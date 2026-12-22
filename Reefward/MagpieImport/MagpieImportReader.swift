import Foundation

struct MagpieImportReader: MagpieReading {
    private let observe: @Sendable (URL) -> Void

    init(observe: @escaping @Sendable (URL) -> Void = { _ in }) {
        self.observe = observe
    }

    func read(root: URL, scope: MagpieImport.Scope) async throws -> MagpieImport.Facts {
        let root = ScopedDisk.path(root.path)
        let manifestPath = root + "/library.json"
        let registered = scope.managedRecords.map {
            ScopedDisk.path($0.upstreamCheckoutCanonicalPath + "/" + $0.repositoryRelativePath)
        }
        let external = (scope.personalRoots + scope.projectRoots).map { ScopedDisk.path($0.path) } + registered
        let disk = ScopedDisk(roots: [manifestPath, root + "/library/skills", root + "/skill-router"] + external,
                              observe: observe)
        let bytes: Data
        do {
            bytes = try disk.bytes(manifestPath, within: manifestPath)
        } catch ScopedDisk.Failure.missing {
            throw MagpieImport.ReadProblem.missingManifest
        } catch {
            throw MagpieImport.ReadProblem.unreadableManifest
        }
        guard let manifest = try? JSONDecoder().decode(Library.self, from: bytes) else {
            throw MagpieImport.ReadProblem.invalidManifest
        }
        var inventory = Inventory(manifest: manifest, root: root, scope: scope, disk: disk)
        return try inventory.read()
    }
}

extension MagpieImportReader {
    struct Row<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    struct Library: Decodable {
        let skills: [Row<Skill>]?
        let sharedSkills: Bool?
        let copySkills: Bool?
        let skillHow: [String: Row<String>]?
        let skillRouter: Bool?
        let skillRouterName: String?
        let projects: [Row<Project>]?
        let applied: [String: Row<Applied>]?

        struct Skill: Decodable {
            let name: String
            let called: String?
            let bundle: String?
            let agents: [String]?
            let offHere: Bool?
            let router: String?
            let source: Source?
            let shared: Source?
            let from: String?
            let home: Home?
            let commit: String?
            let pending: Bool?
            let missing: [String]?
            let gone: String?
        }
        struct Source: Decodable {
            let kind: String
            let repo: String?
            let dir: String?
            let path: String?
            let ref: String?
            let via: String?
        }
        struct Home: Decodable {
            let dir: String?
            let entries: [Entry]?
            struct Entry: Decodable { let agent: String; let path: String; let link: String? }
        }
        struct Project: Decodable {
            let dir: String
            let skills: [String: Row<[String]>]?
            let placed: [String]?
            let copy: Bool?
            let trees: [Row<Project>]?
        }
        struct Applied: Decodable {
            let skills: [String]?
            let router: Bool?
            let routerCommands: [Row<Command>]?
        }
        struct Command: Decodable { let name: String; let path: String; let hash: String }
    }

    struct Inventory {
        typealias FS = ScopedDisk
        typealias Library = MagpieImportReader.Library
        typealias Row<Value: Decodable> = MagpieImportReader.Row<Value>

        let manifest: Library
        let root: String
        let scope: MagpieImport.Scope
        let disk: ScopedDisk
        var gaps: [MagpieImport.Reason] = []
        var entries: [String: MagpieImport.Entry] = [:]
        var hostTrails: [String: Result<Set<String>, any Error>] = [:]

        var store: String { root + "/library/skills" }
        var routerStore: String { root + "/skill-router" }
        var projectRoots: [String] { scope.projectRoots.map { FS.path($0.path) } }
        private var personalRoots: [String] { scope.personalRoots.map(\.path) }
        var routerName: String { manifest.skillRouterName.flatMap { FS.relative($0) && !$0.contains("/") ? $0 : nil } ?? "magpie-skills" }
        private static let projectDirs = [".agents/skills", ".claude/skills", ".pi/skills", ".codex/skills"]

