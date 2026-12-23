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
        case updateAvailable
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
    var impacts: [EntryImpact]
    var expectedPaths: [EntryImpact] = []
    var selectedGaps: [EntryImpact] = []
    let originals: [EntryInventory.Original]
    let nameConflicts: [NameConflict]
    let installation: InstallationStatus
    let indexMembership: IndexMembership
    var originalPathIndexMembership: IndexMembership?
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
        guard let identity = node.skillIdentity else { return [] }
        return Set((entryInventory.installationsByIdentity[identity] ?? [])
            .filter { $0.entry.identity == identity }
            .map(\.entry.asFoundPath))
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
        if query.isEmpty && filter.source == nil && filter.host == nil && filter.status == nil {
            return skillNodes
        }
        let conflictsByHost: [AgentHost: [SurfaceReport.NameConflict]]
        if case .residueOrConflict = filter.status {
            let workspaces = filter.workspace.map { [$0] } ?? allInvocationWorkspaces
            conflictsByHost = Dictionary(uniqueKeysWithValues: (filter.host.map { [$0] } ?? AgentHost.allCases).map { host in
                (host, workspaces.flatMap { nameConflicts(for: host, workspace: $0) })
            })
        } else {
            conflictsByHost = [:]
        }
        return skillNodes.filter { node in
            let identity = node.skillIdentity
            switch filter.source {
            case .source(let key) where identity?.sourceKey != key: return false
            case .unattributed where identity != nil: return false
            default: break
            }
            if filter.host == nil && filter.status == nil {
                if query.isEmpty { return true }
                if directTextMatches(node, query: query) { return true }
                guard !descriptionsByPath.isEmpty else { return false }
                let originals = originals(for: node, in: filter.workspace)
                if originals.contains(where: { descriptionsByPath[$0.path]?.localizedStandardContains(query) == true }) {
                    return true
                }
                let claims = identity.map(visibilityClaims(for:)) ?? []
                let entries = relatedEntries(for: node, workspace: filter.workspace, claims: claims,
                                             originalRoutes: Self.readableOriginalRoutes(originals)).impacts
                return entries.contains {
                    $0.isInstallation && $0.canonicalTarget.flatMap { descriptionsByPath[$0] }?.localizedStandardContains(query) == true
                }
            }
            let matchedDirectText = !query.isEmpty && directTextMatches(node, query: query)
            if !query.isEmpty && !matchedDirectText && descriptionsByPath.isEmpty {
                return false
            }
            let originals = originals(for: node, in: filter.workspace)
            let claims = identity.map(visibilityClaims(for:)) ?? []
            let entries = relatedEntries(for: node, workspace: filter.workspace, claims: claims,
                                         originalRoutes: Self.readableOriginalRoutes(originals)).impacts
            if !query.isEmpty && !matchedDirectText {
                let matchedDirectoryDescription =
                    originals.contains(where: { descriptionsByPath[$0.path]?.localizedStandardContains(query) == true }) ||
                    entries.contains {
                        $0.isInstallation && $0.canonicalTarget.flatMap { descriptionsByPath[$0] }?.localizedStandardContains(query) == true
                    }
                guard matchedDirectoryDescription else { return false }
            }
            let hosts = Set(claims.map(\.host) + entries.flatMap(\.involvedHosts))
            if let host = filter.host, !hosts.contains(host) { return false }
            guard let status = filter.status else { return true }
            if case .updateAvailable = status {
                guard let sourceKey = identity?.sourceKey else { return false }
                return checkoutCards(for: sourceKey).contains { $0.state == .updateAvailable }
            }
            if case .sourceOnly = status {
                return entryInventory.outcome == .complete && entryInventory.entryIssuesByHost.isEmpty &&
                    originals.contains(where: \.isAvailable) &&
                    hosts.allSatisfy { host in
                        installationStatus(for: host, hasInstallation: isInstalled(for: host, in: entries, node: node),
                                           entries: entries) == .notFound
                    }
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
                case .sourceOnly, .updateAvailable: return false
                case .installed: return isInstalled(for: host, in: entries, node: node)
                case .unclaimed: return claim == nil
                case .exposure(let level): return claim == level
                case .residueOrConflict:
                    return retainedEntryHosts(in: entries, claims: claims).contains(host) ||
                        conflictsByHost[host, default: []].contains { conflict in
                            conflict.entries.contains { isActualEntry($0, for: node) }
                        } ||
                        entryInventory.indexMembership(for: host, entries: entries).isManualResidue(for: claim) ||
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
        let entries = (entryInventory.installationsByIdentity[identity] ?? [])
            .map(\.entry)
            .filter { $0.identity == identity }
        return retainedEntryHosts(in: entries, claims: claims)
    }

    private func directTextMatches(_ node: SkillDirectoryNode, query: String) -> Bool {
        let name: String? = switch node {
        case .skill(let id): skillEntry(for: id)?.displayName ?? managedSkill(for: id)?.displayName
        case .unattributedInstallation(let id): unattributedItem(for: id)?.displayName
        case .source, .invalidMapping: nil
        }
        if let name, name.localizedStandardContains(query) { return true }
        if let description = description(for: node), description.localizedStandardContains(query) { return true }
        return false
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
        let expectedPaths = related.impacts.filter(\.isExpectedPath)
        let entries = related.impacts.filter { !$0.isExpectedPath }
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
        let membership = entryInventory.indexMembership(for: scope.host, entries: entries)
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
        return SurfaceReport(
            claim: claim, impacts: entries, expectedPaths: expectedPaths, originals: originals,
            nameConflicts: nameConflicts(for: node, host: scope.host, workspace: scope.workspace),
            installation: installationStatus(for: scope.host, hasInstallation: !hostEntries.isEmpty, entries: expectedPaths),
            indexMembership: membership, nativeCommand: command,
            expected: expected, deviations: deviations, firstRequest: results[.firstRequest]!.result,
            indexDiscovery: results[.indexDiscovery]!.result, nativeCall: results[.nativeCall]!.result,
            conflictingEvidence: conflictingEvidence
        )
    }

    func surface(for node: SkillDirectoryNode?, selectedPaths: Set<String>, in scope: SurfaceScope) -> SurfaceReport? {
        let report = node.map { surface(for: $0, in: scope, observations: []) }
        let gaps = entryInventory.unidentifiedGaps.filter { selectedPaths.contains($0.asFoundPath) }
        guard !gaps.isEmpty else { return report }
        let scopedGaps = gaps.filter { $0.isInWorkspace(scope.workspace) }
        let bodies = Set(scopedGaps.filter { $0.hostImpacts.contains { $0.host == scope.host } }
            .map { Self.bodyPath($0.asFoundPath) })
        let rows = entryInventory.entries.filter { entry in
            guard case .indexRow(let target) = entry.kind else { return false }
            return bodies.contains(target) && entry.isInWorkspace(scope.workspace) &&
                entry.hostImpacts.contains { $0.host == scope.host }
        }
        let membership = entryInventory.indexMembership(for: scope.host, entries: rows)
        let rules = entryInventory.relatedRules(inWorkspace: scope.workspace, indexRows: rows)
        let expectedRules = rules.filter(\.isExpectedPath)
        let originalImpacts = rows + rules.filter { !$0.isExpectedPath }
        if var report {
            report.selectedGaps = scopedGaps
            if !bodies.isEmpty {
                report.originalPathIndexMembership = membership
                report.impacts += originalImpacts.filter { !report.impacts.contains($0) }
                report.expectedPaths += expectedRules.filter { !report.expectedPaths.contains($0) }
            }
            return report
        }
        let unknown = Observation.unknown("原见路径已成无身份缺口。请修复后重查，再核实会话。")
        return SurfaceReport(
            claim: nil, impacts: originalImpacts, expectedPaths: expectedRules, selectedGaps: scopedGaps,
            originals: [], nameConflicts: [], installation: .unknown,
            indexMembership: membership,
            nativeCommand: HostProfiles.all.first { $0.host == scope.host }!.nativeCommand(name: ""),
            expected: nil, deviations: [], firstRequest: unknown, indexDiscovery: unknown,
            nativeCall: unknown, conflictingEvidence: [:]
        )
    }

    private func originals(for node: SkillDirectoryNode, in workspace: String?) -> [EntryInventory.Original] {
        guard let identity = node.skillIdentity else { return [] }
        let originals = entryInventory.originalsByIdentity[identity] ?? []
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
        guard case .unattributedInstallation(let id) = node else { return [] }
        return unattributedPaths(for: id)
    }

    private func relatedEntries(
        for node: SkillDirectoryNode, workspace: String?, claims: [VisibilityClaim],
        originalRoutes: [String: String], indexHost: AgentHost? = nil
    ) -> (impacts: [EntryImpact], indexRoutes: [String: String], ordinaryTargets: [String]) {
        let identity = node.skillIdentity
        let unattributedPaths = identity == nil ? unattributedItemPaths(for: node) : []
        let installations: [EntryImpact]
        if let identity {
            installations = (entryInventory.installationsByIdentity[identity] ?? [])
                .map(\.entry)
                .filter { entry in workspace.map { entry.isInWorkspace($0) } ?? true }
        } else if unattributedPaths.isEmpty {
            installations = []
        } else if unattributedPaths.count == 1, let onlyPath = unattributedPaths.first {
            installations = (entryInventory.unattributedInstallationsByTarget[onlyPath] ?? [])
                .map(\.entry)
                .filter { entry in workspace.map { entry.isInWorkspace($0) } ?? true }
        } else {
            var matched: [EntryInventory.IndexedEntry] = []
            for target in unattributedPaths {
                if let entries = entryInventory.unattributedInstallationsByTarget[target] {
                    for item in entries where workspace.map({ item.entry.isInWorkspace($0) }) ?? true {
                        matched.append(item)
                    }
                }
            }
            matched.sort { $0.index < $1.index }
            installations = matched.map(\.entry)
        }
        let actualInstallations = installations.filter { isActualEntry($0, for: node) }
        let installationsByBody = Dictionary(grouping: actualInstallations, by: { Self.bodyPath($0.asFoundPath) })
        let originalBodies = Dictionary(uniqueKeysWithValues: originalRoutes.map { (Self.bodyPath($0.key), $0.value) })
        var ordinaryBodies: [String: String] = [:]
        for target in unattributedPaths {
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
        let unresolvedRegistered = installations.filter {
            $0.registrations.count == 1 && $0.registrations.first?.identity == identity &&
                ($0.canonicalTarget == nil ||
                    ($0.identity == nil && entryInventory.parsedInstallationTarget(for: $0) == nil))
        }
        var seenRowIndices: Set<Int> = []
        var candidateRows: [EntryInventory.IndexedEntry] = []
        func appendCandidateRows(_ items: [EntryInventory.IndexedEntry]?) {
            guard let items else { return }
            for item in items {
                guard workspace.map({ item.entry.isInWorkspace($0) }) ?? true else { continue }
                if seenRowIndices.insert(item.index).inserted {
                    candidateRows.append(item)
                }
            }
        }
        if let identity {
            appendCandidateRows(entryInventory.indexRowsByIdentity[identity])
        } else {
            for target in unattributedPaths {
                appendCandidateRows(entryInventory.unattributedIndexRowsByCanonicalTarget[target])
            }
        }
        for target in installationsByBody.keys {
            appendCandidateRows(entryInventory.indexRowsByTarget[target])
        }
        for target in originalBodies.keys {
            appendCandidateRows(entryInventory.indexRowsByTarget[target])
        }
        for target in ordinaryBodies.keys {
            appendCandidateRows(entryInventory.indexRowsByTarget[target])
        }
        for target in unattributedTargets.keys {
            appendCandidateRows(entryInventory.indexRowsByTarget[target])
        }
        for projection in unresolvedRegistered {
            appendCandidateRows(entryInventory.indexRowsByTarget[Self.bodyPath(projection.asFoundPath)])
        }
        if candidateRows.count > 1 {
            candidateRows.sort { $0.index < $1.index }
        }
        var indexRoutes: [String: String] = [:]
        let rows = candidateRows.compactMap { candidate -> EntryImpact? in
            let entry = candidate.entry
            guard case .indexRow(let target) = entry.kind else { return nil }
            let located = installationsByBody[target, default: []]
            let original = originalBodies[target]
            let ordinary = entry.identity == nil ? ordinaryBodies[target] : nil
            let physicalMatch = entry.identity == nil &&
                entry.hostImpacts.contains { unattributedTargets[target]?.contains($0.host) == true }
            let matches = isActualEntry(entry, for: node) || !located.isEmpty ||
                (entry.identity == nil && original != nil) || ordinary != nil || physicalMatch ||
                unresolvedRegistered.contains { projection in
                    guard Self.bodyPath(projection.asFoundPath) == target else { return false }
                    return entry.hostImpacts.contains { rowImpact in
                        if projection.canonicalTarget == nil { return projection.involvedHosts.contains(rowImpact.host) }
                        return entry.identity == nil && projection.hostImpacts.contains { impact in
                            guard impact.host == rowImpact.host, case .unknown = impact.authority else { return false }
                            return true
                        }
                    }
                }
            guard matches else { return nil }
            if let indexHost, entry.hostImpacts.contains(where: { $0.host == indexHost }) {
                let directory = (target as NSString).deletingLastPathComponent
                let physical = physicalMatch ? directory : nil
                indexRoutes[directory] = located.lazy.compactMap(entryInventory.parsedInstallationTarget(for:)).first
                    ?? original ?? ordinary ?? physical
            }
            return entry
        }
        let indexedHosts = Set(claims.filter { $0.exposureLevel == .indexed }.map(\.host))
        let rules = entryInventory.relatedRules(inWorkspace: workspace, indexRows: rows, indexedHosts: indexedHosts)
        return (installations + rows + rules, indexRoutes, Array(ordinaryBodies.values))
    }

    private func installationStatus(for host: AgentHost, hasInstallation: Bool, entries: [EntryImpact]) -> SurfaceReport.InstallationStatus {
        if hasInstallation { return .present }
        guard entryInventory.outcome == .complete, entryInventory.entryIssuesByHost[host] == nil else { return .unknown }
        let blocked = entries.contains {
            $0.expectedHosts.contains(host) && entryInventory.blockedParent(of: $0.asFoundPath) != nil
        }
        return blocked ? .unknown : .notFound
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
