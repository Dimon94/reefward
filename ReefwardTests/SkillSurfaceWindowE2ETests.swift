import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowFiltersByRegisteredSourceAfterCheckoutDisappears() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try fixture.writeSkill("independent-copy", at: fixture.projection(.codex, "independent-copy").appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let title = try XCTUnwrap(model.readModel.sourceItem(for: alpha.sourceKey)?.displayName)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let host = NSHostingView(rootView: ContentView(model: model)
            .environment(\.skillSurfacePasteboard, pasteboard).frame(width: 1060, height: 640))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        func popups(_ view: NSView) -> [NSPopUpButton] {
            (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
        }
        func popup(_ item: String) throws -> NSPopUpButton {
            let menus = popups(host)
            return try XCTUnwrap(menus.first { $0.itemTitles.contains(item) }, "\(item)；菜单 \(menus.map(\.itemTitles))")
        }
        func choose(_ item: String, from menu: NSPopUpButton) throws {
            let index = menu.indexOfItem(withTitle: item)
            XCTAssertGreaterThanOrEqual(index, 0, item)
            try XCTUnwrap(menu.menu).performActionForItem(at: index)
            XCTAssertEqual(menu.titleOfSelectedItem, item)
        }
        func contains(_ label: String, in node: NSObject) -> Bool {
            if ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].contains(where: { key in
                node.responds(to: NSSelectorFromString(key)) && node.value(forKey: key) as? String == label
            }) { return true }
            let count = node.accessibilityArrayAttributeCount(.children)
            return node.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count).contains {
                ($0 as? NSObject).map { contains(label, in: $0) } ?? false
            }
        }
        func waitFor(_ label: String, until condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "ReefwardWindow", code: 1, userInfo: [NSLocalizedDescriptionKey: label])
        }
        func waitFor(_ label: String) async throws {
            try await waitFor(label) { contains(label, in: host) }
        }
        func attach(_ name: String) async throws {
            for (label, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                host.display()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = NSImage(size: host.bounds.size, flipped: false) { rect in
                    let background = appearance == .aqua ? NSColor.white : NSColor.black
                    background.setFill()
                    rect.fill()
                    bitmap.draw(in: rect)
                    return true
                }
                let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                let attachment = XCTAttachment(data: try XCTUnwrap(rep.representation(using: .png, properties: [:])),
                                               uniformTypeIdentifier: "public.png")
                attachment.name = "\(name)-\(label)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }

        try await waitFor("调用面 alpha")
        try await waitFor("调用面 independent-copy")
        try await waitFor("主窗启动结束") { model.activeRun == nil && !popups(host).isEmpty }
        let moved = fixture.directory.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: fixture.checkout, to: moved)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        try await waitFor(title)
        host.layoutSubtreeIfNeeded()
        let result = model.readModel
        XCTAssertNil(result.sourceItem(for: alpha.sourceKey))
        XCTAssertTrue(result.mappingTargets.isEmpty)
        XCTAssertTrue(result.checkoutCards(for: alpha.sourceKey).isEmpty)
        XCTAssertEqual(result.managedSkill(for: alpha)?.isUpstreamAvailable, false)
        let changed = await model.setExposureLevel(.disabled, for: alpha, host: .codex)
        XCTAssertFalse(changed)
        let registered = LibraryFilter(source: .source(alpha.sourceKey), host: .codex, status: .insufficientEvidence)
        XCTAssertEqual(result.matches(registered), [.skill(alpha)])
        let source = try popup("全部来源")
        print("LIB03 source 失联分组 \(title)；来源菜单 \(source.itemTitles)；按登记键命中 \(result.matches(registered).count)")
        XCTAssertEqual(source.itemTitles.filter { $0 == title }.count, 1)
        try choose("Codex", from: popup("全部宿主"))
        try choose("证据不足", from: popup("全部状态"))
        try choose("来源不明", from: source)
        try await waitFor("匹配 1 个，共 2 个")
        try await waitFor("调用面 independent-copy")
        XCTAssertFalse(contains("调用面 alpha", in: host))
        if source.itemTitles.contains(title) {
            try choose(title, from: source)
            try await waitFor("调用面 alpha")
            XCTAssertFalse(contains("调用面 independent-copy", in: host))
            print("LIB03 source 已选 \(source.titleOfSelectedItem ?? "—") × Codex × 证据不足；仅 alpha；来源不明仅独立副本")
        }
        try await attach("lost-checkout")
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        try choose("全部来源", from: source)
        try FileManager.default.moveItem(at: moved, to: fixture.checkout)
        let restored = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        try await waitFor("调用面 alpha")
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(try popup("全部来源").itemTitles.filter { $0 == title }.count, 1)
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.isUpstreamAvailable, true)
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        print("LIB03 source 恢复后同键一项；两次盘点零写")
    }

    @MainActor
    func testSkillSurfaceWindowFiltersInspectsAndRestoresFocusWithoutWrites() async throws {
        let fixture = try makeFixture()
        let projects = fixture.directory.appendingPathComponent("projects")
        let project = projects.appendingPathComponent("project")
        let sibling = projects.appendingPathComponent("sibling")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try fixture.git(["init", "-b", "main"], at: project)
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: project.appendingPathComponent(".claude/skills/gamma"))
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: project.appendingPathComponent(".agents/skills/gamma"))
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: sibling.appendingPathComponent(".agents/skills/gamma"))
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let gamma = SkillDirectoryNode.skill(fixture.localIdentity("gamma"))
        try await seedInvocationRegistry(
            fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
            roots: [projects], checkout: fixture.checkout,
            sourceMappings: [fixture.home.appendingPathComponent(".codex/skills/stale").path:
                                SourceMappingRecord(skillSourceKey: alpha.sourceKey.registryValue, repositoryRelativePath: "alpha")]
        )
        let shared = fixture.home.appendingPathComponent(".agents/skills/gamma")
        let broken = fixture.home.appendingPathComponent(".agents/skills/broken")
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: shared)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: fixture.home.appendingPathComponent(".agents/skills/old-alpha"))

        let inspector = InvocationGitInspector()
        let model = AppModel(homeDirectory: fixture.home,
                             persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()),
                             gitInspector: inspector)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let host = NSHostingView(rootView: ContentView(model: model)
            .environment(\.skillSurfacePasteboard, pasteboard).frame(width: 1060, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        var log: [String] = []

        func roots() -> [NSObject] { (window.attachedSheet?.contentView.map { [$0] } ?? []) + [host] }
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
            let control = try await element(text)
            XCTAssertEqual((control as AnyObject).accessibilityPerformPress?(), true, text)
        }
        func expand(_ title: String) async throws {
            let toggle = try await element(title, exact: false)
            XCTAssertEqual((toggle as AnyObject).accessibilityPerformPress?(), true, title)
            try await settle()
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
        func settle() async throws {
            try await waitFor("盘点结束") { model.activeRun == nil ? () : nil }
        }
        func waitForSheetToClose() async throws {
            try await waitFor("关闭调用面") { window.attachedSheet == nil ? () : nil }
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
        func attach(_ name: String) throws {
            let view = window.attachedSheet?.contentView ?? host
            view.display()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let rendered = NSImage(size: view.bounds.size)
            rendered.addRepresentation(bitmap)
            let background = NSImage(size: view.bounds.size, flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                rendered.draw(in: rect)
                return true
            }
            let image = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(background.tiffRepresentation)))
            let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            log.append("截图 \(name)")
        }

        _ = try await element("调用面 gamma")
        try await settle()
        let total = 3
        XCTAssertEqual(model.readModel.invalidMappings.count, 1)
        XCTAssertEqual(model.readModel.matches(LibraryFilter()).count, total)
        XCTAssertNil(find { $0 == "清空筛选" || $0.hasPrefix("匹配 ") }, "未筛选时不显示清除与匹配数")
        try await press("还有旧入口 · Antigravity、Codex、Pi")
        _ = try await element("调用面 · alpha")
        _ = try await element("Antigravity（所选）", exact: false)
        try await press("关闭")
        try await waitForSheetToClose()
        try await settle()
        log.append("全集 \(total) 个且无清除控件；残留提示一步打开 alpha 调用面并选中首个残留宿主")
        try attach("列表残留提示")

        try choose("Pi", in: "全部宿主")
        try choose("残留或冲突", in: "全部状态")
        _ = try await element("匹配 1 个，共 \(total) 个")
        try await press("调用面 alpha")
        _ = try await element("/skill:alpha")
        _ = try await element("Pi（所选）", exact: false)
        try await press("关闭")
        try await waitForSheetToClose()
        try await settle()
        try await press("清空筛选")
        log.append("Pi 残留筛选命中 alpha；详情继承 Pi 并显示 /skill:alpha")

        try choose("Codex", in: "全部宿主")
        try choose("未设档", in: "全部状态")
        let filtered = model.readModel.matches(LibraryFilter(host: .codex, status: .unclaimed))
        XCTAssertEqual(filtered, [gamma])
        _ = try await element("匹配 1 个，共 \(total) 个")
        XCTAssertNil(find { $0 == "调用面 alpha" }, "已设档技能不应出现在 Codex 未设档交集中")
        log.append("Codex ∩ 未设档 → gamma，匹配 1/\(total)")
        try attach("宿主与状态交集")

        let before = try invocationTree(fixture.directory)
        try await press("调用面 gamma")
        _ = try await element("调用面 · gamma")
        try await settle()
        for (cell, action) in [("首请求注入", "工具调用前"), ("索引发现", "业务任务"), ("原生点名", "点名命令")] {
            let text = label(of: try await element(cell, exact: false))
            XCTAssertTrue(text.contains("Unknown"), text)
            XCTAssertTrue(text.contains("期望未设档"), text)
            XCTAssertTrue(text.contains(action), text)
        }
        let program = label(of: try await element("宿主程序", exact: false))
        XCTAssertTrue(program.contains("Unknown"), program)
        XCTAssertNil(find { $0.contains("发现于 \(project.path)") })
        let claim = label(of: try await element("可见性主张", exact: false))
        XCTAssertTrue(claim.contains("未设档"), claim)
        _ = try await element("已安装（Codex 已确认入口）", exact: false)
        _ = try await element("Codex（所选）", exact: false)
        _ = try await element("（未选消费者）", exact: false)
        log.append("Codex 范围：三项观测 Unknown；主张 未设档；逐宿主所选/未选消费者分列")
        try attach("调用面程序状态与三格")

        try await press("复制命令 $gamma")
        XCTAssertEqual(pasteboard.string(forType: .string), "$gamma")
        let sharedPath = shared.path
        try await press("复制路径 \(sharedPath)")
        XCTAssertEqual(pasteboard.string(forType: .string), sharedPath)
        log.append("隔离命名剪贴板读回命令 $gamma 与入口路径")

        try choose(project.path, in: "仅个人范围")
        _ = try await element("项目 \(project.path)", exact: false)
        try choose("Antigravity", in: "Codex")
        _ = try await element("Antigravity 选定记录 · 仅解释规则与裁剪")
        _ = try await element("尚未选择记录")
        _ = try await element("/gamma")
        _ = try await element("Antigravity（所选） · 候选 Antigravity ACP 1.5.25", exact: false)
        _ = try await element("Antigravity（所选） · 已确认可达", exact: false)
        XCTAssertNil(find { $0 == "发现于 \(project.path)/.agents/skills/gamma" }, "发现位置默认收在一层展开内")
        try await expand("检出与发现位置")
        _ = try await element("发现于 \(project.path)/.agents/skills/gamma")
        XCTAssertNil(find { $0.contains("发现于 \(sibling.path)") })
        try scrollDetail(to: 0.68)
        try attach("项目路径与宿主依据")
        log.append("父扫描根下只显示所选项目；Antigravity confirmed 与 ACP candidate 分列，命令 /gamma")

        try await press("重查")
        try await settle()
        _ = try await element("调用面 · gamma")
        XCTAssertEqual(try invocationTree(fixture.directory), before, "打开、切换范围和重查不得写入")
        log.append("打开、切换、重查后夹具树逐字节、链接与修改时间不变")

        let sheet = try XCTUnwrap(window.attachedSheet)
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        sheet.sendEvent(escape)
        try await waitForSheetToClose()
        _ = try await element("匹配 1 个，共 \(total) 个")
        try await waitFor("焦点回到调用面 gamma") { () -> Void? in
            guard let button = find({ $0 == "调用面 gamma" }),
                  (button as AnyObject).isAccessibilityFocused?() == true else { return nil }
            return ()
        }
        log.append("Esc 关闭；筛选保留 匹配 1/\(total)；焦点回到「调用面 gamma」")
        _ = try await element("阅读 gamma")
        try attach("关闭后筛选与焦点")

        try await press("清空筛选")
        for name in ["alpha", "beta", "gamma"] { _ = try await element("调用面 \(name)") }
        XCTAssertNil(find { $0 == "清空筛选" || $0.hasPrefix("匹配 ") })
        log.append("清空筛选恢复全集 \(total) 个，清除控件随之隐藏")
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        let candidates = ["a-checkout", "b-checkout"].map { projects.appendingPathComponent($0) }
        for candidate in candidates {
            try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
            try fixture.git(["init", "-b", "main"], at: candidate)
            try fixture.writeSkill("scan-only", at: candidate.appendingPathComponent(".agents/skills/scan-only/SKILL.md"))
            try fixture.commit("Scan-only skill", at: candidate)
        }
        enum Reopening: String, CaseIterable {
            case afterRelease = "放行后重开"
            case whilePaused = "暂停中重开并保持打开"
            case thenClose = "暂停中重开再关闭"
        }
        for timing in Reopening.allCases {
            if !FileManager.default.fileExists(atPath: shared.path) {
                try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: shared)
            }
            try await press("调用面 gamma")
            _ = try await element("调用面 · gamma")
            try await waitFor("初始盘点发现共享入口") {
                model.activeRun == nil && model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path } ? () : nil
            }
            try FileManager.default.removeItem(at: shared)
            if timing == .afterRelease {
                try fixture.link(fixture.checkout.appendingPathComponent("missing"), at: broken)
            }
            let fixtureBefore = try invocationTree(fixture.directory)
            let visitedBefore = await inspector.visited.count
            await inspector.pauseInspection(at: candidates[0].path)
            try await press("重查")
            try await waitFor("首个候查检出暂停") { await inspector.isPaused ? () : nil }
            do {
                try await press("关闭")
                try await waitForSheetToClose()
                if timing != .afterRelease {
                    try await press("调用面 gamma")
                    _ = try await element("调用面 · gamma")
                    _ = try await element("正在只读核实入口")
                    let isPaused = await inspector.isPaused
                    XCTAssertTrue(isPaused)
                    XCTAssertEqual(model.activeRun, .invocationInspection)
                    if timing == .thenClose {
                        try await press("关闭")
                        try await waitForSheetToClose()
                    }
                }
                let whilePaused = await inspector.visited.dropFirst(visitedBefore).filter { $0.hasPrefix(projects.path + "/") }
                XCTAssertEqual(whilePaused, [candidates[0].path])
                XCTAssertFalse(model.canStartCheckRun)
                XCTAssertFalse(model.canStartUpdateRun)
                XCTAssertTrue(model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path })
                print("LIB03 window · \(timing.rawValue)；放行旧盘点前旧入口仍见，忙状态锁定，项目检出 \(whilePaused.map { URL(fileURLWithPath: $0).lastPathComponent })")
            } catch {
                await inspector.resumeInspection()
                throw error
            }
            if timing == .whilePaused { await inspector.pauseInspection(at: candidates[0].path) }
            await inspector.resumeInspection()
            if timing == .whilePaused {
                do {
                    try await waitFor("重开面板自动盘点进入原暂停点") { await inspector.isPaused ? () : nil }
                } catch {
                    let actual = await inspector.visited.dropFirst(visitedBefore).filter { $0.hasPrefix(projects.path + "/") }
                    let stale = model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path }
                    print("LIB03 window · 自动盘点未启动，旧入口仍见 \(stale)，忙状态 \(String(describing: model.activeRun))，项目检出 \(actual.map { URL(fileURLWithPath: $0).lastPathComponent })")
                    throw error
                }
                let beforeRefresh = await inspector.visited.dropFirst(visitedBefore).filter { $0.hasPrefix(projects.path + "/") }
                let oldWasCancelled = await inspector.wasCancelled
                XCTAssertTrue(oldWasCancelled)
                XCTAssertEqual(beforeRefresh, [candidates[0].path, candidates[0].path])
                XCTAssertEqual(model.activeRun, .invocationInspection)
                XCTAssertTrue(model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path })
                print("LIB03 window · 新盘点已暂停，旧盘点已取消且未发布，两段首个检出 \(beforeRefresh.map { URL(fileURLWithPath: $0).lastPathComponent })")
                await inspector.resumeInspection()
                try await settle()
            } else {
                try await settle()
                let wasCancelled = await inspector.wasCancelled
                XCTAssertTrue(wasCancelled)
                XCTAssertTrue(model.canStartCheckRun && model.canStartUpdateRun)
                XCTAssertTrue(model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path })
                if timing == .afterRelease {
                    try await press("调用面 gamma")
                    _ = try await element("调用面 · gamma")
                    try await settle()
                }
            }
            let closed = timing == .thenClose
            let visits = await inspector.visited.dropFirst(visitedBefore).filter { $0.hasPrefix(projects.path + "/") }
            let stillShowsShared = model.readModel.entryInventory.entries.contains { $0.asFoundPath == shared.path }
            let unlocked = model.activeRun == nil
            let inspected = candidates.map(\.path) + [project.path]
            XCTAssertEqual(visits, [candidates[0].path] + (closed ? [] : inspected))
            XCTAssertEqual(stillShowsShared, closed)
            XCTAssertTrue(unlocked)
            if timing != .afterRelease { XCTAssertTrue(model.canStartCheckRun && model.canStartUpdateRun) }
            XCTAssertEqual(try invocationTree(fixture.directory), fixtureBefore)
            let trace = "\(timing.rawValue)；放行后项目检出 \(visits.map { URL(fileURLWithPath: $0).lastPathComponent })，旧入口仍见 \(stillShowsShared)，检查互斥释放 \(unlocked)，夹具零写"
            print("LIB03 window · \(trace)")
            log.append(trace)
            if !closed {
                try await press("关闭")
                try await waitForSheetToClose()
            }
            if timing == .afterRelease {
                _ = try await element("无身份入口缺口")
                _ = try await element("受影响宿主 Antigravity、Codex、Pi")
                try FileManager.default.removeItem(at: broken)
            }
        }

        if let output = ProcessInfo.processInfo.environment["REEFWARD_ISSUE92_LOG"] {
            let redacted = log.joined(separator: "\n")
                .replacingOccurrences(of: fixture.directory.path, with: "<fixture>")
            try (redacted + "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
    }
}
