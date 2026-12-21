import Foundation

struct EntryInventory: Sendable {
    struct IndexedEntry: Sendable {
        let index: Int
        let entry: EntryImpact
    }

    let outcome: ScanOutcome
    let entries: [EntryImpact]
    let issues: [ScanIssue]
    let originals: [Original]
    let conflicts: [HostProjectionConflict]
    let entryIssuesByHost: [AgentHost: ScanIssue]
    let indexes: [AgentHost: IndexInspection]
    let sharedConfigIssues: [LegacyResidueReport.SharedConfigIssue]
    let ordinaryProjectDiscoveries: [String: [Original.DiscoveryPath]]
    let discoveredLinks: [String: String]
    let discoveredMarkers: [String: ManagedOwnershipMarker]
    let originalsByIdentity: [SkillIdentity: [Original]]
    let installationsByIdentity: [SkillIdentity: [IndexedEntry]]
    let unattributedInstallationsByTarget: [String: [IndexedEntry]]
    let indexRowsByTarget: [String: [IndexedEntry]]
    let indexRowsByIdentity: [SkillIdentity: [IndexedEntry]]
    let unattributedIndexRowsByCanonicalTarget: [String: [IndexedEntry]]
    let ruleSegments: [EntryImpact]
    private let parsedSkillPaths: Set<String>

    var unidentifiedGaps: [EntryImpact] {
        entries.filter { $0.isInstallation && $0.identity == nil && $0.canonicalTarget == nil && $0.registrations.isEmpty }
    }

    static func relatedRules(
        in scopedEntries: [EntryImpact], indexRows: [EntryImpact], indexedHosts: Set<AgentHost> = []
    ) -> [EntryImpact] {
        guard !scopedEntries.isEmpty, !indexRows.isEmpty || !indexedHosts.isEmpty else { return [] }
        return scopedEntries.filter { entry in
            guard entry.kind == .ruleSegment else { return false }
            let consumers = Set(entry.pathEvidence.map(\.location))
            return entry.involvedHosts.contains { host in
                indexedHosts.contains(host) || indexRows.contains { row in
                    guard case .indexRow(let target) = row.kind else { return false }
                    return consumers.contains(target) && row.hostImpacts.contains { $0.host == host }
                }
            }
        }
    }

    func relatedRules(
        inWorkspace workspace: String?, indexRows: [EntryImpact], indexedHosts: Set<AgentHost> = []
    ) -> [EntryImpact] {
        guard !ruleSegments.isEmpty, !indexRows.isEmpty || !indexedHosts.isEmpty else { return [] }
        let scopedRuleSegments = if let workspace {
            ruleSegments.filter { $0.isInWorkspace(workspace) }
        } else {
            ruleSegments
        }
        return Self.relatedRules(in: scopedRuleSegments, indexRows: indexRows, indexedHosts: indexedHosts)
    }

    func indexMembership(for host: AgentHost, entries: [EntryImpact]) -> SurfaceReport.IndexMembership {
        guard let index = indexes[host] else {
            return .unknown(reason: "尚未检查此宿主的索引。", recovery: "请重新检查调用面。")
        }
        switch index.coverage {
        case .notGenerated:
            return .notGenerated
        case .unknown(let issue, let path):
            if issue.blockedParent != nil || issue == .unmanagedTarget {
                return .unknown(reason: issue.localizedDescription, recovery: issue.recoverySuggestion, path: path)
            }
            return .unknown(reason: issue.localizedDescription,
                            recovery: "请在「技能索引」核对此宿主，再返回此处重查。", path: path)
        case .verified:
            guard let mode = index.actualMode else {
                return .unknown(reason: "未核实磁盘上的索引模式。", recovery: "请在「技能索引」核对实际模式后重查。")
            }
            let paths = entries.compactMap { entry -> String? in
                guard case .indexRow(let path) = entry.kind,
                      entry.hostImpacts.contains(where: { $0.host == host }) else { return nil }
                return path
            }
            return paths.isEmpty ? .notIncluded(mode) : .included(mode, paths: Set(paths).sorted())
        }
    }

