import Foundation

struct ProjectionEntriesInspection: Sendable {
    let byHost: [AgentHost: ProjectionInspection]
    let issues: [AgentHost: ScanIssue]
}

struct CheckoutBasisRequest: Sendable {
    let skill: SelectedSkill
    let registeredLocalDirectory: DiskDirectoryIdentity?
}

struct MagpieTakeoverStateSnapshot: Sendable {
    let inventory: MagpieDetectedInventory
    let journal: TakeoverBatchJournal?
}

struct TakeoverPathProbe: Sendable {
    let canonicalPath: String
    let canonicalRepoRoot: String?
    let localDirectory: DiskDirectoryIdentity?
}

actor DiscoveryIOCoordinator {
    private let projectionReconciler: any ProjectionReconciling
    private let legacyResidue: any LegacyResidueHandling
    private let personalRoots: [String]
    private let homeDirectory: URL
    private let contentFingerprint: @Sendable (String, String?) -> String?

    init(
        projectionReconciler: any ProjectionReconciling,
        legacyResidue: any LegacyResidueHandling,
        personalRoots: [String],
        homeDirectory: URL,
        contentFingerprint: @escaping @Sendable (String, String?) -> String? = {
            Discovery.contentFingerprint(ofSkillAtCanonicalPath: $0, checkoutBoundary: $1)
        }
    ) {
        self.projectionReconciler = projectionReconciler
        self.legacyResidue = legacyResidue
        self.personalRoots = personalRoots
        self.homeDirectory = homeDirectory
        self.contentFingerprint = contentFingerprint
    }

    func inspectCheckoutBases(
        requests: [CheckoutBasisRequest],
        checkoutFactsByPath: [String: CheckoutGitFacts],
        stagedIdentity: DiskDirectoryIdentity?,
        maxConcurrency: Int = 8
    ) async throws -> [SkillIdentity: InstallPreview.CheckoutBasis] {
        guard !requests.isEmpty else { return [:] }
        try Task.checkCancellation()

        let fingerprint = contentFingerprint
        let concurrencyLimit = max(1, min(maxConcurrency, requests.count))

        let results = await withTaskGroup(
            of: (Int, Result<InstallPreview.CheckoutBasis, SourceInstallationError>?).self,
            returning: [Int: Result<InstallPreview.CheckoutBasis, SourceInstallationError>].self
        ) { group in
            var results: [Int: Result<InstallPreview.CheckoutBasis, SourceInstallationError>] = [:]
            results.reserveCapacity(requests.count)
            var nextIndex = 0
            var earliestFailureIndex: Int?

            while nextIndex < concurrencyLimit, !Task.isCancelled {
                let index = nextIndex
                let request = requests[index]
                let facts = request.skill.localDirectory == nil ? checkoutFactsByPath[request.skill.checkoutPath] : nil
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return (index, nil) }
                    let outcome = Self.evaluateCheckoutBasis(
                        request: request,
                        facts: facts,
                        stagedIdentity: stagedIdentity,
                        contentFingerprint: fingerprint
                    )
                    return (index, outcome)
                }
            }

            while let (index, outcome) = await group.next() {
                if let outcome {
                    results[index] = outcome
                    if case .failure = outcome {
                        earliestFailureIndex = min(earliestFailureIndex ?? index, index)
                    }
                }
                if !Task.isCancelled, nextIndex < requests.count,
                   earliestFailureIndex.map({ nextIndex <= $0 }) ?? true {
                    let indexToRun = nextIndex
                    let request = requests[indexToRun]
                    let facts = request.skill.localDirectory == nil ? checkoutFactsByPath[request.skill.checkoutPath] : nil
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (indexToRun, nil) }
                        let outcome = Self.evaluateCheckoutBasis(
                            request: request,
                            facts: facts,
                            stagedIdentity: stagedIdentity,
                            contentFingerprint: fingerprint
                        )
                        return (indexToRun, outcome)
                    }
                }
            }

            return results
        }

        try Task.checkCancellation()

        var bases: [SkillIdentity: InstallPreview.CheckoutBasis] = [:]
        bases.reserveCapacity(requests.count)
        for index in requests.indices {
            guard let outcome = results[index] else {
                throw CancellationError()
            }
            switch outcome {
            case .success(let basis):
                bases[requests[index].skill.id] = basis
            case .failure(let error):
                throw error
            }
        }
        return bases
    }

    private nonisolated static func evaluateCheckoutBasis(
        request: CheckoutBasisRequest,
        facts: CheckoutGitFacts?,
        stagedIdentity: DiskDirectoryIdentity?,
        contentFingerprint: @Sendable (String, String?) -> String?
    ) -> Result<InstallPreview.CheckoutBasis, SourceInstallationError> {
        let skill = request.skill
        let path = skill.originalPath
        guard Discovery.resolveCanonical(path) == path,
              let directory = DiskDirectoryIdentity(skill.checkoutPath) else {
            return .failure(.sourceChanged(path))
        }
        if let local = skill.localDirectory {
            let registered = request.registeredLocalDirectory
            guard directory == local, registered == nil || registered == local,
                  Discovery.resolveCanonical(path + "/SKILL.md") == path + "/SKILL.md",
                  Discovery.skillMarkdown(atCanonicalPath: path) != nil else {
                return .failure(.sourceChanged(path))
            }
        } else {
            guard let facts,
                  facts.checkoutPath == skill.checkoutPath,
                  facts.inspectionFailure == nil,
                  facts.head?.sha == skill.revision,
                  facts.originRemoteURL.flatMap(SkillSourceKey.normalize(remoteURL:)) == skill.id.sourceKey else {
                return .failure(.sourceChanged(path))
            }
            guard !facts.dirty.isDirty else {
                return .failure(.dirty(skill.checkoutPath))
            }
        }
        guard let contents = contentFingerprint(path, skill.checkoutPath) else {
            return .failure(.scanIncomplete(path))
        }
        if let stagedIdentity, stagedIdentity != directory {
            return .failure(.sourceChanged(skill.checkoutPath))
        }
        return .success(InstallPreview.CheckoutBasis(directory: directory, contents: contents))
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
        case .syncIndexes(let hosts):
            return try projectionReconciler.reconcile(
                desiredSkills: desiredSkills,
                indexModes: indexModes,
                homeDirectory: homeDirectory,
                scope: .syncIndexes(hosts)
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

    func detectMagpieTakeoverState(
        installedHosts: [AgentHost],
        engine: MagpieOneClickTakeoverEngine
    ) -> MagpieTakeoverStateSnapshot {
        let inventory = MagpieOneClickTakeoverEngine.detect(
            homeDirectory: homeDirectory,
            installedHosts: installedHosts
        )
        let journal = engine.loadJournal()
        return MagpieTakeoverStateSnapshot(inventory: inventory, journal: journal)
    }

    func loadMagpieTakeoverJournal(
        engine: MagpieOneClickTakeoverEngine
    ) -> TakeoverBatchJournal? {
        engine.loadJournal()
    }

    func probeTakeoverPath(_ effectivePath: String) -> TakeoverPathProbe {
        let canonical = Discovery.resolveCanonical(effectivePath)
        let canonicalRepoRoot = Discovery.enclosingWorkTreeRoot(of: canonical).map {
            Discovery.resolveCanonical($0)
        }
        let localDirectory = DiskDirectoryIdentity(canonical)
        return TakeoverPathProbe(
            canonicalPath: canonical,
            canonicalRepoRoot: canonicalRepoRoot,
            localDirectory: localDirectory
        )
    }

    func stageTakeoverProjection(
        _ skill: DesiredManagedSkill,
        hosts: [AgentHost],
        indexModes: [AgentHost: SkillIndexMode]
    ) throws {
        var impacts: [InstallationImpact] = []
        var targets: Set<ProjectionTarget> = []
        for host in hosts {
            let mode = indexModes[host] ?? .catalog
            let impact = try projectionReconciler.previewInstallation(
                skill,
                host: host,
                mode: mode,
                preserves: [],
                maintainsRule: skill.levelsByHost[host] == .indexed,
                homeDirectory: homeDirectory
            )
            impacts.append(impact)
            targets.insert(impact.target)
        }
        let report = try projectionReconciler.reconcile(
            desiredSkills: [skill],
            indexModes: indexModes,
            homeDirectory: homeDirectory,
            scope: .authorized(targets, purpose: .stageProjection(impacts))
        )
        if let first = report.conflicts.first(where: { hosts.contains($0.host) }) {
            throw first
        }
    }

    func removeTakeoverProjectionDirectories(skillName: String, hosts: [AgentHost]) {
        let fm = FileManager.default
        let disk = ProjectionDisk(home: homeDirectory)
        for host in hosts {
            guard let hostRoot = disk.roots[host] else { continue }
            let projectionDir = hostRoot.appendingPathComponent(skillName, isDirectory: true)
            let markerPath = projectionDir.appendingPathComponent(ManagedOwnershipMarker.fileName).path
            if fm.fileExists(atPath: markerPath) {
                try? fm.removeItem(at: projectionDir)
            }
        }
    }
}
