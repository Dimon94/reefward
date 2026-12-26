import Foundation


/// 首批支持的 Agent Host。
enum AgentHost: String, CaseIterable, Codable, CodingKeyRepresentable, Hashable, Sendable, Comparable {
    case claude = "claude"
    case codex = "codex"
    case pi = "pi"
    case antigravity = "antigravity"

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .pi: return "Pi"
        case .antigravity: return "Antigravity"
        }
    }

    static func < (lhs: AgentHost, rhs: AgentHost) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum SkillIndexMode: String, CaseIterable, Codable, Sendable {
    case catalog
    case cliTop5
}

/// 调用面（Invocation Surface）的四个离散档位。
enum ExposureLevel: String, CaseIterable, Codable, Hashable, Sendable {
    case direct = "direct"
    case indexed = "indexed"
    case manualOnly = "manualOnly"
    case disabled = "disabled"

    static let defaultManaged: ExposureLevel = .indexed

    var displayName: String {
        switch self {
        case .direct: return "常驻自动"
        case .indexed: return "按需搜索"
        case .manualOnly: return "仅手动"
        case .disabled: return "停用"
        }
    }
}

/// Host Profile 判断 Skill 路径时使用的发现范围。
enum HostSkillScope: Hashable, Sendable {
    case personal
    case project
}

enum HostReach: Hashable, Sendable {
    case confirmed
    case candidate(runtime: String, version: String)
}

/// 一个 Agent Host 对同名 Skill 的裁决规则。
enum NameCollisionRule: Hashable, Sendable {
    case personalShadowsProject
    case ambiguousCoexistence
}

enum HostVerificationStatus: Hashable, Sendable {
    case verified(managedTargetRootRelativePath: String)
    case unverified(lockReason: String)

    var isWritable: Bool { managedTargetRootRelativePath != nil }

    var managedTargetRootRelativePath: String? {
        guard case .verified(let path) = self else { return nil }
        return path
    }
}

struct ProjectExposureSupport: Equatable, Sendable {
    let supportedLevels: Set<ExposureLevel>
    let hostUnsupportedReason: String?
    let unsupportedLevelReasons: [ExposureLevel: String]

    var isAnySupported: Bool { !supportedLevels.isEmpty }

    func supports(_ level: ExposureLevel) -> Bool {
        supportedLevels.contains(level)
    }

    func unsupportedReason(for level: ExposureLevel) -> String? {
        if let hostUnsupportedReason { return hostUnsupportedReason }
        return unsupportedLevelReasons[level]
    }
}

/// 单个 Agent Host 的只读规则档案。
struct HostProfile: Hashable, Sendable {
    typealias RouteProbe = (runtime: String, version: String, roots: [String])

    private static let antigravityCLILegacyProbe: RouteProbe = (
        "Antigravity CLI", "1.5.25", [".gemini/antigravity-cli/skills", ".gemini/skills"]
    )

    let host: AgentHost
    /// 相对 Home 的 Personal Skill Root。不同宿主可共享同一个根。
    let personalRootRelativePaths: [String]
    /// Project Scan Root 内可归因给该宿主的 Skill 根。
    let projectRootRelativePaths: [String]
    let nameCollisionRule: NameCollisionRule
    let verificationStatus: HostVerificationStatus
    let discoveryRuleRelativePath: String?

    var projectExposureSupport: ProjectExposureSupport {
        switch host {
        case .pi:
            ProjectExposureSupport(
                supportedLevels: Set(ExposureLevel.allCases),
                hostUnsupportedReason: nil,
                unsupportedLevelReasons: [:]
            )
        case .codex:
            ProjectExposureSupport(
                supportedLevels: [.direct, .disabled],
                hostUnsupportedReason: nil,
                unsupportedLevelReasons: [
                    .indexed: "Codex 仅支持常驻自动与停用，不支持在不改项目文件时启用按需搜索。",
                    .manualOnly: "Codex 仅支持常驻自动与停用，不支持在不改项目文件时启用仅手动。",
                ]
            )
        case .claude:
            ProjectExposureSupport(
                supportedLevels: [],
                hostUnsupportedReason: "Claude Code 的全局覆盖会串扰其他项目和个人技能，不改项目文件无法单独控制。",
                unsupportedLevelReasons: [:]
            )
        case .antigravity:
            ProjectExposureSupport(
                supportedLevels: [],
                hostUnsupportedReason: "Antigravity 不提供不改项目文件的项目技能控制通道。",
                unsupportedLevelReasons: [:]
            )
        }
    }

    func supportsProjectExposure(_ level: ExposureLevel) -> Bool {
        projectExposureSupport.supports(level)
    }

