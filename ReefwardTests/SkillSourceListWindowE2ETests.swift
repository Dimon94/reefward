import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSourceListFirstChangeTakesOverWithoutPanel() async throws {
        let fixture = try makeFixture()
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        try fixture.link(original.deletingLastPathComponent(), at: fixture.projection(.claude, "alpha"))
        let (model, driver) = try await openSourceList(fixture, installed: ["claude", "codex"])
        defer { driver.close() }
        let bytes = try Data(contentsOf: original)

        try await driver.choose("仅手动", in: "仅手动")
        try await driver.waitFor("改档生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: fixture.localIdentity("alpha")) != nil ? () : nil
        }

        let managed = try XCTUnwrap(model.readModel.managedSkill(for: fixture.localIdentity("alpha")))
        XCTAssertEqual(managed.levelsByHost, [.claude: .manualOnly])
        XCTAssertEqual(managed.conflicts, [])
        XCTAssertNil(driver.window.attachedSheet)
        XCTAssertNil(driver.find { $0 == "继续" })
        XCTAssertTrue(try fixture.text(fixture.projection(.claude, "alpha").appendingPathComponent("SKILL.md"))
            .contains("disable-model-invocation: true"))
        XCTAssertThrowsError(try fixture.linkTarget(fixture.projection(.claude, "alpha")))
        XCTAssertFalse(fixture.exists(fixture.index(.claude, "SKILL.md")))
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")
    }

    @MainActor
    func testSourceListAsksOnceBeforeChangingSharedEntry() async throws {
        let fixture = try makeFixture()
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        let (model, driver) = try await openSourceList(fixture, installed: ["codex"])
        defer { driver.close() }
        let link = try fixture.linkTarget(shared)

        try await driver.choose("仅手动", in: "仅手动")
        try await driver.press("取消")
        XCTAssertFalse(fixture.exists(fixture.registry))
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        try await driver.waitFor("档位不变") { driver.popup(containing: "仅手动")?.titleOfSelectedItem == "常驻自动" ? () : nil }

        try await driver.choose("仅手动", in: "仅手动")
        try await driver.press("继续")
        try await driver.waitFor("同意后生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: fixture.localIdentity("alpha")) != nil ? () : nil
        }
        XCTAssertEqual(model.readModel.managedSkill(for: fixture.localIdentity("alpha"))?.levelsByHost, [.codex: .manualOnly])
        XCTAssertTrue(fixture.exists(fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md")))
        XCTAssertFalse(fixture.exists(fixture.projection(.pi, "alpha")))
        XCTAssertEqual(try fixture.linkTarget(shared), link)

        try await driver.choose("按需搜索", in: "仅手动")
        try await driver.waitFor("再次改档不询问") {
            model.activeRun == nil &&
                model.readModel.managedSkill(for: fixture.localIdentity("alpha"))?.levelsByHost == [.codex: .indexed] ? () : nil
        }
        XCTAssertNil(driver.find { $0 == "继续" })
        XCTAssertNil(model.pendingExposureChange)
        XCTAssertTrue(fixture.exists(fixture.index(.codex, "SKILL.md")))
    }

    @MainActor
    private func openSourceList(
        _ fixture: Fixture, installed commands: [String]
    ) async throws -> (AppModel, SkillSurfaceWindowDriver) {
        for command in commands {
            let url = fixture.home.appendingPathComponent(".local/bin/\(command)")
            try fixture.write("#!/bin/sh\n", at: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let model = fixture.model()
        await model.start()
        let driver = SkillSurfaceWindowDriver(rootView: SkillSourceList(model: model))
        _ = try await driver.waitFor("技能行") { driver.popup(containing: "仅手动") }
        return (model, driver)
    }
}
