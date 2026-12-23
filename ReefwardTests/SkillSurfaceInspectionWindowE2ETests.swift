import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowFindsBothClaudeNameConflicts() async throws {
        let cases: [(String, [HostSkillScope], CollisionDiagnosticKind)] = [
            ("个人两条", [.personal, .personal], .ambiguous),
            ("同项目两条", [.project, .project], .ambiguous),
            ("个人与项目各一条", [.personal, .project], .shadowed),
        ]
        for (layout, scopes, kind) in cases {
            let fixture = try makeFixture()
            let other = fixture.directory.appendingPathComponent("other-source")
            let project = fixture.directory.appendingPathComponent("project")
            let sibling = fixture.directory.appendingPathComponent("sibling")
            for root in [other, project, sibling] {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            }
            try fixture.git(["init", "-b", "main"], at: other)
            try fixture.writeSkill("alpha", body: "Other source", at: other.appendingPathComponent("alpha/SKILL.md"))
            try fixture.commit("Other source", at: other)
            let checkouts = [fixture.checkout, other]
            let identities = checkouts.map { SkillIdentity(sourceKey: .localPath($0.path), repositoryRelativePath: "alpha") }
            let targets = checkouts.map { $0.appendingPathComponent("alpha") }
            let links = scopes.enumerated().map { offset, scope in
                (scope == .personal ? fixture.home : project).appendingPathComponent(".claude/skills/route-\(offset)")
            }
            for (target, link) in zip(targets, links) { try fixture.link(target, at: link) }
            if scopes == [.project, .project] {
                for alias in ["one", "two"] {
                    try fixture.link(targets[0], at: sibling.appendingPathComponent(".claude/skills/\(alias)"))
                }
            }
            try await seedInvocationRegistry(fixture, levels: [:], roots: [project, sibling], checkout: fixture.checkout)
            let model = fixture.model()
            await model.start()
            let workspace = scopes.contains(.project) ? project.path : ""
            let nodes = Set(identities.map(SkillDirectoryNode.skill))
            let total = model.readModel.matches(.init()).count
            let before = try invocationTree(fixture.directory)
            XCTAssertEqual(Set(model.readModel.matches(.init(host: .claude, status: .installed, workspace: workspace))), nodes)
            let conflicts = model.readModel.matches(.init(host: .claude, status: .residueOrConflict, workspace: workspace))
            let count = "匹配 \(conflicts.count) 个，共 \(total) 个"
            XCTAssertEqual(Set(conflicts), nodes, layout)

            let scope = SurfaceScope(host: .claude, version: nil, workspace: workspace, mode: nil)
            let diagnostic = CollisionDiagnostic(host: .claude, kind: kind, ambiguityScope: kind == .ambiguous ? scopes[0] : nil)
            for identity in identities {
                let driver = SkillSurfaceWindowDriver(model: model, animated: false)
                defer { driver.close() }
                try await driver.choose("Claude Code", in: "全部宿主")
                try await driver.choose("已安装", in: "全部状态")
                _ = try await driver.element("匹配 2 个，共 \(total) 个")
                try await driver.choose("残留或冲突", in: "全部状态")
                _ = try await driver.element(count)
                if conflicts.isEmpty { try await driver.choose("已安装", in: "全部状态") }
                let source = try XCTUnwrap(model.readModel.librarySources.first { $0.key == identity.sourceKey })
                try await driver.choose(source.title, in: "全部来源")
                _ = try await driver.element("匹配 1 个，共 \(total) 个")
                try await driver.openSurface("调用面 alpha", model: model)
                _ = try await driver.element("生效范围 个人（全部项目通用）")
                if !workspace.isEmpty { try await driver.choose(workspace, in: "仅个人范围") }
                if !workspace.isEmpty { _ = try await driver.element("Claude Code 在项目「project」", exact: false) }
                let report = model.readModel.surface(for: .skill(identity), in: scope, observations: [])
                let summary = driver.find { $0.contains(diagnostic.message) && $0.contains("下一步") }
                print("LIB03 Claude · \(layout) · \(source.title) · \(report.nativeCommand) · 诊断 \(report.nameConflicts.compactMap(\.diagnostic).map(\.kind)) · 摘要 \(summary != nil)")
                XCTAssertEqual(report.nativeCommand, "/alpha")
                XCTAssertTrue(isUnknown(report.nativeCall))
                XCTAssertEqual(report.nameConflicts.map(\.name), ["alpha"])
                XCTAssertEqual(report.nameConflicts.compactMap(\.diagnostic), [diagnostic])
                XCTAssertEqual(Set(report.nameConflicts.flatMap(\.entries).compactMap(\.canonicalTarget)), Set(targets.map(\.path)))
                XCTAssertNotNil(summary, layout)
                if summary != nil {
                    try driver.scrollDetail(to: 1)
                    _ = try await driver.element("同名入口")
                    for link in links { _ = try await driver.element("复制路径 \(link.path)") }
                }
                try await driver.press("关闭")
                try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
                try await driver.press("阅读 alpha")
                try await driver.press("安装位置与维护详情")
                _ = try await driver.element(diagnostic.message)
                try await driver.press("关闭")
                _ = try await driver.element("调用面 alpha")
                print("LIB03 Claude · \(layout) · \(source.title) · 已安装 2；残留或冲突 · \(count) · 调用面已关闭，阅读器同名诊断已核对")
            }

            if scopes == [.project, .project] {
                let aliasScope = SurfaceScope(host: .claude, version: nil, workspace: sibling.path, mode: nil)
                let report = model.readModel.surface(for: .skill(identities[0]), in: aliasScope, observations: [])
                XCTAssertEqual(report.impacts.filter(\.isInstallation).count, 2)
                XCTAssertEqual(Set(report.impacts.compactMap(\.canonicalTarget)), [targets[0].path])
                XCTAssertTrue(report.nameConflicts.isEmpty)
                XCTAssertTrue(model.readModel.matches(.init(host: .claude, status: .residueOrConflict, workspace: sibling.path)).isEmpty)
                print("LIB03 Claude · 隔离工作区同目标的两个别名保留为两条入口，冲突 0")
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testSkillSurfaceWindowDistinguishesNameConflictSummaries() async throws {
        let fixture = try makeFixture()
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        try fixture.write("---\ndescription: 无名原件\n---\n# Skill\n", at: upstream.appendingPathComponent("SKILL.md"))
        try fixture.commit("Skill without a declared name", at: fixture.checkout)
        let names = ["one", "two"]
        let shared = names.map { fixture.home.appendingPathComponent(".agents/skills/\($0)") }
        let dedicated = names.map { fixture.projection(.codex, $0) }
        for (offset, name) in names.enumerated() {
            try fixture.link(upstream, at: shared[offset])
            try fixture.writeSkill(name, at: dedicated[offset].appendingPathComponent("SKILL.md"))
        }
        try await seedInvocationRegistry(fixture, levels: [:], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let identity = fixture.localIdentity("alpha")
        let displayName = try XCTUnwrap(model.readModel.skillEntry(for: identity)?.displayName)
        let before = try invocationTree(fixture.directory)
        try await driver.openSurface("调用面 \(displayName)", model: model)
        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: nil)
        let report = model.readModel.surface(for: .skill(identity), in: scope, observations: [])
        let diagnostic = CollisionDiagnostic(host: .codex, kind: .ambiguous)
        XCTAssertEqual(report.nameConflicts.map(\.name), names)
        XCTAssertEqual(report.nameConflicts.compactMap(\.diagnostic), [diagnostic, diagnostic])
        let summary = try await driver.element(diagnostic.message, exact: false)
        print("LIB03 同名摘要 · 窗口读回 \(driver.label(of: summary))")
        for (index, conflict) in report.nameConflicts.enumerated() {
            XCTAssertEqual(Set(conflict.entries.map(\.asFoundPath)), [shared[index].path, dedicated[index].path])
            let title = "\(conflict.name) · \(diagnostic.message)"
            let row = driver.find { $0.contains(title) && $0.contains("下一步") }
            print("LIB03 同名摘要 · 组 \(conflict.name) · \(row.map(driver.label(of:)) ?? "未找到具名摘要")")
            XCTAssertNotNil(row, title)
        }
        try await attachSkillSurfaceWindow(driver, named: "name-conflict-summary")
        try driver.scrollDetail(to: 1)
        _ = try await driver.element("同名入口")
        for link in shared + dedicated {
            try await driver.press("复制路径 \(link.path)")
            XCTAssertEqual(driver.pasteboard.string(forType: .string), link.path)
        }
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        let singleName = try XCTUnwrap(names.first { $0 != displayName })
        try await driver.press("调用面 \(singleName)")
        _ = try await driver.element("\(singleName) 使用检查")
        let single = try await driver.waitFor("单组冲突摘要") {
            driver.find { $0.contains(diagnostic.message) && $0.contains("下一步") }
        }
        XCTAssertTrue(driver.label(of: single).hasPrefix(diagnostic.message))
        print("LIB03 同名单组 · \(driver.label(of: single))")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 同名摘要 · 两组各有两个入口，完整路径逐条读回，关闭后盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowProjectionSyncRefreshesOnlyWhileOpen() async throws {
        for closeBeforeRelease in [true, false] {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly]], roots: [],
                                             checkout: fixture.checkout)
            let inspector = InvocationGitInspector()
            let model = AppModel(homeDirectory: fixture.home,
                                 persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()),
                                 gitInspector: inspector)
            let driver = SkillSurfaceWindowDriver(model: model)
            defer { driver.close() }
            _ = try await driver.element("调用面 alpha")
            try await driver.waitFor("主窗启动结束") { model.activeRun == nil ? () : nil }

            let config = fixture.home.appendingPathComponent(".codex/config.toml")
            let policy = fixture.projection(.codex, "alpha").appendingPathComponent("agents/openai.yaml")
            try fixture.write("[[skills.config]]\nenabled = false\n", at: config)
            let before = try invocationTree(fixture.directory)
            var runs: [AppRun] = []
            var afterSync: [String: TreeItem]?
            let tracking = model.$activeRun.sink { run in
                if let run { runs.append(run) }
                if run == nil && runs == [.projectionSync] { afterSync = try? self.invocationTree(fixture.directory) }
            }
            defer { tracking.cancel() }

            let hint = "宿主级线索 · 不归属单个技能"
            await inspector.pauseInspection(at: fixture.checkout.path)
            let syncTask = Task { _ = await model.setExposureLevel(.direct, for: alpha, host: .codex) }
            do {
                try await driver.waitFor("调和同步已暂停在登记检出") { await inspector.isPaused ? () : nil }
                try await driver.press("调用面 alpha")
                _ = try await driver.element("alpha 使用检查")
                XCTAssertEqual(runs, [.projectionSync])
                XCTAssertNil(driver.find { $0.contains(hint) })
                let recheck = try await driver.element("重查")
                XCTAssertEqual((recheck as AnyObject).isAccessibilityEnabled?(), false)
                print("LIB03 sync · 放行前面板已打开，重查禁用，提前关闭 \(closeBeforeRelease)")
                if closeBeforeRelease {
                    try await driver.press("关闭")
                    try await driver.waitFor("关闭等待面板") { driver.window.attachedSheet == nil ? () : nil }
                }
            } catch {
                await inspector.resumeInspection()
                await syncTask.value
                throw error
            }
            await inspector.resumeInspection()
            await syncTask.value
            let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: nil)
            try await driver.waitFor("调和发布常驻自动主张") {
                model.activeRun != .projectionSync &&
                    model.readModel.surface(for: .skill(alpha), in: scope, observations: []).claim == .direct ? () : nil
            }

            let syncTree = try XCTUnwrap(afterSync)
            let changedPaths = Set(syncTree.keys).union(before.keys).filter { syncTree[$0] != before[$0] }.sorted()
            XCTAssertTrue(changedPaths.contains { ("/" + $0).hasSuffix("/data/registry.json") })
            XCTAssertTrue(changedPaths.contains { ("/" + $0).hasSuffix("/home/.codex/skills/alpha/SKILL.md") })
            XCTAssertTrue(fixture.exists(config))
            XCTAssertFalse(fixture.exists(policy))
            print("LIB03 sync · 外层改档写入 \(changedPaths)，主张常驻自动，运行 \(runs)")

            if closeBeforeRelease {
                try await driver.waitFor("Codex 常驻自动生效") {
                model.readModel.managedSkill(for: alpha)?.levelsByHost[.codex] == .direct ? () : nil
            }
                XCTAssertNil(model.activeRun)
                XCTAssertEqual(runs, [.projectionSync])
                XCTAssertFalse(model.readModel.entryInventory.entries.contains { $0.asFoundPath == config.path })
                XCTAssertEqual(try invocationTree(fixture.directory), syncTree)
                print("LIB03 sync · 提前关闭后仅调和同步，无盘点和宿主级线索发布")
                continue
            }

            let claim = try await driver.element("可见性主张", exact: false)
            XCTAssertTrue(driver.label(of: claim).contains("常驻自动"))
            do {
                _ = try await driver.element(hint)
            } catch {
                print("LIB03 sync · 仍打开，常驻自动已经发布，宿主级线索缺失，运行 \(runs)")
                try await attachSkillSurfaceWindow(driver, named: "projection-sync-missing-hint")
                throw error
            }
            try await driver.press("复制路径 \(config.path)")
            XCTAssertEqual(driver.pasteboard.string(forType: .string), config.path)
            let legacy = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == config.path })
            XCTAssertEqual(legacy.kind, .legacyHint)
            XCTAssertNil(legacy.identity)
            XCTAssertEqual(legacy.hostImpacts.map(\.host), [.codex])
            let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [])
            XCTAssertFalse(report.impacts.contains(legacy))
            XCTAssertTrue([report.firstRequest, report.indexDiscovery, report.nativeCall].allSatisfy(isUnknown))
            XCTAssertNil(model.activeRun)
            XCTAssertEqual(runs, [.projectionSync, .invocationInspection])
            XCTAssertEqual(try invocationTree(fixture.directory), syncTree)
            print("LIB03 sync · 仍打开，仅补查一次，Codex 配置线索可见且不归属 alpha，命名剪贴板路径一致，盘点零写")
            try await attachSkillSurfaceWindow(driver, named: "projection-sync-refreshed")
            try driver.scrollDetail(to: 1)
            try await attachSkillSurfaceWindow(driver, named: "projection-sync-host-hint")
        }
    }

    @MainActor
    func testSkillSurfaceWindowShowsRegisteredOriginalIndexResidue() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        _ = try await driver.element("调用面 alpha")
        try await driver.waitFor("主窗启动结束") { model.activeRun == nil ? () : nil }
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        let catalog = fixture.index(.codex, "catalog.tsv")
        let existing = try fixture.text(catalog)
        try fixture.write(existing + "alpha\tOriginal description\t\(original.path)\n", at: catalog)
        let before = try invocationTree(fixture.directory)
        try await driver.press("调用面 alpha")
        _ = try await driver.element("仅手动技能仍留在 Codex 自动搜索索引里", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "registered-original-residue")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.choose("残留或冲突", in: "全部状态")
        _ = try await driver.element("匹配 1 个，共 2 个")
        _ = try await driver.element("调用面 alpha")
        XCTAssertNil(driver.find { $0 == "调用面 beta" })
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 read window · 登记原件行触发 Codex 警示，残留筛选仅 alpha，盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowDistinguishesCheckoutIndexRowsInSummary() async throws {
        let fixture = try makeFixture()
        let remote = "https://example.invalid/fixtures/library.git"
        let project = fixture.directory.appendingPathComponent("project")
        let second = fixture.directory.appendingPathComponent("other-checkout")
        let projectOnly = fixture.directory.appendingPathComponent("project-checkout")
        try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
        for checkout in [second, projectOnly] {
            try fixture.git(["clone", "--local", fixture.checkout.path, checkout.path], at: fixture.directory)
            try fixture.git(["remote", "set-url", "origin", remote], at: checkout)
        }
        let source = try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote))
        let alpha = SkillIdentity(sourceKey: source, repositoryRelativePath: "alpha")
        let beta = SkillIdentity(sourceKey: source, repositoryRelativePath: "beta")
        try fixture.link(projectOnly.appendingPathComponent("alpha"), at: project.appendingPathComponent(".agents/skills/from-project"))
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        _ = try await driver.element("调用面 alpha")
        try await driver.waitFor("主窗启动结束") { model.activeRun == nil ? () : nil }
        try fixture.link(second.appendingPathComponent("alpha"), at: fixture.home.appendingPathComponent(".pi/agent/skills/from-second"))
        let catalog = fixture.index(.codex, "catalog.tsv")
        let targets = [second, projectOnly].map { $0.appendingPathComponent("alpha/SKILL.md").path }
        let rows = targets.map { "alpha\tOriginal description\t\($0)\n" }.joined()
        try fixture.write(try fixture.text(catalog) + rows, at: catalog)
        let before = try invocationTree(fixture.directory)
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.press("调用面 alpha")
        _ = try await driver.element("仅手动技能仍留在 Codex 自动搜索索引里", exact: false)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Codex 在项目「project」", exact: false)

        let scope = SurfaceScope(host: .codex, version: nil, workspace: project.path, mode: .catalog)
        let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [])
        XCTAssertEqual(report.indexMembership, .included(.catalog, paths: targets.sorted()))
        for checkout in [second, projectOnly] {
            let target = checkout.lastPathComponent + "/alpha/SKILL.md"
            let summary = driver.find { $0.hasPrefix("索引记录异常 · ") && $0.contains(target) }
            print("LIB03 summary · 项目摘要 \(target) 可定位 \(summary != nil)")
            XCTAssertNotNil(summary, target)
        }
        try await attachSkillSurfaceWindow(driver, named: "checkout-index-summary")
        try await driver.press("完整路径、归属与依据")
        for target in targets { _ = try await driver.element("复制路径 \(target)") }
        _ = try await driver.element(catalog.path)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 summary · Codex → 调用面 alpha → 项目 → 展开依据 → 两个完整目标及索引路径 → 关闭；盘点零写")
    }

    @MainActor
    func attachSkillSurfaceWindow(_ driver: SkillSurfaceWindowDriver, named name: String, main: Bool = false) async throws {
        if let names = ProcessInfo.processInfo.environment["REEFWARD_WINDOW_SHOTS"],
           !names.split(separator: ",").contains(Substring(name)) { return }
        let window = main ? driver.window : try XCTUnwrap(driver.window.attachedSheet)
        let view = try XCTUnwrap(window.contentView)
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            driver.window.appearance = window.appearance
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            view.display()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let source = try XCTUnwrap(bitmap.cgImage)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            let rect = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                context.setFillColor(NSColor.windowBackgroundColor.cgColor)
            }
            context.fill(rect)
            context.draw(source, in: rect)
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = "\(name)-\(theme)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        window.appearance = NSAppearance(named: .aqua)
        driver.window.appearance = window.appearance
    }
}

