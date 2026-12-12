import Foundation

struct EntryInventory: Sendable {
    let outcome: ScanOutcome
    let entries: [EntryImpact]
    let issues: [ScanIssue]
    let originals: [Original]
    let conflicts: [HostProjectionConflict]
    let entryIssuesByHost: [AgentHost: ScanIssue]
    let indexes: [AgentHost: IndexInspection]
    let discoveredLinks: [String: String]
    let discoveredMarkers: [String: ManagedOwnershipMarker]

    var unidentifiedGaps: [EntryImpact] {
        entries.filter { $0.isInstallation && $0.identity == nil && $0.canonicalTarget == nil && $0.registrations.isEmpty }
    }

    init(
        outcome: ScanOutcome, entries: [EntryImpact], issues: [ScanIssue],
        originals: [Original] = [], conflicts: [HostProjectionConflict] = [],
        entryIssuesByHost: [AgentHost: ScanIssue] = [:], indexes: [AgentHost: IndexInspection] = [:],
        discoveredLinks: [String: String] = [:], discoveredMarkers: [String: ManagedOwnershipMarker] = [:]
    ) {
        self.outcome = outcome
        self.entries = entries
        self.issues = issues
        self.originals = originals
        self.conflicts = conflicts
        self.entryIssuesByHost = entryIssuesByHost
        self.indexes = indexes
        self.discoveredLinks = discoveredLinks
        self.discoveredMarkers = discoveredMarkers
    }
}

struct LibraryFilter: Sendable {
    enum Source: Sendable {
        case source(SkillSourceKey)
        case unattributed
    }

    enum Status: Sendable {
        case sourceOnly
        case installed
        case unclaimed
        case exposure(ExposureLevel)
        case residueOrConflict
        case insufficientEvidence
    }

    let query: String
    let source: Source?
    let host: AgentHost?
    let status: Status?
    let workspace: String?

    init(query: String = "", source: Source? = nil, host: AgentHost? = nil, status: Status? = nil, workspace: String? = nil) {
        self.query = query
        self.source = source
        self.host = host
        self.status = status
        self.workspace = workspace
    }
}

struct SurfaceScope: Equatable, Sendable {
    let host: AgentHost
    let version: String?
    let workspace: String
    let mode: SkillIndexMode?
}

struct EvidenceRef: Equatable, Sendable {
    enum Proof: Equatable, Sendable {
        case firstRequestInjected, firstRequestIndexedListExposed, firstRequestExcludedWithControl
        case indexResourceRead, indexCompleteMiss, indexExcludedWithControl
        case nativeResourceRead, nativeRejected, nativeDifferentResourceRead
    }

    let sessionAlias: String
    let observedAt: Date
    let location: String
    let matchedTarget: String?
    let basis: String
    let proof: Proof?
    let validUntil: Date?

    init(
        sessionAlias: String, observedAt: Date, location: String, matchedTarget: String?, basis: String,
        proof: Proof? = nil, validUntil: Date? = nil
    ) {
        self.sessionAlias = sessionAlias
        self.observedAt = observedAt
        self.location = location
        self.matchedTarget = matchedTarget
        self.basis = basis
        self.proof = proof
        self.validUntil = validUntil
    }
}

enum Observation: Equatable, Sendable {
    case yes(EvidenceRef)
    case no(EvidenceRef)
    case unknown(String)
}

struct SurfaceObservation: Sendable {
    enum Target: Equatable, Sendable {
        case node(SkillDirectoryNode)
        case path(String)
    }

    enum Dimension: Hashable, CaseIterable, Sendable {
        case firstRequest
        case indexDiscovery
        case nativeCall
    }

    let target: Target
    let scope: SurfaceScope
    let level: ExposureLevel?
    let dimension: Dimension
    let result: Observation
}

struct SurfaceReport: Sendable {
    struct NameConflict: Sendable {
        let name: String
        let diagnostic: CollisionDiagnostic
        let paths: [String]
    }

    enum IndexMembership: Equatable, Sendable {
        case included(SkillIndexMode, paths: [String])
        case notIncluded(SkillIndexMode)
        case unknown(reason: String, recovery: String)
    }

    enum InstallationStatus: Equatable, Sendable {
        case present, notFound, unknown
    }

