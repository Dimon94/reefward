import Foundation
import os
import XCTest
@testable import Reefward

@MainActor
final class MagpieOneClickTakeoverE2ETests: XCTestCase {
    nonisolated private static let magpieBinary = "/Applications/magpie.app/Contents/MacOS/magpie"

    private func requireMagpieBinary() throws {
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: Self.magpieBinary),
            "Magpie CLI not installed at \(Self.magpieBinary)"
        )
    }

    @MainActor
    private struct IsolatedSandbox {
        let root: URL
        let home: URL
        let appSupport: URL
        let binDir: URL
        let appsDir: URL

        init(hosts: [AgentHost]) throws {
            let fm = FileManager.default
            root = fm.temporaryDirectory.appendingPathComponent("reefward-takeover-e2e-\(UUID().uuidString)", isDirectory: true)
            home = root.appendingPathComponent("home", isDirectory: true)
            appSupport = root.appendingPathComponent("app-support", isDirectory: true)
            binDir = root.appendingPathComponent("bin", isDirectory: true)
            appsDir = root.appendingPathComponent("apps", isDirectory: true)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

            for dir in [".claude/skills", ".codex/skills", ".pi/agent/skills", ".gemini/antigravity/skills", ".cursor/skills", ".config/magpie/library/skills"] {
                try fm.createDirectory(at: home.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
            }
            for host in hosts {
                switch host {
                case .claude: try createExecutable(named: "claude")
                case .codex: try createExecutable(named: "codex")
                case .pi: try createExecutable(named: "pi")
                case .antigravity:
                    try createExecutable(named: "agy")
                }
            }
        }

        private func createExecutable(named name: String) throws {
            let url = binDir.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func writeLibrarySkill(name: String, body: String, extraFile: (String, String)? = nil) throws -> URL {
            let dir = home.appendingPathComponent(".config/magpie/library/skills/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try body.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            if let extra = extraFile {
                try extra.1.write(to: dir.appendingPathComponent(extra.0), atomically: true, encoding: .utf8)
            }
            return dir
        }

        func writeManifest(skills: [(name: String, agents: [String])]) throws {
            let payload: [String: Any] = [
                "skills": skills.map { ["name": $0.name, "agents": $0.agents] }
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
            try data.write(to: home.appendingPathComponent(".config/magpie/library.json"))
        }

        func syncMagpie() throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: MagpieOneClickTakeoverE2ETests.magpieBinary)
            process.arguments = ["library", "sync"]
            var env = ProcessInfo.processInfo.environment
            env["HOME"] = home.path
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "magpie library sync failed: \(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")")
        }

        func readManifestAgents(for skillName: String) throws -> [String]? {
            let data = try Data(contentsOf: home.appendingPathComponent(".config/magpie/library.json"))
            let manifest = try JSONDecoder().decode(MagpieImportReader.Library.self, from: data)
            return manifest.skills?.compactMap(\.value).first(where: { $0.name == skillName })?.agents
        }

        func makeAppModel(
            faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil
        ) -> AppModel {
            AppModel(
                homeDirectory: home,
                persistence: Persistence(directoryURL: appSupport),
                magpieCLI: LiveMagpieCLIExecutor(
                    executableOverride: MagpieOneClickTakeoverE2ETests.magpieBinary,
                    extraSearchPaths: [binDir]
                ),
                takeoverFaultInjector: faultInjector,
                hostSearchPaths: [binDir],
                hostApplications: [appsDir],
                hasDeveloperTools: { true }
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testS1_S4_S7_OneClickTakeoverAndUndoWithRealMagpieCLI() async throws {
        try requireMagpieBinary()
        let sandbox = try IsolatedSandbox(hosts: [.claude, .codex, .pi, .antigravity])
        defer { sandbox.cleanup() }

        let alphaDir = try sandbox.writeLibrarySkill(
            name: "alpha-skill",
            body: "---\nname: alpha-skill\ndescription: Alpha skill\n---\n# Alpha\n",
            extraFile: ("notes.txt", "alpha-data")
        )
        let manualDir = try sandbox.writeLibrarySkill(
            name: "manual-skill",
            body: "---\nname: manual-skill\ndescription: Manual only\ndisable-model-invocation: true\n---\n# Manual\n"
        )
        let alphaHashBefore = try MagpieOneClickTakeoverEngine.contentHash(of: alphaDir)
        let manualHashBefore = try MagpieOneClickTakeoverEngine.contentHash(of: manualDir)

        try sandbox.writeManifest(skills: [
            ("alpha-skill", ["claude", "codex", "pi", "agy"]),
            ("manual-skill", ["claude", "codex"])
        ])
        try sandbox.syncMagpie()

        let model = sandbox.makeAppModel()
        await model.start()
        XCTAssertEqual(model.magpieTakeoverInventory.actionableCount, 2)
        XCTAssertTrue(model.showsMagpieTakeoverBanner)

        let journal = await model.startMagpieOneClickTakeover()
        XCTAssertEqual(journal?.status, .completed)
        XCTAssertEqual(journal?.completedCount, 2)
        XCTAssertEqual(journal?.failedSkills.count, 0)

        XCTAssertNil(try sandbox.readManifestAgents(for: "alpha-skill"))
        XCTAssertNil(try sandbox.readManifestAgents(for: "manual-skill"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.home.appendingPathComponent(".gemini/config/skills/alpha-skill/.magpie-library").path))

        let alphaRecord = try XCTUnwrap(journal?.skills.first(where: { $0.skillName == "alpha-skill" }))
        let manualRecord = try XCTUnwrap(journal?.skills.first(where: { $0.skillName == "manual-skill" }))
        let relocatedAlpha = try XCTUnwrap(alphaRecord.relocatedSourcePath)
        let relocatedManual = try XCTUnwrap(manualRecord.relocatedSourcePath)
        XCTAssertEqual(try MagpieOneClickTakeoverEngine.contentHash(of: URL(fileURLWithPath: relocatedAlpha)), alphaHashBefore)
        XCTAssertEqual(try MagpieOneClickTakeoverEngine.contentHash(of: URL(fileURLWithPath: relocatedManual)), manualHashBefore)

        for host in [AgentHost.claude, .codex, .pi, .antigravity] {
            let path = ProjectionDisk(home: sandbox.home).roots[host]!.appendingPathComponent("alpha-skill/\(ManagedOwnershipMarker.fileName)").path
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Missing managed projection for \(host)")
        }
        let managedManual = model.readModel.managedSkills.first(where: { $0.displayName == "manual-skill" })
        XCTAssertEqual(managedManual?.levelsByHost[.claude], .manualOnly)
        let managedAlpha = model.readModel.managedSkills.first(where: { $0.displayName == "alpha-skill" })
        XCTAssertEqual(managedAlpha?.levelsByHost[.claude], .indexed)

        XCTAssertEqual(model.auditHistory.items.first?.takeoverBackupPath, journal?.backupDirectory)

        let undone = await model.undoMagpieOneClickTakeover()
        XCTAssertNil(model.magpieTakeoverError, "Undo error: \(model.magpieTakeoverError ?? "")")
        XCTAssertEqual(undone?.status, .undone)
        let restoredAlphaAgents = try sandbox.readManifestAgents(for: "alpha-skill") ?? []
        XCTAssertTrue(restoredAlphaAgents.contains("claude"))
        XCTAssertTrue(restoredAlphaAgents.contains("codex"))
        XCTAssertTrue(restoredAlphaAgents.contains("pi"))
        XCTAssertTrue(restoredAlphaAgents.contains("agy"))
        XCTAssertTrue(model.readModel.managedSkills.isEmpty)
        for host in [AgentHost.claude, .codex, .pi, .antigravity] {
            let marker = ProjectionDisk(home: sandbox.home).roots[host]!.appendingPathComponent("alpha-skill/\(ManagedOwnershipMarker.fileName)").path
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "Reefward marker should be gone after undo for \(host)")
        }
    }

    func testS2_PreservesUnsupportedHostDistributionByteForByte() async throws {
        try requireMagpieBinary()
        let sandbox = try IsolatedSandbox(hosts: [.claude, .codex])
        defer { sandbox.cleanup() }

        _ = try sandbox.writeLibrarySkill(
            name: "shared-cursor",
            body: "---\nname: shared-cursor\ndescription: Shared with Cursor\n---\n# Shared\n"
        )
        try sandbox.writeManifest(skills: [
            ("shared-cursor", ["claude", "cursor"])
        ])
        try sandbox.syncMagpie()

        let cursorEntry = sandbox.home.appendingPathComponent(".cursor/skills/shared-cursor")
        let cursorLinkBefore = try FileManager.default.destinationOfSymbolicLink(atPath: cursorEntry.path)
        let cursorBytesBefore = try Data(contentsOf: cursorEntry.appendingPathComponent("SKILL.md"))

        let model = sandbox.makeAppModel()
        await model.start()
        let journal = await model.startMagpieOneClickTakeover()
        XCTAssertEqual(journal?.status, .completed)

        let remaining = try sandbox.readManifestAgents(for: "shared-cursor")
        XCTAssertEqual(remaining, ["cursor"])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: cursorEntry.path), cursorLinkBefore)
        XCTAssertEqual(try Data(contentsOf: cursorEntry.appendingPathComponent("SKILL.md")), cursorBytesBefore)

        let claudeMarker = ProjectionDisk(home: sandbox.home).roots[.claude]!.appendingPathComponent("shared-cursor/\(ManagedOwnershipMarker.fileName)").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: claudeMarker))
    }

    func testS3_SkipsUninstalledHost() async throws {
        try requireMagpieBinary()
        let sandbox = try IsolatedSandbox(hosts: [.claude, .codex, .antigravity])
        defer { sandbox.cleanup() }

        _ = try sandbox.writeLibrarySkill(
            name: "pi-and-claude",
            body: "---\nname: pi-and-claude\ndescription: Pi uninstalled\n---\n# Skill\n"
        )
        try sandbox.writeManifest(skills: [
            ("pi-and-claude", ["claude", "pi"])
        ])
        try sandbox.syncMagpie()

        let piEntry = sandbox.home.appendingPathComponent(".pi/agent/skills/pi-and-claude")
        let piLinkBefore = try? FileManager.default.destinationOfSymbolicLink(atPath: piEntry.path)

        let model = sandbox.makeAppModel()
        await model.start()
        let journal = await model.startMagpieOneClickTakeover()
        XCTAssertEqual(journal?.status, .completed)

        XCTAssertEqual(try sandbox.readManifestAgents(for: "pi-and-claude"), ["pi"])
        XCTAssertEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: piEntry.path), piLinkBefore)
        let piManaged = ProjectionDisk(home: sandbox.home).roots[.pi]!.appendingPathComponent("pi-and-claude/\(ManagedOwnershipMarker.fileName)").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: piManaged))
    }

    func testS5_IsolatesMissingOriginalSkillFailure() async throws {
        try requireMagpieBinary()
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }

        for i in 1...4 {
            _ = try sandbox.writeLibrarySkill(
                name: "ok-\(i)",
                body: "---\nname: ok-\(i)\ndescription: OK \(i)\n---\n# OK \(i)\n"
            )
        }
        try sandbox.writeManifest(skills: [
            ("ok-1", ["claude"]),
            ("ok-2", ["claude"]),
            ("ok-3", ["claude"]),
            ("ok-4", ["claude"]),
            ("ghost-skill", ["claude"])
        ])
        try sandbox.syncMagpie()

        let model = sandbox.makeAppModel()
        await model.start()
        let journal = await model.startMagpieOneClickTakeover()
        XCTAssertEqual(journal?.status, .completed)
        XCTAssertEqual(journal?.completedCount, 4)
        XCTAssertEqual(journal?.failedSkills.count, 1)
        XCTAssertEqual(journal?.failedSkills.first?.skillName, "ghost-skill")
        XCTAssertEqual(journal?.failedSkills.first?.failureReason, "找不到原文件")
        XCTAssertEqual(try sandbox.readManifestAgents(for: "ghost-skill"), ["claude"])
    }

    func testS6_CrashRecoveryAtEveryWriteCheckpoint() async throws {
        try requireMagpieBinary()
        for checkpoint in TakeoverCheckpoint.allCases {
            let sandbox = try IsolatedSandbox(hosts: [.claude, .codex])
            defer { sandbox.cleanup() }

            let dir = try sandbox.writeLibrarySkill(
                name: "crash-skill",
                body: "---\nname: crash-skill\ndescription: Crash test\n---\n# Crash\n"
            )
            let hashBefore = try MagpieOneClickTakeoverEngine.contentHash(of: dir)
            try sandbox.writeManifest(skills: [("crash-skill", ["claude", "codex"])])
            try sandbox.syncMagpie()

            let firstRun = sandbox.makeAppModel(faultInjector: { name, cp in
                if name == "crash-skill" && cp == checkpoint {
                    throw MagpieTakeoverError.interrupted(name, cp)
                }
            })
            await firstRun.start()
            _ = await firstRun.startMagpieOneClickTakeover()

            let relaunched = sandbox.makeAppModel()
            await relaunched.start()
            XCTAssertEqual(relaunched.magpieTakeoverJournal?.status, .interrupted, "Checkpoint \(checkpoint) must report interrupted")
            XCTAssertEqual(relaunched.magpieTakeoverJournal?.incompleteSkills.first?.skillName, "crash-skill")
            XCTAssertTrue(relaunched.showsMagpieTakeoverBanner)

            let resumed = await relaunched.resumeMagpieOneClickTakeover()
            XCTAssertEqual(resumed?.status, .completed, "Resume after \(checkpoint) should complete")
            let record = try XCTUnwrap(resumed?.skills.first)
            let relocated = try XCTUnwrap(record.relocatedSourcePath)
            XCTAssertEqual(try MagpieOneClickTakeoverEngine.contentHash(of: URL(fileURLWithPath: relocated)), hashBefore)
            XCTAssertNil(try sandbox.readManifestAgents(for: "crash-skill"))
        }
    }
}