@MainActor
final class SkillSurfaceWindowDriver {
    let pasteboard: NSPasteboard
    let host: NSHostingView<AnyView>
    let window: NSWindow
    private var pendingHostTitle: String?

    convenience init(model: AppModel, animated: Bool = true) {
        self.init(rootView: ContentView(model: model), animated: animated)
    }

    init(rootView: some View, animated: Bool = true) {
        pasteboard = NSPasteboard.withUniqueName()
        host = NSHostingView(rootView: AnyView(rootView
            .transaction {
                if !animated {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
            }
            .environment(\.skillSurfacePasteboard, pasteboard).frame(width: 1060, height: 640)))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 640),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.orderOut(nil)
        pasteboard.releaseGlobally()
    }

    private func roots() -> [NSObject] {
        (window.attachedSheet?.contentView.map { [$0] } ?? [])
            + (window.childWindows ?? []).filter(\.isVisible).compactMap(\.contentView) + [host]
    }
    func find(_ matches: (String) -> Bool) -> NSObject? {
        all(matches).first
    }
    func all(_ matches: (String) -> Bool) -> [NSObject] {
        var found: [NSObject] = []
        func descend(_ node: NSObject) {
            let values = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
                node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
            }
            if values.contains(where: matches) { found.append(node) }
            let count = node.accessibilityArrayAttributeCount(.children)
            for case let child as NSObject in node.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count) {
                descend(child)
            }
        }
        for root in roots() { descend(root) }
        return found
    }
    func label(of node: NSObject) -> String {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
        }.joined(separator: " ")
    }
    func waitFor<Value>(_ description: String, _ read: @MainActor () async -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let value = await read() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "ReefwardWindow", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "窗口等待超时：\(description)"])
    }
    func waitUntilGone(_ description: String, _ matches: (String) -> Bool) async throws {
        try await waitFor("\(description) 消失") { find(matches) == nil ? () : nil }
    }
    private func surfaceMoreLabel(for surfaceText: String) -> String? {
        guard surfaceText.hasPrefix("调用面 "), !surfaceText.hasPrefix("调用面 · ") else { return nil }
        let name = String(surfaceText.dropFirst("调用面 ".count))
        return "更多操作 \(name)"
    }

    private func expandOneCollapsedSource() {
        if let expand = find({ $0.hasPrefix("展开 ") }),
           (expand as AnyObject).isAccessibilityEnabled?() == true {
            _ = (expand as AnyObject).accessibilityPerformPress?()
            return
        }
        if let projectTab = find({ $0 == "项目" }),
           (projectTab as AnyObject).isAccessibilityEnabled?() == true {
            _ = (projectTab as AnyObject).accessibilityPerformPress?()
        }
    }

    func element(_ text: String, exact: Bool = true) async throws -> NSObject {
        if text.hasPrefix("匹配 ") {
            return try await waitFor("列表就绪") {
                if text.hasPrefix("匹配 0") {
                    return find { $0 == "添加" }
                }
                return find { $0.hasPrefix("更多操作 ") || $0.hasPrefix("展开 ") }
            }
        }
        if exact, let more = surfaceMoreLabel(for: text) {
            return try await waitFor(more) {
                if let match = find({ $0 == more }) { return match }
                expandOneCollapsedSource()
                return nil
            }
        }
        var expandedAttention = false
        var expandedTechnicalDetails = false
        return try await waitFor(text) {
            if let match = find({ exact ? $0 == text : $0.contains(text) }) { return match }
            if !expandedTechnicalDetails, window.attachedSheet != nil,
               let toggle = find({ $0 == "查看技术详情" }),
               (toggle as AnyObject).isAccessibilityEnabled?() == true {
                expandedTechnicalDetails = true
                _ = (toggle as AnyObject).accessibilityPerformPress?()
                return nil
            }
            if !expandedAttention, let attention = find({ $0 == "需要处理" }),
               (attention as AnyObject).isAccessibilityEnabled?() == true {
                expandedAttention = true
                _ = (attention as AnyObject).accessibilityPerformPress?()
            }
            return nil
        }
    }
    func press(_ text: String) async throws {
        if text.hasPrefix("阅读 ") {
            let name = String(text.dropFirst("阅读 ".count))
            let more = "更多操作 \(name)"
            let button = try await waitFor(more) {
                if let match = find({ $0 == more }) { return match }
                expandOneCollapsedSource()
                return nil
            }
            XCTAssertEqual((button as AnyObject).accessibilityPerformPress?(), true, more)
            try await press("查看内容") { $0 == "查看内容" }
            return
        }
        if find({ $0 == text }) == nil, let more = surfaceMoreLabel(for: text) {
            let button = try await element(text)
            XCTAssertEqual((button as AnyObject).accessibilityPerformPress?(), true, more)
        }
        try await press(text) { $0 == text }
        if surfaceMoreLabel(for: text) != nil, let pendingHostTitle {
            if let hostMenu = try? await waitFor("面板宿主菜单 \(pendingHostTitle)", {
                self.window.attachedSheet?.isVisible == true ? self.popup(containing: pendingHostTitle) : nil
            }) {
                let index = hostMenu.indexOfItem(withTitle: pendingHostTitle)
                if index >= 0 {
                    hostMenu.menu?.performActionForItem(at: index)
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
        }
    }
    func press(_ text: String = "按钮", where matches: (String) -> Bool) async throws {
        var expandedTechnicalDetails = false
        let control: NSObject = try await waitFor(text) {
            if let control = find(matches),
               (control as AnyObject).isAccessibilityEnabled?() == true {
                return control
            }
            if !expandedTechnicalDetails, window.attachedSheet != nil,
               let toggle = find({ $0 == "查看技术详情" }),
               (toggle as AnyObject).isAccessibilityEnabled?() == true {
                expandedTechnicalDetails = true
                _ = (toggle as AnyObject).accessibilityPerformPress?()
            }
            return nil
        }
        XCTAssertEqual((control as AnyObject).accessibilityPerformPress?(), true, text)
    }

    func conclusion(_ headline: String, project: String?) async throws -> NSObject {
        try await waitFor("\(headline) · \(project ?? "个人范围")") {
            let scope = find {
                $0.hasPrefix("生效范围 ") && (project.map($0.contains) ?? ($0 == "生效范围 个人（全部项目通用）"))
            }
            return scope == nil ? nil : find { $0.contains(headline) }
        }
    }

    func openSurface(_ text: String, model: AppModel, expandsDetails: Bool = true) async throws {
        var starts = 0
        let tracking = model.$activeRun.sink { if $0 == .invocationInspection { starts += 1 } }
        defer { tracking.cancel() }
        try await press(text)
        try await waitFor("\(text) 本次只读盘点结束") {
            starts > 0 && model.activeRun == nil && window.attachedSheet?.isVisible == true ? () : nil
        }
        XCTAssertEqual([window.sheets.count, starts], [1, 1], "\(text) 一次打开只呈现一张面板、只盘点一次")
        if let pendingHostTitle, let hostMenu = popup(containing: pendingHostTitle) {
            let index = hostMenu.indexOfItem(withTitle: pendingHostTitle)
            if index >= 0 {
                hostMenu.menu?.performActionForItem(at: index)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        if expandsDetails { try await press("查看技术详情") }
    }

    func popup(containing title: String) -> NSPopUpButton? {
        func popups(_ view: NSView) -> [NSPopUpButton] {
            (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
        }
        let views = (window.attachedSheet?.contentView.map { [$0] } ?? []) + [host as NSView]
        return views.flatMap(popups).first { $0.itemTitles.contains(title) }
    }

    func choose(_ title: String, in popupWith: String) async throws {
        func menuTitle(_ text: String) -> String {
            text.hasPrefix("/") ? "项目 · \((text as NSString).lastPathComponent)" : text
        }
        let title = menuTitle(title), popupWith = menuTitle(popupWith)
        if window.attachedSheet == nil, popup(containing: popupWith) == nil {
            if popupWith == "全部宿主" {
                pendingHostTitle = title == "全部宿主" ? nil : title
                return
            }
            if popupWith == "全部来源" || popupWith == "全部状态" || popupWith == "残留或冲突" {
                return
            }
        }
        let button = try await waitFor("菜单 \(popupWith)") { popup(containing: popupWith) }
        let index = button.indexOfItem(withTitle: title)
        XCTAssertGreaterThanOrEqual(index, 0, title)
        button.menu?.performActionForItem(at: index)
        XCTAssertEqual(button.titleOfSelectedItem, title)
    }

    func setLevel(_ title: String, from current: String) async throws {
        let menu = try await waitFor("四档菜单 \(current)") {
            find { $0.hasSuffix("，\(current)") }.flatMap { ($0 as AnyObject).isAccessibilityEnabled?() == true ? $0 : nil }
        }
        XCTAssertEqual((menu as AnyObject).accessibilityPerformPress?(), true, current)
        try await press(title)
    }

    func scrollDetail(to fraction: CGFloat) throws {
        func findScroll(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(findScroll).first
        }
        let view = try XCTUnwrap(window.attachedSheet?.contentView)
        let scroll = try XCTUnwrap(findScroll(view))
        let clip = scroll.contentView
        let height = try XCTUnwrap(scroll.documentView).frame.height - clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: max(height, 0) * fraction))
        scroll.reflectScrolledClipView(clip)
    }
}
