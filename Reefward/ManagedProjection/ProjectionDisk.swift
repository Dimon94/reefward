import Darwin
import Foundation

struct ProjectionDisk {
    static let indexName = ManagedOwnershipMarker.skillIndexDirectoryName
    private static let implicitPolicy = "policy:\n  allow_implicit_invocation: false\n"
    static let markerVersion = ManagedOwnershipMarker.currentSchemaVersion
    enum Entry {
        case file(Data), link(String), directory([String: Entry])
    }
    struct Blocked: Error { let reason: HostProjectionConflict.Reason }

    let home: URL
    private let checkoutPaths: [String]
    let roots: [AgentHost: URL]
    let fm = FileManager.default
    private var writes = 0

    init(home: URL, checkoutPaths: [String] = []) {
        self.home = home.standardizedFileURL
        self.checkoutPaths = checkoutPaths.map { Discovery.resolveCanonical($0).lowercased() }
        roots = Dictionary(uniqueKeysWithValues: HostProfiles.all.compactMap { profile in
            profile.verificationStatus.managedTargetRootRelativePath.map { (profile.host, home.standardizedFileURL.appendingPathComponent($0)) }
        })
    }

    static func isValidSlug(_ slug: String) -> Bool {
        !slug.isEmpty && slug != "." && slug != ".." && !slug.contains("/") && !slug.utf8.contains(0) &&
            slug.caseInsensitiveCompare(indexName) != .orderedSame
    }

    func upstreamCheckout(for identity: SkillIdentity, skill: String) -> String? {
        guard skill.hasPrefix("/"), skill == Discovery.resolveCanonical(skill),
              let checkout = Discovery.enclosingWorkTreeRoot(of: skill),
              skill == (checkout as NSString).appendingPathComponent(identity.repositoryRelativePath),
              fm.fileExists(atPath: (skill as NSString).appendingPathComponent("SKILL.md")) else { return nil }
        if case .localPath(let key) = identity.sourceKey, key != checkout { return nil }
        return checkout
    }

    func personalHosts(for path: String) -> Set<AgentHost>? {
        guard path.hasPrefix("/"), (path as NSString).standardizingPath == path else { return nil }
        let hosts = Set(HostProfiles.all.compactMap { profile in
            profile.personalRootRelativePaths.contains { path.hasPrefix(home.appendingPathComponent($0).path + "/") }
                ? profile.host : nil
        })
        return hosts.isDisjoint(with: roots.keys) ? nil : hosts
    }
    func pointsToUpstream(_ path: String, upstream: String) throws -> Bool {
        try itemType(URL(fileURLWithPath: path)) == .typeSymbolicLink && Discovery.resolveCanonical(path) == upstream
    }

    func sharedLink(at path: String, pointingTo upstream: String) throws -> ManagedSkillRecord.ConfirmedSharedLink? {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard metadata.st_mode & S_IFMT == S_IFLNK, Discovery.resolveCanonical(path) == upstream else { return nil }
        return .init(path: path, device: metadata.st_dev, inode: metadata.st_ino,
                     creationSeconds: metadata.st_birthtimespec.tv_sec, creationNanoseconds: metadata.st_birthtimespec.tv_nsec)
    }