        mutating func read() throws -> MagpieImport.Facts {
            let rows = manifest.skills ?? []
            guard !rows.isEmpty else { return .init(records: [], entries: [], gaps: []) }
            let duplicates = Dictionary(grouping: rows.compactMap(\.value), by: \.name).filter { $0.value.count > 1 }.keys
            let declared = readProjects(manifest.projects ?? [])
            let unlisted = Set(projectRoots).subtracting(declared.map(\.dir)).sorted()
            let projects = declared + unlisted.map { ProjectPlacement(dir: $0, skills: [:], placed: [], copy: false) }
            let personal = readPersonalFolders()
            let applied = manifest.applied ?? [:]
            for name in applied.keys.sorted() {
                if applied[name]?.value == nil { gaps.append(note(.incomplete, "applied.\(name) 无法解码")) }
                if Self.host(name) == nil { gaps.append(note(.unsupported, "旧分发记录含未支持宿主 \(name)")) }
            }
            var records: [MagpieImport.Record] = []
            for (index, row) in rows.enumerated() {
                try Task.checkCancellation()
                let label = "skills[\(index)]"
                guard let skill = row.value, FS.relative(skill.name), !skill.name.contains("/") else {
                    gaps.append(note(.incomplete, "\(label) 无法解码或库内名称无效"))
                    continue
                }
                guard skill.bundle?.isEmpty != false else { continue }
                let id = MagpieImport.RecordID(rawValue: label)
                let slot = store + "/" + skill.name
                let duplicate = duplicates.contains(skill.name)
                if duplicate { gaps.append(note(.conflict, "\(label) 的库内名称重复")) }
                let (original, originalRules) = original(skill, id: id, slot: slot, duplicate: duplicate)
                let verdict = SkillDirectory.original(for: original)
                let folderCheckout = folderCheckout(for: verdict)
                let managedFolderOriginal = folderCheckout.flatMap { anchor in
                    scope.managedRecords.contains { matchesManagedOriginal(anchor, record: $0) } ? anchor : nil
                }
                let historical = history(skill)
                var rules = originalRules + recordRules(skill, label: label)
                let name = skill.called?.isEmpty == false ? skill.called ?? skill.name : skill.name
                var unsupported: [URL: MagpieImport.UnsupportedReaders] = [:]
                for folder in personal {
                    for (path, kind) in personalEntries(folder, skill: skill) {
                        let candidates = HostProfiles.hosts(for: folder.path, scope: .personal, homeDirectory: scope.homeDirectory)
                        let shared = folder.path.hasSuffix("/.agents/skills")
                        let input = Placement(path: path, folder: folder.path, kind: kind, project: nil,
                                              listed: skill.agents ?? [], readers: candidates, forcedCopy: false,
                                              placed: shared ? manifest.sharedSkills == true : true)
                        unsupported[FS.url(path)] = unsupportedReaders(input)
                        if let entry = entry(input, id: id, slot: slot, skill: skill, duplicate: duplicate,
                                             original: verdict, folderCheckout: folderCheckout) {
                            add(entry)
                            if kind == .routerMember || kind == .namedEntry {
                                rules += candidates.sorted().map { rule(.entry, .routed, "当前保留旧路由入口", host: $0, path: path) }
                            }
                        }
                    }
                }
                rules += projectEntries(projects, skill: skill, id: id, slot: slot, duplicate: duplicate)
                rules += commandEntries(applied, skill: skill, id: id, slot: slot, duplicate: duplicate)
                gaps += original.gaps
                records.append(.init(id: id, name: name, sourceHint: sourceHint(skill), historicalLocations: historical.map(FS.url),
                                     originalEvidence: original, managedFolderOriginal: managedFolderOriginal, rules: rules,
                                     unsupportedReaders: unsupported))
            }
            return .init(records: records, entries: physicalEntries(), gaps: gaps)
        }

        static func host(_ name: String) -> AgentHost? {
            name == "agy" ? .antigravity : AgentHost(rawValue: name)
        }

        func note(_ kind: MagpieImport.Reason.Kind, _ detail: String, at path: String? = nil) -> MagpieImport.Reason {
            .init(kind, detail: detail, locations: [FS.url(path ?? root + "/library.json")])
        }

