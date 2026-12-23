import Foundation

struct StarterRepository: Identifiable, Hashable, Sendable {
    let id: String
    let address: String
    let title: String
    let summary: String

    var validatedAddress: PublicGitAddress? {
        try? PublicGitAddress(address)
    }

    static let defaults: [StarterRepository] = [
        StarterRepository(
            id: "anthropics/skills",
            address: "anthropics/skills",
            title: "Anthropic Official Skills",
            summary: "官方示例仓库，涵盖 PDF、文档、设计与通用工作流。"
        ),
        StarterRepository(
            id: "ComposioHQ/awesome-claude-skills",
            address: "ComposioHQ/awesome-claude-skills",
            title: "Awesome Claude Skills",
            summary: "社区整理的常用 Agent Skill 集合。"
        ),
        StarterRepository(
            id: "vercel-labs/agent-skills",
            address: "vercel-labs/agent-skills",
            title: "Vercel Agent Skills",
            summary: "前端、React 与工程实践相关 Skill。"
        ),
        StarterRepository(
            id: "obra/superpowers",
            address: "obra/superpowers",
            title: "Superpowers",
            summary: "代码审查、规划与调试工作流 Skill。"
        )
    ]
}

struct SkillsCatalogItem: Identifiable, Hashable, Sendable {
    let id: String
    let skillID: String
    let name: String
    let description: String
    let source: String
    let subpath: String?
    let installs: Int?

    var preferredSelectionHint: String {
        if let subpath, !subpath.isEmpty {
            return subpath
        }
        return skillID.isEmpty ? name : skillID
    }

    var formattedInstalls: String? {
        guard let installs, installs > 0 else { return nil }
        if installs >= 1_000_000 {
            return String(format: "%.1fM 安装", Double(installs) / 1_000_000.0)
        }
        if installs >= 1_000 {
            return String(format: "%.1fk 安装", Double(installs) / 1_000.0)
        }
        return "\(installs) 安装"
    }

    func validatedAddress() throws -> PublicGitAddress {
        let parsed = try PublicGitAddress(source)
        if let subpath, !subpath.isEmpty {
            let segments = subpath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if segments.contains("") || segments.contains(".") || segments.contains("..") {
                throw SkillsCatalogError.invalidSourceAddress
            }
        }
        return parsed
    }
}

struct SkillsCatalogPage: Equatable, Sendable {
    let query: String
    let items: [SkillsCatalogItem]
    let hasMore: Bool
    let requestedLimit: Int
}

enum SkillsCatalogError: LocalizedError, Equatable, Sendable {
    case queryTooShort
    case httpError(Int)
    case invalidResponse
    case network(String)
    case invalidSourceAddress

    var errorDescription: String? {
        switch self {
        case .queryTooShort:
            return "请至少输入 2 个字符再搜索 skills.sh。"
        case .httpError(let status):
            return "skills.sh 目录暂时不可用（HTTP \(status)）。可继续使用精选仓库、手动链接或本机文件夹。"
        case .invalidResponse:
            return "skills.sh 返回的数据无法解析。可继续使用精选仓库、手动链接或本机文件夹。"
        case .network(let message):
            return "无法连接 skills.sh：\(message)。可继续使用精选仓库、手动链接或本机文件夹。"
        case .invalidSourceAddress:
            return PublicCheckoutError.invalidAddress.errorDescription
        }
    }
}

protocol SkillsCatalogSearching: Sendable {
    func search(query: String, limit: Int) async throws -> SkillsCatalogPage
}

struct SkillsSHCatalogClient: SkillsCatalogSearching, Sendable {
    static let defaultPageSize = 20
    static let maxLimit = 100
    static let minimumQueryLength = 2
    static let defaultBaseURL = URL(string: "https://skills.sh/api/search")!

    typealias DataFetcher = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let baseURL: URL
    private let fetchData: DataFetcher

    init(
        baseURL: URL = SkillsSHCatalogClient.defaultBaseURL,
        fetchData: @escaping DataFetcher = SkillsSHCatalogClient.fetchAnonymousData
    ) {
        self.baseURL = baseURL
        self.fetchData = fetchData
    }

