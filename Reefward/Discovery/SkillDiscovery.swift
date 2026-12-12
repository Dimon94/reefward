import CryptoKit
import Foundation

/// Discovery Scan 的产物状态（#3 resolution §8）。
enum ScanOutcome: Sendable {
    case complete
    case partial
    case failed
}

/// 跳过的单项问题：不可读目录、断链、不可解析的 SKILL.md 等。
struct ScanIssue: Sendable, Equatable {
    let path: String
    let reason: String
}

enum DiscoveryOrigin: Sendable, Equatable {
    case personalSkillRoot
    case projectScanRoot
    case managedUpstream
}

enum ManagedArtifactKind: String, Codable, Hashable, Sendable {
    case skillProjection = "skill-projection"
    case skillIndex = "skill-index"
}

struct ManagedOwnershipMarker: Codable, Equatable, Hashable, Sendable {
    static let fileName = ".reefward-managed.json"
    static let skillIndexDirectoryName = "reefward-skill-index"

    let schemaVersion: Int
    let kind: ManagedArtifactKind
    let host: AgentHost
    let skillSourceKey: String?
    let repositoryRelativePath: String?
    let upstreamCheckoutCanonicalPath: String?
}

/// Discovery Scan 发现的一个候选 Skill（未归因，只产出事实）。
struct DiscoveredSkill: Sendable, Equatable {
    /// as-found 路径（展示用）。
    let asFoundPath: String
    /// 完全解析软链接后的绝对路径（归因与去重用）。
    let canonicalPath: String
    /// frontmatter `name`；缺失或空白时回退安装目录名（展示元数据，不参与身份）。
    let name: String
    let description: String
    /// 发现入口。Identity 用它区分安装投影与纯来源 Skill。
    let origin: DiscoveryOrigin
    /// 包含 canonicalPath 的最内层 Git 工作树根的 canonical 路径；不在任何工作树内为 nil（复制投影）。
    let repositoryRootPath: String?
    /// Skill 目录的确定性内容指纹；nil = 已归因（不需要）或读取不完整（不可参与聚合）。
    /// 只用于复制投影之间的呈现聚合，永不用于来源归因。
    let contentFingerprint: String?
    let managedMarker: ManagedOwnershipMarker?

    init(
        asFoundPath: String,
        canonicalPath: String,
        name: String,
        description: String = "",
        origin: DiscoveryOrigin = .personalSkillRoot,
        repositoryRootPath: String? = nil,
        contentFingerprint: String? = nil,
        managedMarker: ManagedOwnershipMarker? = nil
    ) {
        self.asFoundPath = asFoundPath
        self.canonicalPath = canonicalPath
        self.name = name
        self.description = description
        self.origin = origin
        self.repositoryRootPath = repositoryRootPath
        self.contentFingerprint = contentFingerprint
        self.managedMarker = managedMarker
    }
}

/// Discovery Scan 的完整产出。
struct ScanResult: Sendable {
    let outcome: ScanOutcome
    let skills: [DiscoveredSkill]
    let issues: [ScanIssue]
    /// Discovery 只证明 `.git` 存在；remote 身份归后续 Git Fact seam。
    let candidateSourceRoots: Set<String>
    let projectCheckouts: Set<String>

    init(
        outcome: ScanOutcome,
        skills: [DiscoveredSkill],
        issues: [ScanIssue],
        candidateSourceRoots: Set<String> = [],
        projectCheckouts: Set<String> = []
    ) {
        self.outcome = outcome
        self.skills = skills
        self.issues = issues
        self.candidateSourceRoots = candidateSourceRoots
        self.projectCheckouts = projectCheckouts
    }
}

// MARK: - Discovery 扫描入口

enum Discovery {
    static let personalSkillRoots = HostProfiles.personalSkillRoots()