        func rule(_ origin: MagpieImport.RuleEvidence.Origin, _ effect: MagpieImport.RuleEvidence.Effect, _ detail: String,
                          name: String? = nil, host: AgentHost? = nil, project: String? = nil,
                          path: String? = nil, kind: MagpieImport.Reason.Kind = .observed) -> MagpieImport.RuleEvidence {
            .init(origin: origin, effect: effect, host: host ?? name.flatMap(Self.host), legacyHostName: name,
                  projectRoot: project.map(FS.url), evidence: note(kind, detail, at: path))
        }

        func history(_ skill: Library.Skill) -> [String] {
            let oldEntries = (skill.home?.entries ?? []).flatMap { [$0.path, $0.link] }
            let hints = [skill.home?.dir, skill.source?.via, skill.shared?.dir, skill.shared?.via]
            return Set((hints + oldEntries).compactMap { $0 }.filter(FS.absolute)).sorted()
        }

        private mutating func recordRules(_ skill: Library.Skill, label: String) -> [MagpieImport.RuleEvidence] {
            var rules: [MagpieImport.RuleEvidence] = []
            for name in Set((skill.agents ?? []) + (skill.home?.entries ?? []).map(\.agent)).sorted() {
                if Self.host(name) == nil { gaps.append(note(.unsupported, "\(label) 含未支持宿主 \(name)")) }
                if skill.agents?.contains(name) == true {
                    let mode = distributionMode(name)
                    rules.append(rule(.library, mode == nil ? .unresolved : .distributionSetting,
                                      skill.offHere == true ? "在个人名单中，本机关闭" : "在个人名单中 · \(mode ?? "未知")",
                                      name: name, kind: mode == nil ? .unsupported : .observed))
                    if mode == nil { gaps.append(note(.unsupported, "\(label) 的宿主分发选项无法识别")) }
                    if skill.router == "direct" {
                        rules.append(rule(.library, .direct, "旧设置要求直接分发", name: name))
                    } else if manifest.skillRouter == true {
                        rules.append(rule(.library, .routed, "旧库开启技能路由", name: name))
                    }
                }
            }
            if let router = skill.router, !router.isEmpty, router != "direct" {
                gaps.append(note(.unsupported, "\(label) 的技能路由规则无法识别"))
                rules.append(rule(.library, .unresolved, "旧技能路由规则无法识别", kind: .unsupported))
            }
            for name in (manifest.applied ?? [:]).keys.sorted() {
                guard let applied = manifest.applied?[name]?.value else { continue }
                if applied.skills?.contains(skill.name) == true {
                    rules.append(rule(.history, .distributionSetting, "旧分发记录曾写入该技能", name: name))
                }
                if applied.router == true, skill.agents?.contains(name) == true {
                    rules.append(rule(.history, .unresolved, "旧分发记录曾写入路由器，成员仍须核实", name: name))
                }
            }
            return rules
        }

        func distributionMode(_ name: String) -> String? {
            guard let override = manifest.skillHow?[name] else { return manifest.copySkills == true ? "copy" : "link" }
            return ["link", "copy"].contains(override.value ?? "") ? override.value : nil
        }

        private mutating func readPersonalFolders() -> [(path: String, routers: [String])] {
            let paths = HostProfiles.all.flatMap(\.personalRootRelativePaths)
            let folders = Set(personalRoots.flatMap { root -> [String] in
                paths.compactMap { path in
                    if root.hasSuffix("/" + path) { return root }
                    if root.hasSuffix("/" + FS.parent(path)) { return root + "/skills" }
                    if paths.contains(where: { root.hasSuffix("/" + $0) || root.hasSuffix("/" + FS.parent($0)) }) { return nil }
                    return root + "/" + path
                }
            })
            return folders.sorted().compactMap { path in
                do {
                    let names = try disk.names(path)
                    let routers = names.compactMap { name -> String? in
                        let entry = path + "/" + name
                        guard let link = try? disk.link(entry), isRouter(FS.destination(link, at: entry)) else { return nil }
                        return entry
                    }
                    return (path, routers)
                } catch FS.Failure.missing {
                    return nil
                } catch {
                    gaps.append(FS.reason(error, at: path))
                    return nil
                }
            }
        }

