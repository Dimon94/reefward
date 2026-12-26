import Foundation

struct HostProjectRecordScan: Equatable, Sendable {
    let projectPaths: [String]
    let skillRootsByProject: [String: [String]]
    let warnings: [String]

    init(
        projectPaths: [String],
        skillRootsByProject: [String: [String]] = [:],
        warnings: [String]
    ) {
        self.projectPaths = projectPaths
        self.skillRootsByProject = skillRootsByProject
        self.warnings = warnings
    }

    static let empty = HostProjectRecordScan(projectPaths: [], skillRootsByProject: [:], warnings: [])
}

enum HostProjectRecordReader {
    static let maxConcurrentWorktreeLookups = 6

    static let projectSkillRootRelativePaths: [String] = [
        ".claude/skills",
        ".agents/skills",
        ".codex/skills",
        ".pi/skills",
        ".agent/skills",
        "_agents/skills",
        "_agent/skills",
    ]

    static func existingSkillRoots(in projectPath: String) -> [String] {
        let disk = FileManager.default
        let base = URL(fileURLWithPath: projectPath, isDirectory: true)
        return projectSkillRootRelativePaths.compactMap { rel in
            let dir = base.appendingPathComponent(rel, isDirectory: true)
            var isDir: ObjCBool = false
            guard disk.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return dir.path
        }
    }

    static func read(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        personalRoots: [String]? = nil,
        skillRoots: (String) -> [String] = { HostProjectRecordReader.existingSkillRoots(in: $0) }
    ) -> HostProjectRecordScan {
        let disk = FileManager.default
        let homeCanonical = Discovery.resolveCanonical(homeDirectory.path)
        let resolvedPersonalRoots = (personalRoots ?? HostProfiles.personalSkillRoots(homeDirectory: homeDirectory))
            .map(Discovery.resolveCanonical)

        var rawPaths: [String] = []
        var warnings: [String] = []
        var foundAnyRecordFile = false

        let claudeFile = homeDirectory.appendingPathComponent(".claude.json")
        if disk.fileExists(atPath: claudeFile.path) {
            foundAnyRecordFile = true
            switch readClaudeProjects(at: claudeFile) {
            case .success(let paths):
                rawPaths.append(contentsOf: paths)
            case .failure(.message(let message)):
                warnings.append(message)
            }
        }

        let codexFile = homeDirectory.appendingPathComponent(".codex/config.toml")
        if disk.fileExists(atPath: codexFile.path) {
            foundAnyRecordFile = true
            switch readCodexProjects(at: codexFile) {
            case .success(let paths):
                rawPaths.append(contentsOf: paths)
            case .failure(.message(let message)):
                warnings.append(message)
            }
        }

        if !foundAnyRecordFile {
            warnings.append("未找到 Claude Code 或 Codex 的项目记录，可在设置页手动添加项目文件夹。")
        }

        var seen = Set<String>()
        var validPaths: [String] = []
        var skillRootsByProject: [String: [String]] = [:]
        for raw in rawPaths {
            guard raw.hasPrefix("/") else { continue }
            var isDir: ObjCBool = false
            guard disk.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue else { continue }
            let canonical = Discovery.resolveCanonical(raw)
            guard seen.insert(canonical).inserted else { continue }
            guard passesProjectGuardrails(canonical, homeCanonical: homeCanonical, personalRoots: resolvedPersonalRoots) else {
                continue
            }
            let foundSkillRoots = skillRoots(canonical)
            guard !foundSkillRoots.isEmpty else {
                continue
            }
            validPaths.append(canonical)
            skillRootsByProject[canonical] = foundSkillRoots
        }
        return HostProjectRecordScan(
            projectPaths: validPaths,
            skillRootsByProject: skillRootsByProject,
            warnings: warnings
        )
    }