    private static let maximumProjectScanDepth = 10
    private static let projectScanDirectoryDenylist: Set<String> = [
        ".build", ".git", ".gradle", ".swiftpm", ".venv",
        "Carthage", "DerivedData", "Pods",
        "build", "dist", "node_modules", "out", "target", "vendor", "venv",
    ]

    /// 扫描指定 Personal Skill Root 列表，产出完整 ScanResult。
    /// Root 不存在时视为正常空态（#3 resolution §8）；其他错误记 Scan Issue 并标记 partial。
    /// Canonical Path 去重仅在同一 root 内防环；跨 root 的同一 Skill 由 Identity 层聚合（ADR-0001 §3）。
    static func scanPersonalRoots(_ roots: [String]) -> ScanResult {
        var skills: [DiscoveredSkill] = []
        var issues: [ScanIssue] = []
        var candidateSourceRoots = Set<String>()
        var projectCheckouts = Set<String>()
        var hasPartial = false

        for root in roots {
            var canonicals = Set<String>()
            let fm = FileManager.default
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                // 不存在 = 正常空态，不记 Issue
                continue
            }
            scanDirectory(
                root,
                canonicalRoot: resolveCanonical(root),
                origin: .personalSkillRoot,
                depth: 0,
                canonicals: &canonicals,
                skills: &skills,
                issues: &issues,
                candidateSourceRoots: &candidateSourceRoots,
                projectCheckouts: &projectCheckouts,
                partial: &hasPartial
            )
        }