        private func isRouter(_ target: String) -> Bool {
            FS.parent(target) == routerStore && target.split(separator: "/").last?.wholeMatch(of: #/[a-f0-9]{12}/#) != nil
        }

        private func personalEntries(_ folder: (path: String, routers: [String]), skill: Library.Skill) -> [(String, MagpieImport.Location.Kind?)] {
            var paths = [(String, MagpieImport.Location.Kind?)]()
            let names = Set([skill.name, skill.called].compactMap { $0 }.filter { FS.relative($0) && !$0.contains("/") })
            for name in names.sorted() {
                let path = folder.path + "/" + name
                let kind: MagpieImport.Location.Kind?
                if let link = try? disk.link(path), FS.parent(FS.destination(link, at: path)).hasPrefix(routerStore + "/"),
                   FS.parent(FS.destination(link, at: path)).hasSuffix("-slash") {
                    kind = .namedEntry
                } else {
                    kind = nil
                }
                paths.append((path, kind))
            }
            for router in folder.routers { paths.append((router + "/.skills/" + skill.name, .routerMember)) }
            return paths
        }

        private struct ProjectPlacement {
            let dir: String
            let skills: [String: Row<[String]>]
            let placed: Set<String>
            let copy: Bool
        }

        private mutating func readProjects(_ rows: [Row<Library.Project>]) -> [ProjectPlacement] {
            var result: [ProjectPlacement] = []
            for (index, row) in rows.enumerated() {
                guard let row = row.value, FS.absolute(row.dir) else {
                    gaps.append(note(.incomplete, "projects[\(index)] 的项目目录无效"))
                    continue
                }
                let dir = FS.path(row.dir)
                let placed = row.placed ?? []
                if placed.contains(where: { !FS.relative($0) }) {
                    gaps.append(note(.incomplete, "项目放置记录含无效相对路径", at: dir))
                }
                result.append(.init(dir: dir, skills: row.skills ?? [:], placed: Set(placed.filter(FS.relative)), copy: row.copy ?? false))
                result += readProjects(row.trees ?? [])
            }
            let repeated = Dictionary(grouping: result, by: \.dir).filter { $0.value.count > 1 }.keys
            gaps += repeated.sorted().map { note(.conflict, "同一项目有多份放置记录", at: $0) }
            return result.map {
                repeated.contains($0.dir) ? .init(dir: $0.dir, skills: $0.skills, placed: [], copy: $0.copy) : $0
            }
        }

        private mutating func projectEntries(_ projects: [ProjectPlacement], skill: Library.Skill, id: MagpieImport.RecordID,
                                             slot: String, duplicate: Bool) -> [MagpieImport.RuleEvidence] {
            var rules: [MagpieImport.RuleEvidence] = []
            for project in projects {
                let recorded = project.skills[skill.name] != nil || project.placed.contains { $0.hasSuffix("/" + skill.name) }
                if !recorded && !projectRoots.contains(project.dir) { continue }
                let names = project.skills[skill.name]?.value ?? []
                if project.skills[skill.name] != nil && project.skills[skill.name]?.value == nil {
                    gaps.append(note(.incomplete, "项目的技能名单无法解码", at: project.dir))
                }
                for name in Set(names).sorted() {
                    rules.append(rule(.project, Self.host(name) == nil ? .unresolved : .distributionSetting,
                                      "在旧项目名单中", name: name, project: project.dir,
                                      kind: Self.host(name) == nil ? .unsupported : .observed))
                }
                guard projectRoots.contains(where: { FS.contains(FS.path(project.dir), in: FS.path($0)) }) else {
                    gaps.append(note(.outsideScope, "旧项目超出扫描范围。指定目录后重新核实", at: project.dir))
                    continue
                }
                for folder in Self.projectDirs {
                    let relative = folder + "/" + skill.name
                    let path = project.dir + "/" + relative
                    let readers = HostProfiles.hosts(for: "/" + folder, scope: .project)
                    let input = Placement(path: path, folder: project.dir + "/" + folder, kind: nil, project: project.dir, listed: names,
                                          readers: readers, forcedCopy: project.copy, placed: project.placed.contains(relative))
                    if let result = entry(input, id: id, slot: slot, skill: skill, duplicate: duplicate) {
                        add(result)
                    } else if input.placed {
                        gaps.append(note(.missing, "历史放置记录未见当前入口", at: path))
                    }
                }
            }
            return rules
        }
    }
}