    let claim: ExposureLevel?
    let impacts: [EntryImpact]
    let originals: [EntryInventory.Original]
    let nameConflicts: [NameConflict]
    let installation: InstallationStatus
    let indexMembership: IndexMembership
    let nativeCommand: String
    let expected: Set<SurfaceObservation.Dimension>?
    let deviations: Set<SurfaceObservation.Dimension>
    let firstRequest: Observation
    let indexDiscovery: Observation
    let nativeCall: Observation
}

extension SkillReadModel {
    var invocationWorkspaces: [String] {
        Set(projectScanRoots.filter(\.passesGuardrails).map(\.canonicalPath) + entryInventory.entries.compactMap(\.projectRoot)).sorted()
    }

    func matches(_ filter: LibraryFilter) -> [SkillDirectoryNode] {
        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var nodes = directoryNodes(collapsedSources: []).filter {
            switch $0 {
            case .skill, .unattributedInstallation: true
            case .source, .invalidMapping: false
            }
        }
        let known = Set(nodes)
        nodes += managedSkills.map { SkillDirectoryNode.skill($0.id) }.filter { !known.contains($0) }
        return nodes.filter { node in
            let identity = node.skillIdentity
            switch filter.source {
            case .source(let key) where identity?.sourceKey != key: return false
            case .unattributed where identity != nil: return false
            default: break
            }
            let originals = originals(for: node)
            let claims = identity.map(visibilityClaims(for:)) ?? []
            let entries = relatedEntries(for: node, workspace: filter.workspace, claims: claims)
            if !query.isEmpty {
                let name: String? = switch node {
                case .skill(let id): skillEntry(for: id)?.displayName ?? managedSkill(for: id)?.displayName
                case .unattributedInstallation(let id): unattributedItem(for: id)?.displayName
                case .source, .invalidMapping: nil
                }
                let directories = originals.map(\.path) + entries.filter(\.isInstallation).compactMap(\.canonicalTarget)
                let texts = [name, description(for: node)].compactMap { $0 } + directories.compactMap { descriptionsByPath[$0] }
                guard texts.contains(where: { $0.localizedStandardContains(query) }) else { return false }
            }
            let hosts = Set(claims.map(\.host) + entries.flatMap(\.hostImpacts).map(\.host))
            if let host = filter.host, !hosts.contains(host) { return false }
            guard let status = filter.status else { return true }
            if case .sourceOnly = status {
                return entryInventory.outcome == .complete && entryInventory.entryIssuesByHost.isEmpty &&
                    originals.contains(where: \.isAvailable) &&
                    !hosts.contains { isInstalled(for: $0, in: entries, node: node) }
            }
            if filter.host == nil && hosts.isEmpty {
                if case .insufficientEvidence = status {
                    return entryInventory.outcome != .complete || originals.contains { !$0.isAvailable }
                }
            }
            return (filter.host.map { [$0] } ?? Array(hosts)).contains { host in
                let claim = claims.first { $0.host == host }?.exposureLevel
                let impacts = entries.flatMap(\.hostImpacts).filter { $0.host == host }
                switch status {
                case .sourceOnly: return false
                case .installed: return isInstalled(for: host, in: entries, node: node)
                case .unclaimed: return claim == nil
                case .exposure(let level): return claim == level
                case .residueOrConflict:
                    return retainedEntryHosts(in: entries, claims: claims).contains(host) ||
                        ((claim == .manualOnly || claim == .disabled) &&
                            !nameConflicts(for: node, host: host, workspace: filter.workspace).isEmpty) ||
                        (claim == .disabled && (isInstalled(for: host, in: entries, node: node) || entries.contains {
                        if case .indexRow = $0.kind { return $0.hostImpacts.contains { $0.host == host } }
                        return false
                    })) || impacts.contains { if case .conflict = $0.authority { true } else { false } } ||
                        entryInventory.conflicts.contains {
                            $0.skillIdentity == identity && $0.host == host && $0.reason != .projectionMissing
                        }
                case .insufficientEvidence:
                    return entryInventory.outcome != .complete || entryInventory.entryIssuesByHost[host] != nil ||
                        originals.contains { !$0.isAvailable } ||
                        (claim == .indexed && entryInventory.indexes[host]?.coverage != .verified) || impacts.contains {
                            if case .unknown = $0.authority { true } else { $0.reach != .confirmed }
                        }
                }
            }
        }
    }

