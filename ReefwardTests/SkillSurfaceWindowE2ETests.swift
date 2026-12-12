import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowFiltersInspectsAndRestoresFocusWithoutWrites() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try fixture.git(["init", "-b", "main"], at: project)
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"), at: project.appendingPathComponent(".claude/skills/gamma"))
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let gamma = SkillDirectoryNode.skill(fixture.localIdentity("gamma"))
        try await seedInvocationRegistry(
            fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
            roots: [project, fixture.checkout], checkout: fixture.checkout
        )
        try fixture.link(fixture.checkout.appendingPathComponent("gamma"),
                         at: fixture.home.appendingPathComponent(".agents/skills/gamma"))

        let model = fixture.model()
        let host = NSHostingView(rootView: ContentView(model: model).frame(width: 1060, height: 640))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 640),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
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
        func element(_ text: String, exact: Bool = true) async throws -> NSObject {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if let match = find({ exact ? $0 == text : $0.contains(text) }) { return match }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "ReefwardWindow", code: 1, userInfo: [NSLocalizedDescriptionKey: "窗口未出现「\(text)」"])
        }
        func press(_ text: String) async throws {
            let control = try await element(text)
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
        func settle() async throws {
            while model.activeRun != nil { try await Task.sleep(for: .milliseconds(25)) }
            try await Task.sleep(for: .milliseconds(150))
        }
        func attach(_ name: String) throws {
            let view = window.attachedSheet?.contentView ?? host
            view.display()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            log.append("截图 \(name)")
        }

        _ = try await element("调用面 gamma")
        try await settle()
        let total = model.readModel.matches(LibraryFilter()).count
        _ = try await element("匹配 \(total) 个，共 \(total) 个")
        log.append("全集 匹配 \(total)/\(total)")
        try attach("列表全集")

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
        for cell in ["首请求注入", "索引发现", "原生点名"] {
            let text = label(of: try await element(cell, exact: false))
            XCTAssertTrue(text.contains("Unknown"), text)
        }
        let claim = label(of: try await element("可见性主张", exact: false))
        XCTAssertTrue(claim.contains("未设档"), claim)
        _ = try await element("已安装（Codex 已确认入口）", exact: false)
        _ = try await element("Codex（所选）", exact: false)
        _ = try await element("（未选消费者）", exact: false)
        log.append("Codex 范围：三项观测 Unknown；主张 未设档；逐宿主所选/未选消费者分列")
        try attach("调用面 Codex 个人范围")

        let pasteboard = NSPasteboard.general
        let previous = pasteboard.string(forType: .string)
        try await press("复制命令 $gamma")
        XCTAssertEqual(pasteboard.string(forType: .string), "$gamma")
        let sharedPath = fixture.home.appendingPathComponent(".agents/skills/gamma").path
        try await press("复制路径 \(sharedPath)")
        XCTAssertEqual(pasteboard.string(forType: .string), sharedPath)
        pasteboard.clearContents()
        if let previous { pasteboard.setString(previous, forType: .string) }
        log.append("复制命令 $gamma 与入口路径成功，剪贴板已还原")

        try choose(project.path, in: "仅个人范围")
        _ = try await element("项目 \(project.path)", exact: false)
        try choose("Antigravity", in: "Codex")
        _ = try await element("Antigravity 选定记录 · 仅解释规则与裁剪")
        _ = try await element("尚未选择记录")
        _ = try await element("/gamma")
        log.append("切到项目范围与 Antigravity：项目入口出现，选定记录区为空，命令 /gamma")
        try attach("调用面 Antigravity 项目范围")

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
        let deadline = ContinuousClock.now + .seconds(8)
        while window.attachedSheet != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNil(window.attachedSheet, "Esc 应关闭调用面")
        _ = try await element("匹配 1 个，共 \(total) 个")
        try await Task.sleep(for: .milliseconds(200))
        let focused = (try await element("调用面 gamma") as AnyObject).isAccessibilityFocused?() == true
        log.append("Esc 关闭；筛选保留 匹配 1/\(total)；焦点回到「调用面 gamma」：\(focused ? "是" : "否")")
        XCTAssertTrue(focused, "关闭后焦点应回到原行入口")
        _ = try await element("阅读 gamma")
        try attach("关闭后筛选与焦点")

        try await press("清空筛选")
        _ = try await element("匹配 \(total) 个，共 \(total) 个")
        log.append("清空筛选恢复全集")
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        if let output = ProcessInfo.processInfo.environment["REEFWARD_ISSUE92_LOG"] {
            let redacted = log.joined(separator: "\n")
                .replacingOccurrences(of: fixture.directory.path, with: "<fixture>")
            try (redacted + "\n").write(toFile: output, atomically: true, encoding: .utf8)
        }
    }
}
