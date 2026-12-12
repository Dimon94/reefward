import CryptoKit
import Foundation

private typealias Import = MagpieImport

struct MagpieImportReader: MagpieReading {
    private let observe: @Sendable (URL) -> Void

    init(observe: @escaping @Sendable (URL) -> Void = { _ in }) {
        self.observe = observe
    }

    func read(root: URL, scope: MagpieImport.Scope) async throws -> MagpieImport.Facts {
        let root = ScopedDisk.path(root.path)
        let manifestPath = root + "/library.json"
        let external = (scope.personalRoots + scope.projectRoots + scope.registeredOriginals).map { ScopedDisk.path($0.path) }
        let disk = ScopedDisk(roots: [manifestPath, root + "/library/skills", root + "/skill-router"] + external,
                              observe: observe)
        let bytes: Data
        do {
            bytes = try disk.bytes(manifestPath, within: manifestPath)
        } catch ScopedDisk.Failure.missing {
            throw Import.ReadProblem.missingManifest
        } catch {
            throw Import.ReadProblem.unreadableManifest
        }
        guard let manifest = try? JSONDecoder().decode(Library.self, from: bytes) else {
            throw Import.ReadProblem.invalidManifest
        }
        var inventory = Inventory(manifest: manifest, root: root, scope: scope, disk: disk)
        return try inventory.read()
    }
}

private struct Row<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

private struct Library: Decodable {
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

private struct ScopedDisk {
    enum Failure: Error { case missing, outside, unreadable, invalid }

    let roots: [String]
    let observe: @Sendable (URL) -> Void
    private let fm = FileManager.default

