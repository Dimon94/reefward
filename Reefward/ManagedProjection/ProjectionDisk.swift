import CryptoKit
import Darwin
import Foundation

struct ProjectionDisk {
    static let indexName = ManagedOwnershipMarker.skillIndexDirectoryName
    private static let implicitPolicy = "policy:\n  allow_implicit_invocation: false\n"
    static let markerVersion = ManagedOwnershipMarker.currentSchemaVersion
    enum Entry: Equatable {
        case file(Data), link(String), directory([String: Entry])
    }
    struct Blocked: Error {
        let reason: HostProjectionConflict.Reason
        var path: URL? = nil
    }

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
        let body = URL(fileURLWithPath: skill).appendingPathComponent("SKILL.md")
        let agents = URL(fileURLWithPath: skill).appendingPathComponent("agents")
        guard skill.hasPrefix("/"), skill == Discovery.resolveCanonical(skill),
              let checkout = Discovery.enclosingWorkTreeRoot(of: skill),
              skill == (checkout as NSString).appendingPathComponent(identity.repositoryRelativePath),
              (try? itemType(body)) == .typeRegular else { return nil }
        if let agentsType = try? itemType(agents), agentsType != .typeDirectory { return nil }
        if case .localPath(let key) = identity.sourceKey, key != checkout { return nil }
        guard Discovery.contentFingerprint(ofSkillAtCanonicalPath: skill, checkoutBoundary: checkout) != nil else { return nil }
        return checkout
    }

    func upstreamCheckout(for skill: DesiredManagedSkill) -> String? {
        guard let directory = skill.localDirectory else {
            return upstreamCheckout(for: skill.identity, skill: skill.upstreamSkillCanonicalPath)
        }
        let path = skill.upstreamSkillCanonicalPath
        let body = URL(fileURLWithPath: path).appendingPathComponent("SKILL.md")
        let agents = URL(fileURLWithPath: path).appendingPathComponent("agents")
        guard skill.identity.sourceKey == .localPath(path), skill.identity.repositoryRelativePath.isEmpty,
              Discovery.resolveCanonical(path) == path, DiskDirectoryIdentity(path) == directory,
              (try? itemType(body)) == .typeRegular,
              ((try? itemType(agents)).map { $0 == .typeDirectory } ?? true),
              Discovery.contentFingerprint(ofSkillAtCanonicalPath: path, checkoutBoundary: path) != nil else { return nil }
        return path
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
        guard let link = try sharedLinkIdentity(at: path), Discovery.resolveCanonical(path) == upstream else { return nil }
        return link
    }

    private func sharedLinkIdentity(at path: String) throws -> ManagedSkillRecord.ConfirmedSharedLink? {
        var metadata = stat()
        guard lstat(path, &metadata) == 0 else {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard metadata.st_mode & S_IFMT == S_IFLNK else { return nil }
        return .init(path: path, device: metadata.st_dev, inode: metadata.st_ino,
                     creationSeconds: metadata.st_birthtimespec.tv_sec, creationNanoseconds: metadata.st_birthtimespec.tv_nsec)
    }

    mutating func reconcile(
        _ desired: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode], bundle: Bundle,
        scope: ProjectionScope = .all, takeover: DesiredManagedSkill? = nil, replacing: Set<String> = [],
        sharedLinks: [ManagedSkillRecord.ConfirmedSharedLink] = []
    ) throws -> ReconciliationReport {
        var conflicts: [HostProjectionConflict] = []
        var counts: [AgentHost: Int] = [:]
        let ordered = desired.sorted { $0.directorySlug < $1.directorySlug }
        for (host, root) in roots.sorted(by: { $0.key < $1.key }) where scope.includes(host) {
            let hostSkills = ordered.filter { $0.levelsByHost[host] != nil }
            let index = root.appendingPathComponent(Self.indexName)
            let mode = indexModes[host, default: .catalog]
            if case .syncIndexes = scope {
                do {
                    try checkDirectoryPath(root)
                } catch {
                    counts[host] = 0
                    conflicts.append(contentsOf: hostSkills.map { conflict($0, host, root.appendingPathComponent($0.directorySlug), error) })
                    continue
                }
                var indexed: [(DesiredManagedSkill, SkillIndexRow)] = []
                var preserveIndexed: [DesiredManagedSkill] = []
                for skill in hostSkills where skill.levelsByHost[host] == .indexed {
                    let target = root.appendingPathComponent(skill.directorySlug)
                    let skillMD = target.appendingPathComponent("SKILL.md")
                    do {
                        guard try rowBelongs(to: skill, host: host, at: target) else {
                            preserveIndexed.append(skill)
                            continue
                        }
                        guard SkillIndexArtifact.canRepresentPath(skillMD.path) else {
                            throw Blocked(reason: .invalidIndexPath)
                        }
                        let markdown = try SkillMarkdown(at: skillMD)
                        indexed.append((skill, SkillIndexRow(
                            name: markdown.name ?? skill.directorySlug,
                            description: markdown.description,
                            skill_md_path: skillMD.path
                        )))
                    } catch {
                        conflicts.append(conflict(skill, host, target, error))
                        preserveIndexed.append(skill)
                    }
                }
                let replacedRows = hostSkills.filter { !preserveIndexed.contains($0) }
                do {
                    let result = try syncIndex(
                        host: host, target: index, mode: mode,
                        indexed: indexed, preserving: preserveIndexed, updated: replacedRows, scoped: false,
                        existingOnly: false, bundle: bundle
                    )
                    counts[host] = result.count
                    if let issue = result.issue {
                        let affected = indexed.map(\.0) + preserveIndexed
                        conflicts.append(contentsOf: affected.map {
                            conflict($0, host, index, Blocked(reason: .indexUnavailable(issue)))
                        })
                    }
                    let wantsRule = result.count > 0 || !preserveIndexed.isEmpty || hostSkills.contains { $0.levelsByHost[host] == .indexed }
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
                continue
            }
            var writesFor = hostSkills
            var strictIndex = false
            var skipIndexSync = false
            var permitsRule = true
            var installImpacts: [InstallationImpact] = []
            if case .authorized(let targets, let purpose) = scope {
                strictIndex = true
                let hostTargets = targets.filter { $0.host == host }
                writesFor = hostSkills.filter { targets.contains(Self.target(for: $0, host: host, root: root)) }
                switch purpose {
                case .install(let impact): installImpacts = [impact]
                case .change(let impacts): installImpacts = impacts.filter { $0.target.host == host }
                case .stageProjection(let impacts):
                    installImpacts = impacts.filter { $0.target.host == host }
                    skipIndexSync = true
                case .refreshExisting: break
                }
                permitsRule = !skipIndexSync && installImpacts.contains { $0.rule != nil }
                guard hostTargets == Set(writesFor.map({ Self.target(for: $0, host: host, root: root) })),
                      installImpacts.isEmpty || (Set(installImpacts.map(\.target)) == hostTargets &&
                                                installImpacts.allSatisfy({ $0.indexMode == mode })) else {
                    conflicts += hostTargets.map {
                        HostProjectionConflict(skillIdentity: $0.identity, host: host, targetPath: $0.entryPath,
                                               reason: .installationScopeChanged)
                    }
                    continue
                }
            }
            do {
                try checkDirectoryPath(root)
            } catch {
                counts[host] = 0
                conflicts.append(contentsOf: writesFor.map { conflict($0, host, root.appendingPathComponent($0.directorySlug), error) })
                continue
            }
            var indexed: [(DesiredManagedSkill, SkillIndexRow)] = []
            var projected: [DesiredManagedSkill] = []
            var preserveIndexed = hostSkills.filter { skill in
                skill.levelsByHost[host] == .indexed && !writesFor.contains(skill)
            }
            for skill in writesFor {
                let target = root.appendingPathComponent(skill.directorySlug)
                let impact = installImpacts.first { $0.target == Self.target(for: skill, host: host, root: root) }
                let mayReplace = impact?.replacedLink != nil || (takeover == skill && replacing.contains(target.path))
                do {
                    if strictIndex {
                        let exists = try itemType(target) != nil
                        let matches: Bool
                        if let link = impact?.replacedLink {
                            matches = try sharedLink(at: target.path, pointingTo: skill.upstreamSkillCanonicalPath) == link
                        } else if let impact {
                            matches = exists == impact.maintainsProjection &&
                                DiskDirectoryIdentity(target.path) == impact.projectionIdentity
                        } else {
                            matches = exists
                        }
                        guard matches, skill.levelsByHost[host] != .disabled else {
                            throw Blocked(reason: .installationScopeChanged)
                        }
                    }
                    if let row = try project(skill, host: host, target: target, mayReplace: mayReplace) {
                        indexed.append((skill, row))
                    }
                    projected.append(skill)
                } catch {
                    conflicts.append(conflict(skill, host, target, error))
                    if skill.levelsByHost[host] == .indexed || skill.levelsByHost[host] == .disabled {
                        preserveIndexed.append(skill)
                    }
                }
            }
            if skipIndexSync { continue }
            if strictIndex && projected.isEmpty { continue }
            let replacedRows = strictIndex ? projected : projected + hostSkills.filter {
                $0.levelsByHost[host] == .direct || $0.levelsByHost[host] == .manualOnly
            }
            do {
                let result = try syncIndex(
                    host: host, target: index, mode: mode,
                    indexed: indexed, preserving: preserveIndexed, updated: replacedRows, scoped: strictIndex,
                    existingOnly: strictIndex && installImpacts.isEmpty, bundle: bundle
                )
                counts[host] = result.count
                if let issue = result.issue {
                    let affected = indexed.map(\.0) + preserveIndexed
                    conflicts.append(contentsOf: affected.map {
                        conflict($0, host, index, Blocked(reason: .indexUnavailable(issue)))
                    })
                }
                let wantsRule = result.count > 0 || !preserveIndexed.isEmpty || hostSkills.contains { $0.levelsByHost[host] == .indexed }
                if permitsRule, let profile = HostProfiles.all.first(where: { $0.host == host }),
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
                let affected = indexed.isEmpty ? Array(writesFor.prefix(1)) : indexed.map(\.0)
                if affected.isEmpty { throw error }
                conflicts.append(contentsOf: affected.map { conflict($0, host, index, error) })
            }
        }

        if scope != .all {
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

    static func target(for skill: DesiredManagedSkill, host: AgentHost, root: URL) -> ProjectionTarget {
        ProjectionTarget(identity: skill.identity, physicalRoot: skill.upstreamCheckoutCanonicalPath, host: host,
                         entryPath: root.appendingPathComponent(skill.directorySlug).path, level: skill.levelsByHost[host]!)
    }

    func inspectRefresh(_ desired: [DesiredManagedSkill]) -> ProjectionRefreshImpact {
        var impact = ProjectionRefreshImpact()
        for (host, root) in roots.sorted(by: { $0.key < $1.key }) {
            for skill in desired.sorted(by: { $0.directorySlug < $1.directorySlug }) {
                guard let level = skill.levelsByHost[host], level != .disabled else { continue }
                let entry = Self.target(for: skill, host: host, root: root)
                let directory = URL(fileURLWithPath: entry.entryPath)
                do {
                    try checkDirectoryPath(root)
                    try checkOutsideCheckouts(directory)
                    guard try itemType(directory) != nil else { throw Blocked(reason: .projectionMissing) }
                    guard upstreamCheckout(for: skill.identity, skill: skill.upstreamSkillCanonicalPath) ==
                            skill.upstreamCheckoutCanonicalPath else { throw Blocked(reason: .upstreamMissing) }
                    let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
                    let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
                    try verifyProjection(at: directory, owner: Self.marker(host: host, skill: skill),
                                         source: source, markdown: markdown, isolated: nil, refreshing: true)
                    guard let identity = DiskDirectoryIdentity(directory.path) else {
                        throw Blocked(reason: .projectionMissing)
                    }
                    impact.entries[entry] = identity
                } catch {
                    impact.preserved.append(conflict(skill, host, directory, error))
                }
            }
        }
        return impact
    }

    private mutating func project(
        _ skill: DesiredManagedSkill, host: AgentHost, target: URL, mayReplace: Bool
    ) throws -> SkillIndexRow? {
        guard Self.isValidSlug(skill.directorySlug) else { throw Blocked(reason: .invalidSlug) }
        guard upstreamCheckout(for: skill) == skill.upstreamCheckoutCanonicalPath
        else { throw Blocked(reason: .upstreamMissing) }
        guard skill.actualSourceKey == skill.identity.sourceKey else { throw Blocked(reason: .upstreamSourceMismatch) }
        try checkOutsideCheckouts(target)
        let level = skill.levelsByHost[host]!
        let marker = Self.marker(host: host, skill: skill)
        let confirmedUpstream = mayReplace ? skill.upstreamSkillCanonicalPath : nil
        let exists = try itemType(target) != nil
        if level == .disabled, !exists { return nil }
        let replacing = try confirmedUpstream.map { try pointsToUpstream(target.path, upstream: $0) } ?? false
        let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
        let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
        let entries = try projectionEntries(at: source, markdown: markdown, isolated: level != .direct)
        let previous = if exists && !replacing {
            try verifyProjection(at: target, owner: marker, source: source, markdown: markdown,
                                 isolated: nil, refreshing: level != .disabled)
        } else {
            nil as ManagedOwnershipMarker?
        }
        if level == .disabled {
            if previous != nil { try remove(target) }
            return nil
        }
        var generated = entries
        let body = target.appendingPathComponent("SKILL.md")
        if previous != nil, try matches(entries["SKILL.md"]!, at: body, type: itemType(body)) {
            generated[ManagedOwnershipMarker.fileName] = .file(try Data(contentsOf: target.appendingPathComponent(ManagedOwnershipMarker.fileName)))
        } else if case .file(let bytes) = entries["SKILL.md"] {
            var updated = marker
            updated.generatedBodySHA256 = Self.bodyDigest(bytes)
            generated[ManagedOwnershipMarker.fileName] = try markerFile(updated)
        }
        try install(generated, at: target, owner: marker, replacingLinkTo: confirmedUpstream)
        guard level == .indexed else { return nil }
        let path = target.appendingPathComponent("SKILL.md").path
        guard SkillIndexArtifact.canRepresentPath(path) else { throw Blocked(reason: .invalidIndexPath) }
        return SkillIndexRow(
            name: markdown.name ?? skill.directorySlug, description: markdown.description, skill_md_path: path
        )
    }

    func validateScopedIndex(
        for host: AgentHost, impacts: [InstallationImpact], desired: [DesiredManagedSkill]
    ) throws -> [SkillIndexRow] {
        guard let impact = impacts.first else { return [] }
        let index = URL(fileURLWithPath: impact.indexPath)
        guard try itemType(index) != nil else { return [] }
        guard try readMarker(at: index) == Self.marker(host: host, skill: nil) else {
            throw Blocked(reason: .indexUnavailable(.unmanagedTarget), path: index)
        }
        let updated = Set(impacts.map { $0.target.identity })
        let preserving = desired.filter { $0.levelsByHost[host] == .indexed && !updated.contains($0.identity) }
        return try retainedIndexRows(
            at: index, host: host, preserving: preserving, editedPaths: Set(impacts.map { $0.target.entryPath + "/SKILL.md" }),
            scoped: true
        ).rows.values.sorted { $0.skill_md_path < $1.skill_md_path }
    }

    private func retainedIndexRows(
        at index: URL, host: AgentHost, preserving: [DesiredManagedSkill], editedPaths: Set<String>, scoped: Bool
    ) throws -> (mode: SkillIndexMode, rows: [String: SkillIndexRow]) {
        guard let actual = try existingIndexMode(at: index),
              try SkillIndexArtifact.matchingBody(of: indexEntry(at: index), for: actual) != nil else {
            throw Blocked(reason: .indexUnavailable(.invalidEntry), path: index)
        }
        let root = index.deletingLastPathComponent()
        let byPath = Dictionary(grouping: preserving) { root.appendingPathComponent($0.directorySlug + "/SKILL.md").path }
        var retained: [String: SkillIndexRow] = [:]
        for row in try indexData(at: index, mode: actual).rows {
            guard let skills = byPath[row.skill_md_path] else {
                if !editedPaths.contains(row.skill_md_path) {
                    throw Blocked(reason: .indexUnavailable(.unverifiedPreviousRow(row.skill_md_path)), path: index)
                }
                continue
            }
            let projection = URL(fileURLWithPath: row.skill_md_path).deletingLastPathComponent()
            guard skills.count == 1, let skill = skills.first, retained[skill.directorySlug] == nil,
                  try rowBelongs(to: skill, host: host, at: projection) else {
                let issue: SkillIndexIssue = scoped ? .unverifiedPreviousRow(row.skill_md_path) : .invalidData(actual)
                throw Blocked(reason: .indexUnavailable(issue), path: index)
            }
            retained[skill.directorySlug] = row
        }
        return (actual, retained)
    }

    private mutating func syncIndex(
        host: AgentHost, target: URL, mode: SkillIndexMode, indexed: [(DesiredManagedSkill, SkillIndexRow)],
        preserving blocked: [DesiredManagedSkill], updated: [DesiredManagedSkill], scoped: Bool,
        existingOnly: Bool, bundle: Bundle
    ) throws -> (count: Int, issue: SkillIndexIssue?) {
        let marker = Self.marker(host: host, skill: nil)
        var writeMode = mode
        var rowsBySlug = Dictionary(indexed.map { ($0.0.directorySlug, $0.1) }, uniquingKeysWith: { first, _ in first })
        let indexExists = try itemType(target) != nil
        if existingOnly, !indexExists {
            if indexed.isEmpty { return (0, nil) }
            throw Blocked(reason: .indexUnavailable(.missingDirectory))
        }
        let ownsIndex = (rowsBySlug.isEmpty || !blocked.isEmpty || scoped) ? try readMarker(at: target) == marker : false
        if (!blocked.isEmpty || scoped), indexExists {
            guard ownsIndex else { throw Blocked(reason: .indexUnavailable(.unmanagedTarget)) }
            let root = target.deletingLastPathComponent()
            let paths = Set(updated.map { root.appendingPathComponent($0.directorySlug + "/SKILL.md").path })
            let retained = try retainedIndexRows(at: target, host: host, preserving: blocked, editedPaths: paths, scoped: scoped)
            if existingOnly { writeMode = retained.mode }
            rowsBySlug.merge(retained.rows) { generated, _ in generated }
        }
        if rowsBySlug.isEmpty, !ownsIndex { return (0, nil) }
        try checkOutsideCheckouts(target)
        let rows = rowsBySlug.keys.sorted().compactMap { rowsBySlug[$0] }
        if existingOnly {
            try requireOwnership(of: target, matching: marker)
            let dataFile = target.appendingPathComponent(writeMode.dataFileName)
            let bytes = try SkillIndexArtifact.encode(rows, as: writeMode)
            if try !matches(.file(bytes), at: dataFile, type: itemType(dataFile)) {
                try bytes.write(to: dataFile, options: .atomic)
                writes += 1
            }
            return (rows.count, nil)
        }
        if rowsBySlug.isEmpty {
            try remove(target)
            return (0, nil)
        }
        var entries: [String: Entry] = [
            ManagedOwnershipMarker.fileName: try markerFile(marker),
            "SKILL.md": .file(SkillIndexArtifact.entry(for: mode)),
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

    func indexEntry(at target: URL) throws -> Data? {
        let file = target.appendingPathComponent("SKILL.md")
        guard try itemType(file) == .typeRegular else { return nil }
        return try? Data(contentsOf: file)
    }

    func existingIndexMode(at target: URL, entry: Data? = nil) throws -> SkillIndexMode? {
        if let entry, let mode = SkillIndexMode.allCases.first(where: { SkillIndexArtifact.matchingBody(of: entry, for: $0) != nil }) {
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

    @discardableResult
    func requireOwnership(of target: URL, matching expected: ManagedOwnershipMarker) throws -> ManagedOwnershipMarker {
        guard let actual = try readMarker(at: target),
              actual.isStructurallyValid else {
            throw Blocked(reason: .unmanagedTargetExists)
        }
        guard Self.matches(actual, expected: expected) else { throw Blocked(reason: .foreignManagedIdentity) }
        guard actual.upstreamCheckoutCanonicalPath == expected.upstreamCheckoutCanonicalPath else {
            throw Blocked(reason: .projectionCheckoutMismatch)
        }
        return actual
    }

    static func matches(_ actual: ManagedOwnershipMarker, expected: ManagedOwnershipMarker) -> Bool {
        actual.schemaVersion == expected.schemaVersion && (expected.kind == .skillIndex ? actual == expected :
            actual.kind == expected.kind && actual.host == expected.host &&
            actual.skillSourceKey == expected.skillSourceKey && actual.repositoryRelativePath == expected.repositoryRelativePath)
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
    func checkOutsideCheckouts(_ target: URL) throws {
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
        let agentsType = try itemType(upstreamAgents)
        if let agentsType, agentsType != .typeDirectory {
            throw Blocked(reason: .upstreamMissing, path: upstreamAgents)
        }
        var agents = agentsType == .typeDirectory
            ? try resourceLinks(in: upstreamAgents, excluding: ["openai.yaml"]) : [:]
        if isolated { agents["openai.yaml"] = .file(Data(Self.implicitPolicy.utf8)) }
        if !agents.isEmpty { entries["agents"] = .directory(agents) }
        entries["SKILL.md"] = .file(markdown.rendered(
            setting: "disable-model-invocation", to: isolated ? "true" : nil, forManagedProjection: true
        ))
        return entries
    }

    private static func bodyDigest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func rowBelongs(to skill: DesiredManagedSkill, host: AgentHost, at projection: URL) throws -> Bool {
        let expected = Self.marker(host: host, skill: skill)
        guard let marker = try readMarker(at: projection), marker.isStructurallyValid, Self.matches(marker, expected: expected),
              marker.upstreamCheckoutCanonicalPath == expected.upstreamCheckoutCanonicalPath else { return false }
        return try itemType(projection.appendingPathComponent("SKILL.md")) == .typeRegular
    }

    func validateExposureChange(_ skill: DesiredManagedSkill, target: ProjectionTarget) throws {
        let directory = URL(fileURLWithPath: target.entryPath)
        try checkDirectoryPath(directory.deletingLastPathComponent())
        try checkOutsideCheckouts(directory)
        guard upstreamCheckout(for: skill) == skill.upstreamCheckoutCanonicalPath,
              skill.actualSourceKey == skill.identity.sourceKey else {
            throw Blocked(reason: .upstreamSourceMismatch)
        }
        guard try itemType(directory) != nil else { return }
        let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
        let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
        _ = try verifyProjection(at: directory, owner: Self.marker(host: target.host, skill: skill),
                                 source: source, markdown: markdown, isolated: nil, refreshing: true)
    }

    @discardableResult
    private func verifyProjection(
        at target: URL, owner: ManagedOwnershipMarker, source: URL, markdown: SkillMarkdown,
        isolated: Bool?, refreshing: Bool
    ) throws -> ManagedOwnershipMarker {
        let marker = try requireOwnership(of: target, matching: owner)
        let body = target.appendingPathComponent("SKILL.md")
        guard try itemType(body) == .typeRegular, let bytes = try? Data(contentsOf: body) else {
            throw Blocked(reason: .projectionBodyUnverified, path: body)
        }
        let agents = target.appendingPathComponent("agents")
        let hasPolicy = try itemType(agents) == .typeDirectory && itemType(agents.appendingPathComponent("openai.yaml")) != nil
        var expected = try projectionEntries(at: source, markdown: markdown, isolated: isolated ?? hasPolicy)
        if case .file(let rendered) = expected.removeValue(forKey: "SKILL.md"), rendered != bytes {
            guard let digest = marker.generatedBodySHA256, digest.utf8.count == 64,
                  digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw Blocked(reason: .projectionBodyUnverified, path: body)
            }
            guard digest == Self.bodyDigest(bytes) else { throw Blocked(reason: .projectionBodyModified, path: body) }
        }
        let policy = agents.appendingPathComponent("openai.yaml")
        let installed = try SkillMarkdown(at: body)
        let bodyIsIsolated = installed.rendered(setting: "disable-model-invocation", to: nil) != bytes
        guard hasPolicy == bodyIsIsolated else { throw Blocked(reason: .projectionModified, path: policy) }
        if refreshing {
            try verifyGeneratedMembers(at: target, source: source, expected: expected,
                                       ignoring: ["SKILL.md", ManagedOwnershipMarker.fileName], reserved: ["agents", ".git"])
        } else if let first = try differences(in: target, from: expected, ignoring: ["SKILL.md", ManagedOwnershipMarker.fileName]).first {
            throw Blocked(reason: .projectionModified, path: first.path)
        }
        return marker
    }

    private func verifyGeneratedMembers(
        at directory: URL, source: URL, expected: [String: Entry], ignoring: Set<String>, reserved: Set<String>
    ) throws {
        for name in try fm.contentsOfDirectory(atPath: directory.path) where !ignoring.contains(name) {
            let path = directory.appendingPathComponent(name)
            let type = try itemType(path)
            if case .directory(let children) = expected[name], type == .typeDirectory {
                try verifyGeneratedMembers(at: path, source: source.appendingPathComponent(name),
                                           expected: children, ignoring: [], reserved: ["openai.yaml"])
            } else if let entry = expected[name], try matches(entry, at: path, type: type), type != .typeDirectory {
                continue
            } else if expected[name] == nil, !reserved.union(ignoring).contains(where: { name.caseInsensitiveCompare($0) == .orderedSame }),
                      try matches(.link(source.appendingPathComponent(name).path), at: path, type: type) {
                continue
            } else {
                throw Blocked(reason: .projectionModified, path: path)
            }
        }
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
        let names = entries.keys.filter { $0 != ManagedOwnershipMarker.fileName }.sorted()
        for name in names + entries.keys.filter({ $0 == ManagedOwnershipMarker.fileName }) {
            let entry = entries[name]!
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
            skillIdentity: skill.identity, host: host, targetPath: ((error as? Blocked)?.path ?? path).path,
            reason: (error as? Blocked)?.reason ?? .ioFailure(error.localizedDescription)
        )
    }
}
extension ProjectionDisk {
    struct WithdrawalBasis: Equatable, Sendable {
        let home: String
        var expected: [Watch: [String: Stamp]] = [:]
        var steps: [AgentHost: [Step]] = [:]
    }

    struct Watch: Hashable, Sendable {
        enum Depth: Hashable, Sendable { case entry, members, tree }

        let path: String
        var depth: Depth = .entry
    }

    struct Stamp: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let bornSeconds: Int
        let bornNanoseconds: Int
        let mode: mode_t
        let flags: UInt32
        let uid: uid_t
        let gid: gid_t
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ value: stat) {
            device = value.st_dev
            inode = value.st_ino
            bornSeconds = value.st_birthtimespec.tv_sec
            bornNanoseconds = value.st_birthtimespec.tv_nsec
            mode = value.st_mode
            flags = value.st_flags
            uid = value.st_uid
            gid = value.st_gid
            let directory = value.st_mode & S_IFMT == S_IFDIR
            changedSeconds = directory ? 0 : value.st_ctimespec.tv_sec
            changedNanoseconds = directory ? 0 : value.st_ctimespec.tv_nsec
        }

        var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
        var isLink: Bool { mode & S_IFMT == S_IFLNK }
    }

    struct Step: Equatable, Sendable {
        enum Change: Equatable, Sendable {
            case remove
            case indexData(file: URL, replacement: Data)
            case rule(DiscoveryRuleImpact, replacement: Data?)
        }

        let entry: EntryImpact
        let watch: Watch
        let change: Change
    }

    private struct WithdrawalProblem: LocalizedError {
        let path: String
        let recovery: String
        var errorDescription: String? { recovery }
    }

    func planWithdrawal(
        in scope: WithdrawalScope, desired: [DesiredManagedSkill], modes: [AgentHost: SkillIndexMode], bundle: Bundle
    ) throws -> WithdrawalPlan {
        var basis = WithdrawalBasis(home: home.path)
        var items: [AgentHost: [WithdrawalItem]] = [:]
        var ending: Set<ManagedSkillRecord.ConfirmedSharedLink> = []
        let record = scope.record
        let claimsByHost = Dictionary(grouping: scope.claims, by: \.host)
        let claimed = Set(claimsByHost.keys)
        let hosts = scope.intent == .disableAll || scope.intent == .release ? scope.selected.union(claimed) : scope.selected
        let reportHost = hosts.sorted().first ?? .codex
        let sourcePath = (record.upstreamCheckoutCanonicalPath as NSString).appendingPathComponent(record.repositoryRelativePath)
        func blocked(_ path: String, _ recovery: String) -> WithdrawalItem { .blocked(path: path, recovery: recovery) }
        let matching = desired.filter {
            $0.identity.sourceKey.registryValue == record.skillSourceKey && $0.identity.repositoryRelativePath == record.repositoryRelativePath
        }
        let selectionMatches: Bool = if case .disable(let host) = scope.intent { scope.selected == [host] } else { true }
        guard selectionMatches, let skill = matching.first, matching.count == 1, Self.isValidSlug(record.directorySlug),
              skill.directorySlug == record.directorySlug, skill.upstreamCheckoutCanonicalPath == record.upstreamCheckoutCanonicalPath,
              skill.upstreamSkillCanonicalPath == sourcePath, skill.confirmedSharedLinks == (record.confirmedSharedLinks ?? []),
              Set(skill.levelsByHost.keys) == claimed,
              scope.claims.allSatisfy({
                  $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath &&
                      claimsByHost[$0.host]?.count == 1 && skill.levelsByHost[$0.host] == $0.exposureLevel
              }), hosts.isSubset(of: roots.keys) else {
            return WithdrawalPlan(scope: scope, endHandoffs: [], hosts: [
                reportHost: [blocked(sourcePath, "登记锚点、可见性主张或宿主写入资格不唯一。请重查完整清单。")]
            ])
        }

        let source = URL(fileURLWithPath: sourcePath)
        let body = source.appendingPathComponent("SKILL.md")
        let missing: Bool
        do {
            let paths = try watchPath(body.path, in: &basis, followingLinks: false)
            missing = basis.expected[Watch(path: body.path)]?.isEmpty == true && paths.allSatisfy {
                basis.expected[Watch(path: $0)]?[$0]?.isLink != true ||
                    (fm.fileExists(atPath: $0) && Discovery.resolveCanonical($0) == $0)
            }
            if !missing {
                guard skill.actualSourceKey == skill.identity.sourceKey,
                      upstreamCheckout(for: skill) == record.upstreamCheckoutCanonicalPath,
                      try itemType(body) == .typeRegular else {
                    throw WithdrawalProblem(path: sourcePath, recovery: "无法确认登记原件与检出。请恢复同一原件后重查。")
                }
                try watch(Watch(path: sourcePath, depth: .members), in: &basis)
                try watch(Watch(path: source.appendingPathComponent("agents").path, depth: .members), in: &basis)
            } else if scope.intent != .release || scope.claims.isEmpty || scope.claims.contains(where: { $0.exposureLevel != .disabled }) {
                throw WithdrawalProblem(path: sourcePath, recovery: "原件失联。仅可在已有主张均明确停用且无待撤产物或交接时解除。")
            }
        } catch {
            return WithdrawalPlan(scope: scope, endHandoffs: [], hosts: [reportHost: [blocked(sourcePath, error.localizedDescription)]])
        }

        for host in hosts.sorted() {
            let root = roots[host]!
            do {
                let planned = try planHostWithdrawal(
                    host, at: root, skill: skill, desired: desired, scope: scope, sourceMissing: missing,
                    mode: modes[host, default: .catalog], bundle: bundle, basis: &basis
                )
                items[host] = planned.items
                basis.steps[host] = planned.steps
            } catch let problem as WithdrawalProblem {
                items[host] = [blocked(problem.path, problem.recovery)]
            } catch {
                items[host] = [blocked(root.path, error.localizedDescription)]
            }
        }

        if scope.intent == .release {
            for (host, root) in roots where !hosts.contains(host) {
                let location = root.appendingPathComponent(skill.directorySlug)
                do {
                    try checkDirectoryPath(root)
                    let candidate = try readMarker(at: location)
                    let hasRelatedRow = scope.affected.contains { $0.kind == .indexRow(location.appendingPathComponent("SKILL.md").path) }
                    if hasRelatedRow || (candidate?.skillSourceKey == record.skillSourceKey &&
                                         candidate?.repositoryRelativePath == record.repositoryRelativePath) {
                        items[host, default: []].append(blocked(location.path, "未设档位置仍有疑似受管投影。请先核对归属和接管关系。"))
                    }
                    try watch(Watch(path: location.path), in: &basis)
                } catch {
                    if scope.affected.contains(where: { $0.asFoundPath == location.path }) {
                        items[host, default: []].append(blocked(location.path, error.localizedDescription))
                    }
                }
            }
        }

        let steps = basis.steps.values.flatMap { $0 }
        let changingPaths = Set(steps.compactMap { step in
            if case .remove = step.change { return step.watch.path }
            return nil
        })
        for entry in scope.affected where !entry.isExpectedPath {
            let path = entry.asFoundPath
            let host = entry.hostImpacts.first(where: { hosts.contains($0.host) })?.host ?? entry.hostImpacts.first?.host ?? reportHost
            if missing, entry.kind == .indexRow(body.path) {
                items[host, default: []].append(blocked(path, "索引行仍指向失联原件 \(body.path)。请恢复同一原件或处理该索引行后重查。"))
                continue
            }
            let own = steps.first { $0.entry.asFoundPath == path && $0.entry.kind == entry.kind &&
                $0.entry.canonicalTarget == entry.canonicalTarget && entry.scope == .personal }
            if let own {
                let selectedHosts = Set(basis.steps.compactMap { $0.value.contains(own) ? $0.key : nil })
                let sameProjection = entry.kind == .installation(.managed) &&
                    entry.identity == own.entry.identity && entry.checkout == own.entry.checkout &&
                    entry.registrations.contains(.init(identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath))
                let confirmedOwners = Set(entry.hostImpacts.compactMap { impact in
                    impact.reach == .confirmed && impact.authority == .verified(.reefward) ? impact.host : nil
                })
                if entry.hostImpacts.contains(where: { impact in
                    !selectedHosts.contains(impact.host) || (impact.reach != .confirmed &&
                        !(sameProjection && scope.selected.contains(impact.host) && confirmedOwners.contains(impact.host)))
                }) {
                    items[host, default: []].append(blocked(path, "入口仍有其他读者或版本候选。请先分离该入口后重查。"))
                }
                continue
            }
            do {
                let paths = try watchPath(path, in: &basis, followingLinks: true)
                let references = paths.union(paths.map { ($0 as NSString).standardizingPath })
                    .union(entry.canonicalTarget.map { [$0] } ?? [])
                let dependent = references.contains { candidate in
                    changingPaths.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
                }
                if dependent {
                    items[host, default: []].append(blocked(path, "此入口依赖待撤产物。请先让独立或候选读者使用其他入口。"))
                } else if !items[host, default: []].contains(where: {
                    if case .retain(let retained, _) = $0 { return retained.locationID == entry.locationID && retained.kind == entry.kind }
                    return false
                }), !items[host, default: []].contains(.absent(path)) {
                    items[host, default: []].append(.retain(entry, reason: "保留独立入口及其读者。"))
                }
            } catch {
                items[host, default: []].append(blocked(path, "无法复核入口或引用。\(error.localizedDescription)"))
            }
        }

        for confirmation in skill.confirmedSharedLinks {
            let path = confirmation.path
            let readers = personalHosts(for: path) ?? []
            let intersecting = readers.intersection(hosts)
            guard scope.intent == .release || !intersecting.isEmpty else { continue }
            let host = intersecting.sorted().first ?? reportHost
            do {
                try checkDirectoryPath(URL(fileURLWithPath: path).deletingLastPathComponent())
                try checkOutsideCheckouts(URL(fileURLWithPath: path))
                let references = try watchPath(path, in: &basis, followingLinks: true)
                guard try sharedLinkIdentity(at: path) == confirmation else { continue }
                let coupled = desired.contains {
                    $0 != skill && $0.upstreamSkillCanonicalPath == sourcePath && $0.confirmedSharedLinks.contains(confirmation)
                } || references.contains { path in
                    let candidate = (path as NSString).standardizingPath
                    return changingPaths.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
                }
                guard !missing, readers.count > 1, !coupled,
                      try sharedLink(at: path, pointingTo: sourcePath) == confirmation,
                      let entry = try inspectSharedLink(URL(fileURLWithPath: path), hosts: readers, confirmation: confirmation, registered: skill) else {
                    items[host, default: []].append(blocked(path, "旧交接仍有效但无法独立结束。请核对同一实链、读者与其他授权。"))
                    continue
                }
                if scope.intent != .release { ending.insert(confirmation) }
                let disclosed = scope.affected.first { $0.scope == .personal && $0.asFoundPath == path && $0.isInstallation } ?? entry
                let reason = "保留此共享链接，结束此前对它的移除授权。"
                items[host, default: []].removeAll {
                    if case .retain(let entry, _) = $0 { return entry.scope == .personal && entry.asFoundPath == path }
                    return false
                }
                items[host, default: []].append(.retain(disclosed, reason: reason))
            } catch {
                items[host, default: []].append(blocked(path, "无法核实历史交接。\(error.localizedDescription)"))
            }
        }
        return WithdrawalPlan(scope: scope, endHandoffs: ending, hosts: items, diskBasis: basis)
    }

    private func planHostWithdrawal(
        _ host: AgentHost, at root: URL, skill: DesiredManagedSkill, desired: [DesiredManagedSkill], scope: WithdrawalScope,
        sourceMissing: Bool, mode: SkillIndexMode, bundle: Bundle, basis: inout WithdrawalBasis
    ) throws -> (items: [WithdrawalItem], steps: [Step]) {
        let target = root.appendingPathComponent(skill.directorySlug)
        let index = root.appendingPathComponent(Self.indexName)
        let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
        let level = skill.levelsByHost[host]
        let mayWithdraw = level != nil && (scope.selected.contains(host) || scope.intent == .release)
        let others = desired.filter { $0 != skill && $0.levelsByHost[host] == .indexed }
        let indexWatch = Watch(path: index.path, depth: .tree)
        let targetWatch = Watch(path: target.path, depth: .tree)
        var items: [WithdrawalItem] = []
        var steps: [Step] = []
        func require(_ condition: Bool, at path: URL, _ recovery: String) throws {
            guard condition else { throw WithdrawalProblem(path: path.path, recovery: recovery) }
        }
        try checkDirectoryPath(root)
        try checkOutsideCheckouts(target)
        try checkOutsideCheckouts(index)
        _ = try watchPath(root.path, in: &basis, followingLinks: false)
        try watch(targetWatch, in: &basis)
        let present = try itemType(target) != nil
        if present {
            try require(!sourceMissing && level != nil && mayWithdraw, at: target, "仍有未经本次授权或因原件失联而无法核实的投影。请核对归属及原件。")
            let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
            do {
                _ = try verifyProjection(at: target, owner: Self.marker(host: host, skill: skill), source: source,
                                         markdown: markdown, isolated: level == .disabled ? nil : level != .direct, refreshing: false)
            } catch {
                let issue = conflict(skill, host, target, error)
                throw WithdrawalProblem(path: issue.targetPath, recovery: issue.recoverySuggestion)
            }
        }
        let inspection = inspectEntries(for: host, desired: desired, requested: mode, bundle: bundle)
        let bodyPath = target.appendingPathComponent("SKILL.md").path
        let relatedProjection = inspection.entries.first {
            $0.asFoundPath == target.path && $0.kind == .installation(.managed) &&
                $0.registrations.contains(.init(identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath))
        }
        if !present { items.append(.absent(target.path)) }

        try watch(indexWatch, in: &basis)
        let indexExists = try itemType(index) != nil
        let coverage = scope.coverage[host]
        let indexUnread = "索引覆盖不完整。请核实整份索引、实际模式及目标行后重查。"
        let absent: Bool = switch coverage {
        case .notGenerated, .unknown(.missingDirectory, path: _): true
        default: false
        }
        try require(coverage == .verified || (!indexExists && absent), at: index, indexUnread)
        var rowStep: Step?
        var indexRemains = indexExists
        if indexExists {
            let observed = try readIndex(for: host, requested: mode, expectsIndex: true, bundle: bundle)
            let competingMode = SkillIndexMode.allCases.first { $0 != mode }!
            let duplicates = observed.rows.map { Set($0.map(\.skill_md_path)).count != $0.count } ?? true
            try require(inspection.indexCoverage == .verified && observed.health.actualMode == mode && !duplicates &&
                        (try itemType(index.appendingPathComponent(competingMode.dataFileName))) == nil,
                        at: index, indexUnread)
            let rows = observed.rows!
            indexRemains = !rows.isEmpty
            if let row = rows.first(where: { $0.skill_md_path == bodyPath }) {
                let data = index.appendingPathComponent(mode.dataFileName)
                try require(mayWithdraw && present && !sourceMissing && (try rowBelongs(to: skill, host: host, at: target)),
                            at: data, "目标行指向缺失或无法归属的投影。请恢复可核实的目标后重查。")
                let installed = try SkillMarkdown(at: target.appendingPathComponent("SKILL.md"))
                let generatedRow = SkillIndexRow(name: installed.name ?? skill.directorySlug, description: installed.description, skill_md_path: bodyPath)
                try require(try SkillIndexArtifact.encode([row], as: mode) == SkillIndexArtifact.encode([generatedRow], as: mode),
                            at: data, "目标行与上次生成的投影描述不一致。请保留并核对该行。")
                let remaining = rows.filter { $0.skill_md_path != bodyPath }
                let othersByPath = Dictionary(grouping: others) { root.appendingPathComponent($0.directorySlug + "/SKILL.md").path }
                let allRowsVerified = try remaining.allSatisfy { row in
                    guard let skills = othersByPath[row.skill_md_path], skills.count == 1, let consumer = skills.first else { return false }
                    let projection = URL(fileURLWithPath: row.skill_md_path).deletingLastPathComponent()
                    _ = try watchPath(projection.path, in: &basis, followingLinks: false)
                    try watch(Watch(path: projection.appendingPathComponent(ManagedOwnershipMarker.fileName).path), in: &basis)
                    try watch(Watch(path: row.skill_md_path), in: &basis)
                    return try rowBelongs(to: consumer, host: host, at: projection)
                }
                try require(allRowsVerified && (!remaining.isEmpty || others.isEmpty), at: data,
                            "无法保留全部其他按需消费者的原行。请核实旧表和逐条投影。")
                try verifyIndexForWithdrawal(index, mode: mode, rows: rows, host: host, bundle: bundle)
                let entry = inspection.entries.first { $0.kind == .indexRow(bodyPath) }!
                let change: Step.Change = remaining.isEmpty ? .remove :
                    .indexData(file: data, replacement: try SkillIndexArtifact.encode(remaining, as: mode))
                indexRemains = !remaining.isEmpty
                rowStep = Step(entry: entry, watch: indexWatch, change: change)
            } else {
                items.append(.absent(index.appendingPathComponent(mode.dataFileName).path + " → " + bodyPath))
            }
        } else {
            items.append(.absent(index.path))
        }

        if let profile = HostProfiles.all.first(where: { $0.host == host }),
           let rule = DiscoveryRuleImpact(profile: profile, home: home) {
            try checkDirectoryPath(rule.file.deletingLastPathComponent())
            try checkOutsideCheckouts(rule.file)
            _ = try watchPath(rule.file.path, in: &basis, followingLinks: false)
            let ruleEntry = inspection.entries.first { $0.kind == .ruleSegment }
            if !indexRemains && others.isEmpty {
                do {
                    if let segment = try DiscoveryRule.inspect(rule) {
                        try require(!sourceMissing && mayWithdraw && segment.authority == .verified(.reefward), at: rule.file,
                                    "受管指引仍在，或该段无法核实。请核对个人规则后重查。")
                        let replacement = try DiscoveryRule.withdrawnContents(rule)
                        steps.append(Step(entry: ruleEntry!, watch: Watch(path: rule.file.path), change: .rule(rule, replacement: replacement)))
                    } else {
                        items.append(.absent(rule.file.path))
                    }
                } catch {
                    throw WithdrawalProblem(path: rule.file.path, recovery: "无法撤回个人规则。请核对完整段、原文件和目录权限。\(error.localizedDescription)")
                }
            } else if let ruleEntry, !ruleEntry.isExpectedPath {
                items.append(.retain(ruleEntry, reason: "保留仍有消费者的个人规则。"))
            }
        }
        if let rowStep { steps.append(rowStep) }
        if present {
            guard let entry = relatedProjection else { throw changed(target.path) }
            steps.append(Step(entry: entry, watch: targetWatch, change: .remove))
        }
        items += steps.map { .withdraw($0.entry) }
        return (items, steps)
    }

    private func verifyIndexForWithdrawal(_ index: URL, mode: SkillIndexMode, rows: [SkillIndexRow], host: AgentHost, bundle: Bundle) throws {
        let marker = Self.marker(host: host, skill: nil)
        let entry = index.appendingPathComponent("SKILL.md")
        let dataFile = index.appendingPathComponent(mode.dataFileName)
        var filenames = Set([ManagedOwnershipMarker.fileName, entry.lastPathComponent, dataFile.lastPathComponent])
        if mode == .cliTop5 { filenames.insert("search") }
        let canonicalData = try SkillIndexArtifact.encode(rows, as: mode)
        guard try Set(fm.contentsOfDirectory(atPath: index.path)) == filenames,
              try readMarker(at: index) == marker,
              try SkillIndexArtifact.matchingBody(of: indexEntry(at: index), for: mode) != nil,
              try Data(contentsOf: dataFile) == canonicalData,
              try mode != .cliTop5 || inspectSearchLink(at: index, bundle: bundle) == nil else {
            throw WithdrawalProblem(path: index.path, recovery: "索引含改动、额外成员或无法核实的链接。请保留原表并核对后重查。")
        }
    }

    mutating func withdraw(_ plan: WithdrawalPlan) -> WithdrawalReport {
        var completed: [AgentHost: [WithdrawalReport.Outcome]] = [:]
        var failedStep: [AgentHost: EntryImpact] = [:]
        var stop: WithdrawalProblem?
        if var basis = plan.diskBasis, basis.home == home.path,
           !plan.hosts.values.joined().contains(where: { if case .blocked = $0 { true } else { false } }) {
            for (host, steps) in basis.steps.sorted(by: { $0.key < $1.key }) {
                for step in steps {
                    do {
                        try verify(basis)
                        try perform(step, basis: &basis)
                        completed[host, default: []].append(.withdrawn(step.entry))
                    } catch {
                        stop = (error as? WithdrawalProblem) ?? WithdrawalProblem(path: step.watch.path, recovery: error.localizedDescription)
                        completed[host, default: []].append(.failed(path: stop!.path, recovery: stop!.recovery))
                        failedStep[host] = step.entry
                        break
                    }
                }
                if stop != nil { break }
            }
            if stop == nil {
                do {
                    try verify(basis)
                } catch {
                    stop = (error as? WithdrawalProblem) ?? WithdrawalProblem(path: home.path, recovery: error.localizedDescription)
                    completed[plan.hosts.keys.sorted().first ?? .codex, default: []].append(.failed(path: stop!.path, recovery: stop!.recovery))
                }
            }
        } else if !plan.hosts.values.joined().contains(where: { if case .blocked = $0 { true } else { false } }) {
            completed[plan.hosts.keys.sorted().first ?? .codex] = [
                .failed(path: home.path, recovery: "缺少本次计划的磁盘依据。请重查后确认。")
            ]
        }
        for (host, items) in plan.hosts {
            var withdrawn = completed[host, default: []].compactMap { outcome -> EntryImpact? in
                if case .withdrawn(let entry) = outcome { return entry }
                return nil
            }
            for item in items {
                let outcome: WithdrawalReport.Outcome
                switch item {
                case .withdraw(let entry):
                    if let i = withdrawn.firstIndex(of: entry) { withdrawn.remove(at: i); continue }
                    if failedStep[host] == entry { continue }
                    outcome = .notExecuted(item)
                case .retain(let entry, let reason): outcome = .retained(entry, reason: reason)
                case .absent(let path): outcome = .absent(path)
                case .blocked(let path, let recovery): outcome = .failed(path: path, recovery: recovery)
                }
                completed[host, default: []].append(outcome)
            }
        }
        return WithdrawalReport(hosts: completed)
    }

    private mutating func perform(_ step: Step, basis: inout WithdrawalBasis) throws {
        let url = URL(fileURLWithPath: step.watch.path)
        let previous = basis.expected[step.watch]!
        var untouched = previous
        switch step.change {
        case .remove:
            try remove(url)
            untouched = [:]
        case .indexData(let file, let replacement):
            try replacement.write(to: file, options: .atomic)
            guard try Data(contentsOf: file) == replacement else { throw changed(file.path) }
            untouched.removeValue(forKey: file.path)
        case .rule(let rule, let replacement):
            _ = try DiscoveryRule.reconcile(rule, wantsRule: false)
            let readback = try itemType(rule.file) == nil ? nil : Data(contentsOf: rule.file)
            guard readback == replacement else { throw changed(rule.file.path) }
            untouched = [:]
        }
        let after = try snapshot(step.watch)
        switch step.change {
        case .remove:
            guard after.isEmpty else { throw changed(url.path) }
        case .indexData(let file, _):
            guard after.filter({ $0.key != file.path }) == untouched else { throw changed(url.path) }
        case .rule:
            break
        }
        for key in basis.expected.keys where key.path == step.watch.path || key.path.hasPrefix(step.watch.path + "/") {
            basis.expected[key] = after.filter { path, _ in
                if path == key.path { return true }
                switch key.depth {
                case .entry: return false
                case .members: return (path as NSString).deletingLastPathComponent == key.path
                case .tree: return path.hasPrefix(key.path + "/")
                }
            }
        }
    }

    private func changed(_ path: String) -> WithdrawalProblem {
        WithdrawalProblem(path: path, recovery: "实物或相关消费者在核对后发生变化。请重查当前差异。")
    }

    private func verify(_ basis: WithdrawalBasis) throws {
        for (watch, expected) in basis.expected.sorted(by: { $0.key.path < $1.key.path }) {
            do {
                guard try snapshot(watch) == expected else { throw changed(watch.path) }
            } catch {
                throw WithdrawalProblem(path: watch.path, recovery: error.localizedDescription)
            }
        }
    }

    private func snapshot(_ watch: Watch) throws -> [String: Stamp] {
        var metadata = stat()
        guard lstat(watch.path, &metadata) == 0 else {
            if errno == ENOENT { return [:] }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let stamp = Stamp(metadata)
        var result = [watch.path: stamp]
        if watch.depth != .entry, stamp.isDirectory {
            for name in try fm.contentsOfDirectory(atPath: watch.path) {
                let child = (watch.path as NSString).appendingPathComponent(name)
                let info = try snapshot(Watch(path: child, depth: watch.depth == .tree ? .tree : .entry))
                result.merge(info) { first, _ in first }
            }
        }
        return result
    }

    private func watch(_ watch: Watch, in basis: inout WithdrawalBasis) throws {
        if basis.expected[watch] == nil { basis.expected[watch] = try snapshot(watch) }
    }

    @discardableResult
    private func watchPath(_ path: String, in basis: inout WithdrawalBasis, followingLinks: Bool) throws -> Set<String> {
        var links = 0
        var references: Set<String> = [path]
        var pending = URL(fileURLWithPath: path).pathComponents.dropFirst()
        var prefix = "/"
        while let part = pending.popFirst() {
            if part == "." { continue }
            if part == ".." {
                prefix = (prefix as NSString).deletingLastPathComponent
                continue
            }
            prefix = (prefix as NSString).appendingPathComponent(part)
            let key = Watch(path: prefix)
            try watch(key, in: &basis)
            references.insert(prefix)
            if followingLinks, basis.expected[key]?[prefix]?.isLink == true {
                if fm.fileExists(atPath: prefix), Discovery.resolveCanonical(prefix) == prefix { continue }
                links += 1
                guard links <= MAXSYMLINKS else { throw changed(prefix) }
                let destination = try fm.destinationOfSymbolicLink(atPath: prefix)
                let absolute = destination.hasPrefix("/")
                let destinationParts = destination.split(separator: "/").map(String.init)
                pending = (Array(destinationParts) + pending)[...]
                prefix = absolute ? "/" : (prefix as NSString).deletingLastPathComponent
            }
        }
        return references
    }
}