    static func deduplicateWorktrees(
        _ paths: [String],
        maxConcurrency: Int = maxConcurrentWorktreeLookups,
        commonGitDir: @escaping @Sendable (String) async -> String?
    ) async -> [String] {
        guard !paths.isEmpty, !Task.isCancelled else { return [] }

        struct ProjectKey: Hashable {
            let commonDir: String
            let relativePath: String
        }
        struct ClassifiedPath {
            let canonical: String
            let checkout: (root: String, isMain: Bool)?
        }

        let classified: [ClassifiedPath] = paths.map { path in
            let canonical = Discovery.resolveCanonical(path)
            return ClassifiedPath(canonical: canonical, checkout: enclosingCheckout(of: canonical))
        }

        var linkedPaths: [String] = []
        var seenLinked = Set<String>()
        for item in classified {
            if let checkout = item.checkout, !checkout.isMain, seenLinked.insert(item.canonical).inserted {
                linkedPaths.append(item.canonical)
            }
        }

        let resolvedCommonDirs: [String: String]
        if linkedPaths.isEmpty {
            resolvedCommonDirs = [:]
        } else {
            let limit = max(1, min(maxConcurrency, linkedPaths.count))
            resolvedCommonDirs = await withTaskGroup(of: (String, String?).self) { group in
                var results: [String: String] = [:]
                results.reserveCapacity(linkedPaths.count)
                var nextIndex = 0

                while nextIndex < limit {
                    if Task.isCancelled {
                        group.cancelAll()
                        return results
                    }
                    let canonical = linkedPaths[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (canonical, nil) }
                        return (canonical, await commonGitDir(canonical))
                    }
                }

                for await (canonical, resolved) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let resolved {
                        results[canonical] = Discovery.resolveCanonical(resolved)
                    }
                    if nextIndex < linkedPaths.count {
                        let nextCanonical = linkedPaths[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            guard !Task.isCancelled else { return (nextCanonical, nil) }
                            return (nextCanonical, await commonGitDir(nextCanonical))
                        }
                    }
                }

                return results
            }
        }

        guard !Task.isCancelled else { return [] }

        var order: [ProjectKey] = []
        var groups: [ProjectKey: [(path: String, isMain: Bool)]] = [:]
        var nonGit: [String] = []

        for item in classified {
            let canonical = item.canonical
            guard let checkout = item.checkout else {
                nonGit.append(canonical)
                continue
            }
            let commonDir: String
            if checkout.isMain {
                commonDir = Discovery.resolveCanonical(checkout.root + "/.git")
            } else if let resolved = resolvedCommonDirs[canonical] {
                commonDir = resolved
            } else {
                nonGit.append(canonical)
                continue
            }
            let key = ProjectKey(
                commonDir: commonDir,
                relativePath: String(canonical.dropFirst(checkout.root.count))
            )
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append((canonical, checkout.isMain))
        }

        let merged = order.compactMap { key -> String? in
            let members = groups[key, default: []]
            return members.first(where: \.isMain)?.path ?? members.map(\.path).min()
        }
        var seen = Set<String>()
        return (merged + nonGit).filter { seen.insert($0).inserted }
    }

    private static func enclosingCheckout(of path: String) -> (root: String, isMain: Bool)? {
        var directory = URL(fileURLWithPath: path, isDirectory: true)
        while directory.path != "/" {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(".git").path, isDirectory: &isDirectory
            ) {
                return (directory.path, isDirectory.boolValue)
            }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    private enum ReadFailure: Error {
        case message(String)
    }

    private static func readClaudeProjects(at fileURL: URL) -> Result<[String], ReadFailure> {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            return .failure(.message("无法读取 Claude Code 项目记录（~/.claude.json）。"))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.message("Claude Code 项目记录（~/.claude.json）格式损坏，已跳过自动读取。"))
        }
        guard let projectsValue = object["projects"] else {
            return .success([])
        }
        guard let projects = projectsValue as? [String: Any] else {
            return .failure(.message("Claude Code 项目记录（~/.claude.json）的 projects 字段格式异常，已跳过自动读取。"))
        }
        return .success(projects.keys.sorted())
    }

    private static func readCodexProjects(at fileURL: URL) -> Result<[String], ReadFailure> {
        let content: String
        do {
            content = try String(contentsOf: fileURL, encoding: .utf8)
        } catch {
            return .failure(.message("无法读取 Codex 项目记录（~/.codex/config.toml）。"))
        }
        var paths: [String] = []
        for rawLine in content.components(separatedBy: .newlines) {
            let line = stripTomlComment(rawLine).trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), !line.hasPrefix("[[") else { continue }
            guard line.hasSuffix("]") else {
                return .failure(.message("Codex 项目记录（~/.codex/config.toml）格式损坏，已跳过自动读取。"))
            }
            let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            guard inner.hasPrefix("projects.") else { continue }
            let rest = String(inner.dropFirst("projects.".count)).trimmingCharacters(in: .whitespaces)
            guard let path = parseTomlKeySegment(rest) else {
                return .failure(.message("Codex 项目记录（~/.codex/config.toml）的项目路径格式损坏，已跳过自动读取。"))
            }
            paths.append(path)
        }
        return .success(paths)
    }

    private static func stripTomlComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var result = ""
        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                result.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "#" && !inDouble && !inSingle {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func parseTomlKeySegment(_ raw: String) -> String? {
        if raw.hasPrefix("\"") {
            var result = ""
            var escaped = false
            var index = raw.index(after: raw.startIndex)
            while index < raw.endIndex {
                let ch = raw[index]
                if escaped {
                    switch ch {
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    default: result.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    let remainder = raw[raw.index(after: index)...].trimmingCharacters(in: .whitespaces)
                    return (remainder.isEmpty || remainder.hasPrefix(".")) ? result : nil
                } else {
                    result.append(ch)
                }
                index = raw.index(after: index)
            }
            return nil
        }
        if raw.hasPrefix("'") {
            guard let end = raw[raw.index(after: raw.startIndex)...].firstIndex(of: "'") else { return nil }
            let remainder = raw[raw.index(after: end)...].trimmingCharacters(in: .whitespaces)
            guard remainder.isEmpty || remainder.hasPrefix(".") else { return nil }
            return String(raw[raw.index(after: raw.startIndex)..<end])
        }
        let first = raw.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        return first.isEmpty ? nil : first
    }

    private static func passesProjectGuardrails(
        _ canonicalPath: String,
        homeCanonical: String,
        personalRoots: [String]
    ) -> Bool {
        if canonicalPath == "/" || canonicalPath == homeCanonical { return false }
        for personal in personalRoots {
            if canonicalPath == personal { return false }
            let prefix = canonicalPath == "/" ? "/" : canonicalPath + "/"
            if personal.hasPrefix(prefix) { return false }
        }
        return true
    }
}