    func retainedEntryHosts(for identity: SkillIdentity) -> Set<AgentHost> {
        let claims = visibilityClaims(for: identity)
        return retainedEntryHosts(in: relatedEntries(for: .skill(identity), workspace: nil, claims: claims), claims: claims)
    }

    private func retainedEntryHosts(in entries: [EntryImpact], claims: [VisibilityClaim]) -> Set<AgentHost> {
        guard claims.contains(where: { $0.exposureLevel == .manualOnly || $0.exposureLevel == .disabled }) else { return [] }
        return Set(entries.filter { entry in
            entry.isInstallation && entry.canonicalTarget != nil && entry.identity != nil && entry.registrations.isEmpty
        }.flatMap(\.hostImpacts).filter { $0.reach == .confirmed }.map(\.host))
    }

    func surface(
        for node: SkillDirectoryNode, in scope: SurfaceScope, observations: [SurfaceObservation]
    ) -> SurfaceReport {
        let claims = node.skillIdentity.map(visibilityClaims(for:)) ?? []
        let claim = claims.first { $0.host == scope.host }?.exposureLevel
        let entries = relatedEntries(for: node, workspace: scope.workspace, claims: claims)
        let originals = originals(for: node).map { $0.inWorkspace(scope.workspace) }
        let hostEntries = entries.filter { entry in
            isActualEntry(entry, for: node) && entry.isInstallation && hasInstallation(entry, for: scope.host)
        }
        let originalPaths = Set(originals.filter(\.isAvailable).map(\.path))
        let routes = Dictionary(hostEntries.flatMap { entry -> [(String, String)] in
            guard let target = entry.canonicalTarget else { return [] }
            return [(entry.asFoundPath, target), (target, target)]
        }, uniquingKeysWith: { first, _ in first })
        let names = Set(routes.values.compactMap { verifiedNamesByPath[$0] })
        let profile = HostProfiles.all.first { $0.host == scope.host }!
        let command = profile.nativeCommand(name: names.count == 1 ? names.first ?? "" : "")
        let membership = indexMembership(for: scope.host, entries: entries)
        let results = observationsForSurface(
            observations, node: node, scope: scope, claim: claim,
            paths: originalPaths.union(routes.keys), routes: routes, membership: membership,
            originalCount: max(originalPaths.count, unattributedItemPaths(for: node).count)
        )
        let expected: Set<SurfaceObservation.Dimension>? = switch claim {
        case .direct: [.firstRequest, .nativeCall]
        case .indexed: [.indexDiscovery, .nativeCall]
        case .manualOnly: [.nativeCall]
        case .disabled: []
        case nil: nil
        }
        let deviations = expected.map { dimensions in
            Set(results.compactMap { dimension, result -> SurfaceObservation.Dimension? in
                switch result {
                case .yes where !dimensions.contains(dimension), .no where dimensions.contains(dimension): dimension
                default: nil
                }
            })
        } ?? []
        let installation: SurfaceReport.InstallationStatus = if !hostEntries.isEmpty {
            .present
        } else if entryInventory.outcome == .complete && entryInventory.entryIssuesByHost[scope.host] == nil {
            .notFound
        } else {
            .unknown
        }
        return SurfaceReport(
            claim: claim, impacts: entries, originals: originals,
            nameConflicts: nameConflicts(for: node, host: scope.host, workspace: scope.workspace),
            installation: installation,
            indexMembership: membership, nativeCommand: command,
            expected: expected, deviations: deviations, firstRequest: results[.firstRequest]!, indexDiscovery: results[.indexDiscovery]!,
            nativeCall: results[.nativeCall]!
        )
    }

    private func originals(for node: SkillDirectoryNode) -> [EntryInventory.Original] {
        entryInventory.originals.filter { $0.identity == node.skillIdentity }
    }

    private func unattributedItemPaths(for node: SkillDirectoryNode) -> Set<String> {
        guard case .unattributedInstallation(let id) = node, let item = unattributedItem(for: id) else { return [] }
        return Set([item.canonicalPath] + item.installations.map(\.canonicalPath))
    }