    func search(query: String, limit: Int = SkillsSHCatalogClient.defaultPageSize) async throws -> SkillsCatalogPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minimumQueryLength else {
            throw SkillsCatalogError.queryTooShort
        }
        let effectiveLimit = min(max(limit, 1), Self.maxLimit)
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw SkillsCatalogError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "limit", value: String(effectiveLimit))
        ]
        guard let url = components.url else {
            throw SkillsCatalogError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetchData(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                throw CancellationError()
            }
            throw SkillsCatalogError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SkillsCatalogError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw SkillsCatalogError.httpError(http.statusCode)
        }

        let payload: SearchResponse
        do {
            payload = try JSONDecoder().decode(SearchResponse.self, from: data)
        } catch {
            throw SkillsCatalogError.invalidResponse
        }

        var seen: Set<String> = []
        var validItems: [SkillsCatalogItem] = []
        validItems.reserveCapacity(payload.skills.count)
        for raw in payload.skills {
            let source = raw.source.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (raw.name ?? raw.skillId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let skillID = (raw.skillId ?? raw.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let description = (raw.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let subpath = raw.subpath?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedSubpath = (subpath?.isEmpty == false) ? subpath : nil
            let itemID = (raw.id ?? "\(source)/\(skillID)").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !itemID.isEmpty, !name.isEmpty, !source.isEmpty else { continue }
            let item = SkillsCatalogItem(
                id: itemID,
                skillID: skillID,
                name: name,
                description: description,
                source: source,
                subpath: normalizedSubpath,
                installs: raw.installs
            )
            guard (try? item.validatedAddress()) != nil else { continue }
            if seen.insert(item.id).inserted {
                validItems.append(item)
            }
        }

        let rawCount = payload.count ?? payload.skills.count
        let hasMore = rawCount >= effectiveLimit && effectiveLimit < Self.maxLimit
        return SkillsCatalogPage(
            query: trimmed,
            items: validItems,
            hasMore: hasMore,
            requestedLimit: effectiveLimit
        )
    }

    static func fetchAnonymousData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    private struct SearchResponse: Decodable {
        let skills: [RawSkill]
        let count: Int?
    }

    private struct RawSkill: Decodable {
        let id: String?
        let skillId: String?
        let name: String?
        let description: String?
        let source: String
        let subpath: String?
        let installs: Int?
    }
}

extension SkillReadModel {
    func installedSkillCount(forRepository address: String) -> Int {
        guard let parsed = try? PublicGitAddress(address) else { return 0 }
        let sourceSkills = Set(sourceItem(for: parsed.sourceKey)?.skills.map(\.id) ?? [])
        let managed = Set(managedSkills.filter { $0.id.sourceKey == parsed.sourceKey }.map(\.id))
        return sourceSkills.union(managed).count
    }

    func isRepositoryInstalled(_ address: String) -> Bool {
        installedSkillCount(forRepository: address) > 0
    }

    func isCatalogItemInstalled(_ item: SkillsCatalogItem) -> Bool {
        guard let parsed = try? item.validatedAddress() else { return false }
        let hint = item.subpath ?? parsed.subpath
        let candidates = sourceItem(for: parsed.sourceKey)?.skills ?? []
        if candidates.contains(where: { Self.matchesCatalogItem(entry: $0, item: item, subpath: hint) }) {
            return true
        }
        return managedSkills.contains { managed in
            guard managed.id.sourceKey == parsed.sourceKey else { return false }
            return Self.matchesCatalogPath(managed.id.repositoryRelativePath, item: item, subpath: hint)
        }
    }

    private static func matchesCatalogItem(
        entry: SkillDirectoryEntry,
        item: SkillsCatalogItem,
        subpath: String?
    ) -> Bool {
        if matchesCatalogPath(entry.id.repositoryRelativePath, item: item, subpath: subpath) {
            return true
        }
        if entry.displayName.caseInsensitiveCompare(item.name) == .orderedSame {
            return true
        }
        if !item.skillID.isEmpty, entry.displayName.caseInsensitiveCompare(item.skillID) == .orderedSame {
            return true
        }
        return false
    }

    private static func matchesCatalogPath(
        _ relativePath: String,
        item: SkillsCatalogItem,
        subpath: String?
    ) -> Bool {
        let loweredPath = relativePath.lowercased()
        if let subpath, !subpath.isEmpty {
            let loweredSubpath = subpath.lowercased()
            if loweredPath == loweredSubpath || loweredPath.hasPrefix(loweredSubpath + "/") {
                return true
            }
        }
        let target = (item.skillID.isEmpty ? item.name : item.skillID).lowercased()
        guard !target.isEmpty else { return false }
        return loweredPath == target || loweredPath.hasSuffix("/" + target)
    }
}