    func nativeCommand(name: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandName = trimmedName.isEmpty ? "<name>" : trimmedName
        switch host {
        case .codex: return "$\(commandName)"
        case .claude, .antigravity: return "/\(commandName)"
        case .pi: return "/skill:\(commandName)"
        }
    }

    func entryImpact(
        at path: String, scope: HostSkillScope, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [HostReach] {
        routes(in: scope).compactMap { route in
            Self.containsSkill(at: path, in: route.roots, personalHome: scope == .personal ? homeDirectory : nil)
                ? route.reach : nil
        }
    }

    func projectEntryImpacts(at path: String, matchingFilesystem: Bool = false) -> [(workspace: String, reach: HostReach)] {
        let expandedPath = (path as NSString).expandingTildeInPath
        let routePath = expandedPath.hasSuffix("/") ? expandedPath : expandedPath + "/"
        return routes(in: .project).flatMap { route in
            let workspaces = Set(route.roots.flatMap {
                Self.workspaces(in: routePath, matching: $0, matchingFilesystem: matchingFilesystem)
            })
            return workspaces.sorted().map { ($0, route.reach) }
        }
    }

    private static func workspaces(in routePath: String, matching root: String,
                                   matchingFilesystem: Bool) -> [String] {
        let route = "/\(root)/"
        let options: String.CompareOptions = matchingFilesystem ? [.caseInsensitive] : [.literal]
        var start = routePath.startIndex
        var workspaces: [String] = []
        while let match = routePath.range(of: route, options: options, range: start..<routePath.endIndex) {
            start = routePath.index(before: match.upperBound)
            let prefix = routePath[..<match.lowerBound]
            if routePath[match] != route {
                let selected = String(routePath[..<start])
                let expected = String(prefix) + "/" + root
                guard DiskDirectoryIdentity.matches(selected, expected,
                    allowingVacantLeaf: match.upperBound == routePath.endIndex) else { continue }
            }
            workspaces.append(prefix.isEmpty ? "/" : String(prefix))
        }
        return workspaces
    }

    private func routes(in scope: HostSkillScope) -> [(reach: HostReach, roots: [String])] {
        switch (host, scope) {
        case (.claude, .personal): return [(.confirmed, personalRootRelativePaths)]
        case (.claude, .project): return [(.confirmed, projectRootRelativePaths)]
        case (.codex, .personal): return [(.confirmed, personalRootRelativePaths)]
        case (.codex, .project):
            return [(.confirmed, projectRootRelativePaths), (.candidate(runtime: "Codex", version: "0.177.0"), [".codex/skills"])]
        case (.pi, .personal): return [(.confirmed, personalRootRelativePaths)]
        case (.pi, .project):
            return [(.confirmed, projectRootRelativePaths), (.candidate(runtime: "Pi", version: "1.9.1"), [".agents/skills", ".pi/skills"])]
        case (.antigravity, .personal):
            return [
                (.confirmed, personalRootRelativePaths),
                (.candidate(runtime: Self.antigravityCLILegacyProbe.runtime, version: Self.antigravityCLILegacyProbe.version),
                 Self.antigravityCLILegacyProbe.roots),
                (.candidate(runtime: "Antigravity ACP", version: "1.5.25"), [".gemini/config/skills"]),
            ]
        case (.antigravity, .project):
            return [
                (.confirmed, projectRootRelativePaths),
                (.candidate(runtime: "Antigravity App", version: "2.39.0"), [".agent/skills", "_agents/skills", "_agent/skills"]),
                (.candidate(runtime: "Antigravity ACP", version: "1.5.25"), [".agents/skills"]),
            ]
        }
    }

    func unscannedLegacyPersonalRoutes(home: URL, personalRoots: [String]) -> RouteProbe? {
        guard host == .antigravity else { return nil }
        let probe = Self.antigravityCLILegacyProbe
        let homePath = Self.normalizedHomePath(home)
        let uncovered = probe.roots.filter { root in
            let path = homePath + "/" + root
            return !personalRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        return uncovered.isEmpty ? nil : (probe.runtime, probe.version, uncovered)
    }

    fileprivate func containsSkill(at path: String, scope: HostSkillScope, homeDirectory: URL) -> Bool {
        let supportedRoots = scope == .personal
            ? personalRootRelativePaths
            : projectRootRelativePaths
        return Self.containsSkill(at: path, in: supportedRoots, personalHome: scope == .personal ? homeDirectory : nil)
    }

    private static func normalizedHomePath(_ url: URL) -> String {
        let path = url.path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func containsSkill(at path: String, in supportedRoots: [String], personalHome: URL?) -> Bool {
        let expandedPath = path.hasPrefix("~") ? (path as NSString).expandingTildeInPath : path
        if let personalHome {
            let homePath = normalizedHomePath(personalHome)
            let prefix = homePath == "/" ? "/" : homePath + "/"
            guard expandedPath.hasPrefix(prefix) else { return false }
            let remainder = expandedPath.dropFirst(prefix.count)
            return supportedRoots.contains { relativePath in
                remainder == relativePath || (remainder.hasPrefix(relativePath) && remainder.dropFirst(relativePath.count).first == "/")
            }
        }
        return supportedRoots.contains { relativePath in
            let rootComponent = "/" + relativePath
            return expandedPath.contains(rootComponent + "/") || expandedPath.hasSuffix(rootComponent)
        }
    }
}

enum HostProfiles {
    enum Availability: Equatable, Sendable {
        case installed, absent, unknown
    }

    static func availability(for host: AgentHost, searchPaths: [URL], applications: [URL]) -> Availability {
        guard all.first(where: { $0.host == host })?.verificationStatus.isWritable == true else { return .unknown }
        let tools: [String] = switch host {
        case .codex: ["codex"]
        case .claude: ["claude"]
        case .pi: ["pi"]
        case .antigravity: ["antigravity", "agy"]
        }
        let apps: [String] = switch host {
        case .codex: ["Codex"]
        case .antigravity: ["Antigravity"]
        case .claude, .pi: []
        }
        let disk = FileManager.default
        func executable(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return disk.fileExists(atPath: url.path, isDirectory: &isDirectory) &&
                !isDirectory.boolValue && disk.isExecutableFile(atPath: url.path)
        }
        if searchPaths.contains(where: { directory in tools.contains { executable(directory.appendingPathComponent($0)) } }) ||
            applications.contains(where: { directory in
                apps.contains { name in
                    let app = directory.appendingPathComponent(name + ".app")
                    return Bundle(url: app)?.executableURL.map(executable) == true
                }
            }) {
            return .installed
        }
        return .absent
    }

    static let claudeCode = HostProfile(
        host: .claude,
        personalRootRelativePaths: [".claude/skills"],
        projectRootRelativePaths: [".claude/skills"],
        nameCollisionRule: .personalShadowsProject,
        verificationStatus: .verified(managedTargetRootRelativePath: ".claude/skills"),
        discoveryRuleRelativePath: nil
    )

    static let codex = HostProfile(
        host: .codex,
        personalRootRelativePaths: [".agents/skills", ".codex/skills"],
        projectRootRelativePaths: [".agents/skills"],
        nameCollisionRule: .ambiguousCoexistence,
        verificationStatus: .verified(managedTargetRootRelativePath: ".codex/skills"),
        discoveryRuleRelativePath: nil
    )

    static let pi = HostProfile(
        host: .pi,
        personalRootRelativePaths: [".pi/agent/skills", ".agents/skills"],
        projectRootRelativePaths: [],
        nameCollisionRule: .ambiguousCoexistence,
        verificationStatus: .verified(managedTargetRootRelativePath: ".pi/agent/skills"),
        discoveryRuleRelativePath: nil
    )

    static let antigravity = HostProfile(
        host: .antigravity,
        personalRootRelativePaths: [".gemini/config/skills", ".agents/skills"],
        projectRootRelativePaths: [".agents/skills"],
        nameCollisionRule: .ambiguousCoexistence,
        verificationStatus: .verified(managedTargetRootRelativePath: ".gemini/config/skills"),
        discoveryRuleRelativePath: ".gemini/GEMINI.md"
    )

    static let all: [HostProfile] = [claudeCode, codex, pi, antigravity]

    static func profile(for host: AgentHost) -> HostProfile {
        switch host {
        case .claude: claudeCode
        case .codex: codex
        case .pi: pi
        case .antigravity: antigravity
        }
    }

    /// Discovery 默认扫描的 Personal Skill Root。共享根只返回一次。
    static func personalSkillRoots(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        var seen = Set<String>()
        return all.flatMap(\.personalRootRelativePaths).compactMap { relativePath in
            let path = homeDirectory.appendingPathComponent(relativePath).path
            return seen.insert(path).inserted ? path : nil
        }
    }

    /// 根据 as-found 路径与发现范围派生全部 Agent Host；共享根可返回多个宿主。
    static func hosts(
        for asFoundPath: String, scope: HostSkillScope, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Set<AgentHost> {
        Set(all.compactMap { profile in
            profile.containsSkill(at: asFoundPath, scope: scope, homeDirectory: homeDirectory) ? profile.host : nil
        })
    }
}
