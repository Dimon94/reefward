import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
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
            try await driver.press("Codex · 仅手动")
            await inspector.pauseInspection(at: fixture.checkout.path)
            do {
                try await driver.press("Codex · 常驻自动")
                try await driver.waitFor("调和同步已暂停在登记检出") { await inspector.isPaused ? () : nil }
                try await driver.press("调用面 alpha")
                _ = try await driver.element("调用面 · alpha")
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
                throw error
            }
            await inspector.resumeInspection()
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
                _ = try await driver.element("Codex · 常驻自动")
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
        _ = try await driver.element("Codex 技能索引仍收录仅手动技能", exact: false)
        try await attachSkillSurfaceWindow(driver, named: "registered-original-residue")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        try driver.choose("Codex", in: "全部宿主")
        try driver.choose("残留或冲突", in: "全部状态")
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
        try driver.choose("Codex", in: "全部宿主")
        try await driver.press("调用面 alpha")
        _ = try await driver.element("Codex 技能索引仍收录仅手动技能", exact: false)
        try driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Codex 在项目 project", exact: false)

        let scope = SurfaceScope(host: .codex, version: nil, workspace: project.path, mode: .catalog)
        let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [])
        XCTAssertEqual(report.indexMembership, .included(.catalog, paths: targets.sorted()))
        for checkout in [second, projectOnly] {
            let target = checkout.lastPathComponent + "/alpha/SKILL.md"
            let summary = driver.find { $0.hasPrefix("索引行 · ") && $0.contains(target) }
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
    private func attachSkillSurfaceWindow(_ driver: SkillSurfaceWindowDriver, named name: String) async throws {
        let window = try XCTUnwrap(driver.window.attachedSheet)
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

    init(model: AppModel) {
        pasteboard = NSPasteboard.withUniqueName()
        host = NSHostingView(rootView: AnyView(ContentView(model: model)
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

    private func roots() -> [NSObject] { (window.attachedSheet?.contentView.map { [$0] } ?? []) + [host] }
    func find(_ matches: (String) -> Bool) -> NSObject? {
        func descend(_ node: NSObject) -> NSObject? {
            let values = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
                node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
            }
            if values.contains(where: matches) { return node }
            let count = node.accessibilityArrayAttributeCount(.children)
            for case let child as NSObject in node.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count) {
                if let match = descend(child) { return match }
            }
            return nil
        }
        for root in roots() { if let match = descend(root) { return match } }
        return nil
    }
    func label(of node: NSObject) -> String {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
        }.joined(separator: " ")
    }
    func waitFor<Value>(_ description: String, _ read: () async -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let value = await read() { return value }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "ReefwardWindow", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "窗口等待超时：\(description)"])
    }
    func element(_ text: String, exact: Bool = true) async throws -> NSObject {
        try await waitFor(text) { find { exact ? $0 == text : $0.contains(text) } }
    }
    func press(_ text: String) async throws {
        let control: NSObject = try await waitFor(text) {
            guard let control = find({ $0 == text }),
                  (control as AnyObject).isAccessibilityEnabled?() == true else { return nil }
            return control
        }
        XCTAssertEqual((control as AnyObject).accessibilityPerformPress?(), true, text)
    }

    func choose(_ title: String, in popupWith: String) throws {
        func popups(_ view: NSView) -> [NSPopUpButton] {
            (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
        }
        let views = (window.attachedSheet?.contentView.map { [$0] } ?? []) + [host as NSView]
        let popup = try XCTUnwrap(views.flatMap(popups).first { $0.itemTitles.contains(popupWith) }, popupWith)
        let index = popup.indexOfItem(withTitle: title)
        XCTAssertGreaterThanOrEqual(index, 0, title)
        popup.menu?.performActionForItem(at: index)
        XCTAssertEqual(popup.titleOfSelectedItem, title)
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