    static func path(_ raw: String) -> String {
        var components: [Substring] = []
        for component in raw.split(separator: "/") where component != "." {
            if component == ".." { _ = components.popLast() }
            else { components.append(component) }
        }
        if components.first == "var" || components.first == "tmp" { components.insert("private", at: 0) }
        return "/" + components.joined(separator: "/")
    }
    static func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: false) }
    static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    static func contains(_ path: String, in root: String) -> Bool {
        root == "/" || path == root || path.hasPrefix(root + "/")
    }
    static func absolute(_ path: String) -> Bool { path.hasPrefix("/") && relative(String(path.dropFirst())) }
    static func relative(_ path: String) -> Bool {
        path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0")
        }
    }
    static func destination(_ link: String, at path: String) -> String {
        Self.path(link.hasPrefix("/") ? link : parent(path) + "/" + link)
    }

    private func read<T>(_ path: String, _ action: () throws -> T) throws -> T {
        observe(Self.url(path))
        do { return try action() }
        catch CocoaError.fileNoSuchFile { throw Failure.missing }
        catch CocoaError.fileReadNoSuchFile { throw Failure.missing }
        catch { throw Failure.unreadable }
    }
    private func type(_ path: String) throws -> FileAttributeType {
        try read(path) { try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType ?? .typeUnknown }
    }
    func resolve(_ raw: String, within boundary: String? = nil, followLeaf: Bool = true) throws -> String {
        let allowed = boundary.map { [$0] } ?? roots
        var path = Self.path(raw)
        var links = Set<String>()
        while allowed.contains(where: { Self.contains(path, in: $0) }) {
            var prefix = ""
            var replacement: String?
            let parts = path.split(separator: "/")
            for (index, component) in parts.enumerated() {
                prefix += "/" + component
                let kind = try type(prefix)
                let leaf = index == parts.count - 1
                if kind == .typeSymbolicLink, !leaf || followLeaf {
                    guard links.insert(prefix).inserted else { throw Failure.invalid }
                    let link = try read(prefix) { try fm.destinationOfSymbolicLink(atPath: prefix) }
                    let parent = Self.parent(prefix)
                    let target = link.hasPrefix("/") ? link : parent + "/" + link
                    let relocated = Self.path(target)
                    guard !link.split(separator: "/").drop(while: { $0 == ".." || $0 == "." }).contains("..") else {
                        throw Failure.invalid
                    }
                    replacement = ([relocated] + parts.dropFirst(index + 1).map(String.init)).joined(separator: "/")
                    break
                }
                if !leaf, kind != .typeDirectory { throw Failure.invalid }
            }
            guard let replacement else { return path }
            path = replacement
        }
        throw Failure.outside
    }
    func link(_ path: String) throws -> String? {
        let leaf = try resolve(path, followLeaf: false)
        guard try type(leaf) == .typeSymbolicLink else { return nil }
        return try read(leaf) { try fm.destinationOfSymbolicLink(atPath: leaf) }
    }
    func bytes(_ path: String, within root: String? = nil) throws -> Data {
        let file = try resolve(path, within: root)
        guard try type(file) == .typeRegular else { throw Failure.invalid }
        return try read(file) { try Data(contentsOf: Self.url(file)) }
    }
    func names(_ path: String) throws -> [String] {
        let directory = try resolve(path)
        guard try type(directory) == .typeDirectory else { throw Failure.invalid }
        return try read(directory) { try fm.contentsOfDirectory(atPath: directory).sorted() }
    }
    func sameContents(_ copy: String, _ original: String) throws -> Bool {
        let contents = try names(copy).filter { $0 != ".magpie-library" }
        guard try contents == names(original).filter({ $0 != ".magpie-library" }) else { return false }
        return try contents.allSatisfy { name in
            let lhs = copy + "/" + name, rhs = original + "/" + name
            let kind = try type(lhs)
            guard try kind == type(rhs) else { return false }
            switch kind {
            case .typeDirectory: return try sameContents(lhs, rhs)
            case .typeRegular: return try bytes(lhs) == bytes(rhs)
            case .typeSymbolicLink: return try link(lhs) == link(rhs)
            default: throw Failure.invalid
            }
        }
    }
    static func reason(_ error: Error, at path: String) -> Import.Reason {
        let locations = [url(path)]
        switch error as? Failure {
        case .missing: return .init(.missing, detail: "已核实路径不存在", locations: locations)
        case .outside: return .init(.outsideScope, detail: "超出扫描范围。指定目录后重新核实", locations: locations)
        case .invalid: return .init(.incomplete, detail: "路径类型或链接结构无法核实", locations: locations)
        default: return .init(.unreadable, detail: "无法读取。检查目录权限后重新核实", locations: locations)
        }
    }
}

private struct Inventory {
    typealias FS = ScopedDisk

    let manifest: Library
    let root: String
    let scope: Import.Scope
    let disk: ScopedDisk
    var gaps: [Import.Reason] = []
    var entries: [String: Import.Entry] = [:]

    private var store: String { root + "/library/skills" }
    private var routerStore: String { root + "/skill-router" }
    private var projectRoots: [String] { scope.projectRoots.map(\.path) }
    private var personalRoots: [String] { scope.personalRoots.map(\.path) }
    private var routerName: String { manifest.skillRouterName.flatMap { FS.relative($0) && !$0.contains("/") ? $0 : nil } ?? "magpie-skills" }
    private static let projectDirs = [".agents/skills", ".claude/skills", ".pi/skills", ".codex/skills"]