    private func relatedEntries(
        for node: SkillDirectoryNode, workspace: String?, claims: [VisibilityClaim]
    ) -> [EntryImpact] {
        let identity = node.skillIdentity
        let scoped = entryInventory.entries.filter { entry in
            workspace.map { entry.isInWorkspace($0) } ?? true
        }
        let associated = scoped.filter { isActualEntry($0, for: node) }
        let installationBodies = Set(associated.filter(\.isInstallation).map { Self.bodyPath($0.asFoundPath) })
        let indexedHosts = Set(claims.filter { $0.exposureLevel == .indexed }.map(\.host))
        return scoped.filter { entry in
            switch entry.kind {
            case .installation: return associated.contains(entry) || entry.registrations.contains { $0.identity == identity }
            case .indexRow(let target): return associated.contains(entry) || installationBodies.contains(target)
            case .ruleSegment:
                return entry.hostImpacts.contains { indexedHosts.contains($0.host) } ||
                    entry.pathEvidence.contains { installationBodies.contains($0.location) }
            case .legacyHint: return false
            }
        }
    }

    private func isActualEntry(_ entry: EntryImpact, for node: SkillDirectoryNode) -> Bool {
        if let identity = node.skillIdentity { return entry.identity == identity }
        return entry.identity == nil && entry.canonicalTarget.map(unattributedItemPaths(for: node).contains) == true
    }

    private func isInstalled(for host: AgentHost, in entries: [EntryImpact], node: SkillDirectoryNode) -> Bool {
        entries.contains { $0.isInstallation && isActualEntry($0, for: node) && hasInstallation($0, for: host) }
    }

    private func hasInstallation(_ entry: EntryImpact, for host: AgentHost) -> Bool {
        entry.canonicalTarget != nil && entry.hostImpacts.contains { $0.host == host && $0.reach == .confirmed }
    }

    private func nameConflicts(for node: SkillDirectoryNode, host: AgentHost, workspace: String?) -> [SurfaceReport.NameConflict] {
        let routes = entryInventory.entries.compactMap { entry -> (id: String, target: String, entry: EntryImpact)? in
            guard entry.isInstallation, let target = entry.canonicalTarget, hasInstallation(entry, for: host),
                  workspace.map(entry.isInWorkspace) ?? true else { return nil }
            let id = if let checkout = entry.checkout, let identity = entry.identity {
                (checkout as NSString).appendingPathComponent(identity.repositoryRelativePath)
            } else { target }
            return (id, target, entry)
        }
        let ownTargets = Set(routes.filter { isActualEntry($0.entry, for: node) }.map(\.id))
        guard !ownTargets.isEmpty else { return [] }
        let candidates = Dictionary(grouping: routes, by: \.id).map { id, matches in
            NameCollisionCandidate(id: id, frontmatterName: matches.compactMap { verifiedNamesByPath[$0.target] }.first,
                                   installationDirectoryName: (id as NSString).lastPathComponent,
                                   locations: Set(matches.map { HostSkillLocation(host: host, scope: $0.entry.scope) }))
        }
        return NameCollisionEngine.groups(from: candidates).compactMap { group in
            guard group.memberIDs.contains(where: ownTargets.contains), let diagnostic = group.diagnostics.first else { return nil }
            return SurfaceReport.NameConflict(name: group.normalizedName, diagnostic: diagnostic,
                                              paths: Set(routes.filter { group.memberIDs.contains($0.id) }
                                                .map(\.entry.asFoundPath)).sorted())
        }
    }

