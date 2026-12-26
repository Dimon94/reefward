import Darwin
import Foundation
import XCTest
@testable import Reefward

@MainActor
final class CCSwitchOneClickTakeoverE2ETests: XCTestCase {
    @MainActor
    private struct IsolatedSandbox {
        let root: URL
        let home: URL
        let appSupport: URL
        let binDir: URL
        let appsDir: URL

        init(hosts: [AgentHost]) throws {
            let fm = FileManager.default
            root = fm.temporaryDirectory.appendingPathComponent("reefward-ccswitch-e2e-\(UUID().uuidString)", isDirectory: true)
            home = root.appendingPathComponent("home", isDirectory: true)
            appSupport = root.appendingPathComponent("app-support", isDirectory: true)
            binDir = root.appendingPathComponent("bin", isDirectory: true)
            appsDir = root.appendingPathComponent("apps", isDirectory: true)
            try fm.createDirectory(at: home, withIntermediateDirectories: true)
            try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

            for dir in [
                ".claude/skills",
                ".codex/skills",
                ".pi/agent/skills",
                ".gemini/config/skills",
                ".cursor/skills",
                ".cc-switch/skills",
                ".cc-switch/skill-backups"
            ] {
                try fm.createDirectory(at: home.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
            }
            for host in hosts {
                switch host {
                case .claude: try createExecutable(named: "claude")
                case .codex: try createExecutable(named: "codex")
                case .pi: try createExecutable(named: "pi")
                case .antigravity: try createExecutable(named: "agy")
                }
            }
        }

        private func createExecutable(named name: String) throws {
            let url = binDir.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func writeMasterSkill(name: String, body: String, extraFile: (String, String)? = nil) throws -> URL {
            let dir = home.appendingPathComponent(".cc-switch/skills/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try body.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            if let extra = extraFile {
                try extra.1.write(to: dir.appendingPathComponent(extra.0), atomically: true, encoding: .utf8)
            }
            return dir
        }

        func symlinkSkill(name: String, toHost host: AgentHost, relative: Bool = false) throws -> URL {
            let hostDir = CCSwitchTakeoverProvider.hostSkillDirectory(for: host, homeDirectory: home)
            try FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
            let entry = hostDir.appendingPathComponent(name)
            let master = home.appendingPathComponent(".cc-switch/skills/\(name)")
            let destination: String
            if relative {
                switch host {
                case .claude, .codex:
                    destination = "../../.cc-switch/skills/\(name)"
                case .pi, .antigravity:
                    destination = "../../../.cc-switch/skills/\(name)"
                }
            } else {
                destination = master.path
            }
            try FileManager.default.createSymbolicLink(atPath: entry.path, withDestinationPath: destination)
            return entry
        }

        func copySkill(name: String, toHost host: AgentHost) throws -> URL {
            let hostDir = CCSwitchTakeoverProvider.hostSkillDirectory(for: host, homeDirectory: home)
            try FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
            let entry = hostDir.appendingPathComponent(name, isDirectory: true)
            let master = home.appendingPathComponent(".cc-switch/skills/\(name)", isDirectory: true)
            try FileManager.default.copyItem(at: master, to: entry)
            return entry
        }

        func makeAppModel(
            faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil
        ) -> AppModel {
            AppModel(
                homeDirectory: home,
                persistence: Persistence(directoryURL: appSupport),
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

    func testFourHostsTakeoverPreservesMasterBackupsAndCursorAndSupportsUndo() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude, .codex, .pi, .antigravity])
        defer { sandbox.cleanup() }
        let fm = FileManager.default

        let alphaMaster = try sandbox.writeMasterSkill(
            name: "alpha-skill",
            body: "---\nname: alpha-skill\ndescription: Alpha skill\n---\n# Alpha\n",
            extraFile: ("notes.txt", "alpha-data")
        )
        let manualMaster = try sandbox.writeMasterSkill(
            name: "manual-skill",
            body: "---\nname: manual-skill\ndescription: Manual only\ndisable-model-invocation: true\n---\n# Manual\n"
        )
        let alphaHashBefore = try TakeoverContentHash.contentHash(of: alphaMaster)
        let manualHashBefore = try TakeoverContentHash.contentHash(of: manualMaster)

        let claudeAlpha = try sandbox.symlinkSkill(name: "alpha-skill", toHost: .claude, relative: true)
        let codexAlpha = try sandbox.symlinkSkill(name: "alpha-skill", toHost: .codex, relative: false)
        let piAlpha = try sandbox.symlinkSkill(name: "alpha-skill", toHost: .pi, relative: true)
        let agyAlpha = try sandbox.copySkill(name: "alpha-skill", toHost: .antigravity)

        _ = try sandbox.symlinkSkill(name: "manual-skill", toHost: .claude, relative: true)
        _ = try sandbox.symlinkSkill(name: "manual-skill", toHost: .codex, relative: true)

        let claudeLinkBefore = try fm.destinationOfSymbolicLink(atPath: claudeAlpha.path)
        let codexLinkBefore = try fm.destinationOfSymbolicLink(atPath: codexAlpha.path)
        let piLinkBefore = try fm.destinationOfSymbolicLink(atPath: piAlpha.path)

        let cursorEntry = sandbox.home.appendingPathComponent(".cursor/skills/alpha-skill")
        try fm.createSymbolicLink(atPath: cursorEntry.path, withDestinationPath: alphaMaster.path)
        let cursorLinkBefore = try fm.destinationOfSymbolicLink(atPath: cursorEntry.path)

        let backupSentinel = sandbox.home.appendingPathComponent(".cc-switch/skill-backups/keep.txt")
        try "keep-backup".write(to: backupSentinel, atomically: true, encoding: .utf8)
        let configSentinel = sandbox.home.appendingPathComponent(".cc-switch/config.json")
        try "{\"version\":1}".write(to: configSentinel, atomically: true, encoding: .utf8)

        let model = sandbox.makeAppModel()
        await model.start()
        let initialState = model.takeoverState(for: .ccSwitch)
        XCTAssertEqual(initialState.inventory.actionableCount, 2)
        XCTAssertTrue(initialState.showsBanner)
        XCTAssertTrue(initialState.showsSettingsAction)

        let journal = await model.startOneClickTakeover(for: .ccSwitch)
        XCTAssertEqual(journal?.status, .completed)
        XCTAssertEqual(journal?.toolName, "CC Switch")
        XCTAssertEqual(journal?.completedCount, 2)
        XCTAssertEqual(journal?.failedSkills.count, 0)

        let ccJournalPath = sandbox.appSupport.appendingPathComponent("cc-switch-takeover-journal.json").path
        let magpieJournalPath = sandbox.appSupport.appendingPathComponent("magpie-takeover-journal.json").path
        XCTAssertTrue(fm.fileExists(atPath: ccJournalPath))
        XCTAssertFalse(fm.fileExists(atPath: magpieJournalPath))

        XCTAssertEqual(try TakeoverContentHash.contentHash(of: alphaMaster), alphaHashBefore)
        XCTAssertEqual(try TakeoverContentHash.contentHash(of: manualMaster), manualHashBefore)
        XCTAssertEqual(try String(contentsOf: backupSentinel, encoding: .utf8), "keep-backup")
        XCTAssertEqual(try String(contentsOf: configSentinel, encoding: .utf8), "{\"version\":1}")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: cursorEntry.path), cursorLinkBefore)

