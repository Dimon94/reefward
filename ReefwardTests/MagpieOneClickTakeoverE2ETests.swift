import Foundation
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

    private actor RecordingMagpieCLIExecutor: MagpieCLIExecuting {
        private(set) var calls: [String] = []

        func setSkillAgents(name: String, agents: [String], homeDirectory: URL) async throws {
            calls.append("agents:\(name)")
        }

        func removeSkill(name: String, homeDirectory: URL) async throws {
            calls.append("rm:\(name)")
        }

        func takeOverSkill(name: String, homeDirectory: URL) async throws {
            calls.append("take-over:\(name)")
        }
    }

    private static let invalidSkillNames = [
        "../escape",
        "a/b",
        ".",
        "..",
        "bad\u{0000}name",
        "--help"
    ]

    func testRejectsInvalidSkillNamesInDetect() throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }

        let escapedDir = sandbox.home.appendingPathComponent(".config/magpie/library/escape", isDirectory: true)
        try FileManager.default.createDirectory(at: escapedDir, withIntermediateDirectories: true)
        try "---\nname: escape\ndescription: Escaped\n---\n# Escaped\n".write(
            to: escapedDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        _ = try sandbox.writeLibrarySkill(
            name: "valid-skill",
            body: "---\nname: valid-skill\ndescription: Valid\n---\n# Valid\n"
        )

        var manifestSkills: [(name: String, agents: [String])] = Self.invalidSkillNames.map { ($0, ["claude"]) }
        manifestSkills.append(("valid-skill", ["claude"]))
        try sandbox.writeManifest(skills: manifestSkills)

        for name in Self.invalidSkillNames {
            XCTAssertFalse(MagpieOneClickTakeoverEngine.isValidSkillName(name))
        }
        XCTAssertTrue(MagpieOneClickTakeoverEngine.isValidSkillName("valid-skill"))

        let inventory = MagpieOneClickTakeoverEngine.detect(
            homeDirectory: sandbox.home,
            installedHosts: [.claude]
        )
        XCTAssertEqual(inventory.skills.map(\.name), ["valid-skill"])
    }

    func testRejectsInvalidSkillNamesInProcessAndJournalLoad() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }

        let fm = FileManager.default
        let validSource = try sandbox.writeLibrarySkill(
            name: "valid-source",
            body: "---\nname: valid-source\ndescription: Source\n---\n# Source\n"
        )
        let backupEscapeSentinel = sandbox.appSupport.appendingPathComponent("TakeoverBackups/escape", isDirectory: true)
        try fm.createDirectory(at: backupEscapeSentinel, withIntermediateDirectories: true)
        let sentinelFile = backupEscapeSentinel.appendingPathComponent("keep.txt")
        try "keep".write(to: sentinelFile, atomically: true, encoding: .utf8)

        let cli = RecordingMagpieCLIExecutor()
        let engine = MagpieOneClickTakeoverEngine(
            cli: cli,
            homeDirectory: sandbox.home,
            appSupportDirectory: sandbox.appSupport
        )

        let inventory = MagpieDetectedInventory(
            libraryRoot: MagpieOneClickTakeoverEngine.magpieRoot(homeDirectory: sandbox.home),
            skills: Self.invalidSkillNames.map { name in
                MagpieDetectedSkill(
                    name: name,
                    originalSourcePath: validSource.path,
                    isInsideMagpieLibrary: true,
                    originalAgents: ["claude"],
                    revokedAgentNames: ["claude"],
                    revokedHosts: [.claude],
                    remainingAgents: [],
                    defaultLevel: .indexed
                )
            }
        )

        let result = try await engine.execute(
            inventory: inventory,
            installProjection: { _ in
                XCTFail("installProjection must not run for invalid skill names")
                return ("", "")
            },
            saveRegistration: { _, _, _ in
                XCTFail("saveRegistration must not run for invalid skill names")
            },
            onProgress: { _ in }
        )

        XCTAssertEqual(result.completedCount, 0)
        XCTAssertEqual(result.failedSkills.count, Self.invalidSkillNames.count)
        for (record, name) in zip(result.skills, Self.invalidSkillNames) {
            XCTAssertEqual(record.phase, .failed)
            XCTAssertEqual(record.failureReason, MagpieTakeoverError.invalidSkillName(name).localizedDescription)
        }
        let calls = await cli.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(try String(contentsOf: sentinelFile, encoding: .utf8), "keep")
        XCTAssertFalse(fm.fileExists(atPath: sandbox.appSupport.appendingPathComponent("TakeoverSources").path))
        XCTAssertNil(engine.loadJournal())
    }

    func testRejectsInvalidSkillNamesInUndo() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }

        let fm = FileManager.default
        let backupSource = try sandbox.writeLibrarySkill(
            name: "backup-source",
            body: "---\nname: backup-source\ndescription: Backup\n---\n# Backup\n"
        )
        let hostEscapeSentinel = sandbox.home.appendingPathComponent(".claude/escape", isDirectory: true)
        try fm.createDirectory(at: hostEscapeSentinel, withIntermediateDirectories: true)
        let sentinelFile = hostEscapeSentinel.appendingPathComponent("keep.txt")
        try "keep".write(to: sentinelFile, atomically: true, encoding: .utf8)

        let cli = RecordingMagpieCLIExecutor()
        let engine = MagpieOneClickTakeoverEngine(
            cli: cli,
            homeDirectory: sandbox.home,
            appSupportDirectory: sandbox.appSupport
        )

        for name in Self.invalidSkillNames {
            let record = TakeoverSkillRecord(
                skillName: name,
                phase: .completed,
                originalSourcePath: backupSource.path,
                relocatedSourcePath: hostEscapeSentinel.path,
                backupSourcePath: backupSource.path,
                originalContentSHA256: nil,
                originalAgents: ["claude"],
                revokedAgentNames: ["claude"],
                revokedHosts: [.claude],
                remainingAgents: [],
                wasRemovedFromMagpie: true,
                defaultLevel: .indexed,
                managedSourceKey: "local",
                managedRelativePath: "",
                failureReason: nil
            )
            let journal = TakeoverBatchJournal(
                batchID: "test-undo-\(UUID().uuidString)",
                toolName: "Magpie",
                createdAt: Date(),
                updatedAt: Date(),
                backupDirectory: sandbox.appSupport.appendingPathComponent("TakeoverBackups/test").path,
                status: .completed,
                skills: [record]
            )
            do {
                _ = try await engine.undo(
                    journal: journal,
                    withdrawSkill: { _ in
                        XCTFail("withdrawSkill must not run for invalid skill name \(name)")
                    },
                    onProgress: { _ in }
                )
                XCTFail("undo should reject invalid skill name \(name)")
            } catch let error as MagpieTakeoverError {
                XCTAssertEqual(error, .invalidSkillName(name))
            }
        }

        let calls = await cli.calls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(try String(contentsOf: sentinelFile, encoding: .utf8), "keep")
    }

    func testLiveCLIExecutorRejectsInvalidSkillNamesBeforeSpawning() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }

        let markerFile = sandbox.root.appendingPathComponent("cli-invoked.marker")
        let fakeCLI = sandbox.binDir.appendingPathComponent("fake-magpie")
        try "#!/bin/sh\ntouch \"\(markerFile.path)\"\nexit 0\n".write(
            to: fakeCLI,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

        let executor = LiveMagpieCLIExecutor(executableOverride: fakeCLI.path)
        for name in Self.invalidSkillNames {
            do {
                try await executor.setSkillAgents(name: name, agents: ["claude"], homeDirectory: sandbox.home)
                XCTFail("setSkillAgents should reject \(name)")
            } catch let error as MagpieTakeoverError {
                XCTAssertEqual(error, .invalidSkillName(name))
            }

            do {
                try await executor.removeSkill(name: name, homeDirectory: sandbox.home)
                XCTFail("removeSkill should reject \(name)")
            } catch let error as MagpieTakeoverError {
                XCTAssertEqual(error, .invalidSkillName(name))
            }

            do {
                try await executor.takeOverSkill(name: name, homeDirectory: sandbox.home)
                XCTFail("takeOverSkill should reject \(name)")
            } catch let error as MagpieTakeoverError {
                XCTAssertEqual(error, .invalidSkillName(name))
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: markerFile.path))
    }
}
