import AppKit
import Foundation
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testLocalFolderRegistrationAndHost() async throws {
        let fixture = try makeFixture()
        let folder = fixture.directory.appendingPathComponent("Local")
        let alpha = folder.appendingPathComponent("alpha")
        let alphaBody = alpha.appendingPathComponent("SKILL.md")
        let betaBody = folder.appendingPathComponent("beta/SKILL.md")
        let reference = alpha.appendingPathComponent("reference.md")
        try fixture.writeSkill("alpha", at: alphaBody)
        try fixture.writeSkill("beta", at: betaBody)
        try fixture.write("Local reference", at: reference)
        let alphaBytes = try Data(contentsOf: alphaBody)
        let betaBytes = try Data(contentsOf: betaBody)
        let cli = fixture.home.appendingPathComponent(".local/bin/codex")
        try fixture.write("#!/bin/sh\nexit 0\n", at: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let model = fixture.model()
        await model.start()
        let choices = try await model.previewLocalFolder(folder)
        XCTAssertEqual(choices.map(\.name), ["alpha", "beta"])
        let selected = try XCTUnwrap(choices.first)
        let library = try await model.preview(Selection(skill: selected, targets: [:]))
        guard case .stored = try await model.confirm(library) else { return XCTFail("应仅入库") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.projection(.codex, "alpha").path))

        let reopened = fixture.model()
        await reopened.start()
        XCTAssertEqual(reopened.readModel.projectScanRoots.map(\.canonicalPath), [alpha.path])
        XCTAssertNil(reopened.readModel.skillEntry(for: choices[1].id))
        let stored = try await reopened.previewRetainedSource(selected.id)
        XCTAssertEqual(stored.originalPath, alpha.path)
        let install = try await reopened.preview(Selection(skill: stored, targets: [.codex: .enabled(.indexed)]))
        guard case .installed(let result) = try await reopened.confirm(install) else { return XCTFail("应安装到 Codex") }
        XCTAssertTrue(result.indexVerified)
        let projected = fixture.projection(.codex, "alpha").appendingPathComponent("reference.md")
        XCTAssertEqual(Discovery.resolveCanonical(projected.path), reference.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.projection(.claude, "alpha").path))
        XCTAssertEqual(try Data(contentsOf: alphaBody), alphaBytes)
        XCTAssertEqual(try Data(contentsOf: betaBody), betaBytes)

        await reopened.previewExit(.disable(.codex), for: selected.id)
        await reopened.confirmExit()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.projection(.codex, "alpha").path))
        XCTAssertEqual(try Data(contentsOf: alphaBody), alphaBytes)
    }

    @MainActor
    func testLocalFolderRejectsReplacementBeforeConfirming() async throws {
        let fixture = try makeFixture()
        let folder = fixture.directory.appendingPathComponent("local-alpha")
        let body = folder.appendingPathComponent("SKILL.md")
        try fixture.writeSkill("alpha", at: body)
        let model = fixture.model()
        await model.start()
        let choices = try await model.previewLocalFolder(folder)
        let skill = try XCTUnwrap(choices.first)
        let preview = try await model.preview(Selection(skill: skill, targets: [:]))
        try FileManager.default.moveItem(at: folder, to: fixture.directory.appendingPathComponent("original"))
        try fixture.writeSkill("alpha", at: body)
        do {
            _ = try await model.confirm(preview)
            XCTFail("不得登记替换后的同名目录")
        } catch SourceInstallationError.sourceChanged(let path) {
            XCTAssertEqual(path, folder.path)
        }
        XCTAssertTrue(model.readModel.projectScanRoots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.registry.path))
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testTakeoverSelectsSecondCheckoutAndPreservesSharedEntry() async throws {
        let fixture = try makeFixture()
        let remote = "https://example.invalid/team/skills.git"
        let second = fixture.directory.appendingPathComponent("second")
        try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
        try fixture.git(["clone", fixture.checkout.path, second.path], at: fixture.directory)
        try fixture.git(["remote", "set-url", "origin", remote], at: second)
        let original = second.appendingPathComponent("alpha")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let dedicated = fixture.projection(.codex, "alpha")
        try fixture.link(original, at: shared)
        try fixture.link(original, at: dedicated)
        let model = fixture.model()
        await model.start()
        await model.addProjectScanRoot(fixture.checkout)
        await model.addProjectScanRoot(second)
        let id = SkillIdentity(sourceKey: try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote)),
                               repositoryRelativePath: "alpha")
        model.requestTakeover(for: id)
        XCTAssertEqual(model.pendingTakeoverPreview?.originalChoices.count, 2)
        XCTAssertNil(model.pendingTakeoverPreview?.selectedOriginal)
        model.requestTakeover(for: id, original: original.path, host: .codex)
        let preview = try XCTUnwrap(model.pendingTakeoverPreview)
        XCTAssertEqual(preview.installation?.replacedLink?.path, dedicated.path)
        XCTAssertTrue(preview.entries.contains { $0.asFoundPath == shared.path && $0.involvedHosts == [.codex, .pi, .antigravity] })

        try FileManager.default.removeItem(at: dedicated)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: dedicated)
        await model.confirmTakeover()
        XCTAssertNil(model.readModel.managedSkill(for: id))
        XCTAssertEqual(try fixture.linkTarget(dedicated), fixture.checkout.appendingPathComponent("alpha").path)

        try FileManager.default.removeItem(at: dedicated)
        try fixture.link(original, at: dedicated)
        await model.rescan()
        model.requestTakeover(for: id, original: original.path, host: .codex)
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: id)?.upstreamSkillCanonicalPath, original.path)
        XCTAssertEqual(model.readModel.visibilityClaims(for: id).map(\.host), [.codex])
        XCTAssertEqual(try fixture.linkTarget(shared), original.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.projection(.pi, "alpha").path))
        let marker = dedicated.appendingPathComponent(ManagedOwnershipMarker.fileName)
        XCTAssertEqual(try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: marker))
            .upstreamCheckoutCanonicalPath, second.path)
    }

    @MainActor
    func testBatchExposureNativeSelection() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        await model.start()
        await model.addProjectScanRoot(fixture.checkout)
        for name in ["alpha", "beta"] {
            model.requestTakeover(for: fixture.localIdentity(name), host: .codex)
            await model.confirmTakeover()
        }
        XCTAssertEqual(Set(model.readModel.managedSkills.map(\.displayName)), ["alpha", "beta"])
        let native = MagpiePreviewTests.NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }
        let batch = try await native.element("批量设档", in: native.host)
        XCTAssertEqual((batch as AnyObject).accessibilityPerformPress?(), true)
        let alpha = try await native.element("选择 alpha", in: native.host)
        XCTAssertEqual((alpha as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("已选 1 个技能", in: native.host)
        let deadline = ContinuousClock.now + .seconds(8)
        while model.activeRun != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(model.activeRun)
        let next = try await native.element("设置宿主和档位", in: native.host)
        XCTAssertEqual((next as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("批量设置宿主与档位", in: native.sheet)
        _ = try await native.element("为 1 个技能设置默认档位", in: native.sheet)
        add(try native.attachment("LIB06-主窗批量选择", XCTUnwrap(native.sheet)))
    }

    @MainActor
    func testBatchExposureUsesOnlyConfirmedRowsAndPreservesIndex() async throws {
        for mode in [SkillIndexMode.catalog, .cliTop5] {
            let fixture = try makeFixture()
            let model = fixture.model()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let gamma = fixture.localIdentity("gamma")
            await model.start()
            await model.addProjectScanRoot(fixture.checkout)
            for (id, host) in [(alpha, AgentHost.codex), (beta, .codex), (gamma, .claude)] {
                model.requestTakeover(for: id, host: host)
                await model.confirmTakeover()
                XCTAssertEqual(model.readModel.visibilityClaims(for: id).map(\.host), [host])
            }
            await model.setIndexMode(mode, for: .codex)
            let index = fixture.index(.codex, mode.dataFileName)
            let indexBefore = try Data(contentsOf: index)
            let registryBefore = try Data(contentsOf: fixture.registry)
            let betaFile = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md")
            let betaBefore = try Data(contentsOf: betaFile)
            let selection: [SkillIdentity: [AgentHost: TargetChoice]] = [
                gamma: [.codex: .enabled(.indexed), .claude: .disabled, .pi: .unselected],
                beta: [.codex: .enabled(.manualOnly)],
            ]
            await model.previewBatchExposure(selection)
            let original = try XCTUnwrap(model.pendingBatchExposure)
            XCTAssertEqual(original.eligible.count, 3)
            model.cancelBatchExposure()
            let cancelled = await model.confirmBatchExposure(original)
            XCTAssertFalse(cancelled.isEmpty)
            XCTAssertEqual(try Data(contentsOf: index), indexBefore)
            XCTAssertEqual(try Data(contentsOf: fixture.registry), registryBefore)

            await model.previewBatchExposure(selection)
            let stale = try XCTUnwrap(model.pendingBatchExposure)
            try fixture.writeSkill("beta", body: "Human edit", at: betaFile)
            let modified = try Data(contentsOf: betaFile)
            let rejected = await model.confirmBatchExposure(stale)
            XCTAssertFalse(rejected.isEmpty)
            XCTAssertEqual(try Data(contentsOf: fixture.registry), registryBefore)
            XCTAssertEqual(try Data(contentsOf: index), indexBefore)

            await model.previewBatchExposure(selection)
            let allowed = try XCTUnwrap(model.pendingBatchExposure)
            XCTAssertEqual(allowed.eligible.count, 2)
            XCTAssertNotNil(allowed.rows.first { $0.identity == beta }?.issue)
            let applied = await model.confirmBatchExposure(allowed)
            XCTAssertEqual(applied, [])
            XCTAssertEqual(try Data(contentsOf: betaFile), modified)
            XCTAssertEqual(try SkillIndexArtifact(bytes: Data(contentsOf: index), mode: mode).rows.map(\.name),
                           ["alpha", "beta", "gamma"])
            XCTAssertFalse(fixture.exists(fixture.projection(.claude, "gamma")))
            XCTAssertFalse(fixture.exists(fixture.projection(.pi, "gamma")))
            XCTAssertEqual(model.readModel.managedSkill(for: gamma)?.levelsByHost, [.claude: .disabled, .codex: .indexed])

            try betaBefore.write(to: betaFile)
            await model.previewBatchExposure([beta: [.codex: .enabled(.manualOnly)]])
            let manual = try XCTUnwrap(model.pendingBatchExposure)
            let manualResult = await model.confirmBatchExposure(manual)
            XCTAssertEqual(manualResult, [])
            XCTAssertEqual(try SkillIndexArtifact(bytes: Data(contentsOf: index), mode: mode).rows.map(\.name),
                           ["alpha", "gamma"])
            XCTAssertTrue(fixture.exists(betaFile))
        }
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testLocalFolderAliasAndScanBoundaries() async throws {
        let fixture = try makeFixture()
        let folder = fixture.directory.appendingPathComponent("Folder")
        let alias = fixture.directory.appendingPathComponent("Alias")
        let other = fixture.directory.appendingPathComponent("Other")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = fixture.model()
        await model.start()
        do {
            _ = try await model.previewLocalFolder(folder)
            XCTFail("空目录不应可选")
        } catch SourceInstallationError.noLocalSkills {}
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        do {
            _ = try await model.previewLocalFolder(folder)
            XCTFail("不可读目录必须阻断")
        } catch ProjectScanRootError.unavailable {}
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try fixture.writeSkill("alpha", at: folder.appendingPathComponent("SKILL.md"))
        try fixture.writeSkill("alpha", at: other.appendingPathComponent("SKILL.md"))
        try fixture.link(folder, at: alias)
        for path in [folder, alias, other] {
            let choices = try await model.previewLocalFolder(path)
            let selected = try XCTUnwrap(choices.first)
            let preview = try await model.preview(Selection(skill: selected, targets: [:]))
            guard case .stored = try await model.confirm(preview) else { return XCTFail("仅登记原件") }
        }
        let reopened = fixture.model()
        await reopened.start()
        XCTAssertEqual(reopened.readModel.projectScanRoots.map(\.canonicalPath).sorted(), [folder.path, other.path])
        let choices = try await reopened.previewLocalFolder(folder)
        let selected = try XCTUnwrap(choices.first)
        let choice = Selection(skill: selected, targets: [:])
        let moving = try await reopened.preview(choice)
        let registry = try Data(contentsOf: fixture.registry)
        let moved = fixture.directory.appendingPathComponent("Moved")
        try files.moveItem(at: folder, to: moved)
        do {
            _ = try await reopened.confirm(moving)
            XCTFail("不得登记已移走的原件")
        } catch SourceInstallationError.sourceChanged(let path) {
            XCTAssertEqual(path, folder.path)
        }
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registry)
        try files.moveItem(at: moved, to: folder)
        let restored = try await reopened.previewLocalFolder(folder)
        XCTAssertEqual(restored.first?.id, selected.id)
        let preview = try await reopened.preview(choice)
        try fixture.link(other.appendingPathComponent("SKILL.md"), at: folder.appendingPathComponent("outside.md"))
        do {
            _ = try await reopened.confirm(preview)
            XCTFail("不能接受目录外的引用")
        } catch SourceInstallationError.scanIncomplete {}
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registry)
    }

    @MainActor
    func testBatchRuleRequiresConfirmationAndKeepsUserText() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        try fixture.write("已有规则\r\n", at: rule)
        let original = try Data(contentsOf: rule)
        await model.start()
        await model.addProjectScanRoot(fixture.checkout)
        let alpha = fixture.localIdentity("alpha")
        model.requestTakeover(for: alpha, host: .codex)
        await model.confirmTakeover()
        let choice: [SkillIdentity: [AgentHost: TargetChoice]] = [alpha: [.antigravity: .enabled(.indexed)]]
        let before = try Data(contentsOf: fixture.registry)
        await model.previewBatchExposure(choice)
        XCTAssertEqual(model.pendingBatchExposure?.eligible.first?.installation?.rule?.file, rule)
        model.cancelBatchExposure()
        XCTAssertEqual(try Data(contentsOf: rule), original)
        XCTAssertEqual(try Data(contentsOf: fixture.registry), before)
        await model.previewBatchExposure(choice)
        let confirmed = try XCTUnwrap(model.pendingBatchExposure)
        let errors = await model.confirmBatchExposure(confirmed)
        XCTAssertEqual(errors, [])
        let text = try fixture.text(rule)
        XCTAssertTrue(Data(text.utf8).starts(with: original))
        XCTAssertEqual(text.components(separatedBy: fixture.index(.antigravity, "SKILL.md").path).count, 2)
        XCTAssertTrue(fixture.exists(fixture.projection(.antigravity, "alpha")))
        XCTAssertFalse(fixture.exists(fixture.projection(.antigravity, "beta")))
    }
}
