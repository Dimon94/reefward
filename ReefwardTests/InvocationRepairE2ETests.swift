import Combine
import Foundation
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationInspectionDoesNotOfferSyncForDiscoveredChanges() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .direct], beta: [.pi: .direct]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        XCTAssertTrue(model.projectionConflicts.isEmpty)

        let codex = fixture.projection(.codex, "alpha")
        let pi = fixture.projection(.pi, "beta")
        let body = codex.appendingPathComponent("SKILL.md")
        let notes = pi.appendingPathComponent("notes.txt")
        let protected = [codex, pi].map { $0.appendingPathComponent(ManagedOwnershipMarker.fileName) } +
            ["alpha/SKILL.md", "beta/SKILL.md"].map { fixture.checkout.appendingPathComponent($0) }
        let protectedBytes = try protected.map { try Data(contentsOf: $0) }
        let edited = try fixture.text(body) + "\nA 的本地正文\n"
        try fixture.write(edited, at: body)
        try fixture.write("B 的独有笔记\n", at: notes)
        let before = try invocationTree(fixture.directory)

        try await driver.openSurface("调用面 alpha", model: model)
        let conflicts = model.readModel.entryInventory.conflicts.filter { $0.reason == .projectionModified }
        XCTAssertEqual(Set(conflicts.map(\.targetPath)), [body.path, notes.path])
        let review = "请核对变动路径并保留当前文件。"
        _ = try await driver.element(review, exact: false)
        try await driver.press("完整路径、归属与依据")
        _ = try await driver.element("依据 \(body.path)", exact: false)
        try driver.scrollDetail(to: 0.64)
        try await attachSkillSurfaceWindow(driver, named: "inventory-modified-path")
        var rechecked = false
        let inspection = model.$activeRun.sink { if $0 == .invocationInspection { rechecked = true } }
        defer { inspection.cancel() }
        try await driver.press("重查")
        try await driver.waitFor("只读重查结束") { rechecked && model.canInspectInvocationSurface ? () : nil }
        _ = try await driver.element(review, exact: false)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        XCTAssertTrue(model.readModel.managedSkill(for: alpha)?.conflicts.contains { $0.targetPath == body.path } == true)
        try await attachSkillSurfaceWindow(driver, named: "inventory-modified-main", main: true)

        let retry = driver.find { $0 == "重试同步" } != nil
        if retry {
            try await driver.press("重试同步")
            try await driver.waitFor("隔离夹具中同步已调和") {
                model.canInspectInvocationSurface && !fixture.exists(notes) ? () : nil
            }
        }
        let bodyPreserved = try fixture.text(body) == edited
        let notesPreserved = fixture.exists(notes) && (try? fixture.text(notes)) == "B 的独有笔记\n"
        let protectedPreserved = try protected.map { try Data(contentsOf: $0) } == protectedBytes
        let treePreserved = try invocationTree(fixture.directory) == before
        print("LIB03 retry · 盘点后行内重试 \(retry) · A 正文保留 \(bodyPreserved) · B 笔记保留 \(notesPreserved) · 标记及原件字节相同 \(protectedPreserved) · 目录零写 \(treePreserved)")
        XCTAssertFalse(retry)
        XCTAssertTrue(bodyPreserved && notesPreserved && protectedPreserved && treePreserved)
    }

    @MainActor
    func testInvocationRecheckRefreshesSourcedTitleAndNativeCommand() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let body = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        let link = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(body.deletingLastPathComponent(), at: link)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        try await driver.openSurface("调用面 alpha", model: model)
        _ = try await driver.element("调用面 · alpha")
        _ = try await driver.element("$alpha")

        try fixture.writeSkill("delta", at: body)
        let before = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("来源条目已用新名称发布") {
            model.canInspectInvocationSurface && model.readModel.skillEntry(for: identity)?.displayName == "delta" ? () : nil
        }
        let command = try await driver.element("$delta")
        let title = try XCTUnwrap(driver.find { $0.hasPrefix("调用面 · ") })
        print("LIB03 sourced rename · \(driver.label(of: title)) · \(driver.label(of: command)) · Git 路径仍为 alpha")
        XCTAssertEqual(driver.label(of: title), "调用面 · delta")
        XCTAssertNil(driver.find { $0 == "$alpha" })
        _ = try await driver.element("复制路径 \(link.path)")
        try await driver.press("复制命令 $delta")
        XCTAssertEqual(driver.pasteboard.string(forType: .string), "$delta")
        try await attachSkillSurfaceWindow(driver, named: "sourced-rename-recheck")
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testInvocationInventoryShowsRuleWithoutInventingMissingIndexTarget() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        await model.start()
        let host = AgentHost.antigravity
        let profile = try XCTUnwrap(HostProfiles.all.first { $0.host == host })
        let rule = try XCTUnwrap(DiscoveryRuleImpact(profile: profile, home: fixture.home))
        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.indexHealthByHost[host]?.state, .notGenerated)
        XCTAssertFalse(model.readModel.entryInventory.entries.contains { $0.kind == .ruleSegment })

        try fixture.write("个人规则\n", at: rule.file)
        _ = try DiscoveryRule.reconcile(rule, wantsRule: true)
        XCTAssertFalse(fixture.exists(rule.indexEntry.deletingLastPathComponent()))
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()

        let inventory = model.readModel.entryInventory
        XCTAssertEqual(model.readModel.indexHealthByHost[host]?.state, .notGenerated)
        let entry = try XCTUnwrap(inventory.entries.first { $0.kind == .ruleSegment })
        print("LIB03 rule · 无按需项或索引目录 · 实际目标 \(entry.canonicalTarget ?? "无") · 恢复 \(entry.recovery ?? "无")")
        XCTAssertEqual(entry.asFoundPath, rule.file.path)
        XCTAssertEqual(entry.hostImpacts.map(\.authority), [.verified(.reefward)])
        XCTAssertTrue(entry.pathEvidence.contains { $0.location == rule.indexEntry.path })
        XCTAssertNil(entry.canonicalTarget)
        XCTAssertTrue(entry.recovery?.contains("复核") == true)
        XCTAssertTrue(inventory.conflicts.isEmpty)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }
}
