import Foundation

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

struct SurfaceReport: Sendable {
    struct NameConflict: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let name: String
            let diagnostic: CollisionDiagnostic?
        }

        let name: String
        let diagnostic: CollisionDiagnostic?
        let entries: [EntryImpact]

        var id: ID { ID(name: name, diagnostic: diagnostic) }
    }

    enum IndexMembership: Equatable, Sendable {
        case included(SkillIndexMode, paths: [String])
        case notIncluded(SkillIndexMode)
        case notGenerated
        case unknown(reason: String, recovery: String, path: String? = nil)

        func isManualResidue(for claim: ExposureLevel?) -> Bool {
            guard claim == .manualOnly, case .included = self else { return false }
            return true
        }
    }

    enum InstallationStatus: Equatable, Sendable {
        case present, notFound, unknown
    }

    let claim: ExposureLevel?
    let impacts: [EntryImpact]
    var expectedPaths: [EntryImpact] = []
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
    let conflictingEvidence: [SurfaceObservation.Dimension: [SurfaceObservation.QualifiedEvidence]]
}

extension SkillReadModel {
    var invocationWorkspaces: [String] {
        Set(projectScanRoots.filter(\.passesGuardrails).map(\.canonicalPath) + entryInventory.entries.compactMap(\.projectRoot)).sorted()
    }

    private var allInvocationWorkspaces: [String] { [""] + invocationWorkspaces }

    func unattributedEntryPaths(for node: SkillDirectoryNode) -> Set<String> {
        let targets = unattributedItemPaths(for: node)
        guard !targets.isEmpty else { return [] }
        return Set(unattributedEntryRoutes.filter { targets.contains($0.target) }.map(\.path))
    }

    func installationEntryPaths(for node: SkillDirectoryNode) -> Set<String> {
        guard node.skillIdentity != nil else { return [] }
        return Set(entryInventory.entries.filter { $0.isInstallation && isActualEntry($0, for: node) }.map(\.asFoundPath))
    }

    func unattributedNode(at paths: Set<String>) -> SkillDirectoryNode? {
        let targets = Set(unattributedEntryRoutes.filter { paths.contains($0.path) }.map(\.target))
        let matches = unattributedInstallations.filter { item in
            targets.contains(item.canonicalPath) || item.installations.contains { targets.contains($0.canonicalPath) }
        }
        return matches.count == 1 ? .unattributedInstallation(matches[0].id) : nil
    }