    private func indexMembership(for host: AgentHost, entries: [EntryImpact]) -> SurfaceReport.IndexMembership {
        guard let index = entryInventory.indexes[host] else {
            return .unknown(reason: "尚未检查此宿主的索引。", recovery: "请重新检查调用面。")
        }
        switch index.coverage {
        case .unknown(let issue):
            return .unknown(reason: issue.localizedDescription, recovery: issue.recoverySuggestion)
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

    private static func bodyPath(_ directory: String) -> String {
        (directory as NSString).appendingPathComponent("SKILL.md")
    }
}

private extension SkillDirectoryNode {
    var skillIdentity: SkillIdentity? {
        if case .skill(let identity) = self { return identity }
        return nil
    }
}

private extension SkillReadModel {
    func observationsForSurface(
        _ observations: [SurfaceObservation], node: SkillDirectoryNode, scope: SurfaceScope,
        claim: ExposureLevel?, paths: Set<String>, routes: [String: String],
        membership: SurfaceReport.IndexMembership, originalCount: Int
    ) -> [SurfaceObservation.Dimension: Observation] {
        let dimensions = SurfaceObservation.Dimension.allCases
        guard let version = scope.version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let mode = scope.mode else {
            return Dictionary(uniqueKeysWithValues: dimensions.map { ($0, .unknown("请核实宿主版本与索引模式后复核。")) })
        }
        if let actual = entryInventory.indexes[scope.host]?.actualMode, actual != mode {
            return Dictionary(uniqueKeysWithValues: dimensions.map { ($0, .unknown("观测模式与当前磁盘索引模式不同。")) })
        }

        let now = Date()
        let matching = observations.filter { observation in
            guard observation.scope == scope, observation.level == claim else { return false }
            switch observation.target {
            case .node(let target): return target == node
            case .path(let path): return paths.contains(Self.observationDirectory(path))
            }
        }
        var results: [SurfaceObservation.Dimension: Observation] = [:]
        var usedSessions: [String: Set<SurfaceObservation.Dimension>] = [:]
        for dimension in dimensions {
            var reason = "缺少当前宿主、版本、工作区、模式和档位的新会话证据。"
            var verified: [(positive: Bool, reference: EvidenceRef)] = []
            for observation in matching where observation.dimension == dimension {
                let positive: Bool
                let reference: EvidenceRef
                switch observation.result {
                case .yes(let evidence): positive = true; reference = evidence
                case .no(let evidence): positive = false; reference = evidence
                case .unknown(let detail): reason = detail; continue
                }
                if let expiry = reference.validUntil, expiry <= now {
                    reason = "该格证据已过期。请在当前范围重开会话复核。"
                    continue
                }
                if case .node = observation.target, originalCount > 1 {
                    reason = "此条目包含多个物理目标。请按确切路径复核。"
                    continue
                }
                guard !reference.sessionAlias.isEmpty, !reference.location.isEmpty, !reference.basis.isEmpty,
                      !paths.isEmpty, Self.proves(
                        observation, positive: positive, reference: reference,
                        paths: paths, routes: routes, canConfirmIndexExclusion: membership == .notIncluded(mode)
                      ) else {
                    reason = "缺少完整对照、确切目标或独有资源的读取证据。"
                    continue
                }
                verified.append((positive, reference))
                usedSessions[reference.sessionAlias, default: []].insert(dimension)
            }
            guard let latest = verified.max(by: { $0.reference.observedAt < $1.reference.observedAt }) else {
                results[dimension] = .unknown(reason)
                continue
            }
            results[dimension] = verified.contains { $0.positive != latest.positive }
                ? .unknown("同范围的观测互相矛盾。请用独立新会话复核。")
                : (latest.positive ? .yes(latest.reference) : .no(latest.reference))
        }
        for dimensions in usedSessions.values where dimensions.count > 1 {
            for dimension in dimensions {
                results[dimension] = .unknown("多个探针引用了同一会话。请分开使用新会话复核。")
            }
        }
        return results
    }

    static func proves(
        _ observation: SurfaceObservation, positive: Bool, reference: EvidenceRef,
        paths: Set<String>, routes: [String: String], canConfirmIndexExclusion: Bool
    ) -> Bool {
        let matched = reference.matchedTarget.map(observationDirectory)
        let targetMatches: Bool
        if case .path(let path) = observation.target {
            let target = observationDirectory(path)
            targetMatches = matched.map { (routes[$0] ?? $0) == (routes[target] ?? target) } == true
        } else {
            targetMatches = matched.map(paths.contains) == true
        }
        switch (observation.dimension, positive, reference.proof) {
        case (.firstRequest, true, .firstRequestInjected), (.firstRequest, true, .firstRequestIndexedListExposed),
             (.indexDiscovery, true, .indexResourceRead), (.nativeCall, true, .nativeResourceRead):
            return targetMatches && matched.map { routes[$0] != nil } == true
        case (.firstRequest, false, .firstRequestExcludedWithControl), (.indexDiscovery, false, .indexCompleteMiss),
             (.nativeCall, false, .nativeRejected):
            return matched == nil || targetMatches
        case (.indexDiscovery, false, .indexExcludedWithControl):
            return canConfirmIndexExclusion && (matched == nil || targetMatches)
        case (.nativeCall, false, .nativeDifferentResourceRead):
            return matched?.hasPrefix("/") == true && !targetMatches
        default:
            return false
        }
    }

    static func observationDirectory(_ path: String) -> String {
        let path = path as NSString
        return path.lastPathComponent == "SKILL.md" ? path.deletingLastPathComponent : path as String
    }
}
