import Darwin
import Foundation

struct ProjectionDisk {
    private static let indexName = ManagedOwnershipMarker.skillIndexDirectoryName
    private static let implicitPolicy = "policy:\n  allow_implicit_invocation: false\n"
    private static let markerVersion = 1
    private enum Entry {
        case file(Data), link(String), directory([String: Entry])
    }
    private struct Blocked: Error { let reason: HostProjectionConflict.Reason }

    private let home: URL
    private let checkoutPaths: [String]
    let roots: [AgentHost: URL]
    private let fm = FileManager.default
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

    func inspectIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, bundle: Bundle
    ) throws -> SkillIndexHealth {
        try readIndex(for: host, requested: requested, expectsIndex: expectsIndex, bundle: bundle).health
    }

    private func readIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, bundle: Bundle
    ) throws -> (health: SkillIndexHealth, rows: [SkillIndexRow]?) {
        guard let root = roots[host] else {
            let status = HostProfiles.all.first { $0.host == host }!.verificationStatus
            guard case .unverified(let lockReason) = status else { preconditionFailure("宿主写入根缺失") }
            return (SkillIndexHealth(requestedMode: requested, state: .locked(lockReason)), nil)
        }
        let target = root.appendingPathComponent(Self.indexName)
        do {
            try checkDirectoryPath(root)
            guard try itemType(target) != nil else {
                if expectsIndex {
                    return (SkillIndexHealth(
                        requestedMode: requested, state: .unavailable(.missingDirectory),
                        cliStatus: requested == .catalog ? .notNeeded : .unavailable
                    ), nil)
                }
                return (SkillIndexHealth(
                    requestedMode: requested, state: .notGenerated,
                    cliStatus: requested == .catalog ? .notNeeded : .notGenerated,
                    indexedCount: 0, l1EstimatedTokens: 0, l2EstimatedTokens: 0
                ), nil)
            }
            try requireOwnership(of: target, matching: Self.marker(host: host, skill: nil))
        } catch let blocked as Blocked {
            let issue: SkillIndexIssue = blocked.reason == .foreignManagedIdentity ? .foreignTarget : .unmanagedTarget
            return (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(issue),
                cliStatus: requested == .catalog ? .notNeeded : .unavailable
            ), nil)
        }

        let entry = try indexEntry(at: target)
        guard let actual = try existingIndexMode(at: target, entry: entry) else {
            return (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(.invalidEntry),
                cliStatus: requested == .catalog ? .notNeeded : .unavailable,
                l1EstimatedTokens: SkillIndexArtifact.l1Estimate(for: entry)
            ), nil)
        }
        let content = try? indexData(at: target, mode: actual)
        let entryMatches = entry == SkillIndexArtifact.entry(for: actual)
        let cliIssue: SkillIndexIssue?
        do {
            cliIssue = actual == .cliTop5 ? try inspectSearchLink(at: target, bundle: bundle) : nil
        } catch {
            cliIssue = .inspectionFailed(error.localizedDescription)
        }
        let artifactIssue: SkillIndexIssue? = if content == nil {
            .invalidData(actual)
        } else if !entryMatches {
            .invalidEntry
        } else {
            cliIssue
        }

        let cliStatus: SkillIndexHealth.CLIStatus = if actual == .cliTop5 {
            artifactIssue == nil ? .available : .unavailable
        } else {
            requested == .catalog ? .notNeeded : .unavailable
        }
        let issue = artifactIssue ?? (actual == requested ? nil : .modeMismatch)
        return (SkillIndexHealth(
            requestedMode: requested, actualMode: actual, state: issue.map { .unavailable($0) } ?? .ready,
            cliStatus: cliStatus, indexedCount: content?.rows.count,
            l1EstimatedTokens: SkillIndexArtifact.l1Estimate(for: entry),
            l2EstimatedTokens: entryMatches && cliIssue != .searchLinkMissing ? content?.l2Estimate : nil
        ), content?.rows)
    }

    private func indexEntry(at target: URL) throws -> String? {
        let file = target.appendingPathComponent("SKILL.md")
        guard try itemType(file) == .typeRegular else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    private func existingIndexMode(at target: URL, entry: String? = nil) throws -> SkillIndexMode? {
        if let entry, let mode = SkillIndexMode.allCases.first(where: { entry == SkillIndexArtifact.entry(for: $0) }) {
            return mode
        }
        let modes = try SkillIndexMode.allCases.filter { try itemType(target.appendingPathComponent($0.dataFileName)) != nil }
        return modes.count == 1 ? modes.first : nil
    }

    private func indexData(at target: URL, mode: SkillIndexMode) throws -> SkillIndexArtifact {
        let file = target.appendingPathComponent(mode.dataFileName)
        guard try itemType(file) == .typeRegular else { throw SkillIndexIssue.invalidData(mode) }
        do {
            return try SkillIndexArtifact(bytes: Data(contentsOf: file), mode: mode)
        } catch {
            throw SkillIndexIssue.invalidData(mode)
        }
    }

    private func packagedHelper(in bundle: Bundle) throws -> (url: URL?, issue: SkillIndexIssue?) {
        guard let url = bundle.url(forAuxiliaryExecutable: "reefward-skill-search"),
              try itemType(url) == .typeRegular else { return (nil, .helperMissing) }
        return (url, fm.isExecutableFile(atPath: url.path) ? nil : .helperNotExecutable)
    }

    private func inspectSearchLink(at target: URL, bundle: Bundle) throws -> SkillIndexIssue? {
        let helper = try packagedHelper(in: bundle)
        if let issue = helper.issue { return issue }
        let link = target.appendingPathComponent("search")
        guard let type = try itemType(link) else { return .searchLinkMissing }
        guard type == .typeSymbolicLink, try fm.destinationOfSymbolicLink(atPath: link.path) == helper.url?.path
        else { return .searchLinkMismatch }
        return nil
    }

    private static func marker(host: AgentHost, skill: DesiredManagedSkill?) -> ManagedOwnershipMarker {
        ManagedOwnershipMarker(
            schemaVersion: markerVersion, kind: skill == nil ? .skillIndex : .skillProjection, host: host,
            skillSourceKey: skill?.identity.sourceKey.registryValue, repositoryRelativePath: skill?.identity.repositoryRelativePath,
            upstreamCheckoutCanonicalPath: skill?.upstreamCheckoutCanonicalPath
        )
    }

    private func requireOwnership(of target: URL, matching expected: ManagedOwnershipMarker) throws {
        guard let actual = try readMarker(at: target), actual.schemaVersion == Self.markerVersion else {
            throw Blocked(reason: .unmanagedTargetExists)
        }
        guard Self.matches(actual, expected: expected) else { throw Blocked(reason: .foreignManagedIdentity) }
    }

    private static func matches(_ actual: ManagedOwnershipMarker, expected: ManagedOwnershipMarker) -> Bool {
        actual.schemaVersion == expected.schemaVersion && (expected.kind == .skillIndex ? actual == expected :
            actual.kind == expected.kind && actual.host == expected.host &&
            actual.skillSourceKey == expected.skillSourceKey && actual.repositoryRelativePath == expected.repositoryRelativePath &&
            actual.upstreamCheckoutCanonicalPath?.hasPrefix("/") == true)
    }

    private func readMarker(at target: URL) throws -> ManagedOwnershipMarker? {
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

    private func checkDirectoryPath(_ directory: URL) throws {
        var current = home
        for component in directory.pathComponents.dropFirst(home.pathComponents.count) {
            current.appendPathComponent(component)
            guard let type = try itemType(current) else { return }
            guard type == .typeDirectory else { throw Blocked(reason: .unmanagedTargetExists) }
        }
    }
    private func checkOutsideCheckouts(_ target: URL) throws {
        let path = (Discovery.resolveCanonical(home.path) + target.path.dropFirst(home.path.count)).lowercased()
        guard !checkoutPaths.contains(where: { checkout in
            path == checkout || path.hasPrefix(checkout + "/") || checkout.hasPrefix(path + "/")
        }) else { throw Blocked(reason: .unmanagedTargetExists) }
    }

    private func itemType(_ path: URL) throws -> FileAttributeType? {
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

    private func projectionEntries(at source: URL, markdown: SkillMarkdown, isolated: Bool) throws -> [String: Entry] {
        var entries = try resourceLinks(in: source, excluding: ["SKILL.md", "agents", ManagedOwnershipMarker.fileName, ".git"])
        let upstreamAgents = source.appendingPathComponent("agents")
        var agents = fm.fileExists(atPath: upstreamAgents.path)
            ? try resourceLinks(in: upstreamAgents, excluding: ["openai.yaml"]) : [:]
        if isolated { agents["openai.yaml"] = .file(Data(Self.implicitPolicy.utf8)) }
        if !agents.isEmpty { entries["agents"] = .directory(agents) }
        entries["SKILL.md"] = .file(markdown.rendered(setting: "disable-model-invocation", to: isolated ? "true" : nil))
        return entries
    }

    private func matches(_ entry: Entry, at path: URL, type: FileAttributeType?) throws -> Bool {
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
    private func conflict(_ skill: DesiredManagedSkill, _ host: AgentHost, _ path: URL, _ error: Error) -> HostProjectionConflict {
        HostProjectionConflict(
            skillIdentity: skill.identity, host: host, targetPath: path.path,
            reason: (error as? Blocked)?.reason ?? .ioFailure(error.localizedDescription)
        )
    }
}

extension ProjectionDisk {
    func inspectEntries(
        for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, bundle: Bundle
    ) -> ProjectionInspection {
        let hostSkills = desired.filter { $0.levelsByHost[host] != nil }.sorted { $0.directorySlug < $1.directorySlug }
        let indexed = hostSkills.filter { $0.levelsByHost[host] == .indexed }
        let index: (health: SkillIndexHealth, rows: [SkillIndexRow]?)
        do {
            index = try readIndex(for: host, requested: requested, expectsIndex: !indexed.isEmpty, bundle: bundle)
        } catch {
            index = (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(.inspectionFailed(error.localizedDescription))
            ), nil)
        }
        let issue: SkillIndexIssue? = switch index.health.state {
        case .notGenerated: .missingDirectory
        case .locked(let reason): .inspectionFailed(reason)
        case .unavailable(let issue) where index.rows == nil || issue == .invalidEntry: issue
        default: nil
        }
        let coverage: ProjectionInspection.IndexCoverage = issue.map { .unknown($0) } ?? .verified
        guard let root = roots[host] else {
            return ProjectionInspection(health: index.health, indexCoverage: coverage, entries: [], conflicts: [])
        }

        let rootAccess = Result { try checkDirectoryPath(root) }
        let indexDirectory = root.appendingPathComponent(Self.indexName)
        var entries: [EntryImpact] = []
        var conflicts: [HostProjectionConflict] = []
        var projectionsByBody: [String: [EntryImpact]] = [:]
        var seenSharedLinks: Set<String> = []
        for skill in hostSkills {
            guard Self.isValidSlug(skill.directorySlug) else {
                conflicts.append(conflict(skill, host, root, Blocked(reason: .invalidSlug)))
                continue
            }
            let target = root.appendingPathComponent(skill.directorySlug, isDirectory: true)
            let projection = inspectProjection(skill, host: host, at: target, rootAccess: rootAccess)
            entries.append(projection.entry)
            projectionsByBody[target.appendingPathComponent("SKILL.md").path, default: []].append(projection.entry)
            conflicts += projection.conflicts

            for confirmation in skill.confirmedSharedLinks where seenSharedLinks.insert(confirmation.path).inserted {
                guard let hosts = personalHosts(for: confirmation.path), hosts.count > 1, hosts.contains(host) else { continue }
                let link = URL(fileURLWithPath: confirmation.path)
                do {
                    if let entry = try inspectSharedLink(link, hosts: hosts, confirmation: confirmation, registered: skill) {
                        entries.append(entry)
                        if skill.levelsByHost[host] == .disabled {
                            conflicts.append(conflict(skill, host, link, Blocked(reason: .projectionRetained)))
                        }
                    }
                } catch {
                    conflicts.append(conflict(skill, host, link, error))
                }
            }
        }

        let rowPaths = (index.rows ?? []).map(\.skill_md_path)
        if let mode = index.health.actualMode {
            let data = indexDirectory.appendingPathComponent(mode.dataFileName)
            entries += rowPaths.enumerated().map { offset, path in
                inspectRow(path, position: offset + 1, data: data, host: host,
                           candidates: projectionsByBody[path, default: []], issue: issue)
            }
        }
        if case .unavailable(let issue) = index.health.state {
            conflicts += indexed.map { conflict($0, host, indexDirectory, Blocked(reason: .indexUnavailable(issue))) }
        }
        if let profile = HostProfiles.all.first(where: { $0.host == host }),
           let rule = DiscoveryRuleImpact(profile: profile, home: home),
           let observed = inspectRule(rule, host: host, expectsRule: !indexed.isEmpty, rowPaths: rowPaths, indexIssue: issue) {
            entries.append(observed.entry)
            if let error = observed.error {
                conflicts += indexed.map { conflict($0, host, rule.file, error) }
            }
        }
        return ProjectionInspection(health: index.health, indexCoverage: coverage, entries: entries, conflicts: conflicts)
    }

    private func inspectProjection(
        _ skill: DesiredManagedSkill, host: AgentHost, at target: URL, rootAccess: Result<Void, any Error>
    ) -> (entry: EntryImpact, conflicts: [HostProjectionConflict]) {
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let body = target.appendingPathComponent("SKILL.md")
        let disabled = skill.levelsByHost[host] == .disabled
        let registration = EntryImpact.Registration(identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath)
        var pathEvidence = [
            EntryEvidence(location: skill.upstreamCheckoutCanonicalPath, detail: "接管登记的检出路径。"),
            EntryEvidence(location: skill.upstreamSkillCanonicalPath, detail: "接管登记的原件路径。")
        ]
        var ownership: [EntryEvidence] = []
        var canonicalTarget: String?
        var observedSkill: DesiredManagedSkill?
        var kind = ProjectionType.managed
        var conflicts: [HostProjectionConflict] = []
        var authority = Authority.verified(.reefward)
        var recovery: String?

        func record(_ reason: HostProjectionConflict.Reason, at path: URL, detail: String) {
            pathEvidence.append(EntryEvidence(location: path.path, detail: detail))
            let problem = conflict(skill, host, path, Blocked(reason: reason))
            recovery = recovery ?? problem.recoverySuggestion
            conflicts.append(problem)
        }

        do {
            try rootAccess.get()
            let type = try itemType(target)
            if type == nil, disabled {
                let detail = "当前为停用，未见专属投影。"
                let entry = personalEntry(
                    .installation(.managed), at: target, canonicalTarget: nil, hosts: [host],
                    authority: .unknown(detail), evidence: pathEvidence + [EntryEvidence(location: target.path, detail: detail)],
                    recovery: nil, registrations: [registration]
                )
                return (entry, [])
            }
            let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
            let upstream: (reason: HostProjectionConflict.Reason, detail: String)?
            if upstreamCheckout(for: skill.identity, skill: source.path) != skill.upstreamCheckoutCanonicalPath {
                upstream = (.upstreamMissing, "登记的检出或原件不可用。")
            } else if let actual = skill.actualSourceKey {
                upstream = actual == skill.identity.sourceKey ? nil :
                    (.upstreamSourceMismatch, "当前来源键为 \(actual.registryValue)，与登记来源键不一致。")
            } else {
                upstream = (.upstreamSourceUnverified, "缺少当前来源证据。")
            }
            if let upstream {
                record(upstream.reason, at: source, detail: upstream.detail)
            }

            let targetIssue: (reason: HostProjectionConflict.Reason, path: URL, detail: String)?
            if type == nil {
                targetIssue = (.projectionMissing, target, "未找到登记的投影目录。")
            } else if type == .typeSymbolicLink {
                kind = .symlink
                let destination = try fm.destinationOfSymbolicLink(atPath: target.path)
                if upstream?.reason != .upstreamMissing, Discovery.resolveCanonical(target.path) == source.path {
                    canonicalTarget = source.path
                    if upstream == nil { observedSkill = skill }
                }
                targetIssue = (.unmanagedTargetExists, target, "当前路径为软链接，指向 \(destination)。")
            } else {
                let bodyType = try type == .typeDirectory ? itemType(body) : nil
                if bodyType == .typeRegular { canonicalTarget = Discovery.resolveCanonical(target.path) }
                if let actual = try readMarker(at: target), actual.schemaVersion == Self.markerVersion {
                    let expected = Self.marker(host: host, skill: skill)
                    ownership.append(EntryEvidence(location: marker.path, detail:
                        "标记记录 \(actual.kind.rawValue)、\(actual.host.rawValue)、\(actual.skillSourceKey ?? "无来源")、\(actual.repositoryRelativePath ?? "无相对路径")、\(actual.upstreamCheckoutCanonicalPath ?? "无检出路径")。"
                    ))
                    if !Self.matches(actual, expected: expected) {
                        targetIssue = (.foreignManagedIdentity, marker, "标记种类、宿主或身份与接管记录不一致。")
                    } else if actual.upstreamCheckoutCanonicalPath != expected.upstreamCheckoutCanonicalPath {
                        targetIssue = (.projectionCheckoutMismatch, marker, "标记的检出路径与接管记录不一致。")
                    } else if bodyType == nil {
                        targetIssue = (.projectionMissing, body, "标记与登记一致，投影缺少 SKILL.md。")
                    } else if bodyType != .typeRegular {
                        targetIssue = (.projectionModified, body, "投影的 SKILL.md 已变更为非常规文件。")
                    } else {
                        observedSkill = skill
                        targetIssue = nil
                    }
                } else {
                    kind = .copy
                    let detail = try type == .typeDirectory && itemType(marker) != nil
                        ? "所有权标记损坏或无法识别。" : "实物缺少 Reefward 所有权标记。"
                    ownership.append(EntryEvidence(location: marker.path, detail: detail))
                    targetIssue = (.unmanagedTargetExists, target, detail)
                }
            }

            if let problem = targetIssue {
                record(problem.reason, at: problem.path, detail: problem.detail)
                switch problem.reason {
                case .unmanagedTargetExists, .projectionMissing:
                    authority = .unknown(problem.detail)
                default:
                    authority = .conflict(problem.detail)
                }
            } else if let upstream {
                authority = upstream.reason == .upstreamSourceMismatch ? .conflict(upstream.detail) : .unknown(upstream.detail)
            } else {
                let agents = target.appendingPathComponent("agents")
                let isolated = try itemType(agents) == .typeDirectory && itemType(agents.appendingPathComponent("openai.yaml")) != nil
                let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
                let expected = try projectionEntries(at: source, markdown: markdown, isolated: isolated)
                let differences = try differences(in: target, from: expected, ignoring: [ManagedOwnershipMarker.fileName])
                if let first = differences.first {
                    let detail = "投影实物与登记原件的生成内容不一致。"
                    record(.projectionModified, at: first, detail: detail)
                    pathEvidence += differences.dropFirst().map { EntryEvidence(location: $0.path, detail: detail) }
                    authority = .conflict(detail)
                }
            }
            if type != nil, disabled {
                record(.projectionRetained, at: target, detail: "已停用，当前路径仍有实物。")
            }
        } catch {
            let problem = conflict(skill, host, target, error)
            conflicts.append(problem)
            pathEvidence.append(EntryEvidence(location: target.path, detail: "无法核实实物或读取依据。"))
            authority = .unknown(error.localizedDescription)
            recovery = "请检查此路径与文件权限后重查。"
        }
        return (personalEntry(
            .installation(kind), at: target, canonicalTarget: canonicalTarget, skill: observedSkill, hosts: [host],
            authority: authority, evidence: pathEvidence, authorityEvidence: ownership, recovery: recovery,
            registrations: [registration]
        ), conflicts)
    }

    private func inspectSharedLink(
        _ link: URL, hosts: Set<AgentHost>, confirmation: ManagedSkillRecord.ConfirmedSharedLink, registered skill: DesiredManagedSkill
    ) throws -> EntryImpact? {
        try checkDirectoryPath(link.deletingLastPathComponent())
        guard let type = try itemType(link) else { return nil }
        let isLink = type == .typeSymbolicLink
        let related = try isLink && Discovery.resolveCanonical(link.path) == skill.upstreamSkillCanonicalPath
            && itemType(link.appendingPathComponent("SKILL.md")) == .typeRegular
        let destination = isLink ? try fm.destinationOfSymbolicLink(atPath: link.path) : nil
        let sameLink = try isLink && sharedLink(at: link.path, pointingTo: skill.upstreamSkillCanonicalPath) == confirmation
        let detail = sameLink ? "当前软链接与历史接管记录一致。" : "当前实物与历史接管记录不同。"
        let evidence = [EntryEvidence(location: link.path, detail: detail)] + (destination.map {
            [EntryEvidence(location: $0, detail: "当前软链接的目标。")]
        } ?? [])
        return personalEntry(
            .installation(isLink ? .symlink : .copy), at: link,
            canonicalTarget: related ? skill.upstreamSkillCanonicalPath : nil,
            skill: related && skill.actualSourceKey == skill.identity.sourceKey ? skill : nil,
            hosts: hosts, authority: .unknown("历史接管记录缺少当前分发方证据。"),
            evidence: evidence, recovery: "请先核对共享路径的全部消费者和当前目标。"
        )
    }

    private func inspectRow(
        _ path: String, position: Int, data: URL, host: AgentHost, candidates: [EntryImpact], issue: SkillIndexIssue?
    ) -> EntryImpact {
        let row = EntryEvidence(location: data.path, detail: "第 \(position) 条数据行指向 \(path)。")
        let marker = data.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)
        let ownership = EntryEvidence(location: marker.path, detail: "数据所在索引的 Reefward 标记与宿主一致。")
        let verified = candidates.filter { $0.hostImpacts.first?.authority == .verified(.reefward) }
        let projection = candidates.count == 1 ? candidates.first : (verified.count == 1 ? verified.first : nil)
        let target = projection?.canonicalTarget.map { ($0 as NSString).appendingPathComponent("SKILL.md") }
        let impact = projection?.hostImpacts.first
        let authority = if let issue {
            Authority.unknown(issue.localizedDescription)
        } else {
            impact?.authority ?? .unknown("行目标缺少此宿主的唯一投影归属依据。")
        }
        let recovery = if let issue {
            issue.recoverySuggestion
        } else if authority != .verified(.reefward) {
            projection?.recovery ?? "请核对该行的目标路径和接管记录。"
        } else {
            projection?.recovery
        }
        return EntryImpact(
            kind: .indexRow(path), asFoundPath: data.path, canonicalTarget: target, scope: .personal, projectRoot: nil,
            identity: projection?.identity, checkout: projection?.checkout,
            hostImpacts: [HostImpact(
                host: host, reach: .confirmed, reachEvidence: [row], authority: authority,
                authorityEvidence: [ownership] + (impact?.authorityEvidence ?? [])
            )],
            pathEvidence: [row] + (projection?.pathEvidence ?? []),
            recovery: recovery
        )
    }

    private func inspectRule(
        _ rule: DiscoveryRuleImpact, host: AgentHost, expectsRule: Bool, rowPaths: [String], indexIssue: SkillIndexIssue?
    ) -> (entry: EntryImpact, error: (any Error)?)? {
        let authority: Authority
        let line: Int?
        let error: (any Error)?
        do {
            try checkDirectoryPath(rule.file.deletingLastPathComponent())
            if let segment = try DiscoveryRule.inspect(rule) {
                authority = segment.authority
                line = segment.line
                error = authority == .verified(.reefward) ? nil : Blocked(reason: .discoveryRuleConflict)
            } else {
                guard expectsRule else { return nil }
                authority = .unknown("未找到此宿主的受管规则段。")
                line = nil
                error = Blocked(reason: .discoveryRuleMissing)
            }
        } catch is DiscoveryRule.Conflict {
            authority = .conflict("个人规则路径指向链接、非常规文件或检查期间发生了变化。")
            line = nil
            error = Blocked(reason: .discoveryRuleConflict)
        } catch let readError {
            authority = .unknown("无法读取个人规则。\(readError.localizedDescription)")
            line = nil
            error = readError
        }
        let detail = switch authority {
        case .verified: "固定指引和成对标记已核实。归属限于受管段，段外为独立内容。"
        case .unknown(let reason), .conflict(let reason): reason
        }
        let segment = EntryEvidence(location: rule.file.path, detail: line.map { "第 \($0) 行。\(detail)" } ?? detail)
        let verified = authority == .verified(.reefward)
        let index = EntryEvidence(location: rule.indexEntry.path, detail: verified ? "受管段指向的索引入口。" : "登记指引对应的索引入口。")
        let consumers = rowPaths.map { EntryEvidence(location: $0, detail: "当前索引行的目标。") }
        let entry = personalEntry(
            .ruleSegment, at: rule.file, canonicalTarget: verified && indexIssue == nil ? rule.indexEntry.path : nil,
            hosts: [host], authority: authority, evidence: [segment, index] + consumers, authorityEvidence: [segment],
            recovery: error == nil ? indexIssue?.recoverySuggestion : "请核对个人规则段与仍依赖索引的条目。"
        )
        return (entry, error)
    }

    private func personalEntry(
        _ kind: EntryKind, at path: URL, canonicalTarget: String?, skill: DesiredManagedSkill? = nil,
        hosts: Set<AgentHost>, authority: Authority, evidence: [EntryEvidence],
        authorityEvidence: [EntryEvidence] = [], recovery: String?, registrations: [EntryImpact.Registration] = []
    ) -> EntryImpact {
        let reach = EntryEvidence(location: path.path, detail: "此路径属于宿主档案的个人范围。")
        return EntryImpact(
            kind: kind, asFoundPath: path.path, canonicalTarget: canonicalTarget, scope: .personal, projectRoot: nil,
            identity: skill?.identity, checkout: skill?.upstreamCheckoutCanonicalPath,
            hostImpacts: hosts.sorted().map {
                HostImpact(host: $0, reach: .confirmed, reachEvidence: [reach], authority: authority, authorityEvidence: authorityEvidence)
            },
            pathEvidence: evidence, recovery: recovery, registrations: registrations
        )
    }

    private func differences(in directory: URL, from entries: [String: Entry], ignoring: Set<String> = []) throws -> [URL] {
        let names = Set(try fm.contentsOfDirectory(atPath: directory.path)).subtracting(ignoring)
        var changed = names.subtracting(entries.keys).sorted().map { directory.appendingPathComponent($0) }
        for (name, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let path = directory.appendingPathComponent(name)
            if try !matches(entry, at: path, type: itemType(path)) {
                changed.append(path)
            } else if case .directory(let children) = entry {
                changed += try differences(in: path, from: children)
            }
        }
        return changed
    }
}