    mutating func read() throws -> Import.Facts {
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
        var records: [Import.Record] = []
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            let label = "skills[\(index)]"
            guard let skill = row.value, FS.relative(skill.name), !skill.name.contains("/") else {
                gaps.append(note(.incomplete, "\(label) 无法解码或库内名称无效"))
                continue
            }
            guard skill.bundle?.isEmpty != false else { continue }
            let id = Import.RecordID(rawValue: label)
            let slot = store + "/" + skill.name
            let duplicate = duplicates.contains(skill.name)
            if duplicate { gaps.append(note(.conflict, "\(label) 的库内名称重复")) }
            let (original, originalRules) = original(skill, id: id, slot: slot, duplicate: duplicate)
            let historical = history(skill)
            var rules = originalRules + recordRules(skill, label: label, history: historical)
            let name = skill.called?.isEmpty == false ? skill.called ?? skill.name : skill.name
            for folder in personal {
                for (path, kind) in personalEntries(folder, skill: skill) {
                    let candidates = HostProfiles.hosts(for: folder.path, scope: .personal)
                    let shared = folder.path.hasSuffix("/.agents/skills")
                    let input = Placement(path: path, folder: folder.path, kind: kind, project: nil,
                                          listed: skill.agents ?? [], readers: candidates, forcedCopy: false,
                                          placed: shared ? manifest.sharedSkills == true : true)
                    if let entry = entry(input, id: id, slot: slot, skill: skill, duplicate: duplicate) {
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
                                 originalEvidence: original, rules: rules))
        }
        return .init(records: records, entries: entries.values.sorted { $0.location.asFoundURL.path < $1.location.asFoundURL.path }, gaps: gaps)
    }

    private static func host(_ name: String) -> AgentHost? {
        name == "agy" ? .antigravity : AgentHost(rawValue: name)
    }

    private func note(_ kind: Import.Reason.Kind, _ detail: String, at path: String? = nil) -> Import.Reason {
        .init(kind, detail: detail, locations: [FS.url(path ?? root + "/library.json")])
    }

    private func rule(_ origin: Import.RuleEvidence.Origin, _ effect: Import.RuleEvidence.Effect, _ detail: String,
                      name: String? = nil, host: AgentHost? = nil, project: String? = nil,
                      path: String? = nil, kind: Import.Reason.Kind = .observed) -> Import.RuleEvidence {
        .init(origin: origin, effect: effect, host: host ?? name.flatMap(Self.host), legacyHostName: name,
              projectRoot: project.map(FS.url), evidence: note(kind, detail, at: path))
    }

    private func history(_ skill: Library.Skill) -> [String] {
        let oldEntries = (skill.home?.entries ?? []).flatMap { [$0.path, $0.link] }
        let hints = [skill.home?.dir, skill.source?.via, skill.shared?.dir, skill.shared?.via]
        return Set((hints + oldEntries).compactMap { $0 }.filter(FS.absolute)).sorted()
    }

