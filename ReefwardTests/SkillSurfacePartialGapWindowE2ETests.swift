import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowKeepsHealthyLinkAndListsBrokenSiblingGap() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let original = fixture.checkout.appendingPathComponent("alpha")
        let linkA = project.appendingPathComponent(".agents/skills/alpha")
        let linkB = project.appendingPathComponent(".claude/skills/alpha")
        try fixture.link(original, at: linkA)
        try fixture.link(original, at: linkB)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [:]], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let identity = fixture.localIdentity("alpha")
        let installed = LibraryFilter(host: .codex, status: .installed, workspace: project.path)
        let before = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("入口 2 个", exact: false)
        _ = try await driver.element("复制路径 \(linkB.path)")

        try FileManager.default.removeItem(at: linkB)
        try fixture.link(project.appendingPathComponent("missing/alpha"), at: linkB)
        let broken = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("选中时所见路径已成无身份缺口 · 不计入口")
        _ = try await driver.element("Codex 在项目 project 有已确认入口", exact: false)
        _ = try await driver.element("入口 1 个", exact: false)
        _ = try await driver.element("复制路径 \(linkA.path)")
        _ = try await driver.element("复制路径 \(linkB.path)")
        _ = try await driver.element("Claude Code（未选消费者）", exact: false)
        _ = try await driver.element("恢复方向 · ", exact: false)
        _ = try await driver.element("无身份缺口 · ", exact: false)
        XCTAssertNil(driver.find { $0.hasPrefix("入口 1 个") && $0.contains("Claude Code") })
        XCTAssertNil(driver.find { $0.hasPrefix("入口盘点不完整") })
        let gap = try XCTUnwrap(model.readModel.entryInventory.unidentifiedGaps.first { $0.asFoundPath == linkB.path })
        XCTAssertNil(gap.identity)
        XCTAssertTrue(gap.registrations.isEmpty)
        XCTAssertTrue(model.readModel.matches(installed).contains(.skill(identity)))
        try await attachSkillSurfaceWindow(driver, named: "partial-broken-link-surface")
        try await driver.choose("仅个人范围", in: "仅个人范围")
        try await driver.waitFor("个人范围不显示项目缺口") {
            driver.find { $0 == "选中时所见路径已成无身份缺口 · 不计入口" } == nil ? () : nil
        }
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("选中时所见路径已成无身份缺口 · 不计入口")
        XCTAssertEqual(try invocationTree(fixture.directory), broken)
        print("LIB03 recover · A 正常 B 断链：保留 A 已确认入口 1 个，单列 B \(gap.asFoundPath)；宿主 \(gap.hostImpacts.map { "\($0.host.displayName)=\($0.reachDescription)" })")

        try FileManager.default.removeItem(at: linkB)
        try fixture.link(original, at: linkB)
        try await driver.press("重查")
        _ = try await driver.element("入口 2 个", exact: false)
        XCTAssertNil(driver.find { $0 == "选中时所见路径已成无身份缺口 · 不计入口" })
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        try FileManager.default.removeItem(at: linkB)
        let removed = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("真移除后只剩 A") {
            model.canInspectInvocationSurface && model.readModel.entryInventory.unidentifiedGaps.isEmpty
                && driver.find { $0.hasPrefix("入口 1 个") } != nil ? () : nil
        }
        XCTAssertNil(driver.find { $0 == "选中时所见路径已成无身份缺口 · 不计入口" })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 recover · 修复 B 后入口 2 个；真移除 B 后无缺口、入口 1 个；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowKeepsMissingEnabledProjectionAsExpectedPath() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let expected = fixture.projection(.claude, "alpha")
        try await seedInvocationRegistry(fixture, levels: [identity: [.claude: .direct]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        try await driver.choose("Claude Code", in: "全部宿主")
        XCTAssertTrue(fixture.exists(expected.appendingPathComponent("SKILL.md")))
        try FileManager.default.removeItem(at: expected)
        let removed = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)
        _ = try await driver.element("登记的预期路径 · 未见实物")
        _ = try await driver.element("复制路径 \(expected.path)")
        _ = try await driver.element("Claude Code 登记路径缺失 · 不计入口、未确认可达")
        _ = try await driver.element("恢复方向 · ", exact: false)
        _ = try await driver.element("登记路径缺失 · ", exact: false)
        _ = try await driver.element("入口 0 个", exact: false)
        XCTAssertNil(driver.find { $0.contains("已确认可达 · ") })
        XCTAssertNil(driver.find { $0.contains("已登记停用") })
        XCTAssertNil(driver.find { $0.contains("消费者 Claude Code") })
        let entry = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == expected.path })
        XCTAssertNil(entry.canonicalTarget)
        XCTAssertEqual(entry.registrations.map(\.identity), [identity])
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == expected.path })
        XCTAssertEqual(model.readModel.visibilityClaims(for: identity).map(\.exposureLevel), [.direct])
        try await attachSkillSurfaceWindow(driver, named: "missing-enabled-projection-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 P2 · 启用中 Claude Code 专属目录缺失：单列预期路径、保留登记与缺件冲突、入口 0、未称可达；盘点零写")
    }
}