    mutating func reconcile(
        _ desired: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode], bundle: Bundle,
        limitingTo selectedHost: AgentHost? = nil, takeover: DesiredManagedSkill? = nil, replacing: Set<String> = [],
        sharedLinks: [ManagedSkillRecord.ConfirmedSharedLink] = []
    ) throws -> ReconciliationReport {
        var conflicts: [HostProjectionConflict] = []
        var counts: [AgentHost: Int] = [:]
        let ordered = desired.sorted { $0.directorySlug < $1.directorySlug }
        for (host, root) in roots.sorted(by: { $0.key < $1.key }) where selectedHost == nil || selectedHost == host {
            let hostSkills = ordered.filter { $0.levelsByHost[host] != nil }
            let index = root.appendingPathComponent(Self.indexName)
            do {
                try checkDirectoryPath(root)
            } catch {
                counts[host] = 0
                conflicts.append(contentsOf: hostSkills.map { conflict($0, host, root.appendingPathComponent($0.directorySlug), error) })
                continue
            }
            var indexed: [(DesiredManagedSkill, SkillIndexRow)] = []
            var preserveIndexed: [DesiredManagedSkill] = []
            for skill in hostSkills {
                let target = root.appendingPathComponent(skill.directorySlug)
                let mayReplace = takeover == skill && replacing.contains(target.path)
                do {
                    if let row = try project(skill, host: host, target: target, mayReplace: mayReplace) {
                        indexed.append((skill, row))
                    }
                } catch {
                    conflicts.append(conflict(skill, host, target, error))
                    if skill.levelsByHost[host] == .indexed, (error as? Blocked)?.reason == .upstreamSourceMismatch {
                        preserveIndexed.append(skill)
                    }
                }
            }
            do {
                let result = try syncIndex(
                    host: host, target: index, mode: indexModes[host, default: .catalog],
                    indexed: indexed, preserving: preserveIndexed, bundle: bundle
                )
                counts[host] = result.count
                if let issue = result.issue {
                    let affected = indexed.map(\.0) + preserveIndexed
                    conflicts.append(contentsOf: affected.map {
                        conflict($0, host, index, Blocked(reason: .indexUnavailable(issue)))
                    })
                }
                let wantsRule = hostSkills.contains { $0.levelsByHost[host] == .indexed }
                if let profile = HostProfiles.all.first(where: { $0.host == host }),
                   let impact = DiscoveryRuleImpact(profile: profile, home: home),
                   !hostSkills.isEmpty,
                   !wantsRule || (result.count > 0 && result.issue == nil) {
                    do {
                        try checkDirectoryPath(impact.file.deletingLastPathComponent())
                        try checkOutsideCheckouts(impact.file)
                        if try DiscoveryRule.reconcile(impact, wantsRule: wantsRule) { writes += 1 }
                    } catch {
                        let ruleError: Error = if error is DiscoveryRule.Conflict {
                            Blocked(reason: .discoveryRuleConflict)
                        } else { error }
                        let affected = wantsRule ? hostSkills.filter { $0.levelsByHost[host] == .indexed } : hostSkills
                        conflicts.append(contentsOf: affected.map { conflict($0, host, impact.file, ruleError) })
                    }
                }
            } catch {
                counts[host] = 0
                let affected = indexed.isEmpty ? Array(hostSkills.prefix(1)) : indexed.map(\.0)
                if affected.isEmpty { throw error }
                conflicts.append(contentsOf: affected.map { conflict($0, host, index, error) })
            }
        }

        if selectedHost != nil {
            return ReconciliationReport(writeOperationsCount: writes, indexedCountByHost: counts, conflicts: conflicts)
        }

        for skill in ordered where !conflicts.contains(where: { $0.skillIdentity == skill.identity }) {
            for confirmation in skill == takeover ? sharedLinks : skill.confirmedSharedLinks {
                guard let hosts = personalHosts(for: confirmation.path), hosts.count > 1,
                      let host = hosts.intersection(roots.keys).sorted().first else { continue }
                let link = URL(fileURLWithPath: confirmation.path)
                do {
                    try checkDirectoryPath(link.deletingLastPathComponent())
                    try checkOutsideCheckouts(link)
                    if try sharedLink(at: confirmation.path, pointingTo: skill.upstreamSkillCanonicalPath) == confirmation {
                        try remove(link)
                    }
                } catch {
                    conflicts.append(conflict(skill, host, link, error))
                }
            }
        }
        if let takeover, !conflicts.contains(where: { $0.skillIdentity == takeover.identity }) {
            for path in replacing.sorted() {
                guard let hosts = personalHosts(for: path),
                      let host = hosts.intersection(roots.keys).sorted().first else { continue }
                let link = URL(fileURLWithPath: path)
                do {
                    try checkDirectoryPath(link.deletingLastPathComponent())
                    try checkOutsideCheckouts(link)
                    if try pointsToUpstream(path, upstream: takeover.upstreamSkillCanonicalPath) { try remove(link) }
                } catch {
                    conflicts.append(conflict(takeover, host, link, error))
                }
            }
        }
        return ReconciliationReport(writeOperationsCount: writes, indexedCountByHost: counts, conflicts: conflicts)
    }

    private mutating func project(
        _ skill: DesiredManagedSkill, host: AgentHost, target: URL, mayReplace: Bool
    ) throws -> SkillIndexRow? {
        guard Self.isValidSlug(skill.directorySlug) else { throw Blocked(reason: .invalidSlug) }
        guard upstreamCheckout(for: skill.identity, skill: skill.upstreamSkillCanonicalPath) == skill.upstreamCheckoutCanonicalPath
        else { throw Blocked(reason: .upstreamMissing) }
        guard skill.actualSourceKey == skill.identity.sourceKey else { throw Blocked(reason: .upstreamSourceMismatch) }
        try checkOutsideCheckouts(target)
        let level = skill.levelsByHost[host]!
        let marker = Self.marker(host: host, skill: skill)
        let confirmedUpstream = mayReplace ? skill.upstreamSkillCanonicalPath : nil
        if level == .disabled {
            if try itemType(target) != nil,
               !(try confirmedUpstream.map { try pointsToUpstream(target.path, upstream: $0) } ?? false) {
                try requireOwnership(of: target, matching: marker)
                try remove(target)
            }
            return nil
        }
        let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
        let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
        var entries = try projectionEntries(at: source, markdown: markdown, isolated: level != .direct)
        entries[ManagedOwnershipMarker.fileName] = try markerFile(marker)
        try install(entries, at: target, owner: marker, replacingLinkTo: confirmedUpstream)
        guard level == .indexed else { return nil }
        let path = target.appendingPathComponent("SKILL.md").path
        guard SkillIndexArtifact.canRepresentPath(path) else { throw Blocked(reason: .invalidIndexPath) }
        return SkillIndexRow(
            name: markdown.name ?? skill.directorySlug, description: markdown.description, skill_md_path: path
        )
    }

    private mutating func syncIndex(
        host: AgentHost, target: URL, mode: SkillIndexMode, indexed: [(DesiredManagedSkill, SkillIndexRow)],
        preserving blocked: [DesiredManagedSkill], bundle: Bundle
    ) throws -> (count: Int, issue: SkillIndexIssue?) {
        let marker = Self.marker(host: host, skill: nil)
        var rowsBySlug = Dictionary(indexed.map { ($0.0.directorySlug, $0.1) }, uniquingKeysWith: { first, _ in first })
        let ownsIndex = (rowsBySlug.isEmpty || !blocked.isEmpty) ? try readMarker(at: target) == marker : false
        if !blocked.isEmpty, ownsIndex {
            let root = target.deletingLastPathComponent()
            let slugsByPath = try Dictionary(blocked.compactMap { skill -> (String, String)? in
                let projection = root.appendingPathComponent(skill.directorySlug)
                let path = projection.appendingPathComponent("SKILL.md").path
                guard SkillIndexArtifact.canRepresentPath(path), let actual = try readMarker(at: projection),
                      Self.matches(actual, expected: Self.marker(host: host, skill: skill)) else { return nil }
                return (path, skill.directorySlug)
            }, uniquingKeysWith: { first, _ in first })
            if !slugsByPath.isEmpty, let actual = try existingIndexMode(at: target) {
                for row in try indexData(at: target, mode: actual).rows {
                    guard let slug = slugsByPath[row.skill_md_path], rowsBySlug[slug] == nil else { continue }
                    rowsBySlug[slug] = row
                }
            }
        }
        if rowsBySlug.isEmpty, !ownsIndex { return (0, nil) }
        try checkOutsideCheckouts(target)
        if rowsBySlug.isEmpty {
            try remove(target)
            return (0, nil)
        }
        let rows = rowsBySlug.keys.sorted().compactMap { rowsBySlug[$0] }
        var entries: [String: Entry] = [
            ManagedOwnershipMarker.fileName: try markerFile(marker),
            "SKILL.md": .file(Data(SkillIndexArtifact.entry(for: mode).utf8)),
            mode.dataFileName: .file(try SkillIndexArtifact.encode(rows, as: mode))
        ]
        var issue: SkillIndexIssue?
        if mode == .cliTop5 {
            let helper = try packagedHelper(in: bundle)
            issue = helper.issue
            if let url = helper.url { entries["search"] = .link(url.path) }
        }
        try install(entries, at: target, owner: marker)
        return (rows.count, issue)
    }

    func indexEntry(at target: URL) throws -> String? {
        let file = target.appendingPathComponent("SKILL.md")
        guard try itemType(file) == .typeRegular else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    func existingIndexMode(at target: URL, entry: String? = nil) throws -> SkillIndexMode? {
        if let entry, let mode = SkillIndexMode.allCases.first(where: { entry == SkillIndexArtifact.entry(for: $0) }) {
            return mode
        }
        let modes = try SkillIndexMode.allCases.filter { try itemType(target.appendingPathComponent($0.dataFileName)) != nil }
        return modes.count == 1 ? modes.first : nil
    }

    func indexData(at target: URL, mode: SkillIndexMode) throws -> SkillIndexArtifact {
        let file = target.appendingPathComponent(mode.dataFileName)
        guard try itemType(file) == .typeRegular else { throw SkillIndexIssue.invalidData(mode) }
        do {
            return try SkillIndexArtifact(bytes: Data(contentsOf: file), mode: mode)
        } catch {
            throw SkillIndexIssue.invalidData(mode)
        }
    }

    func packagedHelper(in bundle: Bundle) throws -> (url: URL?, issue: SkillIndexIssue?) {
        guard let url = bundle.url(forAuxiliaryExecutable: "reefward-skill-search"),
              try itemType(url) == .typeRegular else { return (nil, .helperMissing) }
        return (url, fm.isExecutableFile(atPath: url.path) ? nil : .helperNotExecutable)
    }

    static func marker(host: AgentHost, skill: DesiredManagedSkill?) -> ManagedOwnershipMarker {
        ManagedOwnershipMarker(
            schemaVersion: markerVersion, kind: skill == nil ? .skillIndex : .skillProjection, host: host,
            skillSourceKey: skill?.identity.sourceKey.registryValue, repositoryRelativePath: skill?.identity.repositoryRelativePath,
            upstreamCheckoutCanonicalPath: skill?.upstreamCheckoutCanonicalPath
        )
    }

    func requireOwnership(of target: URL, matching expected: ManagedOwnershipMarker) throws {
        guard let actual = try readMarker(at: target),
              expected.kind == .skillIndex ? actual.isStructurallyValid : actual.schemaVersion == Self.markerVersion else {
            throw Blocked(reason: .unmanagedTargetExists)
        }
        guard Self.matches(actual, expected: expected) else { throw Blocked(reason: .foreignManagedIdentity) }
    }

    static func matches(_ actual: ManagedOwnershipMarker, expected: ManagedOwnershipMarker) -> Bool {
        actual.schemaVersion == expected.schemaVersion && (expected.kind == .skillIndex ? actual == expected :
            actual.kind == expected.kind && actual.host == expected.host &&
            actual.skillSourceKey == expected.skillSourceKey && actual.repositoryRelativePath == expected.repositoryRelativePath &&
            actual.upstreamCheckoutCanonicalPath?.hasPrefix("/") == true)
    }

    func readMarker(at target: URL) throws -> ManagedOwnershipMarker? {
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        guard try itemType(target) == .typeDirectory, try itemType(marker) == .typeRegular else { return nil }
        let bytes = try Data(contentsOf: marker)
        return try? JSONDecoder().decode(ManagedOwnershipMarker.self, from: bytes)
    }
    private func markerFile(_ marker: ManagedOwnershipMarker) throws -> Entry {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return .file(try encoder.encode(marker))
    }

    func checkDirectoryPath(_ directory: URL) throws {
        guard try blockingParent(of: directory) == nil else { throw Blocked(reason: .unmanagedTargetExists) }
    }

    func blockingParent(of directory: URL) throws -> URL? {
        var current = home
        for component in directory.pathComponents.dropFirst(home.pathComponents.count) {
            current.appendPathComponent(component)
            guard let type = try itemType(current) else { return nil }
            guard type == .typeDirectory else { return current }
        }
        return nil
    }
    private func checkOutsideCheckouts(_ target: URL) throws {
        let path = (Discovery.resolveCanonical(home.path) + target.path.dropFirst(home.path.count)).lowercased()
        guard !checkoutPaths.contains(where: { checkout in
            path == checkout || path.hasPrefix(checkout + "/") || checkout.hasPrefix(path + "/")
        }) else { throw Blocked(reason: .unmanagedTargetExists) }
    }

    func itemType(_ path: URL) throws -> FileAttributeType? {
        do {
            return try fm.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return nil
        }
    }

    private func resourceLinks(in directory: URL, excluding reserved: Set<String>) throws -> [String: Entry] {
        try Dictionary(uniqueKeysWithValues: fm.contentsOfDirectory(atPath: directory.path)
            .filter { name in !reserved.contains { name.caseInsensitiveCompare($0) == .orderedSame } }
            .map { ($0, .link(directory.appendingPathComponent($0).path)) })
    }

    func projectionEntries(at source: URL, markdown: SkillMarkdown, isolated: Bool) throws -> [String: Entry] {
        var entries = try resourceLinks(in: source, excluding: ["SKILL.md", "agents", ManagedOwnershipMarker.fileName, ".git"])
        let upstreamAgents = source.appendingPathComponent("agents")
        var agents = fm.fileExists(atPath: upstreamAgents.path)
            ? try resourceLinks(in: upstreamAgents, excluding: ["openai.yaml"]) : [:]
        if isolated { agents["openai.yaml"] = .file(Data(Self.implicitPolicy.utf8)) }
        if !agents.isEmpty { entries["agents"] = .directory(agents) }
        entries["SKILL.md"] = .file(markdown.rendered(setting: "disable-model-invocation", to: isolated ? "true" : nil))
        return entries
    }

    func matches(_ entry: Entry, at path: URL, type: FileAttributeType?) throws -> Bool {
        switch entry {
        case .file(let bytes): try type == .typeRegular && Data(contentsOf: path) == bytes
        case .link(let destination): try type == .typeSymbolicLink && fm.destinationOfSymbolicLink(atPath: path.path) == destination
        case .directory: type == .typeDirectory
        }
    }

    private mutating func install(
        _ entries: [String: Entry], at target: URL, owner: ManagedOwnershipMarker, replacingLinkTo upstream: String? = nil
    ) throws {
        let replacing = try upstream.map { try pointsToUpstream(target.path, upstream: $0) } ?? false
        if try itemType(target) != nil, !replacing {
            try requireOwnership(of: target, matching: owner)
            try syncDirectory(target, entries: entries)
            return
        }
        let staging = target.deletingLastPathComponent().appendingPathComponent(".reefward-\(UUID().uuidString)")
        defer {
            if (try? itemType(staging)) != nil { try? remove(staging) }
        }
        try syncDirectory(staging, entries: entries)
        if replacing, let upstream {
            guard try pointsToUpstream(target.path, upstream: upstream) else { throw Blocked(reason: .unmanagedTargetExists) }
            guard renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            writes += 1
            return try remove(staging)
        }
        try fm.moveItem(at: staging, to: target)
        writes += 1
    }

    private mutating func syncDirectory(_ directory: URL, entries: [String: Entry]) throws {
        if try itemType(directory) != .typeDirectory {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            writes += 1
        }
        let obsolete = try fm.contentsOfDirectory(atPath: directory.path).filter { entries[$0] == nil }
        for name in obsolete { try remove(directory.appendingPathComponent(name)) }
        for (name, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let path = directory.appendingPathComponent(name)
            let type = try itemType(path)
            switch entry {
            case .file(let bytes):
                if try matches(entry, at: path, type: type) { continue }
                if type != nil, type != .typeRegular {
                    try remove(path)
                }
                try bytes.write(to: path, options: .atomic)
                writes += 1
            case .link(let destination):
                if try matches(entry, at: path, type: type) { continue }
                if type != nil { try remove(path) }
                try fm.createSymbolicLink(atPath: path.path, withDestinationPath: destination)
                writes += 1
            case .directory(let children):
                if let type, type != .typeDirectory { try remove(path) }
                try syncDirectory(path, entries: children)
            }
        }
    }

    private mutating func remove(_ path: URL) throws {
        try fm.removeItem(at: path)
        writes += 1
    }
    func conflict(_ skill: DesiredManagedSkill, _ host: AgentHost, _ path: URL, _ error: Error) -> HostProjectionConflict {
        HostProjectionConflict(
            skillIdentity: skill.identity, host: host, targetPath: path.path,
            reason: (error as? Blocked)?.reason ?? .ioFailure(error.localizedDescription)
        )
    }
}