final class MagpieTakeoverOptimizationTests: XCTestCase {
    private struct MockMagpieCLI: MagpieCLIExecuting {
        private let lock = OSAllocatedUnfairLock(initialState: ())

        func setSkillAgents(name: String, agents: [String], homeDirectory: URL) async throws {
            try lock.withLock { _ in
                try updateManifest(name: name, agents: agents, remove: false, homeDirectory: homeDirectory)
                removeRevokedLinks(name: name, keepingAgents: Set(agents), homeDirectory: homeDirectory)
            }
        }

        func removeSkill(name: String, homeDirectory: URL) async throws {
            try lock.withLock { _ in
                try updateManifest(name: name, agents: [], remove: true, homeDirectory: homeDirectory)
                removeRevokedLinks(name: name, keepingAgents: [], homeDirectory: homeDirectory)
            }
        }

        func takeOverSkill(name: String, homeDirectory: URL) async throws {
            try lock.withLock { _ in
                let fm = FileManager.default
                let libraryDir = homeDirectory.appendingPathComponent(".config/magpie/library/skills/\(name)", isDirectory: true)
                for host in AgentHost.allCases {
                    let candidate = MagpieOneClickTakeoverEngine.primaryHostSkillDirectory(for: host, homeDirectory: homeDirectory)
                        .appendingPathComponent(name, isDirectory: true)
                    if fm.fileExists(atPath: candidate.path) {
                        if fm.fileExists(atPath: libraryDir.path) {
                            try fm.removeItem(at: libraryDir)
                        }
                        try fm.createDirectory(at: libraryDir.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.copyItem(at: candidate, to: libraryDir)
                        try fm.removeItem(at: candidate)
                        break
                    }
                }
                try updateManifest(name: name, agents: [], remove: false, homeDirectory: homeDirectory)
            }
        }

        private func updateManifest(name: String, agents: [String], remove: Bool, homeDirectory: URL) throws {
            let manifestURL = homeDirectory.appendingPathComponent(".config/magpie/library.json")
            var skills: [[String: Any]] = []
            if let data = try? Data(contentsOf: manifestURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let existing = obj["skills"] as? [[String: Any]] {
                skills = existing
            }
            if remove {
                skills.removeAll { ($0["name"] as? String) == name }
            } else if let idx = skills.firstIndex(where: { ($0["name"] as? String) == name }) {
                var updated = skills[idx]
                updated["agents"] = agents
                skills[idx] = updated
            } else {
                skills.append(["name": name, "agents": agents])
            }
            let data = try JSONSerialization.data(withJSONObject: ["skills": skills], options: [.prettyPrinted])
            try data.write(to: manifestURL, options: .atomic)
        }

        private func removeRevokedLinks(name: String, keepingAgents: Set<String>, homeDirectory: URL) {
            let fm = FileManager.default
            let mapping: [(String, AgentHost)] = [("claude", .claude), ("codex", .codex), ("pi", .pi), ("agy", .antigravity)]
            for (agent, host) in mapping where !keepingAgents.contains(agent) {
                for url in MagpieOneClickTakeoverEngine.personalSkillPaths(for: host, skillName: name, homeDirectory: homeDirectory) {
                    var info = stat()
                    if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK {
                        try? fm.removeItem(at: url)
                    }
                }
            }
        }
    }

    private struct InstrumentingProjectionReconciler: ProjectionReconciling {
        struct Counters: Sendable {
            var reconcileCount = 0
            var stageProjectionCount = 0
            var syncIndexesCount = 0
            var fullReconcileCount = 0
            var previewInstallationCount = 0
            var mainThreadViolations: [String] = []
        }

        private let inner = FileSystemProjectionReconciler()
        let state = OSAllocatedUnfairLock(initialState: Counters())

        func reset() {
            state.withLock { $0 = Counters() }
        }

        func snapshot() -> Counters {
            state.withLock { $0 }
        }

        private func recordMainThreadCheck(_ label: String) {
            if Thread.isMainThread {
                state.withLock { $0.mainThreadViolations.append(label) }
            }
        }

        func previewInstallation(
            _ skill: DesiredManagedSkill, host: AgentHost, mode: SkillIndexMode, preserves entries: [EntryImpact],
            maintainsRule: Bool, homeDirectory: URL
        ) throws -> InstallationImpact {
            recordMainThreadCheck("previewInstallation")
            state.withLock { $0.previewInstallationCount += 1 }
            return try inner.previewInstallation(
                skill, host: host, mode: mode, preserves: entries, maintainsRule: maintainsRule, homeDirectory: homeDirectory
            )
        }

        func previewTakeover(
            entry: SkillDirectoryEntry, existingClaims: [VisibilityClaim], homeDirectory: URL
        ) throws -> TakeoverPreview {
            try inner.previewTakeover(entry: entry, existingClaims: existingClaims, homeDirectory: homeDirectory)
        }

        func executeTakeover(
            preview: TakeoverPreview, desiredSkills: [DesiredManagedSkill],
            indexModes: [AgentHost: SkillIndexMode], homeDirectory: URL
        ) throws -> ReconciliationReport {
            try inner.executeTakeover(
                preview: preview, desiredSkills: desiredSkills, indexModes: indexModes, homeDirectory: homeDirectory
            )
        }

        func reconcile(
            desiredSkills: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode],
            homeDirectory: URL, scope: ProjectionScope
        ) throws -> ReconciliationReport {
            recordMainThreadCheck("reconcile")
            state.withLock {
                $0.reconcileCount += 1
                switch scope {
                case .all:
                    $0.fullReconcileCount += 1
                case .syncIndexes:
                    $0.syncIndexesCount += 1
                case .authorized(_, purpose: .stageProjection):
                    $0.stageProjectionCount += 1
                case .host, .authorized:
                    break
                }
            }
            return try inner.reconcile(
                desiredSkills: desiredSkills, indexModes: indexModes, homeDirectory: homeDirectory, scope: scope
            )
        }

        func inspectIndex(
            for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, homeDirectory: URL
        ) throws -> SkillIndexHealth {
            recordMainThreadCheck("inspectIndex")
            return try inner.inspectIndex(for: host, requested: requested, expectsIndex: expectsIndex, homeDirectory: homeDirectory)
        }

        func inspectEntries(
            for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, homeDirectory: URL
        ) throws -> ProjectionInspection {
            recordMainThreadCheck("inspectEntries")
            return try inner.inspectEntries(for: host, desired: desired, requested: requested, homeDirectory: homeDirectory)
        }

        func planWithdrawal(
            in scope: WithdrawalScope, desired: [DesiredManagedSkill], modes: [AgentHost: SkillIndexMode], homeDirectory: URL
        ) throws -> WithdrawalPlan {
            try inner.planWithdrawal(in: scope, desired: desired, modes: modes, homeDirectory: homeDirectory)
        }

        func withdraw(_ plan: WithdrawalPlan, homeDirectory: URL) throws -> WithdrawalReport {
            try inner.withdraw(plan, homeDirectory: homeDirectory)
        }
    }