    private mutating func recordRules(_ skill: Library.Skill, label: String, history: [String]) -> [Import.RuleEvidence] {
        var rules = history.map { rule(.history, .unresolved, "旧位置待核实", path: $0, kind: .insufficientEvidence) }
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

    private func distributionMode(_ name: String) -> String? {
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

    private func personalEntries(_ folder: (path: String, routers: [String]), skill: Library.Skill) -> [(String, Import.Location.Kind?)] {
        var paths = [(String, Import.Location.Kind?)]()
        let names = Set([skill.name, skill.called].compactMap { $0 }.filter { FS.relative($0) && !$0.contains("/") })
        for name in names.sorted() {
            let path = folder.path + "/" + name
            let kind: Import.Location.Kind?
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
            let dir = row.dir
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

    private mutating func projectEntries(_ projects: [ProjectPlacement], skill: Library.Skill, id: Import.RecordID,
                                         slot: String, duplicate: Bool) -> [Import.RuleEvidence] {
        var rules: [Import.RuleEvidence] = []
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

private extension Inventory {
    struct Placement {
        let path: String
        let folder: String
        let kind: Import.Location.Kind?
        let project: String?
        let listed: [String]
        let readers: Set<AgentHost>
        let forcedCopy: Bool
        let placed: Bool
    }

    mutating func entry(_ placement: Placement, id: Import.RecordID, slot: String, skill: Library.Skill,
                        duplicate: Bool, command: Library.Command? = nil) -> Import.Entry? {
        let path = placement.path
        let link: String?
        do {
            link = try disk.link(path)
        } catch FS.Failure.missing {
            return nil
        } catch {
            gaps.append(FS.reason(error, at: path))
            return nil
        }

        let markerPath = path + "/.magpie-library"
        let marker = link == nil && command == nil ? try? disk.bytes(markerPath) : nil
        let kind = placement.kind ?? (link != nil ? .link : marker == nil ? .directory : .copy)
        let target: Import.Finding<URL>
        var evidence: [Import.Reason] = []
        var present = false
        do {
            let physical = try disk.resolve(path)
            let body = try disk.bytes(command == nil ? physical + "/SKILL.md" : physical)
            if body.isEmpty { throw FS.Failure.invalid }
            present = true
            target = .known(FS.url(physical))
        } catch {
            let reason = FS.reason(error, at: path)
            if link == nil, marker == nil, command == nil, kind == .directory {
                if reason.kind != .missing { gaps.append(reason) }
                return nil
            }
            target = .unknown(reason)
            evidence.append(reason)
        }
        let destination = link.map { FS.destination($0, at: path) }
        var exact = present && destination == slot
        if let marker {
            let first = String(decoding: marker, as: UTF8.self).split(whereSeparator: \.isNewline).first
            let expected = "copied from "
            let source = first.flatMap { line -> String? in
                guard line.hasPrefix(expected) else { return nil }
                return String(line.dropFirst(expected.count))
                    .replacingOccurrences(of: " by magpie, and copied again when it changes", with: "")
            }
            let matched = source.map { FS.absolute($0) && FS.path($0) == slot } == true
            exact = present && matched && (try? disk.sameContents(path, slot)) == true
            if !exact { evidence.append(note(.conflict, "复制标记或文件内容失配。保留副本供核对", at: path)) }
        }
        if let command, present, let body = try? disk.bytes(path) {
            let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            exact = hash == command.hash && link == nil
            if !exact { evidence.append(note(.conflict, "命令内容与旧分发记录失配。保留现文件", at: path)) }
        }
        if present, !exact, kind == .link {
            evidence.append(note(.conflict, "链接当前指向其他入口。核对原目标", at: path))
        }
        let isProject = placement.project != nil
        let candidate = isProject ? projectCandidate(placement.folder) : nil
        let matchedManagedHost = present && !isProject ? managedHost(at: path, link: link) : nil
        let supported = Set(placement.listed.compactMap(Self.host))
        let hostIDs = placement.readers.union(supported).union(candidate.map { [$0.0] } ?? [])
        let slotAvailability: Import.Finding<Bool>
        do {
            slotAvailability = .known(try !disk.bytes(slot + "/SKILL.md").isEmpty)
        } catch FS.Failure.missing {
            slotAvailability = .known(false)
        } catch {
            slotAvailability = .unknown(FS.reason(error, at: slot))
        }
        let byHost = Dictionary(uniqueKeysWithValues: hostIDs.map { host -> (AgentHost, Import.HostFact) in
            let names = Set(placement.listed.filter { Self.host($0) == host })
            let listed = !names.isEmpty
            let reach: Import.Reach = placement.readers.contains(host) ? .profile
                : candidate?.0 == host ? .versionCandidate(candidate?.1 ?? "") : .ruleOnly
            let unknown = note(.insufficientEvidence, "当前未证实该宿主的独立分发", at: path)
            let sharedPersonal = !isProject && placement.folder.hasSuffix("/.agents/skills")
            let expectedProjectFolder = host == .claude ? ".claude/skills" : ".agents/skills"
            let projectMatch = !isProject || placement.folder == placement.project.map { $0 + "/" + expectedProjectFolder }
            let modes = names.compactMap(distributionMode)
            let expectsCopy = isProject ? placement.forcedCopy || supported.contains(.antigravity)
                : !sharedPersonal && modes.contains("copy")
            let settingMatch = (kind == .copy) == expectsCopy
            let routed = kind == .routerMember || kind == .namedEntry || kind == .command
            let currentRoute = kind != .namedEntry && manifest.skillRouter == true && skill.router != "direct"
                && (kind == .command || path == placement.folder + "/" + routerName + "/.skills/" + skill.name)
                && names.contains { manifest.applied?[$0]?.value?.router == true }
            let enabled: Import.Finding<Bool> = reach == .profile && listed
                ? (!isProject && skill.offHere == true ? .known(false) : slotAvailability)
                : .unknown(unknown)
            let owns = exact && listed && reach == .profile && placement.placed && projectMatch
                && !duplicate && enabled == .known(true) && (isProject || modes.count == names.count) && (routed ? currentRoute : settingMatch)
            let conflicted = matchedManagedHost != nil && exact
            let authority: Import.Finding<Import.Distributor> = conflicted ? .unknown(unknown)
                : matchedManagedHost == host ? .known(.reefward) : owns ? .known(.magpie) : .unknown(unknown)
            let control: Import.Control = owns && matchedManagedHost == nil ? (isProject ? .projectList : .agentList)
                : reach == .profile && !listed && matchedManagedHost != host ? .readerOnly : .unknown
            let aliases = Set(placement.listed.filter { Self.host($0) == host }
                + (manifest.applied ?? [:]).keys.filter { Self.host($0) == host && manifest.applied?[$0]?.value?.skills?.contains(skill.name) == true })
            let basis = conflicted ? note(.conflict, "入口同时有两套分发归属证据，须人工核对", at: path)
                : owns ? note(.observed, "名单、分发规则和当前入口吻合", at: path) : unknown
            return (host, .init(reach: reach, legacyHostNames: aliases, listed: .known(listed),
                                enabled: enabled, authority: authority, control: control, evidence: evidence + [basis]))
        })
        let shared: Import.Constraint = placement.readers.count > 1 || placement.listed.contains { Self.host($0) == nil }
            ? .coupled(note(.observed, "多个宿主共用同一入口。按宿主调整名单仍会保留共用路径", at: path))
            : placement.readers.isEmpty ? .unknown(note(.insufficientEvidence, "待核实入口的实际读者", at: path)) : .independent
        let roots = placement.project.map { project in
            Set([project] + projectRoots.filter { FS.contains(FS.path(path), in: FS.path($0)) }).sorted().map(FS.url)
        } ?? []
        return .init(recordIDs: [id], location: .init(scope: isProject ? .project : .personal, projectRoots: roots,
                                                      asFoundURL: FS.url(path), kind: kind,
                                                      position: kind == .routerMember ? .section(skill.name) : nil),
                     target: target, linkDestination: link, sharedConstraint: shared, byHost: byHost)
    }

    func projectCandidate(_ folder: String) -> (AgentHost, String)? {
        if folder.hasSuffix("/.agents/skills") || folder.hasSuffix("/.pi/skills") { return (.pi, "Pi 1.9.1") }
        if folder.hasSuffix("/.codex/skills") { return (.codex, "Codex 0.177.0") }
        return nil
    }

    func managedHost(at path: String, link: String?) -> AgentHost? {
        guard link == nil, let bytes = try? disk.bytes(path + "/" + ManagedOwnershipMarker.fileName, within: path),
              let marker = try? JSONDecoder().decode(ManagedOwnershipMarker.self, from: bytes),
              marker.schemaVersion == 1, marker.kind == .skillProjection,
              let host = HostProfiles.all.first(where: { $0.host == marker.host }),
              let folder = host.verificationStatus.managedTargetRootRelativePath,
              FS.parent(path).hasSuffix("/" + folder),
              scope.managedRecords.contains(where: { record in
                  record.skillSourceKey == marker.skillSourceKey && record.repositoryRelativePath == marker.repositoryRelativePath
                      && record.upstreamCheckoutCanonicalPath == marker.upstreamCheckoutCanonicalPath
                      && path.hasSuffix("/" + record.directorySlug)
              }) else { return nil }
        return marker.host
    }

    mutating func add(_ entry: Import.Entry) {
        let path = entry.location.asFoundURL.path
        guard let old = entries[path] else {
            entries[path] = entry
            return
        }
        let use = entry.location.scope == .project ? entry : old
        let projectRoots = Set(entry.location.projectRoots + old.location.projectRoots).sorted { $0.path < $1.path }
        let location = Import.Location(scope: use.location.scope, projectRoots: projectRoots, asFoundURL: use.location.asFoundURL,
                                       kind: use.location.kind, position: use.location.position)
        let other = entry.location.scope == .project ? old : entry
        let byHost = use.byHost.merging(other.byHost) { first, _ in first }
        let shared = byHost.values.filter { $0.reach == .profile }.count > 1
            ? .coupled(note(.observed, "多个范围或宿主共用入口", at: path)) : use.sharedConstraint
        entries[path] = .init(recordIDs: old.recordIDs.union(entry.recordIDs), location: location, target: use.target,
                              linkDestination: use.linkDestination, sharedConstraint: shared, byHost: byHost)
    }

    mutating func commandEntries(_ applied: [String: Row<Library.Applied>], skill: Library.Skill, id: Import.RecordID,
                                 slot: String, duplicate: Bool) -> [Import.RuleEvidence] {
        var rules: [Import.RuleEvidence] = []
        for row in applied["claude"]?.value?.routerCommands ?? [] {
            guard let command = row.value else { continue }
            guard command.name == skill.name, FS.absolute(command.path) else { continue }
            let path = FS.path(command.path)
            guard path.hasSuffix("/.claude/commands/\(skill.name).md") else { continue }
            rules.append(rule(.history, .routed, "旧分发记录曾写入路由命令", name: "claude", path: path))
            let list = skill.agents ?? []
            let placement = Placement(path: path, folder: FS.parent(path), kind: .command, project: nil,
                                      listed: list, readers: [.claude], forcedCopy: false, placed: true)
            if let result = entry(placement, id: id, slot: slot, skill: skill, duplicate: duplicate, command: command) {
                add(result)
            }
        }
        return rules
    }
}

private extension Inventory {
    func sourceHint(_ skill: Library.Skill) -> Import.SourceHint? {
        guard let source = skill.source ?? skill.shared else {
            guard let historical = skill.from, let key = SkillSourceKey.normalize(remoteURL: historical) else { return nil }
            return .init(kind: .git, location: key.displayString, relativePath: nil, revision: skill.commit)
        }
        let revision = skill.commit ?? source.ref
        switch source.kind {
        case "folder":
            guard let dir = source.dir, FS.absolute(dir) else { return nil }
            return .init(kind: .folder, location: dir, relativePath: source.path, revision: revision)
        case "git", "github":
            guard let repo = source.repo else { return nil }
            let remote = source.kind == "github" ? "https://github.com/" + repo : repo
            let cleaned = remote.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? remote
            guard let key = SkillSourceKey.normalize(remoteURL: cleaned) else { return nil }
            return .init(kind: source.kind == "github" ? .github : .git, location: key.displayString,
                         relativePath: source.path, revision: revision)
        default: return nil
        }
    }

    func original(_ skill: Library.Skill, id: Import.RecordID, slot: String, duplicate: Bool)
        -> (Import.OriginalEvidence, [Import.RuleEvidence]) {
        var gaps: [Import.Reason] = []
        var candidates: [Import.OriginalCandidate] = []
        var rules: [Import.RuleEvidence] = []
        var legacy: Import.Finding<Bool> = .known(false)
        if duplicate { gaps.append(note(.conflict, "库位被重复记录引用。核对原件", at: slot)) }
        if skill.pending == true || skill.missing?.isEmpty == false || skill.gone?.isEmpty == false {
            gaps.append(note(.incomplete, "旧库记录标注待取回、缺文件或原来源已移除", at: slot))
        }
        do {
            let physical = try disk.resolve(slot)
            let stored = FS.contains(physical, in: store)
            let body = try disk.bytes(slot + "/SKILL.md")
            guard !body.isEmpty else { throw FS.Failure.invalid }
            legacy = stored && !gaps.isEmpty ? .unknown(gaps[0]) : .known(stored)
            if !stored {
                let link = try disk.link(slot)
                if link == nil { gaps.append(note(.insufficientEvidence, "旧库技能根已重定向，待核对逐技能链接", at: slot)) }
                let candidate = linkedOriginal(skill, physical: physical, slot: slot, body: body, hasLink: link != nil)
                candidates.append(candidate)
            } else if let mapping = scope.sourceMappings[physical], try disk.link(slot) == nil {
                let mapped = mappedOriginals(mapping, body: body)
                candidates = mapped.candidates
                gaps += mapped.gaps
                if candidates.isEmpty { gaps.append(note(.incomplete, "范围内未能复验来源映射的物理目标", at: slot)) }
            }
            if !duplicate, gaps.isEmpty, candidates.count == 1, let candidate = candidates.first,
               candidate.sourceMatches == .known(true), candidate.relativePathMatches == .known(true),
               candidate.bodyMatches == .known(true), case .known = candidate.reference,
               let text = String(data: body, encoding: .utf8) {
                let lines = text.split(whereSeparator: \.isNewline)
                if lines.first == "---" {
                    let flags = lines.dropFirst().prefix(while: { $0 != "---" })
                    if flags.contains("disable-model-invocation: true") {
                        let explicit = flags.contains("user-invocable: true")
                        rules.append(rule(.original, explicit ? .explicitManualOnly : .implicitDisabled,
                                          explicit ? "已核实原文明确仅允许用户调用" : "原文禁止隐式调用",
                                          path: physical + "/SKILL.md"))
                    }
                }
            }
        } catch {
            var reason = FS.reason(error, at: slot)
            if let link = try? disk.link(slot) {
                reason = .init(reason.kind, detail: reason.detail, locations: reason.locations + [FS.url(FS.destination(link, at: slot))])
            } else if reason.kind == .missing, !history(skill).isEmpty || skill.source != nil || skill.from != nil {
                gaps.append(note(.insufficientEvidence, "库位不存在，历史来源仍待核实", at: slot))
            }
            gaps.append(reason)
            if reason.kind != .missing || gaps.count > 1 { legacy = .unknown(reason.kind == .missing ? gaps[0] : reason) }
        }
        return (.init(recordID: id, legacyCopy: legacy, candidates: candidates, gaps: gaps), rules)
    }

    func linkedOriginal(_ skill: Library.Skill, physical: String, slot: String, body: Data,
                        hasLink: Bool) -> Import.OriginalCandidate {
        let unknown = note(.insufficientEvidence, "当前链接仍需核对来源、路径或正文", at: slot)
        let reference: Import.Finding<Import.OriginalCandidate.Reference> = hasLink
            ? .known(.libraryLink(target: FS.url(physical))) : .unknown(unknown)
        let comparedBody = try? disk.bytes(physical + "/SKILL.md")
        let bodyMatches: Import.Finding<Bool> = comparedBody.map { .known($0 == body) } ?? .unknown(unknown)
        if skill.source?.kind == "folder", let dir = skill.source?.dir, FS.absolute(dir) {
            let declared = try? disk.resolve(dir)
            let relative = skill.source?.path ?? ""
            let expected = relative.isEmpty ? declared : (FS.relative(relative) ? declared.map { $0 + "/" + relative } : nil)
            return .init(anchor: .folder(root: FS.url(declared ?? physical), skill: FS.url(physical)),
                         reference: reference, sourceMatches: declared.map { .known(FS.contains(physical, in: $0)) } ?? .unknown(unknown),
                         relativePathMatches: expected.map { .known($0 == physical) } ?? .unknown(unknown), bodyMatches: bodyMatches)
        }
        guard let (checkout, key) = checkout(for: physical) else {
            return .init(anchor: .folder(root: FS.url(physical), skill: FS.url(physical)), reference: reference,
                         sourceMatches: .unknown(unknown), relativePathMatches: .unknown(unknown), bodyMatches: bodyMatches)
        }
        let relative = physical == checkout ? "" : String(physical.dropFirst(checkout.count + 1))
        let expected = skill.source == nil ? nil : sourceHint(skill)
        return .init(anchor: .git(sourceKey: key, checkout: FS.url(checkout), relativePath: relative),
                     reference: reference, sourceMatches: expected.map { .known(key.displayString == $0.location) } ?? .unknown(unknown),
                     relativePathMatches: expected.map { .known(relative == ($0.relativePath ?? "")) } ?? .unknown(unknown),
                     bodyMatches: bodyMatches)
    }

    func checkout(for path: String) -> (String, SkillSourceKey)? {
        var dir = path
        while disk.roots.contains(where: { FS.contains(dir, in: $0) }), dir != "/" {
            if let config = try? disk.bytes(dir + "/.git/config") {
                let sections = String(decoding: config, as: UTF8.self).components(separatedBy: "\n[")
                let origins = sections.filter { $0.hasPrefix("remote \"origin\"]") || $0.hasPrefix("[remote \"origin\"]") }
                let urls = origins.flatMap { section in
                    section.split(whereSeparator: \.isNewline).dropFirst().compactMap { line -> String? in
                        let fields = line.split(separator: "=", maxSplits: 1)
                        guard fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces) == "url" else { return nil }
                        return fields[1].trimmingCharacters(in: .whitespaces)
                    }
                }
                if urls.count == 1, let key = SkillSourceKey.normalize(remoteURL: urls[0]) { return (dir, key) }
                if urls.isEmpty, !sections.contains(where: { $0.lowercased().contains("include") }) { return (dir, .localPath(dir)) }
                return nil
            }
            if (try? disk.resolve(dir + "/.git")) != nil { return nil }
            dir = FS.parent(dir)
        }
        return nil
    }

    func mappedOriginals(_ mapping: SourceMappingRecord, body: Data)
        -> (candidates: [Import.OriginalCandidate], gaps: [Import.Reason]) {
        let relative = mapping.repositoryRelativePath
        guard relative.isEmpty || FS.relative(relative), let key = SkillSourceKey(registryValue: mapping.skillSourceKey) else { return ([], []) }
        let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: relative)
        let roots = (projectRoots + scope.registeredOriginals.map(\.path)).map(FS.path)
        var failures: [Import.Reason] = []
        let children = roots.flatMap { root -> [String] in
            do { return try disk.names(root).filter { !$0.hasPrefix(".") }.map { root + "/" + $0 } }
            catch { failures.append(FS.reason(error, at: root)); return [] }
        }
        let managed = scope.managedRecords.filter { $0.skillSourceKey == mapping.skillSourceKey }
        let checkouts = Set(roots + children + managed.map(\.upstreamCheckoutCanonicalPath))
        let candidates: [Import.OriginalCandidate] = checkouts.sorted().compactMap { dir in
            guard !FS.contains(dir, in: root), let physical = try? disk.resolve(dir), physical == dir,
                  let checkout = checkout(for: physical), checkout.0 == physical, checkout.1 == key else { return nil }
            let expected = relative.isEmpty ? physical : physical + "/" + relative
            do {
                let target = try disk.resolve(expected)
                let bytes = try disk.bytes(target + "/SKILL.md")
                return .init(anchor: .git(sourceKey: key, checkout: FS.url(physical), relativePath: relative),
                             reference: .known(.sourceMapping(target: identity)), sourceMatches: .known(true),
                             relativePathMatches: .known(expected == target), bodyMatches: .known(body == bytes))
            } catch {
                failures.append(FS.reason(error, at: expected))
                return nil
            }
        }
        return (candidates, failures)
    }
}