        let outcome: ScanOutcome = hasPartial ? .partial : .complete
        return ScanResult(
            outcome: outcome,
            skills: skills,
            issues: issues,
            candidateSourceRoots: candidateSourceRoots.union(skills.compactMap(\.repositoryRootPath))
        )
    }

    /// 扫描单个 Project Scan Root。
    /// Canonical Path 去重仅在本次扫描内防环；跨 root 的同一 Skill 由 Identity 层聚合（ADR-0001 §3）。
    static func scanProjectRoot(_ root: String) -> ScanResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            return ScanResult(outcome: .failed, skills: [], issues: [
                ScanIssue(path: root, reason: "目录不存在或不可读")
            ])
        }

        var skills: [DiscoveredSkill] = []
        var issues: [ScanIssue] = []
        var canonicals = Set<String>()
        var candidateSourceRoots = Set<String>()
        var projectCheckouts = Set<String>()
        var hasPartial = false

        scanDirectory(
            root,
            canonicalRoot: resolveCanonical(root),
            origin: .projectScanRoot,
            depth: 0,
            canonicals: &canonicals,
            skills: &skills,
            issues: &issues,
            candidateSourceRoots: &candidateSourceRoots,
            projectCheckouts: &projectCheckouts,
            partial: &hasPartial
        )

        let outcome: ScanOutcome = hasPartial ? .partial : .complete
        return ScanResult(
            outcome: outcome,
            skills: skills,
            issues: issues,
            candidateSourceRoots: candidateSourceRoots.union(skills.compactMap(\.repositoryRootPath)),
            projectCheckouts: projectCheckouts
        )
    }

    /// 一次完整 Discovery Scan：Personal Skill Root 与全部持久 Project Scan Root 共用同一产物。
    static func scanAll(personalRoots: [String], projectRoots: [String]) -> ScanResult {
        let personalResult = scanPersonalRoots(personalRoots)
        let projectResults = projectRoots.map(scanProjectRoot)
        let results = [personalResult] + projectResults
        let hasIncompleteResult = results.contains { result in
            switch result.outcome {
            case .complete: false
            case .partial, .failed: true
            }
        }
        let allProjectRootsFailed = !projectResults.isEmpty && projectResults.allSatisfy { result in
            if case .failed = result.outcome { return true }
            return false
        }
        let outcome: ScanOutcome = personalRoots.isEmpty && allProjectRootsFailed
            ? .failed
            : (hasIncompleteResult ? .partial : .complete)
        let skills = results.flatMap(\.skills)
        let candidateRoots = Set(results.flatMap(\.candidateSourceRoots))
        let upstreamSkills = managedUpstreamSkills(from: skills, candidateRoots: candidateRoots)
        return ScanResult(
            outcome: outcome,
            skills: skills + upstreamSkills,
            issues: results.flatMap(\.issues),
            candidateSourceRoots: candidateRoots,
            projectCheckouts: Set(projectResults.flatMap(\.projectCheckouts))
        )
    }

    // MARK: - 递归遍历

    /// L4 IN: `depth` 以当前 as-found root 为 0；origin 决定扫描几何；canonicalRoot 用于识别软链接目标。
    /// OUT: 追加发现事实；Project Scan Root 命中 denylist 时追加 Scan Issue，第 11 层另标记 partial。
    /// INVARIANT: Project Scan Root 只扫描 0...10 层，as-found 与 canonical 遍历路径均不能绕过 denylist；
    ///            Personal Skill Root 不套用该策略；两者都保持命中 Skill 后叶子停止与 Canonical Path 防环。
    /// TEST: repo://ReefwardTests/DiscoveryTests.swift（denylist、软链接别名、深度 10 边界、隐藏目录与防环）。
    private static func scanDirectory(
        _ path: String,
        canonicalRoot: String,
        origin: DiscoveryOrigin,
        depth: Int,
        canonicals: inout Set<String>,
        skills: inout [DiscoveredSkill],
        issues: inout [ScanIssue],
        candidateSourceRoots: inout Set<String>,
        projectCheckouts: inout Set<String>,
        partial: inout Bool
    ) {
        let fm = FileManager.default
        let canonical = resolveCanonical(path)
        guard canonicals.insert(canonical).inserted else {
            return
        }
        let markerPath = (path as NSString).appendingPathComponent(ManagedOwnershipMarker.fileName)
        let marker: ManagedOwnershipMarker?
        do {
            marker = try readManagedMarker(at: markerPath, directoryName: (path as NSString).lastPathComponent)
        } catch {
            issues.append(ScanIssue(path: markerPath, reason: "受管所有权标记无效或不可读。请恢复有效标记后重新扫描。"))
            partial = true
            return
        }
        if marker?.kind == .skillIndex { return }

        if let upstream = marker?.upstreamCheckoutCanonicalPath,
           fm.fileExists(atPath: (upstream as NSString).appendingPathComponent(".git")) {
            candidateSourceRoots.insert(upstream)
        }
        if fm.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) {
            candidateSourceRoots.insert(canonical)
            if origin == .projectScanRoot { projectCheckouts.insert(canonical) }
        }
        let skillMD = (path as NSString).appendingPathComponent("SKILL.md")

        if marker != nil || fm.fileExists(atPath: skillMD) {
            guard let metadata = parseSkillMD(at: skillMD, asFoundPath: path) else {
                issues.append(ScanIssue(path: path, reason: "SKILL.md 不可解析（frontmatter 缺失或格式错误）"))
                partial = true
                return
            }
            let repositoryRoot = marker == nil ? enclosingWorkTreeRoot(of: canonical) : nil
            var fingerprint: String?
            if marker == nil && repositoryRoot == nil {
                fingerprint = contentFingerprint(ofSkillAtCanonicalPath: canonical)
                if fingerprint == nil {
                    issues.append(ScanIssue(
                        path: path,
                        reason: "Skill 内容读取不完整，无法计算内容指纹；该复制安装不参与聚合"
                    ))
                    partial = true
                }
            }
            skills.append(DiscoveredSkill(
                asFoundPath: path,
                canonicalPath: canonical,
                name: metadata.name,
                description: metadata.description,
                origin: origin,
                repositoryRootPath: repositoryRoot,
                contentFingerprint: fingerprint,
                managedMarker: marker
            ))
            return // 命中 Skill 后叶子停止
        }

        // 非 Skill 目录：继续递归子目录
        let children: [String]
        do {
            children = try fm.contentsOfDirectory(atPath: path)
        } catch {
            issues.append(ScanIssue(path: path, reason: "目录不可读：\(error.localizedDescription)"))
            partial = true
            return
        }

        for child in children.sorted() {
            let childPath = (path as NSString).appendingPathComponent(child)

            // 跟随软链接后的 canonical 路径用于防环
            let canonical = resolveCanonical(childPath)
            if canonicals.contains(canonical) {
                continue // 环或重复，跳过
            }

            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: childPath, isDirectory: &isDir)
            guard exists, isDir.boolValue else {
                if !exists, (try? fm.destinationOfSymbolicLink(atPath: childPath)) != nil {
                    issues.append(ScanIssue(path: childPath, reason: "软链接目标不存在或不可访问"))
                    partial = true
                }
                continue // 跳过非目录条目
            }

            if origin == .projectScanRoot,
               let deniedName = deniedProjectDirectoryName(
                   asFoundName: child,
                   canonicalPath: canonical,
                   canonicalRoot: canonicalRoot
               ) {
                issues.append(ScanIssue(
                    path: childPath,
                    reason: "Project Scan Root denylist 已跳过目录：\(deniedName)"
                ))
                // denylist 定义可信扫描几何；Issue 让排除可见，但不把预期排除误判为不完整。
                continue
            }

            let childDepth = depth + 1
            if origin == .projectScanRoot, childDepth > maximumProjectScanDepth {
                issues.append(ScanIssue(
                    path: childPath,
                    reason: "Project Scan Root 已达到 \(maximumProjectScanDepth) 层深度上限"
                ))
                partial = true
                continue
            }
            // Personal Skill Root 仍只跳过 Git 内部目录，不套用 Project Scan Root denylist 或深度上限。
            if child == ".git" { continue }

            scanDirectory(
                childPath,
                canonicalRoot: canonicalRoot,
                origin: origin,
                depth: childDepth,
                canonicals: &canonicals,
                skills: &skills,
                issues: &issues,
                candidateSourceRoots: &candidateSourceRoots,
                projectCheckouts: &projectCheckouts,
                partial: &partial
            )
        }
    }

    private static func readManagedMarker(at path: String, directoryName: String) throws -> ManagedOwnershipMarker? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let marker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard marker.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        switch marker.kind {
        case .skillIndex:
            guard directoryName == ManagedOwnershipMarker.skillIndexDirectoryName,
                  marker.skillSourceKey == nil, marker.repositoryRelativePath == nil,
                  marker.upstreamCheckoutCanonicalPath == nil else { throw CocoaError(.fileReadCorruptFile) }
        case .skillProjection:
            guard let sourceKey = marker.skillSourceKey,
                  !sourceKey.isEmpty, sourceKey == sourceKey.trimmingCharacters(in: .whitespacesAndNewlines),
                  let relative = marker.repositoryRelativePath,
                  relative.isEmpty || relative.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  let checkout = marker.upstreamCheckoutCanonicalPath, checkout.hasPrefix("/"),
                  (checkout as NSString).standardizingPath == checkout else { throw CocoaError(.fileReadCorruptFile) }
        }
        return marker
    }

    private static func managedUpstreamSkills(
        from skills: [DiscoveredSkill],
        candidateRoots: Set<String>
    ) -> [DiscoveredSkill] {
        var discoveredPaths = Set(skills.filter { $0.repositoryRootPath != nil }.map(\.canonicalPath))
        return skills.compactMap { skill in
            guard let checkout = skill.managedMarker?.upstreamCheckoutCanonicalPath,
                  let relative = skill.managedMarker?.repositoryRelativePath,
                  candidateRoots.contains(checkout) else {
                return nil
            }
            let path = (checkout as NSString).appendingPathComponent(relative)
            guard !discoveredPaths.contains(path), resolveCanonical(path) == path,
                  enclosingWorkTreeRoot(of: path) == checkout,
                  let metadata = parseSkillMD(
                    at: (path as NSString).appendingPathComponent("SKILL.md"), asFoundPath: path
                  ) else {
                return nil
            }
            discoveredPaths.insert(path)
            return DiscoveredSkill(
                asFoundPath: path, canonicalPath: path,
                name: metadata.name, description: metadata.description,
                origin: .managedUpstream, repositoryRootPath: checkout
            )
        }
    }

    private static func deniedProjectDirectoryName(
        asFoundName: String,
        canonicalPath: String,
        canonicalRoot: String
    ) -> String? {
        if projectScanDirectoryDenylist.contains(asFoundName) {
            return asFoundName
        }

        let rootComponents = (canonicalRoot as NSString).pathComponents
        let pathComponents = (canonicalPath as NSString).pathComponents
        let sharedPrefixCount = zip(rootComponents, pathComponents)
            .prefix { $0.0 == $0.1 }
            .count
        return pathComponents
            .dropFirst(sharedPrefixCount)
            .first { projectScanDirectoryDenylist.contains($0) }
    }

    // MARK: - Canonical Path

    /// `realpath` 完全解析软链接后的绝对路径；解析失败时回退到原始路径。
    static func resolveCanonical(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }

    // MARK: - Git 工作树根检测（文件系统事实；Git 子进程 seam 归 #19）

    /// 返回包含 canonicalPath 的最内层 Git 工作树根：自该路径向上找第一个含 `.git` 条目
    /// （目录或文件）的目录；不在任何工作树内返回 nil（复制投影，ADR-0001 §4）。
    /// 这是纯文件系统事实，不调用 git 子进程。
    static func enclosingWorkTreeRoot(of canonicalPath: String) -> String? {
        let fm = FileManager.default
        var dir = canonicalPath
        while true {
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) {
                return dir
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir { return nil }
            dir = parent
        }
    }

    // MARK: - 内容指纹（复制投影聚合的事实基础；fail closed）

    /// 计算 Skill 目录的确定性内容指纹：覆盖目录内全部常规文件的相对路径与字节，
    /// 按相对路径排序后 SHA-256；软链接只记录链接目标字符串，绝不跟随（不读 Skill 目录外内容）。
    /// 任何条目读取失败或遇到非常规文件类型（socket/pipe/设备等）返回 nil——
    /// nil 表示内容未知，调用方记 Scan Issue 且该复制不参与聚合（fail closed）。
    static func contentFingerprint(ofSkillAtCanonicalPath path: String) -> String? {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: path, isDirectory: true)
        // .producesRelativePathURLs：枚举器会把根解析到真实路径（/tmp→/private/tmp 等），
        // 相对路径只能由枚举器自身给出，不能用字符串前缀自算。
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.producesRelativePathURLs]
        ) else { return nil }

        enum EntryPayload { case file(Data), symlink(String) }
        var entries: [(relativePath: String, payload: EntryPayload)] = []

        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            } catch {
                return nil
            }
            // 目录不贡献字节（其存在由文件相对路径隐含）；其余类型分支落空即 fail closed
            if values.isDirectory == true { continue }
            let relativePath = url.relativePath

            if values.isSymbolicLink == true {
                // 只记录链接目标字符串，绝不解析跟随
                guard let dest = try? fm.destinationOfSymbolicLink(atPath: url.path) else { return nil }
                entries.append((relativePath, .symlink(dest)))
            } else if values.isRegularFile == true {
                guard let data = try? Data(contentsOf: url) else { return nil }
                entries.append((relativePath, .file(data)))
            } else {
                return nil // 非常规或未知文件类型：内容未知
            }
        }

        entries.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        for entry in entries {
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0x00]))
            switch entry.payload {
            case .file(let data):
                hasher.update(data: Data([0x46])) // 'F'
                hasher.update(data: data)
            case .symlink(let dest):
                hasher.update(data: Data([0x4C])) // 'L'
                hasher.update(data: Data(dest.utf8))
            }
            hasher.update(data: Data([0x00]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - SKILL.md 原文读取

    /// 读取指定 canonical 路径下的 SKILL.md 原文（只读展示用）；读取失败返回 nil。
    static func skillMarkdown(atCanonicalPath path: String) -> String? {
        try? String(
            contentsOfFile: (path as NSString).appendingPathComponent("SKILL.md"),
            encoding: .utf8
        )
    }

    // MARK: - SKILL.md frontmatter 解析

    /// 解析顶层精确 `SKILL.md`：要求 frontmatter 起止分隔符完整且 `description` 非空白。
    /// 展示名优先取 frontmatter `name`；缺失或空白时回退 as-found 安装目录名。
    /// 其余不合格候选由扫描入口记为 Scan Issue，不进入 Skill 列表。
    private static func parseSkillMD(at path: String, asFoundPath: String) -> (name: String, description: String)? {
        guard let markdown = try? SkillMarkdown(at: URL(fileURLWithPath: path)) else { return nil }
        let installationDirectoryName = (asFoundPath as NSString).lastPathComponent
        let displayName = markdown.name.flatMap { $0.isEmpty ? nil : $0 } ?? installationDirectoryName
        guard !displayName.isEmpty else { return nil }
        return (displayName, markdown.description)
    }
}

struct SkillMarkdown {
    let name: String?
    let description: String
    let disablesModelInvocation: Bool
    let userInvocable: Bool
    private let frontmatter: [String]
    private let rootFieldOffsets: [(key: String, offset: Int)]
    private let body: Substring
    private let indent: String
    init(at path: URL) throws {
        try self.init(content: String(contentsOf: path, encoding: .utf8), path: path)
    }

    init(content: String, path: URL) throws {
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let delimiter: (Substring) -> Bool = { $0.trimmingCharacters(in: .whitespaces) == "---" }
        guard let first = lines.first, delimiter(first), let closing = lines.dropFirst().firstIndex(where: delimiter) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        }
        let header = lines[1..<closing].map(String.init)
        let fields = header.enumerated().compactMap { offset, line in
            line.wholeMatch(of: #/^( *)([a-zA-Z0-9_-]+|"[^"]+"|'[^']+') *: *(.*)$/#).map {
                (offset: offset, indent: String($0.1), key: $0.2.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")), value: String($0.3))
            }
        }
        let indent = fields.map(\.indent).min() ?? ""
        self.indent = indent
        let rootFields = fields.filter { $0.indent == indent }
        func scalar(_ key: String) -> String? {
            guard let field = rootFields.first(where: { $0.key == key }) else { return nil }
            let value = field.value.trimmingCharacters(in: .whitespaces)
            if value.first == ">" || value.first == "|" {
                return header[(field.offset + 1)...].prefix { $0.hasPrefix(indent + " ") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            if value.first == "'", value.last == "'" {
                return value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            }
            if value.first == "\"", let quoted = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) { return quoted }
            return value.isEmpty ? nil : value.components(separatedBy: " #")[0]
        }
        name = scalar("name")
        guard let description = scalar("description"), !description.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        }
        self.description = description
        disablesModelInvocation = scalar("disable-model-invocation")?.trimmingCharacters(in: .whitespaces) == "true"
        userInvocable = scalar("user-invocable")?.trimmingCharacters(in: .whitespaces) == "true"
        frontmatter = header
        rootFieldOffsets = rootFields.map { ($0.key, $0.offset) }
        body = content[lines[closing].endIndex...]
    }

    func rendered(setting key: String, to value: String?) -> Data {
        var excluded = IndexSet()
        for field in rootFieldOffsets where field.key == key {
            let end = frontmatter[(field.offset + 1)...].prefix { $0.hasPrefix(indent + " ") }.endIndex
            excluded.insert(integersIn: field.offset..<end)
        }
        var header = frontmatter.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
        if let value { header.append(indent + key + ": " + value) }
        return Data(("---\n" + header.joined(separator: "\n") + "\n---" + body).utf8)
    }
}
