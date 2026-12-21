import Foundation

struct ProjectionEntriesInspection: Sendable {
    let byHost: [AgentHost: ProjectionInspection]
    let issues: [AgentHost: ScanIssue]
}

actor DiscoveryIOCoordinator {
    private let projectionReconciler: any ProjectionReconciling
    private let legacyResidue: any LegacyResidueHandling
    private let personalRoots: [String]
    private let homeDirectory: URL

    init(
        projectionReconciler: any ProjectionReconciling,
        legacyResidue: any LegacyResidueHandling,
        personalRoots: [String],
        homeDirectory: URL
    ) {
        self.projectionReconciler = projectionReconciler
        self.legacyResidue = legacyResidue
        self.personalRoots = personalRoots
        self.homeDirectory = homeDirectory
    }

    func scanAll(
        projectRoots: [String],
        discoverMarkerCheckouts: Bool,
        selectedSkillRoots: [String: String],
        desired: [DesiredManagedSkill]
    ) -> ScanResult {
        Discovery.scanAll(
            personalRoots: personalRoots,
            projectRoots: projectRoots,
            discoverMarkerCheckouts: discoverMarkerCheckouts,
            selectedSkillRoots: selectedSkillRoots
        ).includingManagedUpstreams(desired)
    }

    func reconcile(
        desiredSkills: [DesiredManagedSkill],
        indexModes: [AgentHost: SkillIndexMode],
        refresh: AppModel.ProjectionRefresh
    ) throws -> ReconciliationReport {
        switch refresh {
        case .reconcile:
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory
            )
        case .update(let targets):
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory,
                scope: .authorized(targets, purpose: .refreshExisting)
            )
        case .index(let host):
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory,
                scope: .host(host)
            )
        case .batch(let impacts):
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory,
                scope: .authorized(Set(impacts.map(\.target)), purpose: .change(impacts))
            )
        case .installation(let impact):
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory,
                scope: .authorized([impact.target], purpose: .install(impact))
            )
        }
    }

    func inspectIndexes(
        _ modes: [AgentHost: SkillIndexMode],
        desired: [DesiredManagedSkill]
    ) -> [AgentHost: SkillIndexHealth] {
        var health: [AgentHost: SkillIndexHealth] = [:]
        for host in AgentHost.allCases {
            let mode = modes[host, default: .catalog]
            do {
                health[host] = try projectionReconciler.inspectIndex(
                    for: host,
                    requested: mode,
                    expectsIndex: desired.contains { $0.levelsByHost[host] == .indexed },
                    homeDirectory: homeDirectory
                )
            } catch {
                health[host] = SkillIndexHealth(
                    requestedMode: mode,
                    state: .unavailable(.inspectionFailed(error.localizedDescription))
                )
            }
        }
        return health
    }

    func inspectEntries(
        for host: AgentHost,
        desired: [DesiredManagedSkill],
        requested: SkillIndexMode
    ) throws -> ProjectionInspection {
        try projectionReconciler.inspectEntries(
            for: host,
            desired: desired,
            requested: requested,
            homeDirectory: homeDirectory
        )
    }

    func inspectProjectionEntries(
        _ modes: [AgentHost: SkillIndexMode],
        desired: [DesiredManagedSkill]
    ) -> ProjectionEntriesInspection {
        var inspections: [AgentHost: ProjectionInspection] = [:]
        var issues: [AgentHost: ScanIssue] = [:]
        for profile in HostProfiles.all {
            let host = profile.host
            let mode = modes[host, default: .catalog]
            do {
                inspections[host] = try projectionReconciler.inspectEntries(
                    for: host,
                    desired: desired,
                    requested: mode,
                    homeDirectory: homeDirectory
                )
            } catch {
                let issue = SkillIndexIssue.inspectionFailed(error.localizedDescription)
                let root = profile.verificationStatus.managedTargetRootRelativePath.map {
                    homeDirectory.appendingPathComponent($0)
                }
                let indexPath = root?.appendingPathComponent(ManagedOwnershipMarker.skillIndexDirectoryName).path
                issues[host] = ScanIssue(
                    path: root?.path ?? homeDirectory.path,
                    reason: "\(host.displayName)：\(issue.localizedDescription) \(issue.recoverySuggestion)"
                )
                inspections[host] = ProjectionInspection(
                    health: SkillIndexHealth(requestedMode: mode, state: .unavailable(issue)),
                    indexCoverage: .unknown(issue, path: indexPath),
                    entries: [],
                    conflicts: []
                )
            }
        }
        return ProjectionEntriesInspection(byHost: inspections, issues: issues)
    }

    func inspectLegacyResidue() -> LegacyResidueReport {
        legacyResidue.inspect(homeDirectory: homeDirectory)
    }

    func uninstallLegacyPiArtifacts() throws -> LegacyResidueReport {
        try legacyResidue.uninstallLegacyPiArtifacts(homeDirectory: homeDirectory)
    }
}