    init(
        outcome: ScanOutcome, entries: [EntryImpact], issues: [ScanIssue],
        originals: [Original] = [], conflicts: [HostProjectionConflict] = [],
        entryIssuesByHost: [AgentHost: ScanIssue] = [:], indexes: [AgentHost: IndexInspection] = [:],
        sharedConfigIssues: [LegacyResidueReport.SharedConfigIssue] = [], parsedSkillPaths: Set<String> = [],
        ordinaryProjectDiscoveries: [String: [Original.DiscoveryPath]] = [:],
        discoveredLinks: [String: String] = [:], discoveredMarkers: [String: ManagedOwnershipMarker] = [:]
    ) {
        self.outcome = outcome
        self.entries = entries
        self.issues = issues
        self.originals = originals
        self.conflicts = conflicts
        self.entryIssuesByHost = entryIssuesByHost
        self.indexes = indexes
        self.sharedConfigIssues = sharedConfigIssues
        self.parsedSkillPaths = parsedSkillPaths
        self.ordinaryProjectDiscoveries = ordinaryProjectDiscoveries
        self.discoveredLinks = discoveredLinks
        self.discoveredMarkers = discoveredMarkers
        self.originalsByIdentity = Dictionary(grouping: originals, by: \.identity)
        var installationsByIdentity: [SkillIdentity: [IndexedEntry]] = [:]
        var unattributedInstallationsByTarget: [String: [IndexedEntry]] = [:]
        var indexRowsByTarget: [String: [IndexedEntry]] = [:]
        var indexRowsByIdentity: [SkillIdentity: [IndexedEntry]] = [:]
        var unattributedIndexRowsByCanonicalTarget: [String: [IndexedEntry]] = [:]
        var ruleSegments: [EntryImpact] = []
        for (index, entry) in entries.enumerated() {
            let indexed = IndexedEntry(index: index, entry: entry)
            switch entry.kind {
            case .installation:
                var identities: Set<SkillIdentity> = []
                if let identity = entry.identity {
                    identities.insert(identity)
                }
                for registration in entry.registrations {
                    identities.insert(registration.identity)
                }
                for identity in identities {
                    installationsByIdentity[identity, default: []].append(indexed)
                }
                if entry.identity == nil, let target = entry.canonicalTarget {
                    unattributedInstallationsByTarget[target, default: []].append(indexed)
                }
            case .indexRow(let target):
                indexRowsByTarget[target, default: []].append(indexed)
                if let identity = entry.identity {
                    indexRowsByIdentity[identity, default: []].append(indexed)
                } else if let canonicalTarget = entry.canonicalTarget {
                    unattributedIndexRowsByCanonicalTarget[canonicalTarget, default: []].append(indexed)
                }
            case .ruleSegment:
                ruleSegments.append(entry)
            case .legacyHint:
                break
            }
        }
        self.installationsByIdentity = installationsByIdentity
        self.unattributedInstallationsByTarget = unattributedInstallationsByTarget
        self.indexRowsByTarget = indexRowsByTarget
        self.indexRowsByIdentity = indexRowsByIdentity
        self.unattributedIndexRowsByCanonicalTarget = unattributedIndexRowsByCanonicalTarget
        self.ruleSegments = ruleSegments
    }

    func blockedParent(of path: String) -> String? {
        conflicts.lazy.compactMap { $0.targetPath == path ? $0.reason.blockedParent : nil }.first
    }

    func parsedInstallationTarget(for entry: EntryImpact) -> String? {
        guard entry.isInstallation, let target = entry.canonicalTarget, parsedSkillPaths.contains(target) else { return nil }
        return target
    }
}

extension EntryInventory {
    struct Original: Equatable, Sendable {
        struct DiscoveryPath: Equatable, Sendable {
            let path: String
            let workspace: String?
        }

        let identity: SkillIdentity
        let checkout: String
        let path: String
        let discoveries: [DiscoveryPath]
        let isAvailable: Bool
        let isRegistered: Bool

        var discoveredPaths: [String] { Set(discoveries.map(\.path)).sorted() }

        func inWorkspace(_ workspace: String) -> Original {
            Original(identity: identity, checkout: checkout, path: path,
                     discoveries: discoveries.filter { $0.workspace == nil || $0.workspace == workspace },
                     isAvailable: isAvailable, isRegistered: isRegistered)
        }

        var recovery: String? {
            isAvailable ? nil : "请核对登记检出、来源键与原件路径后重查。"
        }
    }

    struct IndexInspection: Sendable {
        let actualMode: SkillIndexMode?
        let coverage: ProjectionInspection.IndexCoverage
    }