    private struct CountingGitInspector: GitInspecting {
        let remoteByCheckout: [String: String]
        let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

        func reset() {
            counts.withLock { $0 = [:] }
        }

        func totalCalls() -> Int {
            counts.withLock { $0.values.reduce(0, +) }
        }

        func calls(for checkoutPath: String) -> Int {
            let canonical = Discovery.resolveCanonical(checkoutPath)
            return counts.withLock { $0[canonical] ?? 0 }
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            let canonical = Discovery.resolveCanonical(checkoutPath)
            counts.withLock { $0[canonical, default: 0] += 1 }
            let remote = remoteByCheckout[canonical]
            let sha = "0123456789abcdef0123456789abcdef01234567"
            return CheckoutGitFacts(
                checkoutPath: canonical,
                gitCommonDirectory: (canonical as NSString).appendingPathComponent(".git"),
                head: .branch(name: "main", sha: sha),
                originRemoteURL: remote,
                upstream: remote.map {
                    GitUpstream(ref: "refs/remotes/origin/main", remoteName: "origin", remoteURL: $0, sha: sha)
                },
                dirty: .clean,
                relativePosition: .unknown,
                worktrees: [GitWorktree(path: canonical, branch: "main")],
                siblingBranchConflict: false,
                inspectionFailure: nil
            )
        }
    }

