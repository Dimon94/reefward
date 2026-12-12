import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowShowsBrokenSharedLinkAsUnidentifiedGapUntilRepaired() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let shared = project.appendingPathComponent(".agents/skills/alpha")
        let original = fixture.checkout.appendingPathComponent("alpha")
        try fixture.link(original, at: shared)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [:]], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let identity = fixture.localIdentity("alpha")
        let installed = LibraryFilter(host: .codex, status: .installed, workspace: project.path)
        XCTAssertTrue(model.readModel.matches(installed).contains(.skill(identity)))
        let before = try invocationTree(fixture.directory)

        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Codex 在项目 project", exact: false)
        XCTAssertNil(driver.find { $0.hasPrefix("入口盘点不完整") })
        XCTAssertNil(driver.find { $0 == "当前范围没有入口" })

        try FileManager.default.removeItem(at: shared)
        try fixture.link(project.appendingPathComponent("missing/alpha"), at: shared)
        XCTAssertTrue(fixture.exists(original.appendingPathComponent("SKILL.md")))
        let broken = try invocationTree(fixture.directory)
        try await driver.press("重查")
        let notice = try await driver.element("入口盘点不完整，不能断言当前范围没有入口。", exact: false)
        XCTAssertTrue(driver.label(of: notice).contains("无身份缺口"))
        XCTAssertNil(driver.find { $0 == "当前范围没有入口" })
        _ = try await driver.element("复制路径 \(shared.path)")
        for impact in ["Codex（所选） · 已确认可达", "Pi（未选消费者） · 候选 Pi 1.9.1 · 不计安装、不授予写权",
                       "Antigravity（未选消费者） · 已确认可达",
                       "Antigravity（未选消费者） · 候选 Antigravity ACP 1.5.25 · 不计安装、不授予写权"] {
            _ = try await driver.element(impact, exact: false)
        }
        _ = try await driver.element("恢复方向 · ", exact: false)
        let gap = try XCTUnwrap(model.readModel.entryInventory.unidentifiedGaps.first { $0.asFoundPath == shared.path })
        XCTAssertFalse(model.readModel.matches(installed).contains(.skill(identity)))
        XCTAssertTrue(gap.registrations.isEmpty)
        XCTAssertNil(gap.identity)
        try await attachSkillSurfaceWindow(driver, named: "broken-link-gap-surface")
        print("LIB03 recover · 断链后调用面：盘点不完整提示指向 \(gap.asFoundPath)；宿主 \(gap.hostImpacts.map { "\($0.host.displayName)=\($0.reachDescription)" })")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }

        _ = try await driver.element("无身份入口缺口")
        _ = try await driver.element(shared.path)
        for impact in ["Codex · 已确认可达", "Pi · 候选 Pi 1.9.1 · 不计安装、不授予写权", "Antigravity · 已确认可达",
                       "Antigravity · 候选 Antigravity ACP 1.5.25 · 不计安装、不授予写权"] {
            _ = try await driver.element(impact)
        }
        _ = try await driver.element("依据 ", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "broken-link-gap-main", main: true)
        XCTAssertEqual(try invocationTree(fixture.directory), broken)

        XCTAssertNil(driver.find { $0 == "调用面 alpha" })
        try FileManager.default.removeItem(at: shared)
        try fixture.link(original, at: shared)
        try await driver.openSurface("调用面 beta", model: model)
        try await driver.waitFor("修复后重查清除缺口") {
            model.canInspectInvocationSurface && model.readModel.entryInventory.unidentifiedGaps.isEmpty ? () : nil
        }
        _ = try await driver.element("当前范围没有入口")
        XCTAssertNil(driver.find { $0.hasPrefix("入口盘点不完整") })
        try await attachSkillSurfaceWindow(driver, named: "complete-empty-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertNil(driver.find { $0 == "无身份入口缺口" })
        XCTAssertTrue(model.readModel.matches(installed).contains(.skill(identity)))
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Codex 在项目 project", exact: false)
        XCTAssertNil(driver.find { $0.hasPrefix("入口盘点不完整") })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 recover · 断链后主窗不计安装；修复后经完整盘点缺口清除、安装恢复；已接管但无任何档位的 beta 完整盘点后仍报「当前范围没有入口」；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowKeepsSameTailSharedLinksDistinct() async throws {
        let fixture = try makeFixture()
        let original = fixture.checkout.appendingPathComponent("alpha")
        let links = ["a", "b"].map { fixture.home.appendingPathComponent(".agents/skills/\($0)/x/y/alpha") }
        for link in links { try fixture.link(original, at: link) }
        try await seedInvocationRegistry(fixture, levels: [:], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)
        for root in ["a", "b"] {
            let title = try await driver.element("…/\(root)/x/y/alpha", exact: false)
            print("LIB03 same-tail · \(driver.label(of: title))")
        }
        for link in links { _ = try await driver.element("复制路径 \(link.path)") }
        try await attachSkillSurfaceWindow(driver, named: "same-tail-shared-links")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 same-tail · a/x/y/alpha 与 b/x/y/alpha 摘要按完整路径区分，盘点零写")
    }

    @MainActor
    func testMainWindowKeepsBothConflictsForDisabledPathOccupiedByUnmarkedDirectory() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let occupied = fixture.projection(.codex, "alpha")
        try fixture.writeSkill("alpha", body: "User copy", at: occupied.appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [identity: [.codex: .disabled]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)
        let conflicts = try await driver.waitFor("停用路径两条冲突") { () -> [HostProjectionConflict]? in
            guard model.canInspectInvocationSurface,
                  let row = model.readModel.managedSkills.first(where: { $0.id == identity }) else { return nil }
            let found = row.conflicts.filter { $0.host == .codex && $0.targetPath == occupied.path }
            return Set(found.map(\.reason)) == [.unmanagedTargetExists, .projectionRetained] ? found : nil
        }
        for conflict in conflicts {
            _ = try await driver.element("Codex · \(occupied.path)\n\(conflict.recoverySuggestion)")
        }
        try await attachSkillSurfaceWindow(driver, named: "disabled-double-conflict", main: true)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 disabled · 同一 Codex 路径两条冲突均显示：\(conflicts.map(\.recoverySuggestion))；盘点零写")
    }
}