    static func assemble(
        scan: ScanResult, contents: SkillDirectoryContents, homeDirectory: URL,
        desired: [DesiredManagedSkill], projections: [AgentHost: ProjectionInspection],
        legacy: LegacyResidueReport, entryIssuesByHost: [AgentHost: ScanIssue], rejectedProjects: [ScanIssue]
    ) -> EntryInventory {
        let discoveries = scan.entryPaths.flatMap { path in
            discoveryGroups(for: path, homeDirectory: homeDirectory)
        }
        let pathsByTarget = Dictionary(grouping: discoveries.compactMap { discovery in
            discovery.path.canonicalTarget.map {
                ($0, Original.DiscoveryPath(path: discovery.path.asFoundPath, workspace: discovery.workspace))
            }
        }, by: \.0)
        let registered = Dictionary(grouping: desired, by: \.upstreamSkillCanonicalPath)
        let available = contents.sources.flatMap { source in
            source.checkoutSkillInventories.flatMap { checkout in
                checkout.skillIdentities.map { identity in
                    let directory = (checkout.checkoutCanonicalPath as NSString)
                        .appendingPathComponent(identity.repositoryRelativePath)
                    let registration = registered[directory, default: []].first { $0.identity == identity }
                    return Original(
                        identity: identity, checkout: checkout.checkoutCanonicalPath, path: directory,
                        discoveries: pathsByTarget[directory, default: []].map(\.1),
                        isAvailable: registration.map { $0.actualSourceKey == identity.sourceKey } ?? true,
                        isRegistered: registration != nil
                    )
                }
            }
        }
        let unavailable = desired.compactMap { skill -> Original? in
            guard !available.contains(where: {
                $0.identity == skill.identity && $0.checkout == skill.upstreamCheckoutCanonicalPath
            }) else { return nil }
            return Original(
                identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath, path: skill.upstreamSkillCanonicalPath,
                discoveries: [], isAvailable: false, isRegistered: true
            )
        }
        let originals = available + unavailable
        let directoryInstallations = contents.sources.flatMap(\.skills).flatMap { skill in
            skill.installations.map { (installation: $0, identity: skill.id) }
        }
        let installationsByTarget = Dictionary(grouping: directoryInstallations, by: \.installation.canonicalPath)
        let originalsByPath = Dictionary(grouping: available, by: \.path)
        let skillsByPath = Dictionary(scan.skills.map { ($0.canonicalPath, $0) }, uniquingKeysWith: { first, _ in first })
        let issues = scan.issues + scan.entryPathIssues
        let issuesByPath = Dictionary(grouping: issues, by: \.path)
        var ordinaryProjectDiscoveries: [String: [Original.DiscoveryPath]] = [:]
        let discovered = discoveries.compactMap { path, workspace, impacts, rootEvidence -> EntryImpact? in
            let scope: HostSkillScope = path.origin == .personalSkillRoot ? .personal : .project
            let skill = path.canonicalTarget.flatMap { skillsByPath[$0] }
            guard !impacts.isEmpty else {
                if path.origin == .projectScanRoot, let skill {
                    ordinaryProjectDiscoveries[skill.canonicalPath, default: []].append(
                        Original.DiscoveryPath(path: path.asFoundPath, workspace: workspace)
                    )
                }
                return nil
            }
            let target = skill?.canonicalPath
            let original = target.flatMap { originalsByPath[$0]?.first }
            let installation = target.flatMap { installationsByTarget[$0]?.first }
            let type: ProjectionType = if path.linkTarget != nil { .symlink }
                else if skill?.managedMarker != nil { .managed }
                else if original != nil { .repositorySelf }
                else { .copy }
            let markerPath = (path.asFoundPath as NSString).appendingPathComponent(ManagedOwnershipMarker.fileName)
            let problems = issuesByPath[path.asFoundPath, default: []] + issuesByPath[markerPath, default: []]
            let linkEvidence = path.linkTarget.map {
                [EntryEvidence(location: path.asFoundPath, detail: "软链接目标：\($0)")]
            } ?? []
            var pathEvidence = [rootEvidence] + linkEvidence
            if skill == nil, let directory = path.canonicalTarget {
                pathEvidence.append(EntryEvidence(location: directory, detail: "本轮扫描解析出的目录。"))
            }
            pathEvidence += problems.map { EntryEvidence(location: $0.path, detail: $0.reason) }
            return EntryImpact(
                kind: .installation(type), asFoundPath: path.asFoundPath, canonicalTarget: target,
                scope: scope, projectRoot: workspace, identity: original?.identity ?? installation?.identity,
                checkout: original?.checkout ?? installation.flatMap { _ in skill?.managedMarker?.upstreamCheckoutCanonicalPath },
                hostImpacts: impacts, pathEvidence: pathEvidence,
                recovery: problems.first?.reason ?? (type == .symlink && impacts.count > 1
                    ? "请核对共享路径的实际目标和全部消费者。" : nil)
            )
        }
        let inspections = AgentHost.allCases.compactMap { projections[$0] }
        return EntryInventory(
            outcome: scan.outcome == .complete && (!rejectedProjects.isEmpty || !scan.entryPathIssues.isEmpty) ? .partial : scan.outcome,
            entries: merge(discovered + inspections.flatMap(\.entries) + legacyEntries(legacy)),
            issues: issues + rejectedProjects, originals: originals, conflicts: inspections.flatMap(\.conflicts),
            entryIssuesByHost: entryIssuesByHost,
            indexes: projections.mapValues { IndexInspection(actualMode: $0.health.actualMode, coverage: $0.indexCoverage) },
            sharedConfigIssues: legacy.sharedConfigIssues,
            parsedSkillPaths: Set(skillsByPath.keys), ordinaryProjectDiscoveries: ordinaryProjectDiscoveries,
            discoveredLinks: Dictionary(scan.entryPaths.compactMap { entry in
                entry.linkTarget.map { (entry.asFoundPath, $0) }
            }, uniquingKeysWith: { first, _ in first }),
            discoveredMarkers: skillsByPath.compactMapValues(\.managedMarker)
        )
    }