        let alphaRecord = try XCTUnwrap(journal?.skills.first(where: { $0.skillName == "alpha-skill" }))
        let manualRecord = try XCTUnwrap(journal?.skills.first(where: { $0.skillName == "manual-skill" }))
        XCTAssertEqual(alphaRecord.originalContentSHA256, alphaHashBefore)
        XCTAssertEqual(alphaRecord.hostEntries?.count, 4)
        let relocatedAlpha = try XCTUnwrap(alphaRecord.relocatedSourcePath)
        let relocatedManual = try XCTUnwrap(manualRecord.relocatedSourcePath)
        XCTAssertEqual(try TakeoverContentHash.contentHash(of: URL(fileURLWithPath: relocatedAlpha)), alphaHashBefore)
        XCTAssertEqual(try TakeoverContentHash.contentHash(of: URL(fileURLWithPath: relocatedManual)), manualHashBefore)

        for host in [AgentHost.claude, .codex, .pi, .antigravity] {
            let marker = ProjectionDisk(home: sandbox.home).roots[host]!.appendingPathComponent("alpha-skill/\(ManagedOwnershipMarker.fileName)").path
            XCTAssertTrue(fm.fileExists(atPath: marker), "Missing managed projection for \(host)")
        }
        let managedAlpha = model.readModel.managedSkills.first(where: { $0.displayName == "alpha-skill" })
        XCTAssertEqual(managedAlpha?.levelsByHost[.claude], .indexed)
        XCTAssertEqual(managedAlpha?.levelsByHost[.antigravity], .indexed)
        let managedManual = model.readModel.managedSkills.first(where: { $0.displayName == "manual-skill" })
        XCTAssertEqual(managedManual?.levelsByHost[.claude], .manualOnly)

        XCTAssertEqual(model.auditHistory.items.first?.record.takeoverSummary?.toolName, "CC Switch")
        XCTAssertEqual(model.auditHistory.items.first?.takeoverBackupPath, journal?.backupDirectory)
        XCTAssertTrue(model.takeoverState(for: .ccSwitch).inventory.isEmpty)

