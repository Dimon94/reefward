import Foundation
import os
import XCTest
@testable import Reefward

final class DiscoveryIOCoordinatorTests: XCTestCase {
    private var tmp: URL!
    private let fm = FileManager.default

    override func setUp() {
        super.setUp()
        tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: tmp)
        super.tearDown()
    }

    private func writeSkill(at dir: URL, name: String, extraFiles: Int = 0) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let content = "---\nname: \(name)\ndescription: Test skill \(name)\n---\n"
        try content.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        for index in 0..<extraFiles {
            let payload = String(repeating: "\(name)-\(index)-", count: 512)
            try payload.write(
                to: dir.appendingPathComponent("payload-\(index).txt"),
                atomically: true,
                encoding: .utf8
            )
        }
    }

    private func makeGitWorkTree(at dir: URL) throws {
        try fm.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    }

    private struct ThreadRecordingReconciler: ProjectionReconciling {
        enum UnexpectedOperation: Error { case unsupported }

        struct State: Sendable {
            var reconcileCount = 0
            var inspectIndexCount = 0
            var inspectEntriesCount = 0
            var mainThreadViolations: [String] = []
        }

        let state = OSAllocatedUnfairLock(initialState: State())

        func previewInstallation(
            _ skill: DesiredManagedSkill, host: AgentHost, mode: SkillIndexMode,
            preserves entries: [EntryImpact], maintainsRule: Bool, homeDirectory: URL
        ) throws -> InstallationImpact {
            throw UnexpectedOperation.unsupported
        }

        func previewTakeover(
            entry: SkillDirectoryEntry, existingClaims: [VisibilityClaim], homeDirectory: URL
        ) throws -> TakeoverPreview {
            throw UnexpectedOperation.unsupported
        }

        func executeTakeover(
            preview: TakeoverPreview, desiredSkills: [DesiredManagedSkill],
            indexModes: [AgentHost: SkillIndexMode], homeDirectory: URL
        ) throws -> ReconciliationReport {
            throw UnexpectedOperation.unsupported
        }

        func reconcile(
            desiredSkills: [DesiredManagedSkill],
            indexModes: [AgentHost: SkillIndexMode],
            homeDirectory: URL,
            scope: ProjectionScope
        ) throws -> ReconciliationReport {
            let isMain = Thread.isMainThread
            state.withLock {
                $0.reconcileCount += 1
                if isMain { $0.mainThreadViolations.append("reconcile") }
            }
            return ReconciliationReport(writeOperationsCount: 0, indexedCountByHost: [:], conflicts: [])
        }

        func inspectIndex(
            for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, homeDirectory: URL
        ) throws -> SkillIndexHealth {
            let isMain = Thread.isMainThread
            state.withLock {
                $0.inspectIndexCount += 1
                if isMain { $0.mainThreadViolations.append("inspectIndex(\(host.rawValue))") }
            }
            return SkillIndexHealth(requestedMode: requested, state: .notGenerated)
        }

        func inspectEntries(
            for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, homeDirectory: URL
        ) throws -> ProjectionInspection {
            let isMain = Thread.isMainThread
            state.withLock {
                $0.inspectEntriesCount += 1
                if isMain { $0.mainThreadViolations.append("inspectEntries(\(host.rawValue))") }
            }
            return ProjectionInspection(
                health: SkillIndexHealth(requestedMode: requested, state: .notGenerated),
                indexCoverage: .notGenerated,
                entries: [],
                conflicts: []
            )
        }

        func planWithdrawal(
            in scope: WithdrawalScope, desired: [DesiredManagedSkill],
            modes: [AgentHost: SkillIndexMode], homeDirectory: URL
        ) throws -> WithdrawalPlan {
            throw UnexpectedOperation.unsupported
        }

        func withdraw(_ plan: WithdrawalPlan, homeDirectory: URL) throws -> WithdrawalReport {
            throw UnexpectedOperation.unsupported
        }
    }

    private struct ThreadRecordingLegacyResidue: LegacyResidueHandling {
        struct State: Sendable {
            var inspectCount = 0
            var uninstallCount = 0
            var mainThreadViolations: [String] = []
            var removableArtifacts: [LegacyResidueReport.VerifiedPiArtifact]
        }

        let state: OSAllocatedUnfairLock<State>

        init(removableArtifacts: [LegacyResidueReport.VerifiedPiArtifact] = []) {
            state = OSAllocatedUnfairLock(initialState: State(removableArtifacts: removableArtifacts))
        }

        func inspect(homeDirectory: URL) -> LegacyResidueReport {
            let isMain = Thread.isMainThread
            let artifacts = state.withLock { current -> [LegacyResidueReport.VerifiedPiArtifact] in
                current.inspectCount += 1
                if isMain { current.mainThreadViolations.append("legacyResidue.inspect") }
                return current.removableArtifacts
            }
            return LegacyResidueReport(
                verifiedPiArtifacts: artifacts,
                unrecognizedPiExtensionPath: nil,
                sharedConfigHints: [],
                sharedConfigIssues: []
            )
        }

        func uninstallLegacyPiArtifacts(homeDirectory: URL) throws -> LegacyResidueReport {
            let isMain = Thread.isMainThread
            state.withLock {
                $0.uninstallCount += 1
                if isMain { $0.mainThreadViolations.append("legacyResidue.uninstallLegacyPiArtifacts") }
                $0.removableArtifacts = []
            }
            return LegacyResidueReport(
                verifiedPiArtifacts: [],
                unrecognizedPiExtensionPath: nil,
                sharedConfigHints: [],
                sharedConfigIssues: []
            )
        }
    }

    private struct DelayedLegacyResidue: LegacyResidueHandling {
        let sentinelPath: String
        let delaySeconds: TimeInterval
        let callCount = OSAllocatedUnfairLock(initialState: 0)
        let secondCallStarted: @Sendable () -> Void

        func inspect(homeDirectory: URL) -> LegacyResidueReport {
            let count = callCount.withLock { current -> Int in
                current += 1
                return current
            }
            if count == 1 {
                return LegacyResidueReport(
                    verifiedPiArtifacts: [],
                    unrecognizedPiExtensionPath: nil,
                    sharedConfigHints: [],
                    sharedConfigIssues: []
                )
            }
            secondCallStarted()
            Thread.sleep(forTimeInterval: delaySeconds)
            return LegacyResidueReport(
                verifiedPiArtifacts: [],
                unrecognizedPiExtensionPath: sentinelPath,
                sharedConfigHints: [],
                sharedConfigIssues: []
            )
        }

        func uninstallLegacyPiArtifacts(homeDirectory: URL) throws -> LegacyResidueReport {
            LegacyResidueReport(
                verifiedPiArtifacts: [],
                unrecognizedPiExtensionPath: nil,
                sharedConfigHints: [],
                sharedConfigIssues: []
            )
        }
    }

    private actor StubGitClient: GitInspecting, GitExecuting {
        private let remoteURL = "https://example.com/team/skills.git"

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {}

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {}

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            let sha = "1111111111111111111111111111111111111111"
            return CheckoutGitFacts(
                checkoutPath: checkoutPath,
                gitCommonDirectory: (checkoutPath as NSString).appendingPathComponent(".git"),
                head: .branch(name: "main", sha: sha),
                originRemoteURL: remoteURL,
                upstream: GitUpstream(ref: "refs/remotes/origin/main", remoteName: "origin", remoteURL: remoteURL, sha: sha),
                dirty: .clean,
                relativePosition: scope == .afterSuccessfulCheck ? .upToDate : .unknown,
                worktrees: [GitWorktree(path: checkoutPath, branch: "main")],
                siblingBranchConflict: false,
                inspectionFailure: nil
            )
        }
    }

    private final class MainActorStallMonitor: Sendable {
        private struct State: Sendable {
            var running = false
            var samples = 0
            var maxStallSeconds: Double = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func start() {
            state.withLock {
                $0.running = true
                $0.samples = 0
                $0.maxStallSeconds = 0
            }
            DispatchQueue.global(qos: .userInteractive).async { [state] in
                let clock = ContinuousClock()
                while state.withLock({ $0.running }) {
                    let semaphore = DispatchSemaphore(value: 0)
                    let enqueued = clock.now
                    DispatchQueue.main.async {
                        let elapsed = enqueued.duration(to: clock.now)
                        let seconds = Double(elapsed.components.seconds) +
                            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
                        state.withLock {
                            if $0.running {
                                $0.samples += 1
                                if seconds > $0.maxStallSeconds {
                                    $0.maxStallSeconds = seconds
                                }
                            }
                        }
                        semaphore.signal()
                    }
                    _ = semaphore.wait(timeout: .now() + .seconds(2))
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }
        }

        func stop() -> (samples: Int, maxStallSeconds: Double) {
            state.withLock {
                $0.running = false
                return ($0.samples, $0.maxStallSeconds)
            }
        }
    }

    @MainActor
    func testDiscoveryProjectionAndResidueIODoNotRunOnMainThread() async throws {
        let home = tmp.appendingPathComponent("home")
        let personalRoot = home.appendingPathComponent(".agents/skills")
        let checkout = tmp.appendingPathComponent("repo")
        let skillDir = checkout.appendingPathComponent("skills/alpha")
        try makeGitWorkTree(at: checkout)
        try writeSkill(at: skillDir, name: "alpha")
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: personalRoot.appendingPathComponent("alpha"),
            withDestinationURL: skillDir
        )

        let persistence = Persistence(directoryURL: tmp.appendingPathComponent("data"))
        let canonicalCheckout = Discovery.resolveCanonical(checkout.path)
        let registry = AppRegistry(persistence: persistence, homeDirectory: home, personalRoots: [personalRoot.path])
        _ = await registry.load()
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/skills").registryValue
        try await registry.upsertManagedSkill(
            ManagedSkillRecord(
                skillSourceKey: sourceKey,
                repositoryRelativePath: "skills/alpha",
                upstreamCheckoutCanonicalPath: canonicalCheckout,
                directorySlug: "alpha"
            ),
            initialClaims: [
                VisibilityClaim(
                    skillSourceKey: sourceKey,
                    repositoryRelativePath: "skills/alpha",
                    host: .codex,
                    exposureLevel: .indexed
                )
            ]
        )

        let reconciler = ThreadRecordingReconciler()
        let residue = ThreadRecordingLegacyResidue(removableArtifacts: [
            .init(
                path: home.appendingPathComponent(".pi/agent/extensions/reefward-visibility/index.ts").path,
                owner: .reefward,
                markerPath: home.appendingPathComponent(".pi/agent/extensions/reefward-visibility/index.ts").path
            )
        ])
        let git = StubGitClient()
        let model = AppModel(
            personalRoots: [personalRoot.path],
            homeDirectory: home,
            persistence: persistence,
            gitInspector: git,
            gitExecutor: git,
            projectionReconciler: reconciler,
            legacyResidue: residue
        )

        await model.start()
        XCTAssertTrue(model.registryReady)

        await model.rescan()
        await model.refreshIndexHealth()
        await model.inspectInvocationSurface()
        await model.checkNow()
        let uninstalled = await model.uninstallLegacyPiExtension()
        XCTAssertTrue(uninstalled)

        let reconcilerState = reconciler.state.withLock { $0 }
        let residueState = residue.state.withLock { $0 }

        XCTAssertGreaterThan(reconcilerState.reconcileCount, 0)
        XCTAssertGreaterThan(reconcilerState.inspectEntriesCount, 0)
        XCTAssertGreaterThan(reconcilerState.inspectIndexCount, 0)
        XCTAssertGreaterThan(residueState.inspectCount, 0)
        XCTAssertGreaterThan(residueState.uninstallCount, 0)
        XCTAssertTrue(
            reconcilerState.mainThreadViolations.isEmpty,
            "ProjectionReconciling ran on main thread: \(reconcilerState.mainThreadViolations)"
        )
        XCTAssertTrue(
            residueState.mainThreadViolations.isEmpty,
            "LegacyResidueHandling ran on main thread: \(residueState.mainThreadViolations)"
        )
    }

    @MainActor
    func testCancelledInvocationInspectionDoesNotOverwritePublishedState() async throws {
        let home = tmp.appendingPathComponent("home")
        let personalRoot = home.appendingPathComponent(".agents/skills")
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)

        let startedInspection = OSAllocatedUnfairLock(initialState: false)
        let residue = DelayedLegacyResidue(
            sentinelPath: "/stale/cancelled-inspection",
            delaySeconds: 0.12,
            secondCallStarted: { startedInspection.withLock { $0 = true } }
        )
        let model = AppModel(
            personalRoots: [personalRoot.path],
            homeDirectory: home,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data-cancel")),
            projectionReconciler: ThreadRecordingReconciler(),
            legacyResidue: residue
        )

        await model.start()
        XCTAssertNil(model.legacyResidueReport.unrecognizedPiExtensionPath)

        let task = Task { @MainActor in
            await model.inspectInvocationSurface()
        }
        while !startedInspection.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        await task.value

        XCTAssertNil(model.activeRun)
        XCTAssertNil(model.legacyResidueReport.unrecognizedPiExtensionPath)
    }

    @MainActor
    func testMainActorStallDurationDuringRescanAndCheckNowBenchmark() async throws {
        let home = tmp.appendingPathComponent("home")
        let personalRoot = home.appendingPathComponent(".agents/skills")
        let checkout = tmp.appendingPathComponent("git-checkout")
        let trackedSkill = checkout.appendingPathComponent("tracked-skill")
        try makeGitWorkTree(at: checkout)
        try writeSkill(at: trackedSkill, name: "tracked-skill")
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: personalRoot.appendingPathComponent("tracked-skill"),
            withDestinationURL: trackedSkill
        )

        var projectRoots: [URL] = []
        for rootIndex in 0..<5 {
            let root = tmp.appendingPathComponent("projects/root-\(rootIndex)")
            for skillIndex in 0..<10 {
                let skillDir = root.appendingPathComponent("nested/skill-\(rootIndex)-\(skillIndex)")
                try writeSkill(at: skillDir, name: "skill-\(rootIndex)-\(skillIndex)", extraFiles: 4)
            }
            projectRoots.append(root)
        }

        let persistence = Persistence(directoryURL: tmp.appendingPathComponent("bench-data"))
        let git = StubGitClient()
        let model = AppModel(
            personalRoots: [personalRoot.path],
            homeDirectory: home,
            persistence: persistence,
            gitInspector: git,
            gitExecutor: git,
            projectionReconciler: ThreadRecordingReconciler(),
            legacyResidue: ThreadRecordingLegacyResidue()
        )
        await model.start()
        for root in projectRoots {
            await model.addProjectScanRoot(root)
        }

        let rescanMonitor = MainActorStallMonitor()
        rescanMonitor.start()
        await model.rescan()
        let rescanMetrics = rescanMonitor.stop()

        let checkMonitor = MainActorStallMonitor()
        checkMonitor.start()
        await model.checkNow()
        let checkMetrics = checkMonitor.stop()

        XCTAssertEqual(model.readModel.unattributedInstallations.count, 50)
        XCTAssertGreaterThan(rescanMetrics.samples, 0)
        XCTAssertGreaterThan(checkMetrics.samples, 0)
        XCTAssertLessThan(
            rescanMetrics.maxStallSeconds,
            0.1,
            "MainActor stalled for \(rescanMetrics.maxStallSeconds)s during rescan"
        )
        XCTAssertLessThan(
            checkMetrics.maxStallSeconds,
            0.1,
            "MainActor stalled for \(checkMetrics.maxStallSeconds)s during checkNow"
        )
    }
}