    private static func discoveryGroups(for path: DiscoveredEntryPath, homeDirectory: URL) -> [
        (path: DiscoveredEntryPath, workspace: String?, impacts: [HostImpact], rootEvidence: EntryEvidence)
    ] {
        let rootEvidence = EntryEvidence(location: path.scanRoot, detail: "本轮扫描命中的根。")
        var impactsByWorkspace: [String?: [HostImpact]] = [:]
        for profile in HostProfiles.all {
            let routes: [(workspace: String?, reach: HostReach)] = if path.origin == .personalSkillRoot {
                profile.entryImpact(at: path.asFoundPath, scope: .personal, homeDirectory: homeDirectory).map { (nil, $0) }
            } else {
                profile.projectEntryImpacts(at: path.asFoundPath).map { ($0.workspace, $0.reach) }
            }
            for (workspace, reach) in routes {
                let evidence = switch reach {
                case .confirmed: rootEvidence
                case .candidate(let runtime, let version):
                    EntryEvidence(location: path.asFoundPath, detail: "#66：\(runtime) \(version) 的版本候选。")
                }
                impactsByWorkspace[workspace, default: []].append(HostImpact(
                    host: profile.host, reach: reach, reachEvidence: [evidence], authority: .unknown("缺少此入口的分发依据。"),
                    authorityEvidence: []
                ))
            }
        }
        if impactsByWorkspace.isEmpty { return [(path, path.projectRoot, [], rootEvidence)] }
        return impactsByWorkspace.sorted { ($0.key ?? "") < ($1.key ?? "") }.map { workspace, impacts in
            (path, workspace, impacts, rootEvidence)
        }
    }

    private struct EntryKey: Hashable {
        let path: String
        let scope: HostSkillScope
        let projectRoot: String?
        let indexTarget: String?
        let category: Int

        init(_ entry: EntryImpact) {
            path = entry.asFoundPath
            scope = entry.scope
            projectRoot = entry.projectRoot
            switch entry.kind {
            case .installation: category = 0; indexTarget = nil
            case .indexRow(let path): category = 1; indexTarget = path
            case .ruleSegment: category = 2; indexTarget = nil
            case .legacyHint: category = 3; indexTarget = nil
            }
        }
    }

