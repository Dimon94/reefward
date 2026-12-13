import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowKeepsUnattributedBrokenSharedLinkGapUntilRechecked() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let original = fixture.directory.appendingPathComponent("loose/alpha")
        let link = project.appendingPathComponent(".agents/skills/alpha")
        try fixture.writeSkill("alpha", description: "来源不明共享原件", at: original.appendingPathComponent("SKILL.md"))
        try fixture.link(original, at: link)
        try await seedInvocationRegistry(fixture, levels: [:], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        try await driver.choose("来源不明", in: "全部来源")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Codex 在项目 project 有已确认入口", exact: false)
        _ = try await driver.element("复制路径 \(link.path)")

        try FileManager.default.removeItem(at: link)
        try fixture.link(project.appendingPathComponent("missing/alpha"), at: link)
        let broken = try invocationTree(fixture.directory)
        try await driver.press("重查")
        let notice = try await driver.element("入口盘点不完整，不能断言当前范围没有入口。", exact: false)
        XCTAssertTrue(driver.label(of: notice).contains("无身份缺口"))
        XCTAssertNil(driver.find { $0 == "无法定位原选择" })
        _ = try await driver.element("调用面 · alpha")
        _ = try await driver.element("复制路径 \(link.path)")
        for impact in ["Codex（所选） · 已确认可达", "Pi（未选消费者） · 候选 Pi 1.9.1 · 不计安装、不授予写权",
                       "Antigravity（未选消费者） · 候选 Antigravity ACP 1.5.25 · 不计安装、不授予写权"] {
            _ = try await driver.element(impact, exact: false)
        }
        _ = try await driver.element("恢复方向 · ", exact: false)
        XCTAssertNil(driver.find { $0.contains("有已确认入口") })
        let gap = try XCTUnwrap(model.readModel.entryInventory.unidentifiedGaps.first { $0.asFoundPath == link.path })
        XCTAssertNil(gap.identity)
        XCTAssertTrue(gap.registrations.isEmpty)
        XCTAssertFalse(model.readModel.unattributedInstallations.contains { $0.canonicalPath == original.path })
        try await attachSkillSurfaceWindow(driver, named: "unattributed-broken-link-surface")
        XCTAssertEqual(try invocationTree(fixture.directory), broken)
        print("LIB03 recover · 来源不明断链后详情保留 \(gap.asFoundPath)；宿主 \(gap.hostImpacts.map { "\($0.host.displayName)=\($0.reachDescription)" })")

        try FileManager.default.removeItem(at: link)
        try fixture.link(original, at: link)
        try await driver.press("重查")
        _ = try await driver.element("Codex 在项目 project 有已确认入口", exact: false)
        XCTAssertNil(driver.find { $0.hasPrefix("入口盘点不完整") })
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        try FileManager.default.removeItem(at: link)
        let removed = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("无法定位原选择")
        XCTAssertTrue(model.readModel.entryInventory.unidentifiedGaps.isEmpty)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 recover · 修复后重查恢复已确认入口；真移除后转重新选择；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowKeepsDisabledRegistrationWithoutCountingClearedPath() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let expected = fixture.projection(.codex, "alpha")
        try await seedInvocationRegistry(fixture, levels: [identity: [.codex: .disabled]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        XCTAssertFalse(fixture.exists(expected))
        let before = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)
        _ = try await driver.element("Codex 在个人范围未发现安装", exact: false)
        _ = try await driver.element("入口 0 个")
        _ = try await driver.element("当前范围没有入口")
        _ = try await driver.element("登记的预期路径 · 未见实物")
        _ = try await driver.element("复制路径 \(expected.path)")
        _ = try await driver.element("Codex 已登记停用 · 不计入口、未确认可达")
        XCTAssertNil(driver.find { $0.contains("已确认可达 · ") })
        XCTAssertNil(driver.find { $0.contains("消费者 Codex") })
        let entry = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == expected.path })
        XCTAssertNil(entry.canonicalTarget)
        XCTAssertTrue(entry.hostImpacts.isEmpty)
        XCTAssertEqual(entry.expectedHosts, [.codex])
        XCTAssertEqual(entry.registrations.map(\.identity), [identity])
        XCTAssertEqual(model.readModel.visibilityClaims(for: identity).map(\.exposureLevel), [.disabled])
        try await attachSkillSurfaceWindow(driver, named: "disabled-cleared-surface")
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        try fixture.writeSkill("alpha", body: "User copy", at: expected.appendingPathComponent("SKILL.md"))
        let retained = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("入口 1 个 · 个人 1 · 项目 0 · 消费者 Codex")
        _ = try await driver.element("Codex（所选） · 已确认可达", exact: false)
        XCTAssertNil(driver.find { $0 == "登记的预期路径 · 未见实物" })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), retained)
        print("LIB03 S5 · 停用且已清除：登记与预期路径保留、入口 0、未称可达；实有残留对照仍计入口 1；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowKeepsVanishedWorkspaceSelectionUntilChanged() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let projects = fixture.directory.appendingPathComponent("projects")
        let child = projects.appendingPathComponent("A")
        let entry = child.appendingPathComponent(".agents/skills/alpha")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        _ = try fixture.git(["init", "-b", "main"], at: child)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: entry)
        try await seedInvocationRegistry(fixture, levels: [identity: [.codex: .indexed]], roots: [projects], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        XCTAssertTrue(model.readModel.invocationWorkspaces.contains(child.path))
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(child.path, in: "仅个人范围")
        _ = try await driver.element("复制路径 \(entry.path)")

        try FileManager.default.removeItem(at: entry)
        let removed = try invocationTree(fixture.directory)
        try await driver.press("重查")
        let menu = try await driver.waitFor("范围菜单承接失效选择") { () -> NSPopUpButton? in
            guard model.canInspectInvocationSurface, !model.readModel.invocationWorkspaces.contains(child.path),
                  let menu = driver.popup(containing: "仅个人范围") else { return nil }
            return menu.titleOfSelectedItem == "范围已消失 · A" ? menu : nil
        }
        _ = try await driver.element("所选范围 \(child.path) 本轮未见入口或扫描根。结果仍按该范围计算，改选后此项消失。")
        _ = try await driver.element("复制路径 \(fixture.projection(.codex, "alpha").path)")
        XCTAssertNil(driver.find { $0 == "复制路径 \(entry.path)" })
        try await attachSkillSurfaceWindow(driver, named: "vanished-workspace-surface")
        try await driver.choose(projects.path, in: "仅个人范围")
        try await driver.waitFor("改选后失效项与说明消失") {
            menu.indexOfItem(withTitle: "范围已消失 · A") == -1 && driver.find { $0.hasPrefix("所选范围 ") } == nil ? () : nil
        }
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 scope · 子工作区最后入口移除后菜单承接「范围已消失 · A」，改选 projects 后消失；盘点零写")
    }
}