        let undone = await model.undoOneClickTakeover(for: .ccSwitch)
        XCTAssertNil(model.takeoverState(for: .ccSwitch).error)
        XCTAssertEqual(undone?.status, .undone)
        XCTAssertTrue(model.readModel.managedSkills.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: relocatedAlpha))
        XCTAssertFalse(fm.fileExists(atPath: relocatedManual))

        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: claudeAlpha.path), claudeLinkBefore)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: codexAlpha.path), codexLinkBefore)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: piAlpha.path), piLinkBefore)

        var agyInfo = stat()
        XCTAssertEqual(lstat(agyAlpha.path, &agyInfo), 0)
        XCTAssertEqual(agyInfo.st_mode & S_IFMT, S_IFDIR)
        XCTAssertEqual(try TakeoverContentHash.contentHash(of: agyAlpha), alphaHashBefore)
        XCTAssertFalse(fm.fileExists(atPath: agyAlpha.appendingPathComponent(ManagedOwnershipMarker.fileName).path))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: cursorEntry.path), cursorLinkBefore)
    }

    func testSkipsExternalSymlinksMismatchedCopiesAndIgnoresUnmanagedFolders() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude, .antigravity])
        defer { sandbox.cleanup() }
        let fm = FileManager.default

        _ = try sandbox.writeMasterSkill(
            name: "valid-skill",
            body: "---\nname: valid-skill\ndescription: Valid\n---\n# Valid\n"
        )
        _ = try sandbox.symlinkSkill(name: "valid-skill", toHost: .claude)

        _ = try sandbox.writeMasterSkill(
            name: "external-link-skill",
            body: "---\nname: external-link-skill\ndescription: Master\n---\n# Master\n"
        )
        let outsideDir = sandbox.root.appendingPathComponent("outside-skill", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try "---\nname: external-link-skill\n---\n# Outside\n".write(
            to: outsideDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let externalHostEntry = sandbox.home.appendingPathComponent(".claude/skills/external-link-skill")
        try fm.createSymbolicLink(atPath: externalHostEntry.path, withDestinationPath: outsideDir.path)

        _ = try sandbox.writeMasterSkill(
            name: "diverged-copy",
            body: "---\nname: diverged-copy\ndescription: Master\n---\n# Master\n"
        )
        let divergedEntry = sandbox.home.appendingPathComponent(".gemini/config/skills/diverged-copy", isDirectory: true)
        try fm.createDirectory(at: divergedEntry, withIntermediateDirectories: true)
        try "---\nname: diverged-copy\n---\n# Modified locally\n".write(
            to: divergedEntry.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )

        let unmanagedDir = sandbox.home.appendingPathComponent(".claude/skills/unmanaged-local", isDirectory: true)
        try fm.createDirectory(at: unmanagedDir, withIntermediateDirectories: true)
        try "---\nname: unmanaged-local\n---\n# Local\n".write(
            to: unmanagedDir.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )

        let model = sandbox.makeAppModel()
        await model.start()
        let state = model.takeoverState(for: .ccSwitch)
        XCTAssertEqual(state.inventory.skills.map(\.name), ["valid-skill"])
        XCTAssertEqual(state.inventory.skippedSkills.count, 2)
        XCTAssertTrue(state.inventory.skippedSkills.contains(where: { $0.skillName == "external-link-skill" && $0.host == .claude }))
        XCTAssertTrue(state.inventory.skippedSkills.contains(where: { $0.skillName == "diverged-copy" && $0.host == .antigravity }))
        XCTAssertFalse(state.inventory.skippedSkills.contains(where: { $0.skillName == "unmanaged-local" }))

        let journal = await model.startOneClickTakeover(for: .ccSwitch)
        XCTAssertEqual(journal?.completedCount, 1)
        XCTAssertEqual(journal?.allSkippedSkills.count, 2)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: externalHostEntry.path), outsideDir.path)
        XCTAssertEqual(
            try String(contentsOf: divergedEntry.appendingPathComponent("SKILL.md"), encoding: .utf8),
            "---\nname: diverged-copy\n---\n# Modified locally\n"
        )
        XCTAssertTrue(fm.fileExists(atPath: unmanagedDir.appendingPathComponent("SKILL.md").path))
    }

    func testSkipsUninstalledHostAndHidesActionWhenEmpty() async throws {
        let sandbox = try IsolatedSandbox(hosts: [.claude])
        defer { sandbox.cleanup() }
        let fm = FileManager.default

        let emptyModel = sandbox.makeAppModel()
        await emptyModel.start()
        XCTAssertFalse(emptyModel.takeoverState(for: .ccSwitch).showsSettingsAction)
        XCTAssertFalse(emptyModel.takeoverState(for: .ccSwitch).showsBanner)

        _ = try sandbox.writeMasterSkill(
            name: "pi-only-skill",
            body: "---\nname: pi-only-skill\ndescription: Pi only\n---\n# Pi\n"
        )
        let piEntry = try sandbox.symlinkSkill(name: "pi-only-skill", toHost: .pi, relative: true)
        let piLinkBefore = try fm.destinationOfSymbolicLink(atPath: piEntry.path)

        let model = sandbox.makeAppModel()
        await model.start()
        XCTAssertTrue(model.takeoverState(for: .ccSwitch).inventory.isEmpty)
        XCTAssertFalse(model.takeoverState(for: .ccSwitch).showsSettingsAction)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: piEntry.path), piLinkBefore)
    }

    func testCrashRecoveryResumeAndUndoAtEveryCheckpoint() async throws {
        let fm = FileManager.default
        for checkpoint in TakeoverCheckpoint.allCases {
            let resumeSandbox = try IsolatedSandbox(hosts: [.claude, .antigravity])
            defer { resumeSandbox.cleanup() }

            let master = try resumeSandbox.writeMasterSkill(
                name: "crash-skill",
                body: "---\nname: crash-skill\ndescription: Crash test\n---\n# Crash\n"
            )
            let hashBefore = try TakeoverContentHash.contentHash(of: master)
            _ = try resumeSandbox.symlinkSkill(name: "crash-skill", toHost: .claude, relative: true)
            _ = try resumeSandbox.copySkill(name: "crash-skill", toHost: .antigravity)

            let firstRun = resumeSandbox.makeAppModel(faultInjector: { name, cp in
                if name == "crash-skill" && cp == checkpoint {
                    throw TakeoverError.interrupted(name, cp)
                }
            })
            await firstRun.start()
            _ = await firstRun.startOneClickTakeover(for: .ccSwitch)

            let relaunched = resumeSandbox.makeAppModel()
            await relaunched.start()
            let interruptedState = relaunched.takeoverState(for: .ccSwitch)
            XCTAssertEqual(interruptedState.journal?.status, .interrupted, "Checkpoint \(checkpoint) must report interrupted")
            XCTAssertEqual(interruptedState.journal?.incompleteSkills.first?.skillName, "crash-skill")
            XCTAssertTrue(interruptedState.showsBanner)
            XCTAssertTrue(interruptedState.showsSettingsAction)

            let resumed = await relaunched.resumeOneClickTakeover(for: .ccSwitch)
            XCTAssertEqual(resumed?.status, .completed, "Resume after \(checkpoint) should complete")
            let record = try XCTUnwrap(resumed?.skills.first)
            let relocated = try XCTUnwrap(record.relocatedSourcePath)
            XCTAssertEqual(try TakeoverContentHash.contentHash(of: URL(fileURLWithPath: relocated)), hashBefore)
            XCTAssertEqual(try TakeoverContentHash.contentHash(of: master), hashBefore)
        }

        for checkpoint in [TakeoverCheckpoint.beforeLegacyRevoke, .beforeProjectionInstall, .beforeRegistrySave] {
            let undoSandbox = try IsolatedSandbox(hosts: [.claude, .antigravity])
            defer { undoSandbox.cleanup() }

            let master = try undoSandbox.writeMasterSkill(
                name: "undo-crash",
                body: "---\nname: undo-crash\ndescription: Undo crash\n---\n# Undo\n"
            )
            let hashBefore = try TakeoverContentHash.contentHash(of: master)
            let claudeEntry = try undoSandbox.symlinkSkill(name: "undo-crash", toHost: .claude, relative: true)
            let agyEntry = try undoSandbox.copySkill(name: "undo-crash", toHost: .antigravity)
            let claudeLinkBefore = try fm.destinationOfSymbolicLink(atPath: claudeEntry.path)

            let firstRun = undoSandbox.makeAppModel(faultInjector: { name, cp in
                if name == "undo-crash" && cp == checkpoint {
                    throw TakeoverError.interrupted(name, cp)
                }
            })
            await firstRun.start()
            _ = await firstRun.startOneClickTakeover(for: .ccSwitch)

            let relaunched = undoSandbox.makeAppModel()
            await relaunched.start()
            let undone = await relaunched.undoOneClickTakeover(for: .ccSwitch)
            XCTAssertEqual(undone?.status, .undone, "Undo after \(checkpoint) should succeed")
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: claudeEntry.path), claudeLinkBefore)
            XCTAssertEqual(try TakeoverContentHash.contentHash(of: agyEntry), hashBefore)
            XCTAssertFalse(fm.fileExists(atPath: agyEntry.appendingPathComponent(ManagedOwnershipMarker.fileName).path))
        }
    }
}
