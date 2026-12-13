import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowChecksBrokenSelectedPathsInCatalog() async throws {
        for hasSibling in [false, true] { try await verifyBrokenSelectedIndex(.catalog, hasSibling: hasSibling) }
    }

    @MainActor
    func testSkillSurfaceWindowChecksBrokenSelectedPathsInCLIIndex() async throws {
        for hasSibling in [false, true] { try await verifyBrokenSelectedIndex(.cliTop5, hasSibling: hasSibling) }
    }

    @MainActor
    private func verifyBrokenSelectedIndex(_ mode: SkillIndexMode, hasSibling: Bool) async throws {
        let fixture = try makeFixture()
        let host = AgentHost.codex
        let project = fixture.directory.appendingPathComponent("project")
        let other = fixture.directory.appendingPathComponent("other")
        let original = (hasSibling ? fixture.directory.appendingPathComponent("loose") : fixture.checkout)
            .appendingPathComponent("alpha")
        let a = project.appendingPathComponent(".agents/skills/alpha")
        let b = project.appendingPathComponent(".agents/skills/sibling")
        let otherLink = other.appendingPathComponent(".agents/skills/alpha")
        let foreign = fixture.checkout.appendingPathComponent("gamma")
        let body = a.appendingPathComponent("SKILL.md").path
        let siblingBody = b.appendingPathComponent("SKILL.md").path
        let otherBody = otherLink.appendingPathComponent("SKILL.md").path
        let shot = "repair40-\(hasSibling ? "sibling" : "git")-\(mode.rawValue)"
        let modeTitle = mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
        let pathFact = "原路径收录"
        let pathIncluded = "\(pathFact) 已收录 \(modeTitle)"
        let index = fixture.index(host, mode.dataFileName)
        let piIndex = fixture.index(.pi, "catalog.tsv")
        let marker = index.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)

        if hasSibling {
            try fixture.writeSkill("alpha", at: original.appendingPathComponent("SKILL.md"))
            try fixture.link(original, at: b)
        }
        try fixture.link(original, at: a)
        try fixture.link(foreign, at: otherLink)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [host: .indexed, .pi: .indexed]],
                                         roots: hasSibling ? [project, other] : [project, other, fixture.checkout],
                                         checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        await model.setIndexMode(mode, for: host)
        let betaBody = fixture.projection(host, "beta").appendingPathComponent("SKILL.md").path
        let piBetaBody = fixture.projection(.pi, "beta").appendingPathComponent("SKILL.md").path
        let rows = [("beta", betaBody), ("alpha", body), ("gamma", otherBody)]
        try writeInvocationIndex(rows, host: host, mode: mode, fixture: fixture)
        try writeInvocationIndex([("beta", piBetaBody), ("alpha", body)], host: .pi, mode: .catalog, fixture: fixture)

        try await driver.choose(host.displayName, in: "全部宿主")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("磁盘收录 已收录 \(modeTitle)")
        let initial = model.readModel
        let node: SkillDirectoryNode = if hasSibling {
            .unattributedInstallation(try XCTUnwrap(initial.unattributedInstallations.first { $0.canonicalPath == original.path }).id)
        } else {
            .skill(fixture.localIdentity("alpha"))
        }
        let selection = SkillSurfaceSelection(node: node, name: "alpha", host: host,
                                              originalPaths: initial.unattributedEntryPaths(for: node),
                                              entryPaths: initial.installationEntryPaths(for: node))
        XCTAssertTrue((hasSibling ? selection.originalPaths : selection.entryPaths).contains(a.path))

        func recheck(_ stage: String, ready: (SkillReadModel) -> Bool) async throws -> SkillReadModel {
            let before = try invocationTree(fixture.directory)
            try await driver.press("重查")
            try await driver.waitFor(stage) {
                model.canInspectInvocationSurface && ready(model.readModel) ? () : nil
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before, stage)
            return model.readModel
        }

        try FileManager.default.removeItem(at: a)
        try fixture.link(project.appendingPathComponent("missing/alpha"), at: a)
        let broken = try await recheck("A 断链") { data in
            data.entryInventory.unidentifiedGaps.contains { $0.asFoundPath == a.path }
        }
        _ = try await driver.element("无身份缺口 · ", exact: false)
        let current = try XCTUnwrap(selection.resolvedNode(in: broken))
        XCTAssertEqual(current, node)
        if !hasSibling { XCTAssertNotNil(broken.skillEntry(for: fixture.localIdentity("alpha"))) }
        let scope = SurfaceScope(host: host, version: nil, workspace: project.path, mode: mode)
        let healthyEvidence = broken.surface(for: current, in: scope, observations: [])
        XCTAssertEqual(healthyEvidence.installation, hasSibling ? .present : .unknown)
        XCTAssertEqual(healthyEvidence.impacts.filter(\.isInstallation).map(\.asFoundPath), hasSibling ? [b.path] : [])
        XCTAssertEqual(healthyEvidence.indexMembership, .notIncluded(mode))
        let rawRow = try XCTUnwrap(broken.entryInventory.entries.first { $0.asFoundPath == index.path && $0.kind == .indexRow(body) })
        XCTAssertNil(rawRow.identity)
        XCTAssertNil(rawRow.canonicalTarget)
        XCTAssertTrue(rawRow.registrations.isEmpty)
        XCTAssertTrue(rawRow.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) })
        XCTAssertEqual(broken.entryInventory.unidentifiedGaps.filter { $0.asFoundPath == a.path }.count, 1)
        XCTAssertEqual(try fixture.linkTarget(a), project.appendingPathComponent("missing/alpha").path)

        let visible = driver.find { $0 == pathIncluded }
        let nodeFact = try await driver.element("磁盘收录 未收录 \(modeTitle)")
        print("LIB03 \(shot) · \(driver.label(of: nodeFact)) · 原行 \(rawRow.kind) · \(visible.map(driver.label(of:)) ?? "无原路径收录")")
        XCTAssertNotNil(visible, shot)
        _ = try await driver.element(hasSibling ? "已安装 已安装（Codex 已确认入口）" : "已安装 未知 · 入口盘点不完整")
        _ = try await driver.element(hasSibling ? "复制命令 $alpha" : "命令格式 $<name>", exact: hasSibling)
        for dimension in ["首请求注入", "索引发现", "原生点名"] {
            _ = try await driver.element("\(dimension) · 期望未设档 · Unknown", exact: false)
        }
        if visible != nil {
            _ = try await driver.element("选中时所见路径已成无身份缺口 · 不计入口")
            _ = try await driver.element(hasSibling ? "入口 2 个" : "入口 1 个", exact: false)
            try await attachSkillSurfaceWindow(driver, named: "\(shot)-status")
            try await driver.press("完整路径、归属与依据")
            try await driver.press("复制路径 \(body)")
            XCTAssertEqual(driver.pasteboard.string(forType: .string), body)
            let evidence = try XCTUnwrap(rawRow.pathEvidence.first)
            _ = try await driver.element("依据 \(evidence.location) · \(evidence.detail)")
            _ = try await driver.element("恢复方向 · \(try XCTUnwrap(rawRow.recovery))")
            _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Unknown", exact: false)
            try driver.scrollDetail(to: 0.65)
            try await attachSkillSurfaceWindow(driver, named: "\(shot)-row")
        }
        XCTAssertNil(driver.find { $0 == "复制路径 \(otherBody)" || $0 == "复制路径 \(piIndex.path)" })
        for workspace in ["仅个人范围", other.path] {
            try await driver.choose(workspace, in: "仅个人范围")
            try await driver.waitFor("切换到 \(workspace) 后原路径收录退出") {
                driver.find { $0.hasPrefix(pathFact) || $0 == "复制路径 \(body)" } == nil ? () : nil
            }
        }
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("无身份缺口 · ", exact: false)
        try await driver.choose("Claude Code", in: host.displayName)
        _ = try await driver.element("宿主程序 Unknown · 未核实 Claude Code 是否安装及版本")
        XCTAssertNil(driver.find { $0.hasPrefix(pathFact) || $0 == "复制路径 \(index.path)" })
        try await driver.choose(host.displayName, in: host.displayName)
        _ = try await driver.element("宿主程序 Unknown · 未核实 Codex 是否安装及版本")

        if hasSibling {
            try writeInvocationIndex(rows + [("alpha", siblingBody)], host: host, mode: mode, fixture: fixture)
            _ = try await recheck("补独立 B 行") { $0.entryInventory.entries.contains { $0.kind == .indexRow(siblingBody) } }
            _ = try await driver.element("磁盘收录 已收录 \(modeTitle)")
            XCTAssertNotNil(driver.find { $0 == pathIncluded })
            if visible != nil {
                _ = try await driver.element("入口 3 个", exact: false)
                _ = try await driver.element("复制路径 \(siblingBody)")
                try driver.scrollDetail(to: 0)
                try await attachSkillSurfaceWindow(driver, named: "\(shot)-both-indexed")
                print("LIB03 \(shot) · A、B 各自收录 · 共 2 个索引行、1 个安装")
            }
        }

        let savedMarker = try fixture.text(marker)
        try fixture.write(#"{"schemaVersion":1,"kind":"skill-index"}"#, at: marker)
        _ = try await recheck("索引缺归属证据") { data in
            if case .unknown = data.entryInventory.indexes[host]?.coverage { return true }
            return false
        }
        _ = try await driver.element("磁盘收录 未知 · ", exact: false)
        XCTAssertNotNil(driver.find { $0.hasPrefix("\(pathFact) 未知 · ") })
        XCTAssertNil(driver.find { $0 == "复制路径 \(body)" })
        if visible != nil {
            try driver.scrollDetail(to: 0)
            try await attachSkillSurfaceWindow(driver, named: "\(shot)-index-unknown")
        }
        try fixture.write(savedMarker, at: marker)

        try FileManager.default.removeItem(at: a)
        try fixture.link(original, at: a)
        _ = try await recheck("A 恢复") { $0.entryInventory.unidentifiedGaps.isEmpty }
        _ = try await driver.element("磁盘收录 已收录 \(modeTitle)")
        XCTAssertNil(driver.find { $0.hasPrefix(pathFact) || $0.contains("已成无身份缺口") })
        _ = try await driver.element("复制命令 $alpha")

        try FileManager.default.removeItem(at: a)
        try fixture.link(foreign, at: a)
        let occupied = try await recheck("A 异主占位") { data in
            data.entryInventory.entries.contains { $0.asFoundPath == a.path && $0.identity == fixture.localIdentity("gamma") }
        }
        XCTAssertFalse(occupied.entryInventory.unidentifiedGaps.contains { $0.asFoundPath == a.path })
        XCTAssertEqual(selection.resolvedNode(in: occupied), node)
        XCTAssertNil(driver.find { $0.hasPrefix(pathFact) || $0 == "复制路径 \(body)" })
        XCTAssertEqual(occupied.surface(for: .skill(fixture.localIdentity("gamma")), in: scope, observations: []).indexMembership,
                       .included(mode, paths: [body]))

        try FileManager.default.removeItem(at: a)
        _ = try await recheck("A 真移除") { data in
            !data.entryInventory.entries.contains { $0.asFoundPath == a.path }
        }
        XCTAssertNil(driver.find { $0.hasPrefix(pathFact) || $0 == "复制路径 \(body)" || $0.contains("已成无身份缺口") })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        let foreignRow = try await driver.element("调用面 gamma")
        XCTAssertFalse((foreignRow as AnyObject).isAccessibilityFocused?() == true)
        print("LIB03 \(shot) · 范围与宿主隔离、索引缺证、修复、异主、移除、零写")
    }
}
