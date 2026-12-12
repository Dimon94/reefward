import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testReaderKeepsClaudeProjectsSeparate() async throws {
        let fixture = try makeFixture()
        let other = fixture.directory.appendingPathComponent("other-source")
        try fixture.writeSkill("alpha", body: "Other source", at: other.appendingPathComponent("alpha/SKILL.md"))
        try fixture.git(["init", "-b", "main"], at: other)
        try fixture.commit("Other source", at: other)
        let checkouts = [fixture.checkout, other]
        let projects = ["project", "sibling"].map { fixture.directory.appendingPathComponent($0) }
        let links = projects.enumerated().map { $0.element.appendingPathComponent(".claude/skills/route-\($0.offset)") }
        for (checkout, link) in zip(checkouts, links) { try fixture.link(checkout.appendingPathComponent("alpha"), at: link) }
        try await seedInvocationRegistry(fixture, levels: [:], roots: projects, checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.choose("Claude Code", in: "全部宿主")
        try await driver.choose("已安装", in: "全部状态")
        let total = model.readModel.matches(.init()).count
        _ = try await driver.element("匹配 2 个，共 \(total) 个")
        let before = try invocationTree(fixture.directory)
        try await driver.choose("残留或冲突", in: "全部状态")
        _ = try await driver.element("匹配 0 个，共 \(total) 个")
        try await driver.choose("已安装", in: "全部状态")

        for (index, workspace) in projects.enumerated() {
            let checkout = checkouts[index]
            let identity = SkillIdentity(sourceKey: .localPath(checkout.path), repositoryRelativePath: "alpha")
            try await driver.choose(checkout.lastPathComponent, in: "全部来源")
            _ = try await driver.element("匹配 1 个，共 \(total) 个")
            try await driver.openSurface("调用面 alpha", model: model)
            try await driver.choose(workspace.path, in: "仅个人范围")
            _ = try await driver.element("Claude Code 在项目 \(workspace.lastPathComponent)", exact: false)
            let scope = SurfaceScope(host: .claude, version: nil, workspace: workspace.path, mode: nil)
            let report = model.readModel.surface(for: .skill(identity), in: scope, observations: [])
            XCTAssertEqual(report.installation, .present)
            XCTAssertTrue(report.nameConflicts.isEmpty)
            try await driver.press("关闭")
            try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }

            try await driver.press("阅读 alpha")
            try await driver.press("安装位置与维护详情")
            _ = try await driver.element(links[index].path)
            _ = try await driver.element("同名共存组 · 2")
            let ambiguity = driver.find { $0.contains("项目范围内多个同名 Skill 歧义共存") }
            print("LIB03 跨项目阅读器 · \(workspace.lastPathComponent) · 已安装，冲突筛选 0，调用面诊断 0，阅读器歧义 \(ambiguity != nil)")
            XCTAssertNil(ambiguity, workspace.lastPathComponent)
            if index == 0 { try await attachSkillSurfaceWindow(driver, named: "claude-separate-reader", main: true) }
            try await driver.press("关闭")
        }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testSkillSurfaceWindowKeepsClaudeAmbiguityAndShadowingInOneProject() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let checkouts = [fixture.checkout] + ["B", "C"].map { fixture.directory.appendingPathComponent($0) }
        let targets = checkouts.map { $0.appendingPathComponent("alpha") }
        let links = [fixture.home, fixture.home, project].enumerated().map {
            $0.element.appendingPathComponent(".claude/skills/route-\($0.offset)")
        }
        for checkout in checkouts.dropFirst() {
            try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
            try fixture.git(["init", "-b", "main"], at: checkout)
            try fixture.writeSkill("alpha", body: checkout.lastPathComponent, at: checkout.appendingPathComponent("alpha/SKILL.md"))
            try fixture.commit("Independent alpha", at: checkout)
        }
        for (target, link) in zip(targets, links) { try fixture.link(target, at: link) }
        try await seedInvocationRegistry(fixture, levels: [:], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        try await driver.choose("Claude Code", in: "全部宿主")
        let before = try invocationTree(fixture.directory)
        try await driver.choose("残留或冲突", in: "全部状态")
        _ = try await driver.element("匹配 3 个，共 3 个")
        try await attachSkillSurfaceWindow(driver, named: "claude-mixed-filter", main: true)

        let nodes = checkouts.map { SkillDirectoryNode.skill(.init(sourceKey: .localPath($0.path), repositoryRelativePath: "alpha")) }
        let scope = SurfaceScope(host: .claude, version: nil, workspace: project.path, mode: nil)
        for (workspace, expected) in [("", Set(nodes.prefix(2))), (project.path, Set(nodes))] {
            XCTAssertEqual(Set(model.readModel.matches(.init(host: .claude, status: .residueOrConflict, workspace: workspace))), expected)
        }
        try await driver.choose("checkout", in: "全部来源")
        _ = try await driver.element("匹配 1 个，共 3 个")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Claude Code 在项目 project", exact: false)

        let report = model.readModel.surface(for: nodes[0], in: scope, observations: [])
        let ambiguity = report.nameConflicts.first { $0.diagnostic?.kind == .ambiguous }
        let shadowing = report.nameConflicts.first { $0.diagnostic?.kind == .shadowed }
        print("LIB03 混合同名 · \(report.nameConflicts.map { ($0.diagnostic?.kind, $0.entries.map(\.asFoundPath)) })")
        XCTAssertEqual(report.nameConflicts.count, 2)
        XCTAssertEqual(Set(ambiguity?.entries.map(\.asFoundPath) ?? []), Set(links.prefix(2).map(\.path)))
        XCTAssertEqual(Set(shadowing?.entries.map(\.asFoundPath) ?? []), Set(links.map(\.path)))
        XCTAssertEqual(Set(report.nameConflicts.flatMap(\.entries).compactMap(\.canonicalTarget)), Set(targets.map(\.path)))
        let projectReport = model.readModel.surface(for: nodes[2], in: scope, observations: [])
        XCTAssertEqual(projectReport.nameConflicts.map(\.id), report.nameConflicts.map(\.id))
        XCTAssertEqual(report.nativeCommand, "/alpha")
        XCTAssertTrue(isUnknown(report.nativeCall))
        let ambiguitySummary = driver.find { $0.contains("个人范围") && $0.contains("歧义共存") && $0.contains("恢复") }
        let shadowingSummary = driver.find { $0.contains("Project Skill 被遮蔽") && $0.contains("恢复") }
        XCTAssertNotNil(ambiguitySummary)
        XCTAssertNotNil(shadowingSummary)
        try await attachSkillSurfaceWindow(driver, named: "claude-mixed-summary")
        try driver.scrollDetail(to: 1)
        _ = try await driver.element("同名入口")
        if let ambiguity { _ = try await driver.element(try XCTUnwrap(ambiguity.diagnostic).message) }
        if let shadowing { _ = try await driver.element(try XCTUnwrap(shadowing.diagnostic).message) }
        let routes = links.map { "复制路径 \($0.path)" }
        let destinations = targets.map { "实际去向 \($0.path)" }
        let attribution = "Claude Code（所选） · 已确认可达 · 分发方 Unknown · 缺少此入口的分发依据。"
        let review = "请保留此入口，按实际去向核对原件。"
        let disclosure = "完整路径、归属与依据"
        try await attachSkillSurfaceWindow(driver, named: "claude-mixed-paths")
        try await driver.press(disclosure)
        _ = try await driver.element(destinations[0])
        let checkedLabels = Set(routes + destinations + [attribution, review, disclosure])
        var labels: [String] = []
        _ = driver.find {
            if checkedLabels.contains($0) { labels.append($0) }
            return false
        }
        for (route, destination) in zip(routes, destinations) {
            let entry = [route, attribution, review, disclosure, destination]
            let matches = labels.indices.filter { labels[$0...].starts(with: entry) }
            XCTAssertEqual(matches.count, 1, "\(route) · \(attribution) · \(destination) 须有一条紧邻指引")
        }
        XCTAssertNil(driver.find { $0.hasPrefix("恢复 · ") && $0.contains(review) })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        try await driver.choose("C", in: "全部来源")
        _ = try await driver.element("匹配 1 个，共 3 个")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("个人范围内多个同名 Skill 歧义共存", exact: false)
        _ = try await driver.element("Project Skill 被遮蔽", exact: false)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        try await driver.press("阅读 alpha")
        try await driver.press("安装位置与维护详情")
        _ = try await driver.element(try XCTUnwrap(ambiguity?.diagnostic).message)
        _ = try await driver.element(try XCTUnwrap(shadowing?.diagnostic).message)
        print("LIB03 混合同名阅读器 · 项目 C 同时显示个人歧义和项目遮蔽")
        try await driver.press("关闭")
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testSkillSurfaceWindowDirectsDeepAliasGapToMainWindowScanIssue() async throws {
        let fixture = try makeFixture()
        let shallow = fixture.checkout.appendingPathComponent("b-wrapper")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shallow.appendingPathComponent("alpha"))
        let deep = (1...9).reduce(fixture.checkout) { $0.appendingPathComponent("z-\($1)") }
        let alias = deep.appendingPathComponent("alias")
        let missed = alias.appendingPathComponent("alpha")
        try fixture.link(shallow, at: alias)
        try await seedInvocationRegistry(fixture, levels: [:], roots: [fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        _ = try await driver.element("调用面 beta")
        let before = try invocationTree(fixture.directory)

        try await driver.openSurface("调用面 beta", model: model)
        try await driver.choose(fixture.checkout.path, in: "仅个人范围")
        let inventory = model.readModel.entryInventory
        XCTAssertEqual(model.readModel.scanOutcome, .complete)
        XCTAssertEqual(inventory.outcome, .partial)
        XCTAssertTrue(inventory.unidentifiedGaps.isEmpty)
        let issue = try XCTUnwrap(inventory.issues.first { $0.path == missed.path })
        let notice = try await driver.element("入口盘点不完整，不能断言当前范围没有入口。", exact: false)
        let text = driver.label(of: notice)
        print("LIB03 深别名 · \(text) · \(issue.path) · \(issue.reason)")
        XCTAssertTrue(text.contains("关闭详情，在主窗查看扫描问题和路径"))
        XCTAssertFalse(text.contains("核对上方问题"))
        XCTAssertNil(driver.find { $0 == "当前范围没有入口" })
        try await attachSkillSurfaceWindow(driver, named: "deep-alias-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        _ = try await driver.element("\(issue.path) · \(issue.reason)")
        try await attachSkillSurfaceWindow(driver, named: "deep-alias-main", main: true)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testSkillSurfaceWindowKeepsSameBrokenPathInBothScopes() async throws {
        let fixture = try makeFixture()
        let personalRoot = fixture.home.appendingPathComponent(".agents/skills")
        let team = personalRoot.appendingPathComponent("team")
        let broken = team.appendingPathComponent("alpha")
        try fixture.link(fixture.directory.appendingPathComponent("missing/alpha"), at: broken)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [:]], roots: [team], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        _ = try await driver.element("调用面 beta")
        let before = try invocationTree(fixture.directory)
        let gaps = model.readModel.entryInventory.unidentifiedGaps.filter { $0.asFoundPath == broken.path }
        XCTAssertEqual(gaps.count, 2)
        let personalGap = try XCTUnwrap(gaps.first { $0.scope == .personal })
        let projectGap = try XCTUnwrap(gaps.first { $0.scope == .project })
        let workspace = try XCTUnwrap(projectGap.projectRoot)
        XCTAssertTrue(personalGap.pathEvidence.contains { $0.location == personalRoot.path })
        XCTAssertTrue(projectGap.pathEvidence.contains { $0.location == team.path })
        XCTAssertEqual(Set(personalGap.hostImpacts.map(\.host)), [.codex, .antigravity, .pi])
        XCTAssertTrue(personalGap.hostImpacts.contains { $0.host == .pi && $0.reach == .confirmed })
        XCTAssertTrue(projectGap.hostImpacts.contains { $0.host == .pi && $0.reach == .candidate(runtime: "Pi", version: "1.9.1") })
        XCTAssertTrue(projectGap.hostImpacts.contains { $0.host == .antigravity && $0.reach == .candidate(runtime: "Antigravity ACP", version: "1.5.25") })
        let labels = ["个人范围 · \(broken.path)", "项目 \(workspace) · \(broken.path)"]
        print("LIB03 双范围断链 · \(gaps.map { ($0.scope, $0.pathEvidence.first?.location, $0.hostImpacts.map(\.reachDescription)) }) · 主窗 \(labels.map { label in driver.find { $0 == label } != nil })")
        for label in labels { XCTAssertNotNil(driver.find { $0 == label }) }
        _ = try await driver.element("Pi · 已确认可达")
        _ = try await driver.element("Pi · 候选 Pi 1.9.1", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "dual-scope-gap-main", main: true)
        try await driver.openSurface("调用面 beta", model: model)
        try await driver.choose(workspace, in: "仅个人范围")
        _ = try await driver.element("入口盘点不完整，不能断言当前范围没有入口。", exact: false)
        _ = try await driver.element("Pi（未选消费者） · 已确认可达", exact: false)
        _ = try await driver.element("Pi（未选消费者） · 候选 Pi 1.9.1", exact: false)
        _ = try await driver.element("安装 · 软链接 · 个人范围")
        _ = try await driver.element("安装 · 软链接 · 项目 \(workspace)")
        try driver.scrollDetail(to: 1)
        try await attachSkillSurfaceWindow(driver, named: "dual-scope-gap-surface")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testMainWindowDistinguishesSameTitleSourceFilters() async throws {
        let fixture = try makeFixture()
        let checkouts = ["a", "b"].map { fixture.directory.appendingPathComponent("\($0)/library") }
        for (index, checkout) in checkouts.enumerated() {
            try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
            try fixture.git(["init", "-b", "main"], at: checkout)
            let name = ["first", "second"][index]
            try fixture.writeSkill(name, at: checkout.appendingPathComponent("\(name)/SKILL.md"))
            try fixture.commit("Local library", at: checkout)
        }
        let missing = fixture.directory.appendingPathComponent("gone/retired")
        let registered = SkillIdentity(sourceKey: .localPath(missing.path), repositoryRelativePath: "retired-skill")
        try await seedInvocationRegistry(fixture, levels: [registered: [:]], roots: checkouts + [fixture.checkout], checkout: missing)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        _ = try await driver.element("调用面 first")
        let before = try invocationTree(fixture.directory)
        let popup = try await driver.waitFor("来源菜单") { driver.popup(containing: "全部来源") }
        let titles = popup.itemTitles
        let choices = ["…/a/library", "…/b/library"]
        print("LIB03 来源菜单 · \(titles)")
        XCTAssertFalse(titles.contains("library"))
        XCTAssertTrue(titles.contains("checkout"))
        XCTAssertTrue(titles.contains("retired"))
        for (index, title) in choices.enumerated() {
            XCTAssertTrue(titles.contains(title))
            if titles.contains(title) {
                try await driver.choose(title, in: "全部来源")
                _ = try await driver.element("匹配 1 个，共 6 个")
                _ = try await driver.element("调用面 \(["first", "second"][index])")
                XCTAssertNil(driver.find { $0 == "调用面 \(["second", "first"][index])" })
                try await attachSkillSurfaceWindow(driver, named: "source-filter-\(index)", main: true)
                try await driver.choose("仅来源", in: "全部状态")
                _ = try await driver.element("匹配 1 个，共 6 个")
                _ = try await driver.element("调用面 \(["first", "second"][index])")
                XCTAssertNil(driver.find { $0 == "调用面 \(["second", "first"][index])" })
                let heading = driver.find { $0 == "未接管" }
                print("LIB03 仅来源 · \(title) · 命中 \(["first", "second"][index]) 1/6 · 未接管标题 \(heading != nil)")
                XCTAssertNotNil(heading)
                try await attachSkillSurfaceWindow(driver, named: "source-only-\(index)", main: true)
                try await driver.choose("全部状态", in: "全部状态")
            }
        }
        try await driver.choose("retired", in: "全部来源")
        _ = try await driver.element("匹配 1 个，共 6 个")
        XCTAssertEqual(model.readModel.matches(.init(source: .source(registered.sourceKey))), [.skill(registered)])
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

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
        XCTAssertNil(driver.find { $0 == "请保留此入口，按实际去向核对原件。" })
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
        _ = try await driver.element("重试同步")
        try await attachSkillSurfaceWindow(driver, named: "disabled-double-conflict", main: true)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 disabled · 同一 Codex 路径两条冲突均显示：\(conflicts.map(\.recoverySuggestion))；盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowReportsProjectionLevelDifferencesUntilRechecked() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let helper = fixture.checkout.appendingPathComponent("alpha/agents/helper.txt")
        try fixture.write("上游辅助文件", at: helper)
        try fixture.commit("Add alpha helper", at: fixture.checkout)
        try await seedInvocationRegistry(fixture, levels: [identity: [.codex: .manualOnly]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        try await driver.choose("Codex", in: "全部宿主")

        let target = fixture.projection(.codex, "alpha")
        let body = target.appendingPathComponent("SKILL.md")
        let policy = target.appendingPathComponent("agents/openai.yaml")
        let bodyText = try fixture.text(body)
        let policyBytes = try Data(contentsOf: policy)
        let flag = "disable-model-invocation: true\n"
        XCTAssertTrue(bodyText.contains(flag))
        try fixture.write(bodyText.replacingOccurrences(of: flag, with: ""), at: body)
        try FileManager.default.removeItem(at: policy)
        let changed = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 alpha", model: model)

        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: nil)
        let report = model.readModel.surface(for: .skill(identity), in: scope, observations: [])
        XCTAssertEqual(report.claim, .manualOnly)
        XCTAssertEqual(report.installation, .present)
        XCTAssertTrue(report.deviations.isEmpty)
        XCTAssertTrue([report.firstRequest, report.indexDiscovery, report.nativeCall].allSatisfy(isUnknown))
        let claim = driver.label(of: try await driver.element("可见性主张", exact: false))
        XCTAssertTrue(claim.contains("仅手动"), claim)
        for name in ["首请求注入", "索引发现", "原生点名"] {
            let label = driver.label(of: try await driver.element(name, exact: false))
            XCTAssertTrue(label.contains(" · Unknown · "), label)
        }
        let entry = try XCTUnwrap(report.impacts.first { $0.asFoundPath == target.path })
        XCTAssertEqual(entry.hostImpacts.first?.authority, .verified(.reefward))
        let conflicts = model.readModel.entryInventory.conflicts.filter { $0.skillIdentity == identity && $0.host == .codex }
        XCTAssertEqual(Set(conflicts.map(\.reason)), [.projectionLevelMismatch])
        XCTAssertEqual(Set(conflicts.map(\.targetPath)), [body.path, policy.path])
        let review = try XCTUnwrap(entry.recovery)
        _ = try await driver.element(review, exact: false)
        _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Reefward")
        XCTAssertNil(driver.find { $0 == "请保留此入口，按实际去向核对原件。" })
        for conflict in conflicts {
            _ = try await driver.element("Codex · \(conflict.targetPath)\n\(conflict.recoverySuggestion)")
        }
        XCTAssertNil(driver.find { $0 == "重试同步" })
        try await attachSkillSurfaceWindow(driver, named: "s8-projection-main", main: true)
        try await driver.press("复制路径 \(target.path)")
        XCTAssertEqual(driver.pasteboard.string(forType: .string), target.path)
        try await driver.press("完整路径、归属与依据")
        for path in [body.path, policy.path] { _ = try await driver.element("依据 \(path)", exact: false) }
        try driver.scrollDetail(to: 0.64)
        try await attachSkillSurfaceWindow(driver, named: "s8-projection-difference")
        XCTAssertEqual(try invocationTree(fixture.directory), changed)
        print("LIB03 S8 主窗 · 仅手动 · \(body.path) · \(policy.path) · \(review) · 分发方 Reefward · 三格 Unknown · 盘点零写")

        try fixture.write(bodyText, at: body)
        try policyBytes.write(to: policy)
        let restored = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("两条档位差异清除") {
            model.canInspectInvocationSurface && model.readModel.entryInventory.conflicts.isEmpty ? () : nil
        }
        _ = try await driver.element("Codex 在个人范围有已确认入口", exact: false)
        XCTAssertNil(driver.find { $0.contains(review) || $0.hasPrefix("依据 \(body.path)") || $0.hasPrefix("依据 \(policy.path)") })
        try driver.scrollDetail(to: 0)
        try await attachSkillSurfaceWindow(driver, named: "s8-projection-rechecked")
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        print("LIB03 S8 重查 · 夹具恢复后两条差异与提示清除 · 重查零写")
    }
}