    private var unattributedEntryRoutes: [(path: String, target: String)] {
        let ordinary = entryInventory.ordinaryProjectDiscoveries.flatMap { target, discoveries in
            discoveries.map { (path: $0.path, target: target) }
        }
        return ordinary + entryInventory.entries.compactMap { entry in
            guard entry.identity == nil, let target = entryInventory.parsedInstallationTarget(for: entry) else { return nil }
            return (entry.asFoundPath, target)
        }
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
        let conflictsByHost: [AgentHost: [SurfaceReport.NameConflict]]
        if case .residueOrConflict = filter.status {
            let workspaces = filter.workspace.map { [$0] } ?? allInvocationWorkspaces
            conflictsByHost = Dictionary(uniqueKeysWithValues: (filter.host.map { [$0] } ?? AgentHost.allCases).map { host in
                (host, workspaces.flatMap { nameConflicts(for: host, workspace: $0) })
            })
        } else {
            conflictsByHost = [:]
        }
        return nodes.filter { node in
            let identity = node.skillIdentity
            switch filter.source {
            case .source(let key) where identity?.sourceKey != key: return false
            case .unattributed where identity != nil: return false
            default: break
            }
            let originals = originals(for: node, in: filter.workspace)
            let claims = identity.map(visibilityClaims(for:)) ?? []
            let entries = relatedEntries(for: node, workspace: filter.workspace, claims: claims,
                                         originalRoutes: Self.readableOriginalRoutes(originals)).impacts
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
                switch status {
                case .unclaimed: return originals.contains(where: \.isAvailable)
                case .insufficientEvidence: return true
                default: return false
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
                        conflictsByHost[host, default: []].contains { conflict in
                            conflict.entries.contains { isActualEntry($0, for: node) }
                        } ||
                        indexMembership(for: host, entries: entries).isManualResidue(for: claim) ||
                        (claim == .disabled && (isInstalled(for: host, in: entries, node: node) || entries.contains {
                        if case .indexRow = $0.kind { return $0.hostImpacts.contains { $0.host == host } }
                        return false
                    })) || impacts.contains { if case .conflict = $0.authority { true } else { false } } ||
                        entryInventory.conflicts.contains {
                            $0.skillIdentity == identity && $0.host == host && $0.reason != .projectionMissing
                        }
                case .insufficientEvidence: return true
                }
            }
        }
    }

    func retainedEntryHosts(for identity: SkillIdentity) -> Set<AgentHost> {
        let claims = visibilityClaims(for: identity)
        return retainedEntryHosts(in: entryInventory.entries.filter { $0.identity == identity }, claims: claims)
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
        let originals = originals(for: node, in: scope.workspace)
        let originalRoutes = Self.readableOriginalRoutes(originals)
        let related = relatedEntries(for: node, workspace: scope.workspace, claims: claims,
                                     originalRoutes: originalRoutes, indexHost: scope.host)
        let expectedPaths = related.impacts.filter {
            isClearedDisabledProjection($0, claims: claims) || isMissingRegisteredPath($0)
        }
        let entries = related.impacts.filter { !expectedPaths.contains($0) }
        let hostEntries = entries.filter { entry in
            isActualEntry(entry, for: node) && hasInstallation(entry, for: scope.host)
        }
        let originalPaths = Set(originalRoutes.values)
        let originalCount = if node.skillIdentity == nil {
            Set(entries.compactMap(entryInventory.parsedInstallationTarget(for:)) + related.ordinaryTargets).count
        } else {
            originalPaths.count
        }
        let routes = Dictionary(hostEntries.flatMap { entry -> [(String, String)] in
            guard let target = entry.canonicalTarget else { return [] }
            return [(entry.asFoundPath, target), (target, target)]
        }, uniquingKeysWith: { first, _ in first })
        let names = Set(routes.values.compactMap { verifiedNamesByPath[$0] })
        let profile = HostProfiles.all.first { $0.host == scope.host }!
        let command = profile.nativeCommand(name: names.count == 1 ? names.first ?? "" : "")
        let membership = indexMembership(for: scope.host, entries: entries)
        var indexRoutes = routes
        for original in originalPaths { indexRoutes[original] = original }
        if case .included = membership {
            for (path, target) in related.indexRoutes {
                indexRoutes[path] = target
                indexRoutes[target] = target
            }
        }
        let results = observationsForSurface(
            observations, node: node, scope: scope, claim: claim,
            paths: originalPaths.union(routes.keys), routes: routes, indexRoutes: indexRoutes, membership: membership,
            originalCount: originalCount
        )
        let expected: Set<SurfaceObservation.Dimension>? = switch claim {
        case .direct: [.firstRequest, .nativeCall]
        case .indexed: [.indexDiscovery, .nativeCall]
        case .manualOnly: [.nativeCall]
        case .disabled: []
        case nil: nil
        }
        let deviations = expected.map { dimensions in
            Set(results.compactMap { dimension, assessment -> SurfaceObservation.Dimension? in
                let expectedPositive = dimensions.contains(dimension)
                return assessment.evidence.contains { $0.positive != expectedPositive } ? dimension : nil
            })
        } ?? []
        let conflictingEvidence = results.compactMapValues { assessment -> [SurfaceObservation.QualifiedEvidence]? in
            guard case .unknown = assessment.result, !assessment.evidence.isEmpty else { return nil }
            return assessment.evidence
        }
        let installation: SurfaceReport.InstallationStatus = if !hostEntries.isEmpty {
            .present
        } else if entryInventory.outcome == .complete && entryInventory.entryIssuesByHost[scope.host] == nil && !expectedPaths.contains(where: {
            entryInventory.blockedParent(of: $0.asFoundPath) != nil && $0.hostImpacts.contains { $0.host == scope.host } }) {
            .notFound
        } else {
            .unknown
        }
        return SurfaceReport(
            claim: claim, impacts: entries, expectedPaths: expectedPaths, originals: originals,
            nameConflicts: nameConflicts(for: node, host: scope.host, workspace: scope.workspace),
            installation: installation,
            indexMembership: membership, nativeCommand: command,
            expected: expected, deviations: deviations, firstRequest: results[.firstRequest]!.result,
            indexDiscovery: results[.indexDiscovery]!.result, nativeCall: results[.nativeCall]!.result,
            conflictingEvidence: conflictingEvidence
        )
    }

    private func originals(for node: SkillDirectoryNode, in workspace: String?) -> [EntryInventory.Original] {
        let originals = entryInventory.originals.filter { $0.identity == node.skillIdentity }
        guard let workspace else { return originals }
        return originals.map { $0.inWorkspace(workspace) }
    }

    private static func readableOriginalRoutes(_ originals: [EntryInventory.Original]) -> [String: String] {
        var routes: [String: String] = [:]
        for original in originals where original.isAvailable && (original.isRegistered || !original.discoveries.isEmpty) {
            routes[original.path] = original.path
            for discovery in original.discoveries {
                routes[discovery.path] = original.path
            }
        }
        return routes
    }

    private func unattributedItemPaths(for node: SkillDirectoryNode) -> Set<String> {
        guard case .unattributedInstallation(let id) = node, let item = unattributedItem(for: id) else { return [] }
        return Set([item.canonicalPath] + item.installations.map(\.canonicalPath))
    }

    private func relatedEntries(
        for node: SkillDirectoryNode, workspace: String?, claims: [VisibilityClaim],
        originalRoutes: [String: String], indexHost: AgentHost? = nil
    ) -> (impacts: [EntryImpact], indexRoutes: [String: String], ordinaryTargets: [String]) {
        let identity = node.skillIdentity
        let scoped = entryInventory.entries.filter { entry in
            workspace.map { entry.isInWorkspace($0) } ?? true
        }
        let installations = scoped.filter { entry in
            entry.isInstallation && (isActualEntry(entry, for: node) || entry.registrations.contains { $0.identity == identity })
        }
        let actualInstallations = installations.filter { isActualEntry($0, for: node) }
        let installationsByBody = Dictionary(grouping: actualInstallations, by: { Self.bodyPath($0.asFoundPath) })
        let originalBodies = Dictionary(uniqueKeysWithValues: originalRoutes.map { (Self.bodyPath($0.key), $0.value) })
        var ordinaryBodies: [String: String] = [:]
        for target in unattributedItemPaths(for: node) {
            for discovery in entryInventory.ordinaryProjectDiscoveries[target, default: []]
            where workspace == nil || discovery.workspace == workspace {
                ordinaryBodies[Self.bodyPath(discovery.path)] = target
                ordinaryBodies[Self.bodyPath(target)] = target
            }
        }
        let unattributedTargets = Dictionary(grouping: actualInstallations.compactMap { installation -> (String, [AgentHost])? in
            guard identity == nil, let target = entryInventory.parsedInstallationTarget(for: installation) else { return nil }
            return (Self.bodyPath(target), installation.hostImpacts.map(\.host))
        }, by: \.0).mapValues { Set($0.flatMap(\.1)) }
        let missingRegistered = installations.filter {
            $0.canonicalTarget == nil && $0.registrations.count == 1 && $0.registrations.first?.identity == identity
        }
        var indexRoutes: [String: String] = [:]
        let rows = scoped.compactMap { entry -> (entry: EntryImpact, target: String)? in
            guard case .indexRow(let target) = entry.kind else { return nil }
            let located = installationsByBody[target, default: []]
            let original = originalBodies[target]
            let ordinary = entry.identity == nil ? ordinaryBodies[target] : nil
            let physicalMatch = entry.identity == nil &&
                entry.hostImpacts.contains { unattributedTargets[target]?.contains($0.host) == true }
            let matches = isActualEntry(entry, for: node) || !located.isEmpty ||
                (entry.identity == nil && original != nil) || ordinary != nil || physicalMatch ||
                missingRegistered.contains { projection in
                    Self.bodyPath(projection.asFoundPath) == target &&
                        projection.hostImpacts.contains { impact in entry.hostImpacts.contains { $0.host == impact.host } }
                }
            guard matches else { return nil }
            if let indexHost, entry.hostImpacts.contains(where: { $0.host == indexHost }) {
                let directory = (target as NSString).deletingLastPathComponent
                let physical = physicalMatch ? directory : nil
                indexRoutes[directory] = located.lazy.compactMap(entryInventory.parsedInstallationTarget(for:)).first
                    ?? original ?? ordinary ?? physical
            }
            return (entry, target)
        }
        let indexedHosts = Set(claims.filter { $0.exposureLevel == .indexed }.map(\.host))
        let rules = scoped.filter { entry in
            guard entry.kind == .ruleSegment else { return false }
            let consumers = Set(entry.pathEvidence.map(\.location))
            return entry.hostImpacts.contains { impact in
                indexedHosts.contains(impact.host) || rows.contains { row in
                    consumers.contains(row.target) && row.entry.hostImpacts.contains { $0.host == impact.host }
                }
            }
        }
        return (installations + rows.map(\.entry) + rules, indexRoutes, Array(ordinaryBodies.values))
    }

    private func isClearedDisabledProjection(_ entry: EntryImpact, claims: [VisibilityClaim]) -> Bool {
        guard case .installation(.managed) = entry.kind, entry.canonicalTarget == nil, entry.recovery == nil,
              !entry.registrations.isEmpty else { return false }
        return entry.hostImpacts.allSatisfy { impact in
            claims.contains { $0.host == impact.host && $0.exposureLevel == .disabled }
        }
    }

    private func isMissingRegisteredPath(_ entry: EntryImpact) -> Bool {
        let reason: HostProjectionConflict.Reason
        switch entry.kind {
        case .installation(.managed) where entry.canonicalTarget == nil && !entry.registrations.isEmpty: reason = .projectionMissing
        case .ruleSegment: reason = .discoveryRuleMissing
        default: return false
        }
        return entryInventory.conflicts.contains { $0.targetPath == entry.asFoundPath && ($0.reason == reason || $0.reason.blockedParent != nil) }
    }

    private func isActualEntry(_ entry: EntryImpact, for node: SkillDirectoryNode) -> Bool {
        if let identity = node.skillIdentity { return entry.identity == identity }
        return entry.identity == nil && entry.canonicalTarget.map(unattributedItemPaths(for: node).contains) == true
    }

    private func isInstalled(for host: AgentHost, in entries: [EntryImpact], node: SkillDirectoryNode) -> Bool {
        entries.contains { isActualEntry($0, for: node) && hasInstallation($0, for: host) }
    }

    private func hasInstallation(_ entry: EntryImpact, for host: AgentHost) -> Bool {
        entryInventory.parsedInstallationTarget(for: entry) != nil &&
            entry.hostImpacts.contains { $0.host == host && $0.reach == .confirmed }
    }

    func claudeNameDiagnostics(for node: SkillDirectoryNode) -> [CollisionDiagnostic] {
        var seen: Set<CollisionDiagnostic> = []
        return allInvocationWorkspaces
            .flatMap { nameConflicts(for: node, host: .claude, workspace: $0).compactMap(\.diagnostic) }
            .filter { seen.insert($0).inserted }
    }

    private func nameConflicts(for node: SkillDirectoryNode, host: AgentHost, workspace: String) -> [SurfaceReport.NameConflict] {
        let conflicts = nameConflicts(for: host, workspace: workspace)
        let relatedNames = Set(conflicts.filter { conflict in
            conflict.entries.contains { isActualEntry($0, for: node) }
        }.map(\.name))
        return conflicts.filter { relatedNames.contains($0.name) }
    }

    private func nameConflicts(for host: AgentHost, workspace: String) -> [SurfaceReport.NameConflict] {
        let routes = entryInventory.entries.compactMap { entry -> (candidate: NameCollisionCandidate, entry: EntryImpact)? in
            guard let target = entryInventory.parsedInstallationTarget(for: entry),
                  entry.hostImpacts.contains(where: { $0.host == host }),
                  entry.isInWorkspace(workspace) else { return nil }
            let candidate = NameCollisionCandidate(
                id: target, frontmatterName: verifiedNamesByPath[target],
                installationDirectoryName: (entry.asFoundPath as NSString).lastPathComponent,
                locations: hasInstallation(entry, for: host) ? [HostSkillLocation(host: host, scope: entry.scope)] : []
            )
            return (candidate, entry)
        }
        return NameCollisionEngine.groups(from: routes.map(\.candidate)).flatMap { group -> [SurfaceReport.NameConflict] in
            let members = routes.filter { $0.candidate.normalizedName == group.normalizedName }
                .sorted { $0.entry.asFoundPath < $1.entry.asFoundPath }
            let diagnostics = group.diagnostics.filter { $0.host == host }
            if diagnostics.isEmpty {
                guard members.contains(where: { $0.candidate.locations.isEmpty }) else { return [] }
                return [.init(name: group.normalizedName, diagnostic: nil, entries: members.map(\.entry))]
            }
            return diagnostics.map { diagnostic in
                let matching = members.filter { member in
                    if let scope = diagnostic.ambiguityScope { return member.entry.scope == scope }
                    if diagnostic.kind == .shadowed {
                        return members.contains {
                            $0.entry.scope != member.entry.scope && $0.candidate.id != member.candidate.id
                        }
                    }
                    return true
                }
                return .init(name: group.normalizedName, diagnostic: diagnostic, entries: matching.map(\.entry))
            }
        }
    }

    private func indexMembership(for host: AgentHost, entries: [EntryImpact]) -> SurfaceReport.IndexMembership {
        guard let index = entryInventory.indexes[host] else {
            return .unknown(reason: "尚未检查此宿主的索引。", recovery: "请重新检查调用面。")
        }
        switch index.coverage {
        case .notGenerated:
            return .notGenerated
        case .unknown(let issue, let path):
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