    private final class TakeoverMainActorStallMonitor: Sendable {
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

    private func makeSandbox(hosts: [AgentHost]) throws -> (root: URL, home: URL, appSupport: URL, binDir: URL, appsDir: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("reefward-takeover-opt-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let appSupport = root.appendingPathComponent("app-support", isDirectory: true)
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let appsDir = root.appendingPathComponent("apps", isDirectory: true)
        for dir in [home, appSupport, binDir, appsDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for dir in [".claude/skills", ".codex/skills", ".pi/agent/skills", ".gemini/antigravity/skills", ".config/magpie/library/skills"] {
            try fm.createDirectory(at: home.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
        }
        for host in hosts {
            let name: String
            switch host {
            case .claude: name = "claude"
            case .codex: name = "codex"
            case .pi: name = "pi"
            case .antigravity: name = "agy"
            }
            let url = binDir.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return (root, home, appSupport, binDir, appsDir)
    }

    private func writeSkill(at dir: URL, name: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let body = "---\nname: \(name)\ndescription: Benchmark skill \(name)\n---\n# \(name)\n"
        try body.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    private func seedExistingManagedSkills(
        count: Int,
        root: URL,
        home: URL,
        appSupport: URL,
        hosts: [AgentHost]
    ) async throws {
        let persistence = Persistence(directoryURL: appSupport)
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: home,
            personalRoots: HostProfiles.personalSkillRoots(homeDirectory: home)
        )
        _ = await registry.load()
        let existingRoot = root.appendingPathComponent("existing-managed", isDirectory: true)
        try FileManager.default.createDirectory(at: existingRoot, withIntermediateDirectories: true)
        for i in 0..<count {
            let name = String(format: "existing-%03d", i)
            let skillDir = existingRoot.appendingPathComponent(name, isDirectory: true)
            try writeSkill(at: skillDir, name: name)
            let canonical = Discovery.resolveCanonical(skillDir.path)
            let dirID = try XCTUnwrap(DiskDirectoryIdentity(canonical))
            let sourceKey = SkillSourceKey.localPath(canonical).registryValue
            let managed = ManagedSkillRecord(
                skillSourceKey: sourceKey,
                repositoryRelativePath: "",
                upstreamCheckoutCanonicalPath: canonical,
                directorySlug: name,
                confirmedSharedLinks: []
            )
            let claims = hosts.map {
                VisibilityClaim(
                    skillSourceKey: sourceKey,
                    repositoryRelativePath: "",
                    host: $0,
                    exposureLevel: .indexed
                )
            }
            try await registry.register(
                skillRoot: URL(fileURLWithPath: canonical, isDirectory: true),
                as: .managed(managed, claims),
                localDirectory: dirID
            )
        }
    }

    @MainActor
    private func runScaleScenario(existingCount: Int, magpieCount: Int) async throws {
        let hosts: [AgentHost] = [.claude, .codex]
        let sandbox = try makeSandbox(hosts: hosts)
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        try await seedExistingManagedSkills(
            count: existingCount,
            root: sandbox.root,
            home: sandbox.home,
            appSupport: sandbox.appSupport,
            hosts: hosts
        )

        var manifestSkills: [[String: Any]] = []
        for i in 0..<magpieCount {
            let name = String(format: "magpie-%03d", i)
            let libDir = sandbox.home.appendingPathComponent(".config/magpie/library/skills/\(name)", isDirectory: true)
            try writeSkill(at: libDir, name: name)
            for host in hosts {
                let linkURL = MagpieOneClickTakeoverEngine.primaryHostSkillDirectory(for: host, homeDirectory: sandbox.home)
                    .appendingPathComponent(name)
                try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: libDir)
            }
            manifestSkills.append(["name": name, "agents": ["claude", "codex"]])
        }
        let manifestData = try JSONSerialization.data(withJSONObject: ["skills": manifestSkills], options: [.prettyPrinted])
        try manifestData.write(to: sandbox.home.appendingPathComponent(".config/magpie/library.json"))

        let reconciler = InstrumentingProjectionReconciler()
        let gitInspector = CountingGitInspector(remoteByCheckout: [:])
        let model = AppModel(
            homeDirectory: sandbox.home,
            persistence: Persistence(directoryURL: sandbox.appSupport),
            gitInspector: gitInspector,
            projectionReconciler: reconciler,
            magpieCLI: MockMagpieCLI(),
            hostSearchPaths: [sandbox.binDir],
            hostApplications: [sandbox.appsDir],
            hasDeveloperTools: { true }
        )

        let stallMonitor = TakeoverMainActorStallMonitor()
        stallMonitor.start()
        let clock = ContinuousClock()

        let startBegin = clock.now
        await model.start()
        let detectDuration = startBegin.duration(to: clock.now)
        XCTAssertEqual(model.magpieTakeoverInventory.actionableCount, magpieCount)
        XCTAssertTrue(reconciler.snapshot().mainThreadViolations.isEmpty)

        reconciler.reset()
        gitInspector.reset()
        let takeoverBegin = clock.now
        let takeoverJournal = await model.startMagpieOneClickTakeover()
        let takeoverDuration = takeoverBegin.duration(to: clock.now)
        let takeoverCounts = reconciler.snapshot()
        let takeoverGitCalls = gitInspector.totalCalls()

        XCTAssertEqual(takeoverJournal?.status, .completed)
        XCTAssertEqual(takeoverJournal?.completedCount, magpieCount)
        XCTAssertEqual(takeoverCounts.syncIndexesCount, 1)
        XCTAssertEqual(takeoverCounts.fullReconcileCount, 0)
        XCTAssertEqual(takeoverCounts.stageProjectionCount, magpieCount)
        XCTAssertTrue(takeoverCounts.mainThreadViolations.isEmpty)

        let journalURL = sandbox.appSupport.appendingPathComponent("magpie-takeover-journal.json")
        let journalLogURL = sandbox.appSupport.appendingPathComponent("magpie-takeover-journal.jsonl")
        let compactedBytes = (try? Data(contentsOf: journalURL).count) ?? 0
        XCTAssertGreaterThan(compactedBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journalLogURL.path))

        for host in hosts {
            let catalogURL = ProjectionDisk(home: sandbox.home).roots[host]!
                .appendingPathComponent("\(ProjectionDisk.indexName)/catalog.tsv")
            let catalogText = try String(contentsOf: catalogURL, encoding: .utf8)
            let rowCount = catalogText.split(separator: "\n").count - 1
            XCTAssertEqual(rowCount, existingCount + magpieCount)
        }

        reconciler.reset()
        let undoBegin = clock.now
        let undoneJournal = await model.undoMagpieOneClickTakeover()
        let undoDuration = undoBegin.duration(to: clock.now)
        let undoCounts = reconciler.snapshot()

        let stallStats = stallMonitor.stop()
        XCTAssertEqual(undoneJournal?.status, .undone)
        XCTAssertEqual(undoCounts.reconcileCount, 1)
        XCTAssertTrue(undoCounts.mainThreadViolations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journalLogURL.path))

        for host in hosts {
            let catalogURL = ProjectionDisk(home: sandbox.home).roots[host]!
                .appendingPathComponent("\(ProjectionDisk.indexName)/catalog.tsv")
            let catalogText = try String(contentsOf: catalogURL, encoding: .utf8)
            let rowCount = catalogText.split(separator: "\n").count - 1
            XCTAssertEqual(rowCount, existingCount)
        }

        let maxStallMs = stallStats.maxStallSeconds * 1000.0
        let detectMs = Double(detectDuration.components.seconds) * 1000.0 + Double(detectDuration.components.attoseconds) / 1e15
        let takeoverMs = Double(takeoverDuration.components.seconds) * 1000.0 + Double(takeoverDuration.components.attoseconds) / 1e15
        let undoMs = Double(undoDuration.components.seconds) * 1000.0 + Double(undoDuration.components.attoseconds) / 1e15
        print(
            "MagpieTakeoverBenchmark M=\(existingCount) N=\(magpieCount) " +
            "maxMainActorStallMs=\(String(format: "%.2f", maxStallMs)) " +
            "detectMs=\(String(format: "%.1f", detectMs)) " +
            "takeoverMs=\(String(format: "%.1f", takeoverMs)) " +
            "undoMs=\(String(format: "%.1f", undoMs)) " +
            "takeoverReconcileCalls=\(takeoverCounts.reconcileCount) " +
            "takeoverIndexSyncCalls=\(takeoverCounts.syncIndexesCount) " +
            "undoReconcileCalls=\(undoCounts.reconcileCount) " +
            "gitInspectCalls=\(takeoverGitCalls) " +
            "compactedJournalBytes=\(compactedBytes)"
        )
    }

    @MainActor
    func testBenchmarkAndMainActorOffload_M50_N25_And_N50() async throws {
        try await runScaleScenario(existingCount: 50, magpieCount: 25)
        try await runScaleScenario(existingCount: 50, magpieCount: 50)
    }

    @MainActor
    func testRegression_UndoSingleReconcile_GitCacheOnce_TakeoverSingleIndexSync() async throws {
        let hosts: [AgentHost] = [.claude, .codex]
        let sandbox = try makeSandbox(hosts: hosts)
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        let repoRoot = sandbox.root.appendingPathComponent("shared-skills-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoRoot.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let canonicalRepoRoot = Discovery.resolveCanonical(repoRoot.path)

        var manifestSkills: [[String: Any]] = []
        for i in 1...5 {
            let name = "git-skill-\(i)"
            let skillDir = repoRoot.appendingPathComponent("skills/\(name)", isDirectory: true)
            try writeSkill(at: skillDir, name: name)
            for host in hosts {
                let linkURL = MagpieOneClickTakeoverEngine.primaryHostSkillDirectory(for: host, homeDirectory: sandbox.home)
                    .appendingPathComponent(name)
                try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: skillDir)
            }
            manifestSkills.append([
                "name": name,
                "agents": ["claude", "codex"],
                "home": ["dir": skillDir.path]
            ])
        }
        let manifestData = try JSONSerialization.data(withJSONObject: ["skills": manifestSkills], options: [.prettyPrinted])
        try manifestData.write(to: sandbox.home.appendingPathComponent(".config/magpie/library.json"))

        let reconciler = InstrumentingProjectionReconciler()
        let gitInspector = CountingGitInspector(remoteByCheckout: [
            canonicalRepoRoot: "https://github.com/example/shared-skills.git"
        ])
        let model = AppModel(
            homeDirectory: sandbox.home,
            persistence: Persistence(directoryURL: sandbox.appSupport),
            gitInspector: gitInspector,
            projectionReconciler: reconciler,
            magpieCLI: MockMagpieCLI(),
            hostSearchPaths: [sandbox.binDir],
            hostApplications: [sandbox.appsDir],
            hasDeveloperTools: { true }
        )

        await model.start()
        XCTAssertEqual(model.magpieTakeoverInventory.actionableCount, 5)

        reconciler.reset()
        gitInspector.reset()
        let takeoverJournal = await model.startMagpieOneClickTakeover()
        let takeoverCounts = reconciler.snapshot()
        XCTAssertEqual(takeoverJournal?.status, .completed)
        XCTAssertEqual(takeoverJournal?.completedCount, 5)
        XCTAssertEqual(gitInspector.calls(for: canonicalRepoRoot), 1)
        XCTAssertEqual(takeoverCounts.syncIndexesCount, 1)
        XCTAssertEqual(takeoverCounts.fullReconcileCount, 0)
        XCTAssertEqual(takeoverCounts.stageProjectionCount, 5)
        XCTAssertTrue(takeoverCounts.mainThreadViolations.isEmpty)

        reconciler.reset()
        let undoneJournal = await model.undoMagpieOneClickTakeover()
        let undoCounts = reconciler.snapshot()
        XCTAssertEqual(undoneJournal?.status, .undone)
        XCTAssertEqual(undoCounts.reconcileCount, 1)
        XCTAssertTrue(undoCounts.mainThreadViolations.isEmpty)
    }

    @MainActor
    func testAppendLogReplayCompactionAndCrashRecoveryCheckpoints() async throws {
        let hosts: [AgentHost] = [.claude, .codex]
        let sandbox = try makeSandbox(hosts: hosts)
        defer { try? FileManager.default.removeItem(at: sandbox.root) }

        let engine = MagpieOneClickTakeoverEngine(
            cli: MockMagpieCLI(),
            homeDirectory: sandbox.home,
            appSupportDirectory: sandbox.appSupport
        )

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let initialJournal = TakeoverBatchJournal(
            batchID: "batch-replay-1",
            toolName: "Magpie",
            createdAt: t0,
            updatedAt: t0,
            backupDirectory: sandbox.appSupport.appendingPathComponent("TakeoverBackups/batch-replay-1").path,
            status: .running,
            skills: [
                TakeoverSkillRecord(
                    skillName: "s-one",
                    phase: .planned,
                    originalSourcePath: "/tmp/s-one",
                    relocatedSourcePath: nil,
                    backupSourcePath: nil,
                    originalContentSHA256: nil,
                    originalAgents: ["claude"],
                    revokedAgentNames: ["claude"],
                    revokedHosts: [.claude],
                    remainingAgents: [],
                    wasRemovedFromMagpie: true,
                    defaultLevel: .indexed,
                    managedSourceKey: nil,
                    managedRelativePath: nil,
                    failureReason: nil
                ),
                TakeoverSkillRecord(
                    skillName: "s-two",
                    phase: .planned,
                    originalSourcePath: "/tmp/s-two",
                    relocatedSourcePath: nil,
                    backupSourcePath: nil,
                    originalContentSHA256: nil,
                    originalAgents: ["claude", "cursor"],
                    revokedAgentNames: ["claude"],
                    revokedHosts: [.claude],
                    remainingAgents: ["cursor"],
                    wasRemovedFromMagpie: false,
                    defaultLevel: .manualOnly,
                    managedSourceKey: nil,
                    managedRelativePath: nil,
                    failureReason: nil
                ),
                TakeoverSkillRecord(
                    skillName: "s-three",
                    phase: .planned,
                    originalSourcePath: nil,
                    relocatedSourcePath: nil,
                    backupSourcePath: nil,
                    originalContentSHA256: nil,
                    originalAgents: ["claude"],
                    revokedAgentNames: ["claude"],
                    revokedHosts: [.claude],
                    remainingAgents: [],
                    wasRemovedFromMagpie: true,
                    defaultLevel: .indexed,
                    managedSourceKey: nil,
                    managedRelativePath: nil,
                    failureReason: nil
                )
            ]
        )
        try engine.saveJournal(initialJournal)

        let legacyLoaded = try XCTUnwrap(engine.loadJournal())
        XCTAssertEqual(legacyLoaded.status, .interrupted)
        XCTAssertEqual(legacyLoaded.skills.count, 3)

        try engine.saveJournal(initialJournal)
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(1),
            skillIndex: 0,
            skillName: "s-one",
            phase: .originalSecured,
            relocatedSourcePath: "/tmp/relocated/s-one",
            backupSourcePath: "/tmp/backup/s-one",
            originalContentSHA256: "deadbeef"
        ))
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(2),
            skillIndex: 0,
            skillName: "s-one",
            phase: .legacyRevoked,
            wasRemovedFromMagpie: true
        ))
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(3),
            skillIndex: 0,
            skillName: "s-one",
            phase: .projectionInstalled,
            managedSourceKey: "local:/tmp/relocated/s-one",
            managedRelativePath: ""
        ))
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(4),
            skillIndex: 0,
            skillName: "s-one",
            phase: .completed
        ))
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(5),
            skillIndex: 1,
            skillName: "s-two",
            phase: .legacyRevoked,
            wasRemovedFromMagpie: false
        ))
        try engine.appendJournalLog(TakeoverJournalLogEntry(
            batchID: "batch-replay-1",
            updatedAt: t0.addingTimeInterval(6),
            skillIndex: 2,
            skillName: "s-three",
            phase: .failed,
            failureReason: "找不到原文件"
        ))
        let partialHandle = try FileHandle(forWritingTo: engine.journalLogURL)
        try partialHandle.seekToEnd()
        try partialHandle.write(contentsOf: Data("{\"batchID\":\"batch-replay-1\",\"partial".utf8))
        try partialHandle.close()

        let replayed = try XCTUnwrap(engine.loadJournal())
        XCTAssertEqual(replayed.status, .interrupted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: engine.journalLogURL.path))
        XCTAssertEqual(replayed.skills[0].phase, .completed)
        XCTAssertEqual(replayed.skills[0].relocatedSourcePath, "/tmp/relocated/s-one")
        XCTAssertEqual(replayed.skills[0].backupSourcePath, "/tmp/backup/s-one")
        XCTAssertEqual(replayed.skills[0].originalContentSHA256, "deadbeef")
        XCTAssertEqual(replayed.skills[0].managedSourceKey, "local:/tmp/relocated/s-one")
        XCTAssertEqual(replayed.skills[0].managedRelativePath, "")
        XCTAssertEqual(replayed.skills[1].phase, .legacyRevoked)
        XCTAssertEqual(replayed.skills[1].wasRemovedFromMagpie, false)
        XCTAssertEqual(replayed.skills[2].phase, .failed)
        XCTAssertEqual(replayed.skills[2].failureReason, "找不到原文件")

        let reloaded = try XCTUnwrap(engine.loadJournal())
        XCTAssertEqual(reloaded, replayed)

        for checkpoint in TakeoverCheckpoint.allCases {
            let cpSandbox = try makeSandbox(hosts: [.claude, .codex])
            defer { try? FileManager.default.removeItem(at: cpSandbox.root) }
            let libDir = cpSandbox.home.appendingPathComponent(".config/magpie/library/skills/cp-skill", isDirectory: true)
            try writeSkill(at: libDir, name: "cp-skill")
            for host in [AgentHost.claude, .codex] {
                let linkURL = MagpieOneClickTakeoverEngine.primaryHostSkillDirectory(for: host, homeDirectory: cpSandbox.home)
                    .appendingPathComponent("cp-skill")
                try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: libDir)
            }
            let manifest = try JSONSerialization.data(
                withJSONObject: ["skills": [["name": "cp-skill", "agents": ["claude", "codex"]]]],
                options: [.prettyPrinted]
            )
            try manifest.write(to: cpSandbox.home.appendingPathComponent(".config/magpie/library.json"))

            let firstModel = AppModel(
                homeDirectory: cpSandbox.home,
                persistence: Persistence(directoryURL: cpSandbox.appSupport),
                magpieCLI: MockMagpieCLI(),
                takeoverFaultInjector: { name, cp in
                    if name == "cp-skill" && cp == checkpoint {
                        throw MagpieTakeoverError.interrupted(name, cp)
                    }
                },
                hostSearchPaths: [cpSandbox.binDir],
                hostApplications: [cpSandbox.appsDir],
                hasDeveloperTools: { true }
            )
            await firstModel.start()
            _ = await firstModel.startMagpieOneClickTakeover()

            let resumedModel = AppModel(
                homeDirectory: cpSandbox.home,
                persistence: Persistence(directoryURL: cpSandbox.appSupport),
                magpieCLI: MockMagpieCLI(),
                hostSearchPaths: [cpSandbox.binDir],
                hostApplications: [cpSandbox.appsDir],
                hasDeveloperTools: { true }
            )
            await resumedModel.start()
            XCTAssertEqual(resumedModel.magpieTakeoverJournal?.status, .interrupted)
            let resumed = await resumedModel.resumeMagpieOneClickTakeover()
            XCTAssertEqual(resumed?.status, .completed)
            XCTAssertEqual(resumed?.completedCount, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cpSandbox.appSupport.appendingPathComponent("magpie-takeover-journal.jsonl").path))

            let undone = await resumedModel.undoMagpieOneClickTakeover()
            XCTAssertEqual(undone?.status, .undone)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cpSandbox.appSupport.appendingPathComponent("magpie-takeover-journal.jsonl").path))
        }
    }
}
