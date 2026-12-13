import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowKeepsIndexedPathWithUnverifiedProjection() async throws {
        for mode in SkillIndexMode.allCases {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let node = SkillDirectoryNode.skill(alpha)
            let target = fixture.projection(.codex, "alpha")
            let body = target.appendingPathComponent("SKILL.md")
            let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
            let index = fixture.index(.codex, mode.dataFileName)
            try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [], checkout: fixture.checkout)
            let model = fixture.model()
            let driver = SkillSurfaceWindowDriver(model: model, animated: false)
            defer { driver.close() }
            try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
            if mode == .cliTop5 { await model.setIndexMode(mode, for: .codex) }
            XCTAssertTrue(fixture.exists(body))
            try fixture.write(#"{"schemaVersion":1,"kind":"skill-projection","host":"codex"}"#, at: marker)
            let before = try invocationTree(fixture.directory)
            try await driver.choose("Codex", in: "全部宿主")
            try await driver.openSurface("调用面 alpha", model: model)

            let data = model.readModel
            let inventory = data.entryInventory
            let row = try XCTUnwrap(inventory.entries.first { $0.kind == .indexRow(body.path) })
            let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == target.path })
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let probes: [(SurfaceObservation.Dimension, EvidenceRef.Proof)] = [
                (.firstRequest, .firstRequestIndexedListExposed), (.indexDiscovery, .indexResourceRead),
                (.nativeCall, .nativeResourceRead)
            ]
            let observations = probes.map { dimension, proof in
                SurfaceObservation(target: .path(body.path), scope: scope, level: .indexed, dimension: dimension,
                                   result: .yes(.init(sessionAlias: "\(dimension)", observedAt: Date(), location: "fixture",
                                                      matchedTarget: body.path, basis: "合成路径探针", proof: proof)))
            }
            let report = data.surface(for: node, in: scope, observations: observations)
            let membership = SurfaceReport.IndexMembership.included(mode, paths: [body.path])
            XCTAssertEqual(inventory.indexes[.codex]?.coverage, .verified)
            XCTAssertEqual(entry.registrations, [.init(identity: alpha, checkout: fixture.checkout.path)])
            XCTAssertEqual(entry.canonicalTarget, target.path)
            XCTAssertNil(entry.identity)
            XCTAssertNil(row.identity)
            XCTAssertNil(row.checkout)
            XCTAssertEqual(row.canonicalTarget, body.path)
            XCTAssertEqual(row.asFoundPath, index.path)
            let consumer = try XCTUnwrap(row.hostImpacts.first)
            XCTAssertEqual(consumer.host, .codex)
            XCTAssertTrue(isUnknownAuthority(consumer.authority))
            XCTAssertTrue(consumer.authorityEvidence.contains { $0.location == marker.path })
            XCTAssertTrue(row.pathEvidence.contains { $0.location == index.path && $0.detail.contains(body.path) })
            XCTAssertEqual(report.installation, .unknown)
            XCTAssertFalse(data.matches(.init(host: .codex, status: .installed)).contains(node))
            XCTAssertTrue([report.firstRequest, report.indexDiscovery, report.nativeCall].allSatisfy(isUnknown))
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            print("LIB03 repair37 · \(mode) · 清单有原行 · \(report.indexMembership) · 详情保留原行 \(report.impacts.contains(row)) · 安装、分发方和三项观测 Unknown · 盘点零写")
            guard report.indexMembership == membership, report.impacts.contains(row) else {
                XCTFail("\(mode) 详情须按完整路径保留该索引原行")
                continue
            }
            let modeLabel = mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
            _ = try await driver.element("磁盘收录 已收录 \(modeLabel)")
            _ = try await driver.element("索引行 · ", exact: false)
            try await attachSkillSurfaceWindow(driver, named: "indexed-unverified-\(mode.rawValue)")
            try await driver.press("完整路径、归属与依据")
            _ = try await driver.element("Codex 依据 \(marker.path)", exact: false)
            _ = try await driver.element("复制路径 \(body.path)")
            try driver.scrollDetail(to: 1)
            try await attachSkillSurfaceWindow(driver, named: "indexed-unverified-\(mode.rawValue)-evidence")

            let indexMarker = index.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)
            try fixture.write(#"{"schemaVersion":1,"kind":"skill-index"}"#, at: indexMarker)
            let unverified = try invocationTree(fixture.directory)
            try await driver.press("重查")
            let reason = SkillIndexIssue.unmanagedTarget.localizedDescription
            _ = try await driver.element("磁盘收录 未知 · \(reason)")
            XCTAssertEqual(model.readModel.entryInventory.indexes[.codex]?.coverage,
                           .unknown(.unmanagedTarget, path: index.deletingLastPathComponent().path))
            XCTAssertEqual(try invocationTree(fixture.directory), unverified)
            print("LIB03 repair37 · \(mode) · 索引自身标记缺宿主 · 重查收录 Unknown · 重查零写")
        }
    }

    @MainActor
    func testSkillSurfaceWindowReportsUnverifiedProjectionOwnership() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let target = fixture.projection(.codex, "alpha")
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        try await seedInvocationRegistry(fixture, levels: [
            identity: [.codex: .manualOnly], fixture.localIdentity("beta"): [.pi: .manualOnly]
        ], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let originalMarker = try Data(contentsOf: marker)
        try fixture.write(#"{"schemaVersion":1,"kind":"skill-projection","host":"codex"}"#, at: marker)
        let damaged = try invocationTree(fixture.directory)
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.openSurface("调用面 alpha", model: model)

        let data = model.readModel
        let inventory = data.entryInventory
        let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == target.path })
        let consumer = try XCTUnwrap(entry.hostImpacts.first)
        let reasons = inventory.conflicts.filter { $0.skillIdentity == identity }.map(\.reason)
        let recovery = try XCTUnwrap(entry.recovery)
        XCTAssertEqual(try invocationTree(fixture.directory), damaged)
        print("LIB03 repair36 · \(target.path) · \(consumer.authority) · \(reasons) · 登记 \(entry.registrations.count) · \(recovery) · 盘点零写")
        guard isUnknownAuthority(consumer.authority) else {
            return XCTFail("缺字段的已登记投影归属应为 Unknown")
        }
        XCTAssertEqual(reasons, [.unmanagedTargetExists])
        XCTAssertEqual(entry.canonicalTarget, target.path)
        XCTAssertNil(entry.identity)
        XCTAssertNil(entry.checkout)
        XCTAssertEqual(entry.registrations, [.init(identity: identity, checkout: fixture.checkout.path)])
        XCTAssertEqual(entry.hostImpacts.map(\.host), [.codex])
        XCTAssertEqual(consumer.reach, .confirmed)
        XCTAssertFalse(consumer.reachEvidence.isEmpty)
        XCTAssertTrue(consumer.authorityEvidence.contains { $0.location == marker.path })
        XCTAssertFalse(data.unattributedInstallations.contains { $0.canonicalPath == target.path })
        let original = try XCTUnwrap(inventory.originals.first { $0.identity == identity })
        XCTAssertTrue(original.isAvailable && original.isRegistered)
        XCTAssertEqual(original.path, fixture.checkout.appendingPathComponent("alpha").path)
        XCTAssertEqual(original.checkout, fixture.checkout.path)
        XCTAssertTrue(inventory.entries.contains { $0.asFoundPath == fixture.projection(.pi, "beta").path })
        XCTAssertTrue(recovery.contains("保留") && recovery.contains("核对"))
        _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Unknown", exact: false)
        _ = try await driver.element("恢复方向 · \(recovery)")
        XCTAssertNil(driver.find { $0.contains("属于其他受管技能") || $0.contains("分发方 用户") })
        try await driver.press("完整路径、归属与依据")
        _ = try await driver.element("Codex 依据 \(marker.path)", exact: false)
        try driver.scrollDetail(to: 0.56)
        try await attachSkillSurfaceWindow(driver, named: "unverified-projection-surface")

        try originalMarker.write(to: marker)
        let restored = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Reefward")
        let refreshed = model.readModel.entryInventory
        let verified = try XCTUnwrap(refreshed.entries.first { $0.asFoundPath == target.path })
        XCTAssertEqual(verified.identity, identity)
        XCTAssertEqual(verified.checkout, fixture.checkout.path)
        XCTAssertNil(verified.recovery)
        XCTAssertFalse(refreshed.conflicts.contains { $0.skillIdentity == identity })
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        print("LIB03 repair36 · 恢复同主标记后重查 · \(verified.hostImpacts.map(\.authority)) · 原件与检出已核实 · 旧错误清除 · 重查零写")
    }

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
    func testSkillSurfaceWindowKeepsBrokenOriginalGapWithoutClaimingSameContentCopy() async throws {
        try await verifyBrokenOriginalIndex(.catalog)
    }

    @MainActor
    func testSkillSurfaceWindowKeepsBrokenOriginalCLIIndexWithoutClaimingSameContentCopy() async throws {
        try await verifyBrokenOriginalIndex(.cliTop5)
    }

    @MainActor
    private func verifyBrokenOriginalIndex(_ mode: SkillIndexMode) async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let original = fixture.directory.appendingPathComponent("loose/alpha")
        let link = project.appendingPathComponent(".agents/skills/alpha")
        let copy = project.appendingPathComponent(".agents/skills/other")
        let body = link.appendingPathComponent("SKILL.md").path
        let copyBody = copy.appendingPathComponent("SKILL.md").path
        let index = fixture.index(.codex, mode.dataFileName)
        let piIndex = fixture.index(.pi, "catalog.tsv")
        let modeTitle = mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
        try fixture.writeSkill("alpha", description: "来源不明共享原件", at: original.appendingPathComponent("SKILL.md"))
        try fixture.link(original, at: link)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [.codex: .indexed, .pi: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        await model.setIndexMode(mode, for: .codex)
        let beta = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        let piBeta = fixture.projection(.pi, "beta").appendingPathComponent("SKILL.md").path
        try writeInvocationIndex([("beta", beta), ("alpha", body), ("alpha", copyBody)], host: .codex, mode: mode, fixture: fixture)
        try writeInvocationIndex([("beta", piBeta), ("alpha", body)], host: .pi, mode: .catalog, fixture: fixture)
        let healthy = try invocationTree(fixture.directory)
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.choose("来源不明", in: "全部来源")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        let id = try XCTUnwrap(model.readModel.unattributedInstallations.first?.id)
        _ = try await driver.element("复制路径 \(link.path)")
        _ = try await driver.element("磁盘收录 已收录 \(modeTitle)")
        XCTAssertEqual(try invocationTree(fixture.directory), healthy)

        try FileManager.default.removeItem(at: link)
        try fixture.link(project.appendingPathComponent("missing/alpha"), at: link)
        try fixture.writeSkill("alpha", description: "来源不明共享原件", at: copy.appendingPathComponent("SKILL.md"))
        let broken = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("同指纹副本接替旧组") {
            model.canInspectInvocationSurface && model.readModel.unattributedItem(for: id)?.canonicalPath == copy.path ? () : nil
        }
        _ = try await driver.element("调用面 · alpha")
        let leaked = driver.find {
            $0 == "复制路径 \(copy.path)" || $0 == "复制路径 \(copyBody)" ||
                $0 == "复制路径 \(piIndex.path)" || $0.contains("有已确认入口") || $0 == "复制命令 $alpha"
        }
        XCTAssertNil(leaked)
        _ = try await driver.element("复制路径 \(link.path)")
        _ = try await driver.element("已安装 未知 · 入口盘点不完整")
        _ = try await driver.element("命令格式 $<name>", exact: false)
        for dimension in ["首请求注入", "索引发现", "原生点名"] {
            _ = try await driver.element("\(dimension) · 期望未设档 · Unknown", exact: false)
        }
        let inventory = model.readModel.entryInventory
        XCTAssertEqual(inventory.indexes[.codex]?.coverage, .verified)
        let row = try XCTUnwrap(inventory.entries.first { $0.kind == .indexRow(body) && $0.asFoundPath == index.path })
        XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
        let membership = try await driver.element("磁盘收录 ", exact: false)
        print("LIB03 repair39 · \(mode) · 已核实索引原行 \(body) · 窗口 \(driver.label(of: membership))")
        XCTAssertTrue(driver.label(of: membership).contains("已收录 \(modeTitle)"))
        _ = try await driver.element("选中时所见路径已成无身份缺口 · 不计入口")
        _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Unknown", exact: false)
        _ = try await driver.element("恢复方向 · ", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "broken-original-\(mode.rawValue)-status")
        try await driver.press("完整路径、归属与依据")
        try await driver.press("复制路径 \(body)")
        XCTAssertEqual(driver.pasteboard.string(forType: .string), body)
        _ = try await driver.element(index.path)
        let evidence = try XCTUnwrap(row.pathEvidence.first)
        _ = try await driver.element("依据 \(evidence.location) · \(evidence.detail)")
        _ = try await driver.element("恢复方向 · \(try XCTUnwrap(row.recovery))")
        XCTAssertNil(driver.find { $0 == "复制路径 \(copyBody)" || $0 == "复制路径 \(piIndex.path)" })
        try driver.scrollDetail(to: 0.52)
        try await attachSkillSurfaceWindow(driver, named: "broken-original-\(mode.rawValue)-row")
        try await driver.choose("仅个人范围", in: "仅个人范围")
        _ = try await driver.element("磁盘收录 未收录 \(modeTitle)")
        XCTAssertNil(driver.find { $0 == "复制路径 \(body)" || $0 == "复制路径 \(link.path)" })
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("磁盘收录 已收录 \(modeTitle)")
        XCTAssertEqual(try invocationTree(fixture.directory), broken)

        let marker = index.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)
        try fixture.write(#"{"schemaVersion":1,"kind":"skill-index"}"#, at: marker)
        let unreadable = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("磁盘收录 未知 · ", exact: false)
        try driver.scrollDetail(to: 0)
        try await attachSkillSurfaceWindow(driver, named: "broken-original-\(mode.rawValue)-index-unknown")
        print("LIB03 repair39 · \(mode) · 正文路径逐字复制、同范围同宿主原行、三格 Unknown；索引标记缺宿主后收录 Unknown")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        let copyRow = try await driver.element("调用面 alpha")
        await Task.yield()
        let focused = (copyRow as AnyObject).isAccessibilityFocused?() == true
        print("LIB03 repair39 · \(mode) · 关闭后副本行焦点 \(focused)")
        XCTAssertFalse(focused)

        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("复制路径 \(copy.path)")
        _ = try await driver.element("Codex 在项目 project 有已确认入口", exact: false)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), unreadable)
        print("LIB03 repair39 · \(mode) · 副本从列表独立打开；盘点零写")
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