    private static func merge(_ entries: [EntryImpact]) -> [EntryImpact] {
        var indices: [EntryKey: Int] = [:]
        var merged: [EntryImpact] = []
        for entry in entries {
            let key = EntryKey(entry)
            guard let index = indices[key] else {
                indices[key] = merged.count
                merged.append(entry)
                continue
            }
            let existing = merged[index]
            let existingMatchesRegistration = existing.registrations.contains {
                $0.identity == existing.identity && $0.checkout == existing.checkout
            }
            let incomingMatchesRegistration = entry.registrations.contains {
                $0.identity == entry.identity && $0.checkout == entry.checkout
            }
            var hosts = existing.hostImpacts
            for impact in entry.hostImpacts {
                if let slot = hosts.firstIndex(where: { $0.id == impact.id }) {
                    let previous = hosts[slot]
                    hosts[slot] = HostImpact(
                        host: impact.host, reach: impact.reach,
                        reachEvidence: unique(previous.reachEvidence + impact.reachEvidence),
                        authority: existingMatchesRegistration && !incomingMatchesRegistration ? previous.authority : impact.authority,
                        authorityEvidence: unique(previous.authorityEvidence + impact.authorityEvidence)
                    )
                } else {
                    hosts.append(impact)
                }
            }
            merged[index] = EntryImpact(
                kind: entry.kind, asFoundPath: entry.asFoundPath,
                canonicalTarget: entry.canonicalTarget ?? existing.canonicalTarget,
                scope: entry.scope, projectRoot: entry.projectRoot,
                identity: entry.identity ?? existing.identity, checkout: entry.checkout ?? existing.checkout,
                hostImpacts: hosts, pathEvidence: unique(existing.pathEvidence + entry.pathEvidence),
                recovery: entry.recovery ?? existing.recovery,
                registrations: existing.registrations + entry.registrations.filter { !existing.registrations.contains($0) },
                expectedHosts: existing.expectedHosts.union(entry.expectedHosts)
            )
        }
        return merged
    }

    private static func unique(_ evidence: [EntryEvidence]) -> [EntryEvidence] {
        var result: [EntryEvidence] = []
        for item in evidence where !result.contains(item) { result.append(item) }
        return result
    }

    private static func legacyEntries(_ legacy: LegacyResidueReport) -> [EntryImpact] {
        var entries = legacy.sharedConfigHints.map { hint in
            legacyEntry(path: hint.path, host: hint.host, authority: .unknown("配置或备份仅提供宿主级线索。"),
                        evidence: [], recovery: hint.manualCleanupSteps)
        }
        if let path = legacy.unrecognizedPiExtensionPath {
            entries.append(legacyEntry(
                path: path, host: .pi, authority: .unknown("未核实旧版 Pi 扩展的标记。"),
                evidence: [], recovery: "请核对扩展来源与当前路由。"
            ))
        }
        entries += legacy.verifiedPiArtifacts.map { artifact in
            legacyEntry(
                path: artifact.path, host: .pi,
                authority: .verified(artifact.owner == .reefward ? .reefward : .external("Pagugu")),
                evidence: [EntryEvidence(location: artifact.markerPath, detail: "已核实 Pi 独占扩展版本标记及其专属路径。")],
                recovery: "请核对旧版 Pi 扩展及其配置是否仍参与分发。"
            )
        }
        return entries
    }

    private static func legacyEntry(
        path: String, host: AgentHost, authority: Authority, evidence: [EntryEvidence], recovery: String
    ) -> EntryImpact {
        let clue = EntryEvidence(location: path, detail: "旧配置线索。")
        return EntryImpact(
            kind: .legacyHint, asFoundPath: path, canonicalTarget: nil, scope: .personal, projectRoot: nil,
            identity: nil, checkout: nil, hostImpacts: [
                HostImpact(host: host, reach: .confirmed, reachEvidence: [clue], authority: authority, authorityEvidence: evidence)
            ], pathEvidence: [clue], recovery: recovery
        )
    }
}

extension EntryImpact {
    var isInstallation: Bool {
        if case .installation = kind { return true }
        return false
    }

    var unattributedInstallationReview: String? {
        guard isInstallation, canonicalTarget != nil, recovery == nil,
              hostImpacts.contains(where: { if case .unknown = $0.authority { true } else { false } }) else { return nil }
        if kind == .installation(.copy), scope == .project {
            return "请保留副本，回到该项目核对来源和原件。"
        }
        return "请保留此入口，按实际去向核对原件。"
    }

    func isInWorkspace(_ workspace: String) -> Bool { scope == .personal || projectRoot == workspace }
}
