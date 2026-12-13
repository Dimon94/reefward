import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowAttributesNestedPersonalPathsToTheirHomeRoots() async throws {
        let fixture = try makeFixture()
        let sharedHosts: Set<AgentHost> = [.codex, .pi, .antigravity]
        let scenarios: [(root: String, path: String, name: String, hosts: Set<AgentHost>)] = [
            (".codex/skills", "kit/.agents/skills/x", "nested-codex", [.codex]),
            (".agents/skills", "kit/.claude/skills/x", "nested-shared", sharedHosts),
            (".claude/skills", "kit/.agents/skills/y", "nested-claude", [.claude]),
            (".claude/skills", "kit/.gemini/skills/z", "nested-gemini", [.claude]),
            (".agents/skills", "shared", "shared", sharedHosts),
        ]
        let linkedTarget = fixture.directory.appendingPathComponent("linked-copy")
        for scenario in scenarios {
            let directory = fixture.home.appendingPathComponent("\(scenario.root)/\(scenario.path)")
            let target = scenario.name == "nested-shared" ? linkedTarget : directory
            try fixture.writeSkill(scenario.name, at: target.appendingPathComponent("SKILL.md"))
            if target != directory { try fixture.link(target, at: directory) }
        }
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.openSurface("调用面 nested-codex", model: model)
        let data = model.readModel
        XCTAssertEqual(data.entryInventory.outcome, .complete)
        for scenario in scenarios {
            let root = fixture.home.appendingPathComponent(scenario.root).path
            let path = root + "/" + scenario.path
            let target = scenario.name == "nested-shared" ? linkedTarget.path : path
            let entries = data.entryInventory.entries.filter { $0.asFoundPath == path }
            XCTAssertEqual(entries.count, 1)
            let entry = try XCTUnwrap(entries.first)
            XCTAssertEqual(entry.canonicalTarget, target)
            XCTAssertEqual(entry.scope, .personal)
            XCTAssertNil(entry.projectRoot)
            XCTAssertEqual(entry.pathEvidence.first?.location, root)
            if target != path {
                XCTAssertEqual(entry.pathEvidence.last, EntryEvidence(location: path, detail: "软链接目标：\(target)"))
            }
            XCTAssertTrue(entry.registrations.isEmpty)
            XCTAssertTrue(entry.expectedHosts.isEmpty)
            XCTAssertTrue(entry.hostImpacts.allSatisfy { $0.reachEvidence.map(\.location) == [root] && isUnknownAuthority($0.authority) })
            XCTAssertEqual(Set(entry.hostImpacts.map(\.host)), scenario.hosts, path)
            XCTAssertEqual(entry.hostImpacts.map(\.reach), Array(repeating: .confirmed, count: scenario.hosts.count), path)
            let item = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == target })
            XCTAssertEqual(item.installations.first?.hosts, scenario.hosts, path)
            let node = SkillDirectoryNode.unattributedInstallation(item.id)
            let visible = AgentHost.allCases.filter { data.matches(.init(host: $0, workspace: "")).contains(node) }
            let installed = AgentHost.allCases.filter { data.matches(.init(host: $0, status: .installed, workspace: "")).contains(node) }
            print("LIB03 personal · \(scenario.root)/\(scenario.path) · \(entry.hostImpacts.map { "\($0.host.rawValue)=\($0.reach)" }) · 宿主筛选 \(visible) · 已安装筛选 \(installed)")
            XCTAssertEqual(Set(visible), scenario.hosts, path)
            XCTAssertEqual(Set(installed), scenario.hosts, path)
            for host in AgentHost.allCases {
                let scope = SurfaceScope(host: host, version: nil, workspace: "", mode: nil)
                let report = data.surface(for: node, in: scope, observations: [])
                XCTAssertEqual(report.impacts, [entry])
                XCTAssertEqual(report.installation, scenario.hosts.contains(host) ? .present : .notFound, "\(path) · \(host)")
            }
        }
        _ = try await driver.element("入口 1 个 · 个人 1 · 项目 0 · 消费者 Codex", exact: false)
        XCTAssertNil(driver.find { $0.hasPrefix("入口 1 个") && ($0.contains("Pi") || $0.contains("Antigravity")) })
        try await driver.press("完整路径、归属与依据")
        _ = try await driver.element(fixture.projection(.codex, "kit/.agents/skills/x").path)
        _ = try await driver.element("依据 \(fixture.home.appendingPathComponent(".codex/skills").path) · 本轮扫描命中的根。")
        try driver.scrollDetail(to: 0.65)
        try await attachSkillSurfaceWindow(driver, named: "nested-personal-root-surface")
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 personal · 原见路径、扫描根、软链接和读者依据保留，未增加登记，盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowReportsUnverifiedIndexOwnership() async throws {
        let fixture = try makeFixture()
        let host = AgentHost.codex
        let alpha = fixture.localIdentity("alpha")
        let index = fixture.projection(host, "reefward-skill-index")
        let marker = index.appendingPathComponent(ManagedOwnershipMarker.fileName)
        try await seedInvocationRegistry(fixture, levels: [alpha: [host: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let scope = SurfaceScope(host: host, version: nil, workspace: "", mode: .catalog)
        let target = fixture.projection(host, "alpha").appendingPathComponent("SKILL.md").path
        XCTAssertEqual(model.readModel.surface(for: .skill(alpha), in: scope, observations: []).indexMembership,
                       .included(.catalog, paths: [target]))
        let originalMarker = try fixture.text(marker)
        try fixture.write(#"{"schemaVersion":1,"kind":"skill-index","host":"codex","skillSourceKey":"broken"}"#, at: marker)
        let damaged = try invocationTree(fixture.directory)
        try await driver.choose(host.displayName, in: "全部宿主")
        try await driver.openSurface("调用面 alpha", model: model)

        let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [])
        let issue = SkillIndexIssue.unmanagedTarget
        let reason = issue.localizedDescription
        let recovery = issue.recoverySuggestion
        print("LIB03 disk · \(index.path) · \(report.indexMembership) · 健康度 \(String(describing: model.readModel.indexHealthByHost[host]?.state))")
        XCTAssertTrue(reason.contains("无法核实归属"), reason)
        XCTAssertTrue(recovery.contains("核对索引的归属标记"), recovery)
        XCTAssertEqual(report.indexMembership, .unknown(reason: reason, recovery: recovery, path: index.path))
        XCTAssertEqual(model.readModel.entryInventory.indexes[host]?.coverage, .unknown(issue, path: index.path))
        XCTAssertEqual(model.readModel.indexHealthByHost[host]?.state, .unavailable(issue))
        XCTAssertNil(model.readModel.indexHealthByHost[host]?.indexedCount)
        XCTAssertFalse(model.readModel.entryInventory.entries.contains { $0.kind == .indexRow(target) })
        XCTAssertFalse(model.readModel.unattributedInstallations.contains { $0.canonicalPath == index.path })
        _ = try await driver.element("Codex 技能索引不可读 · \(reason)")
        _ = try await driver.element("磁盘收录 未知 · \(reason)")
        _ = try await driver.element("复制路径 \(index.path)")
        _ = try await driver.element("恢复 · \(recovery)")
        try await attachSkillSurfaceWindow(driver, named: "unverified-index-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }

        try await driver.press("技能索引")
        _ = try await driver.element("静态索引未就绪。\(reason)\(recovery)")
        _ = try await driver.element("实际：未知 · 收录 未知", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "unverified-index-health")
        try await driver.press("完成")
        try await driver.waitFor("关闭技能索引") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), damaged)

        for (raw, expected) in [
            (#"{"schemaVersion":1,"kind":"skill-projection","host":"codex"}"#, SkillIndexIssue.unmanagedTarget),
            ("无效标记", .unmanagedTarget),
            (#"{"schemaVersion":1,"kind":"skill-index","host":"pi"}"#, .foreignTarget),
        ] {
            try fixture.write(raw, at: marker)
            let occupied = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let checked = model.readModel
            let state = checked.indexHealthByHost[host]?.state
            print("LIB03 disk · \(raw) · 健康度 \(String(describing: state))")
            XCTAssertEqual(state, .unavailable(expected))
            XCTAssertEqual(checked.entryInventory.indexes[host]?.coverage, .unknown(expected, path: index.path))
            let guidance = expected == .foreignTarget ? "请在「技能索引」核对此宿主，再返回此处重查。" : recovery
            XCTAssertEqual(checked.surface(for: .skill(alpha), in: scope, observations: []).indexMembership,
                           .unknown(reason: expected.localizedDescription, recovery: guidance, path: index.path))
            XCTAssertNil(checked.indexHealthByHost[host]?.indexedCount)
            XCTAssertFalse(checked.entryInventory.entries.contains { $0.kind == .indexRow(target) })
            XCTAssertFalse(checked.unattributedInstallations.contains { $0.canonicalPath == index.path })
            XCTAssertEqual(try invocationTree(fixture.directory), occupied)
        }

        try fixture.write(originalMarker, at: marker)
        let restored = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.indexHealthByHost[host]?.state, .ready)
        XCTAssertEqual(model.readModel.surface(for: .skill(alpha), in: scope, observations: []).indexMembership,
                       .included(.catalog, paths: [target]))
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        print("LIB03 disk · 调用面和技能索引同因同方向，行与条数未知；恢复有效标记后重新收录 1 行，盘点零写")
    }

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
        XCTAssertTrue(entry.hostImpacts.isEmpty)
        XCTAssertEqual(entry.expectedHosts, [.claude])
        XCTAssertEqual(entry.registrations.map(\.identity), [identity])
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == expected.path })
        XCTAssertEqual(model.readModel.visibilityClaims(for: identity).map(\.exposureLevel), [.direct])
        try await attachSkillSurfaceWindow(driver, named: "missing-enabled-projection-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 P2 · 启用中 Claude Code 专属目录缺失：单列预期路径、保留登记与缺件冲突、入口 0、未称可达；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowListsMissingRuleSegmentAsExpectedPathUntilRestored() async throws {
        let host = AgentHost.antigravity
        let fixture = try makeFixture()
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [beta: [host: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let ruleFile = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let managed = try fixture.text(ruleFile)
        let betaTarget = fixture.projection(host, "beta").appendingPathComponent("SKILL.md").path
        try await driver.choose(host.displayName, in: "全部宿主")
        try await driver.openSurface("调用面 beta", model: model)
        _ = try await driver.element("入口 3 个", exact: false)
        try fixture.write("个人规则\n", at: ruleFile)
        let stripped = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("Antigravity 缺受管规则段 · 不计入口、未确认可达")
        _ = try await driver.element("登记的预期路径 · 未见实物")
        _ = try await driver.element("复制路径 \(ruleFile.path)")
        _ = try await driver.element("依据 \(betaTarget) · 当前索引行的目标。")
        _ = try await driver.element("依据 \(ruleFile.path) · 未找到此宿主的受管规则段。")
        _ = try await driver.element("恢复方向 · ", exact: false)
        _ = try await driver.element("缺受管规则段 · ", exact: false)
        _ = try await driver.element("入口 2 个", exact: false)
        XCTAssertNil(driver.find { $0.contains("未找到此宿主的受管规则段") && $0.contains("已确认可达") })
        XCTAssertNil(driver.find { $0.contains("已登记停用") })
        let scope = SurfaceScope(host: host, version: "fixture", workspace: "", mode: .catalog)
        let report = model.readModel.surface(for: .skill(beta), in: scope, observations: [])
        let rule = try XCTUnwrap(report.expectedPaths.first { $0.kind == .ruleSegment })
        XCTAssertEqual(rule.asFoundPath, ruleFile.path)
        let inventoryRule = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == ruleFile.path })
        XCTAssertEqual(inventoryRule, rule)
        XCTAssertTrue(inventoryRule.hostImpacts.isEmpty)
        XCTAssertEqual(inventoryRule.expectedHosts, [host])
        XCTAssertTrue(inventoryRule.pathEvidence.contains { $0.location == betaTarget })
        XCTAssertFalse(report.impacts.contains { $0.kind == .ruleSegment })
        XCTAssertEqual(report.installation, .present)
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.reason == .discoveryRuleMissing && $0.targetPath == ruleFile.path })
        XCTAssertEqual(try fixture.text(ruleFile), "个人规则\n")
        XCTAssertEqual(try invocationTree(fixture.directory), stripped)
        try await attachSkillSurfaceWindow(driver, named: "missing-rule-segment-surface")
        print("LIB03 P2 · 规则段缺失：单列 \(rule.asFoundPath)，入口 \(report.impacts.count)，依据 \(rule.pathEvidence.map(\.location))；用户正文保留，盘点零写")

        try fixture.write(managed, at: ruleFile)
        try await driver.press("重查")
        _ = try await driver.element("入口 3 个", exact: false)
        XCTAssertNil(driver.find { $0.contains("缺受管规则段") })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        print("LIB03 P2 · 恢复规则段后重查：入口 3 个，缺段提示清除")
    }

    @MainActor
    func testSkillSurfaceWindowListsBlockedParentChildrenAsUnknownUntilRestored() async throws {
        let host = AgentHost.antigravity
        let fixture = try makeFixture()
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [beta: [host: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let gemini = fixture.home.appendingPathComponent(".gemini")
        let parked = fixture.directory.appendingPathComponent("parked-gemini")
        let ruleFile = gemini.appendingPathComponent("GEMINI.md")
        let projection = fixture.projection(host, "beta")
        try await driver.choose(host.displayName, in: "全部宿主")
        try await driver.openSurface("调用面 beta", model: model)
        _ = try await driver.element("入口 3 个", exact: false)
        try FileManager.default.moveItem(at: gemini, to: parked)
        try fixture.write("not a directory\n", at: gemini)
        let blocked = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("重查改变入口数") {
            driver.find { $0.hasPrefix("入口 ") && !$0.hasPrefix("入口 3 个") } != nil ? () : nil
        }
        let scope = SurfaceScope(host: host, version: "fixture", workspace: "", mode: .catalog)
        let report = model.readModel.surface(for: .skill(beta), in: scope, observations: [])
        print("LIB03 blocked-parent · 入口 \(report.impacts.map { "\($0.kind)@\($0.asFoundPath)=\($0.hostImpacts.map(\.reachDescription))" }) · 预期 \(report.expectedPaths.map(\.asFoundPath)) · 安装 \(report.installation) · 冲突 \(model.readModel.entryInventory.conflicts.map { "\($0.reason)@\($0.targetPath)" })")
        _ = try await driver.element("检查受阻 · 其下路径未核实")
        _ = try await driver.element("Antigravity · \(gemini.path) 不是目录 · 其下 2 项 Unknown，不计入口、未确认可达")
        _ = try await driver.element("复制路径 \(gemini.path)")
        _ = try await driver.element("未核实 · 安装 · 受管投影 · \(projection.path)")
        _ = try await driver.element("未核实 · 规则段 · \(ruleFile.path)")
        _ = try await driver.element("Antigravity 检查受阻 · \(gemini.path) 不是目录", exact: false)
        _ = try await driver.element("恢复 · 父路径 \(gemini.path) 不是普通目录", exact: false)
        _ = try await driver.element("入口 0 个", exact: false)
        _ = try await driver.element("Antigravity 入口未知 · 盘点不完整")
        XCTAssertNil(driver.find { $0.contains("已确认可达") })
        XCTAssertNil(driver.find { $0.contains("缺受管规则段") || $0.contains("登记路径缺失") || $0.contains("已登记停用") })
        XCTAssertTrue(report.impacts.isEmpty)
        XCTAssertEqual(Set(report.expectedPaths.map(\.asFoundPath)), [projection.path, ruleFile.path])
        XCTAssertEqual(report.installation, .unknown)
        let reasons = model.readModel.entryInventory.conflicts.filter { $0.targetPath == projection.path || $0.targetPath == ruleFile.path }
        XCTAssertEqual(Set(reasons.map(\.reason)), [.parentPathBlocked(gemini.path)])
        let children = model.readModel.entryInventory.entries.filter { $0.asFoundPath == projection.path || $0.asFoundPath == ruleFile.path }
        XCTAssertEqual(Set(children.map(\.asFoundPath)), [projection.path, ruleFile.path])
        for child in children {
            XCTAssertTrue(child.hostImpacts.isEmpty, "未见子项 \(child.asFoundPath) 的宿主影响：\(child.hostImpacts)")
            XCTAssertEqual(child.expectedHosts, [host])
        }
        XCTAssertEqual(model.readModel.entryInventory.indexes[host]?.coverage,
                       .unknown(.parentPathBlocked(gemini.path), path: gemini.path))
        if case .unknown(let reason, let recovery, let path) = report.indexMembership {
            XCTAssertEqual(path, gemini.path)
            XCTAssertTrue(reason.contains("不是普通目录"), reason)
            XCTAssertTrue(recovery.contains("恢复为目录"), recovery)
        } else {
            XCTFail("父路径受阻时磁盘收录应为 Unknown")
        }
        XCTAssertNil(driver.find { $0.contains("技能索引路径已有用户安装") })
        _ = try await driver.element("Antigravity 技能索引不可读 · 索引父路径 \(gemini.path) 不是普通目录。")
        _ = try await driver.element("恢复 · 请移走受阻项或恢复为目录后重查。")
        XCTAssertEqual(try invocationTree(fixture.directory), blocked)
        try await attachSkillSurfaceWindow(driver, named: "blocked-parent-surface")
        print("LIB03 blocked-parent · \(gemini.path) 为普通文件：投影与规则段列为未核实子项，入口 0，安装 Unknown；盘点零写")

        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        try await driver.choose("仅来源", in: "全部状态")
        let sourceOnly = model.readModel.matches(.init(host: host, status: .sourceOnly))
        print("LIB03 blocked-parent · Antigravity 仅来源命中 beta：\(sourceOnly.contains(.skill(beta)))")
        XCTAssertFalse(sourceOnly.contains(.skill(beta)))
        let total = model.readModel.matches(.init()).count
        _ = try await driver.element("匹配 0 个，共 \(total) 个")
        XCTAssertNil(driver.find { $0 == "调用面 beta" })
        XCTAssertFalse(model.readModel.matches(.init(status: .sourceOnly)).contains(.skill(beta)))
        XCTAssertEqual(try invocationTree(fixture.directory), blocked)
        try await driver.choose("全部状态", in: "全部状态")
        try await driver.openSurface("调用面 beta", model: model)
        _ = try await driver.element("Antigravity 入口未知 · 盘点不完整")

        try FileManager.default.removeItem(at: gemini)
        try FileManager.default.moveItem(at: parked, to: gemini)
        let restored = try invocationTree(fixture.directory)
        try await driver.press("重查")
        _ = try await driver.element("入口 3 个", exact: false)
        XCTAssertNil(driver.find { $0.contains("检查受阻") })
        XCTAssertEqual(model.readModel.surface(for: .skill(beta), in: scope, observations: []).indexMembership,
                       .included(.catalog, paths: [projection.appendingPathComponent("SKILL.md").path]))
        let inspected = model.readModel.entryInventory
        XCTAssertFalse(inspected.conflicts.contains { $0.host == host })
        for path in [projection.path, ruleFile.path] {
            let entry = try XCTUnwrap(inspected.entries.first { $0.asFoundPath == path })
            XCTAssertTrue(entry.hostImpacts.contains { $0.host == host && $0.reach == .confirmed })
            XCTAssertTrue(entry.expectedHosts.isEmpty)
        }
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        print("LIB03 blocked-parent · 恢复目录后重查：入口 3 个，受阻提示清除")
    }

    @MainActor
    func testSkillSurfaceWindowKeepsSameTailBrokenGapsDistinct() async throws {
        let fixture = try makeFixture()
        let original = fixture.checkout.appendingPathComponent("alpha")
        let links = ["a", "b"].map { fixture.home.appendingPathComponent(".agents/skills/\($0)/x/y/alpha") }
        for link in links { try fixture.link(original, at: link) }
        try await seedInvocationRegistry(fixture, levels: [:], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        try await driver.openSurface("调用面 alpha", model: model)
        _ = try await driver.element("入口 2 个", exact: false)
        for link in links {
            try FileManager.default.removeItem(at: link)
            try fixture.link(fixture.directory.appendingPathComponent("missing/alpha"), at: link)
        }
        let broken = try invocationTree(fixture.directory)
        try await driver.press("重查")
        for (root, link) in zip(["a", "b"], links) {
            let title = try await driver.element("无身份缺口 · …/\(root)/x/y/alpha", exact: false)
            _ = try await driver.element("复制路径 \(link.path)")
            print("LIB03 same-tail-gap · \(driver.label(of: title))")
        }
        XCTAssertNil(driver.find { $0.hasPrefix("无身份缺口 · …/x/y/alpha") })
        XCTAssertEqual(model.readModel.entryInventory.unidentifiedGaps.count, 2)
        XCTAssertEqual(try invocationTree(fixture.directory), broken)
        try await attachSkillSurfaceWindow(driver, named: "same-tail-broken-gaps")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        print("LIB03 same-tail-gap · a/x/y/alpha 与 b/x/y/alpha 同时断链，摘要按完整路径区分；盘点零写")
    }
}
