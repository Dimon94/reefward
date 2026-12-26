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

    private func makeLinkedGitWorkTree(at dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try "gitdir: /tmp/reefward-placeholder-gitdir\n".write(
            to: dir.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func writeClaudeProjects(home: URL, paths: [String]) throws {
        var projects: [String: [String: Any]] = [:]
        for path in paths { projects[path] = [:] }
        let data = try JSONSerialization.data(withJSONObject: ["projects": projects], options: [.prettyPrinted])
        try data.write(to: home.appendingPathComponent(".claude.json"))
    }

    private func writeCodexConfig(home: URL, projectPaths: [String]) throws {
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let lines = projectPaths.map { "[projects.\"\($0)\"]\ntrust_level = \"trusted\"\n" }.joined(separator: "\n")
        try lines.write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    }

    private static func isRunningOnMainThread() -> Bool {
        Thread.isMainThread
    }

    private struct WorktreeTrackingGitClient: GitInspecting, GitExecuting {
        struct State: Sendable {
            var commonGitDirCalls: [String] = []
            var mainThreadViolations: [String] = []
        }

        let commonDirByPath: [String: String]
        let state = OSAllocatedUnfairLock(initialState: State())

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {}

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {}

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            let sha = "1111111111111111111111111111111111111111"
            return CheckoutGitFacts(
                checkoutPath: checkoutPath,
                gitCommonDirectory: (checkoutPath as NSString).appendingPathComponent(".git"),
                head: .branch(name: "main", sha: sha),
                originRemoteURL: "https://example.com/team/skills.git",
                upstream: nil,
                dirty: .clean,
                relativePosition: .unknown,
                worktrees: [GitWorktree(path: checkoutPath, branch: "main")],
                siblingBranchConflict: false,
                inspectionFailure: nil
            )
        }

        func commonGitDir(at path: String) async -> String? {
            let isMain = DiscoveryIOCoordinatorTests.isRunningOnMainThread()
            state.withLock {
                $0.commonGitDirCalls.append(path)
                if isMain { $0.mainThreadViolations.append(path) }
            }
            return commonDirByPath[path]
        }
    }

    func testDeduplicateWorktreesCapsConcurrencyAtSix() async throws {
        var paths: [String] = []
        var expectedCommonByCanonical: [String: String] = [:]
        for index in 0..<12 {
            let dir = tmp.appendingPathComponent("wt-\(index)", isDirectory: true)
            try makeLinkedGitWorkTree(at: dir)
            let canonical = Discovery.resolveCanonical(dir.path)
            paths.append(dir.path)
            expectedCommonByCanonical[canonical] = tmp.appendingPathComponent("common-\(index)/.git").path
        }

        struct CounterState: Sendable {
            var inFlight = 0
            var maxInFlight = 0
            var totalCalls = 0
        }
        let counter = OSAllocatedUnfairLock(initialState: CounterState())
        let commonByCanonical = expectedCommonByCanonical

        let deduplicated = await HostProjectRecordReader.deduplicateWorktrees(paths) { canonical in
            counter.withLock {
                $0.inFlight += 1
                $0.totalCalls += 1
                if $0.inFlight > $0.maxInFlight {
                    $0.maxInFlight = $0.inFlight
                }
            }
            try? await Task.sleep(for: .milliseconds(30))
            counter.withLock { $0.inFlight -= 1 }
            return commonByCanonical[canonical]
        }

        let metrics = counter.withLock { $0 }
        XCTAssertEqual(metrics.totalCalls, 12)
        XCTAssertGreaterThan(metrics.maxInFlight, 1)
        XCTAssertLessThanOrEqual(metrics.maxInFlight, HostProjectRecordReader.maxConcurrentWorktreeLookups)
        XCTAssertEqual(deduplicated, paths.map(Discovery.resolveCanonical))
    }

    func testDeduplicateWorktreesStopsLaunchingTasksOnCancellation() async throws {
        var paths: [String] = []
        for index in 0..<16 {
            let dir = tmp.appendingPathComponent("cancel-wt-\(index)", isDirectory: true)
            try makeLinkedGitWorkTree(at: dir)
            paths.append(dir.path)
        }

        let startedCount = OSAllocatedUnfairLock(initialState: 0)
        let capturedPaths = paths
        let task = Task {
            await HostProjectRecordReader.deduplicateWorktrees(capturedPaths) { _ in
                startedCount.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(250))
                return "/tmp/common/.git"
            }
        }

        while startedCount.withLock({ $0 }) < HostProjectRecordReader.maxConcurrentWorktreeLookups {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        let result = await task.value

        XCTAssertTrue(result.isEmpty)
        XCTAssertLessThanOrEqual(startedCount.withLock { $0 }, HostProjectRecordReader.maxConcurrentWorktreeLookups)
    }

    func testDeduplicateWorktreesPreservesOrderMainPrioritySubdirectoriesAndNonGitFallback() async throws {
        let repoA = tmp.appendingPathComponent("repoA", isDirectory: true)
        let repoASub = repoA.appendingPathComponent("packages/web", isDirectory: true)
        let repoAWt1 = tmp.appendingPathComponent("repoA-wt1", isDirectory: true)
        let repoAWt1Sub = repoAWt1.appendingPathComponent("packages/web", isDirectory: true)
        let repoAWt2 = tmp.appendingPathComponent("repoA-wt2", isDirectory: true)
        let repoBWtB = tmp.appendingPathComponent("repoB-wt-b", isDirectory: true)
        let repoBWtA = tmp.appendingPathComponent("repoB-wt-a", isDirectory: true)
        let repoCBroken = tmp.appendingPathComponent("repoC-broken", isDirectory: true)
        let plainDir = tmp.appendingPathComponent("plain-dir", isDirectory: true)

        try makeGitWorkTree(at: repoA)
        try fm.createDirectory(at: repoASub, withIntermediateDirectories: true)
        try makeLinkedGitWorkTree(at: repoAWt1)
        try fm.createDirectory(at: repoAWt1Sub, withIntermediateDirectories: true)
        try makeLinkedGitWorkTree(at: repoAWt2)
        try makeLinkedGitWorkTree(at: repoBWtB)
        try makeLinkedGitWorkTree(at: repoBWtA)
        try makeLinkedGitWorkTree(at: repoCBroken)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let repoACommon = Discovery.resolveCanonical(repoA.appendingPathComponent(".git").path)
        let repoBCommon = tmp.appendingPathComponent("repoB-common/.git").path

        let canonicalAWt1Sub = Discovery.resolveCanonical(repoAWt1Sub.path)
        let canonicalAWt2 = Discovery.resolveCanonical(repoAWt2.path)
        let canonicalBWtB = Discovery.resolveCanonical(repoBWtB.path)
        let canonicalBWtA = Discovery.resolveCanonical(repoBWtA.path)
        let canonicalCBroken = Discovery.resolveCanonical(repoCBroken.path)

        let delaysMs: [String: Int] = [
            canonicalAWt2: 60,
            canonicalAWt1Sub: 45,
            canonicalBWtB: 30,
            canonicalBWtA: 10,
            canonicalCBroken: 5,
        ]
        let commonByCanonical: [String: String] = [
            canonicalAWt2: repoACommon,
            canonicalAWt1Sub: repoACommon,
            canonicalBWtB: repoBCommon,
            canonicalBWtA: repoBCommon,
        ]

        let input = [
            repoAWt2.path,
            repoAWt1Sub.path,
            repoBWtB.path,
            plainDir.path,
            repoA.path,
            repoASub.path,
            repoBWtA.path,
            repoCBroken.path,
        ]

        let deduplicated = await HostProjectRecordReader.deduplicateWorktrees(input) { canonical in
            if let delay = delaysMs[canonical] {
                try? await Task.sleep(for: .milliseconds(delay))
            }
            return commonByCanonical[canonical]
        }

        XCTAssertEqual(deduplicated, [
            Discovery.resolveCanonical(repoA.path),
            Discovery.resolveCanonical(repoASub.path),
            canonicalBWtA,
            Discovery.resolveCanonical(plainDir.path),
            canonicalCBroken,
        ])
    }

    @MainActor
    func testDiscoverHostProjectsRunsOffMainThreadWithSinglePassSkillRootLookup() async throws {
        let home = tmp.appendingPathComponent("host-discovery-home", isDirectory: true)
        let personalRoot = home.appendingPathComponent(".agents/skills", isDirectory: true)
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)

        let mainRepo = tmp.appendingPathComponent("shared-main", isDirectory: true)
        let linkedWt = tmp.appendingPathComponent("shared-wt", isDirectory: true)
        let standalone = tmp.appendingPathComponent("standalone-proj", isDirectory: true)
        let emptyProj = tmp.appendingPathComponent("empty-proj", isDirectory: true)

        try makeGitWorkTree(at: mainRepo)
        try writeSkill(at: mainRepo.appendingPathComponent(".agents/skills/main-skill"), name: "main-skill")
        try makeLinkedGitWorkTree(at: linkedWt)
        try writeSkill(at: linkedWt.appendingPathComponent(".agents/skills/main-skill"), name: "main-skill")
        try writeSkill(at: standalone.appendingPathComponent(".claude/skills/solo-skill"), name: "solo-skill")
        try fm.createDirectory(at: emptyProj, withIntermediateDirectories: true)

        try writeClaudeProjects(home: home, paths: [linkedWt.path, standalone.path, emptyProj.path])
        try writeCodexConfig(home: home, projectPaths: [mainRepo.path, standalone.path])

        let mainCanonical = Discovery.resolveCanonical(mainRepo.path)
        let linkedCanonical = Discovery.resolveCanonical(linkedWt.path)
        let standaloneCanonical = Discovery.resolveCanonical(standalone.path)
        let emptyCanonical = Discovery.resolveCanonical(emptyProj.path)
        let mainGitDir = Discovery.resolveCanonical(mainRepo.appendingPathComponent(".git").path)

        let coordinator = DiscoveryIOCoordinator(
            projectionReconciler: ThreadRecordingReconciler(),
            legacyResidue: ThreadRecordingLegacyResidue(),
            personalRoots: [personalRoot.path],
            homeDirectory: home
        )

        struct LookupState: Sendable {
            var skillRootCounts: [String: Int] = [:]
            var mainThreadViolations: [String] = []
        }
        let lookupState = OSAllocatedUnfairLock(initialState: LookupState())

        let discovery = await coordinator.discoverHostProjects(
            commonGitDir: { path in
                if Self.isRunningOnMainThread() {
                    lookupState.withLock { $0.mainThreadViolations.append("commonGitDir:\(path)") }
                }
                return path == linkedCanonical ? mainGitDir : nil
            },
            skillRoots: { projectPath in
                let isMain = Self.isRunningOnMainThread()
                lookupState.withLock {
                    $0.skillRootCounts[projectPath, default: 0] += 1
                    if isMain { $0.mainThreadViolations.append("skillRoots:\(projectPath)") }
                }
                return HostProjectRecordReader.existingSkillRoots(in: projectPath)
            }
        )

        let recorded = lookupState.withLock { $0 }
        XCTAssertTrue(recorded.mainThreadViolations.isEmpty, "Off-MainActor violation: \(recorded.mainThreadViolations)")
        XCTAssertEqual(recorded.skillRootCounts[mainCanonical], 1)
        XCTAssertEqual(recorded.skillRootCounts[linkedCanonical], 1)
        XCTAssertEqual(recorded.skillRootCounts[standaloneCanonical], 1)
        XCTAssertEqual(recorded.skillRootCounts[emptyCanonical], 1)
        XCTAssertEqual(discovery.deduplicatedProjectPaths, [mainCanonical, standaloneCanonical])
        XCTAssertEqual(
            discovery.skillRoots,
            [
                "\(mainCanonical)/.agents/skills",
                "\(standaloneCanonical)/.claude/skills",
            ]
        )
        XCTAssertEqual(
            Set(discovery.recordScan.projectPaths),
            Set([mainCanonical, linkedCanonical, standaloneCanonical])
        )
        XCTAssertEqual(
            discovery.recordScan.skillRootsByProject[mainCanonical],
            ["\(mainCanonical)/.agents/skills"]
        )

        let trackingGit = WorktreeTrackingGitClient(commonDirByPath: [linkedCanonical: mainGitDir])
        let model = AppModel(
            personalRoots: [personalRoot.path],
            homeDirectory: home,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("host-discovery-data")),
            gitInspector: trackingGit,
            gitExecutor: trackingGit,
            projectionReconciler: ThreadRecordingReconciler(),
            legacyResidue: ThreadRecordingLegacyResidue()
        )
        await model.start()

        let gitState = trackingGit.state.withLock { $0 }
        XCTAssertEqual(gitState.commonGitDirCalls, [linkedCanonical])
        XCTAssertTrue(gitState.mainThreadViolations.isEmpty)
        XCTAssertTrue(model.readModel.projectRecordWarnings.isEmpty)
        XCTAssertEqual(
            model.readModel.automaticProjectRoots,
            Set([mainCanonical, linkedCanonical, standaloneCanonical])
        )
        XCTAssertEqual(
            Set(model.readModel.projectSkillGroups.map(\.rootPath)),
            Set([mainCanonical, standaloneCanonical])
        )
    }

    func testDeduplicateWorktreesParallelBenchmarkReducesWallTime() async throws {
        var paths: [String] = []
        var commonByCanonical: [String: String] = [:]
        for index in 0..<12 {
            let dir = tmp.appendingPathComponent("bench-wt-\(index)", isDirectory: true)
            try makeLinkedGitWorkTree(at: dir)
            let canonical = Discovery.resolveCanonical(dir.path)
            paths.append(dir.path)
            commonByCanonical[canonical] = tmp.appendingPathComponent("bench-common-\(index % 4)/.git").path
        }

        let lookupTable = commonByCanonical
        let clock = ContinuousClock()

        let serialStart = clock.now
        let serialResult = await HostProjectRecordReader.deduplicateWorktrees(paths, maxConcurrency: 1) { canonical in
            try? await Task.sleep(for: .milliseconds(40))
            return lookupTable[canonical]
        }
        let serialElapsed = serialStart.duration(to: clock.now)

        let parallelStart = clock.now
        let parallelResult = await HostProjectRecordReader.deduplicateWorktrees(paths) { canonical in
            try? await Task.sleep(for: .milliseconds(40))
            return lookupTable[canonical]
        }
        let parallelElapsed = parallelStart.duration(to: clock.now)

        let serialSeconds = Double(serialElapsed.components.seconds) +
            Double(serialElapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
        let parallelSeconds = Double(parallelElapsed.components.seconds) +
            Double(parallelElapsed.components.attoseconds) / 1_000_000_000_000_000_000.0

        XCTAssertEqual(parallelResult, serialResult)
        XCTAssertLessThan(
            parallelSeconds,
            serialSeconds * 0.6,
            "Parallel deduplication (\(parallelSeconds)s) was not significantly faster than serial (\(serialSeconds)s)"
        )
    }
}
