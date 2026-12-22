import AppKit
import SwiftUI
import XCTest
@testable import Reefward

@MainActor
final class ExitWindowProbe {
    let window: NSWindow
    let host: NSView
    let pasteboard = NSPasteboard.withUniqueName()

    init<Root: View>(_ root: Root) {
        let hosting = NSHostingView(rootView: root.environment(\.skillSurfacePasteboard, pasteboard).frame(width: 1060, height: 720))
        hosting.sizingOptions = []
        host = hosting
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    convenience init(list model: AppModel) {
        self.init(SkillCards(model: model, open: { _, _ in }, update: { _, _ in }, addScanRoot: {}) { EmptyView() })
    }

    func close() {
        window.orderOut(nil)
        pasteboard.releaseGlobally()
    }

    private func strings(_ node: NSObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityIdentifier"].compactMap { key in
            node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
        }
    }

    private func walk(_ node: NSObject, _ visit: (NSObject) -> Bool) -> NSObject? {
        if visit(node) { return node }
        let count = node.accessibilityArrayAttributeCount(.children)
        for case let child as NSObject in node.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count) {
            if let match = walk(child, visit) { return match }
        }
        return nil
    }

    func find(_ matches: (String) -> Bool) -> NSObject? {
        walk(window.attachedSheet?.contentView ?? host) { strings($0).contains(where: matches) }
    }

    var text: String {
        var seen: [String] = []
        _ = walk(window.attachedSheet?.contentView ?? host) { node in
            seen.append(contentsOf: strings(node).filter { !$0.isEmpty })
            return false
        }
        return seen.joined(separator: "\n")
    }

    func element(_ text: String, exact: Bool = true, enabled: Bool = false) async throws -> NSObject {
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let match = find({ exact ? $0 == text : $0.contains(text) }),
               !enabled || (match as AnyObject).isAccessibilityEnabled?() == true {
                return match
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "ReefwardWindow", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "窗口未出现「\(text)」\n\(self.text)"])
    }

    func press(_ text: String, exact: Bool = true) async throws {
        let control = try await element(text, exact: exact, enabled: true)
        XCTAssertEqual((control as AnyObject).accessibilityPerformPress?(), true, text)
    }

    func isFocused(_ text: String) async throws -> Bool {
        try await Task.sleep(for: .milliseconds(200))
        return (try await element(text) as AnyObject).isAccessibilityFocused?() == true
    }

    func settle(_ model: AppModel) async throws {
        while model.activeRun != nil { try await Task.sleep(for: .milliseconds(25)) }
        try await Task.sleep(for: .milliseconds(150))
    }

    func screenshot(_ name: String) throws -> XCTAttachment {
        let surface = window.attachedSheet?.contentView ?? host
        surface.display()
        let bitmap = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                       uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        return attachment
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func exitWindowText(_ model: AppModel, _ name: String, details: Bool = true) async throws -> String {
        let probe = ExitWindowProbe(list: model)
        defer { probe.close() }
        _ = try await probe.element("退出确认")
        if details {
            for title in ["详情", "逐宿主差异与完整路径"] where probe.find({ $0 == title }) != nil {
                try await probe.press(title)
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        add(try probe.screenshot(name))
        return probe.text
    }

    func exitNotes(_ ui: String, _ marks: [String]) -> String {
        ui.split(separator: "\n").filter { line in marks.contains { line.contains($0) } }.joined(separator: " / ")
    }

    func hostIsolationReadback() -> String {
        let env = ProcessInfo.processInfo.environment
        let account = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? ""
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        func mask(_ path: String?) -> String {
            guard let path else { return "nil" }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if resolved.hasPrefix(temporary) { return "$TMPDIR" + resolved.dropFirst(temporary.count) }
            if !account.isEmpty, resolved.hasPrefix(account) { return "~" + resolved.dropFirst(account.count) }
            return resolved
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
        let isolated = [env["HOME"], env["CFFIXED_USER_HOME"], NSHomeDirectory(), support].allSatisfy {
            guard let path = $0 else { return false }
            return !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(account)
        }
        return """
        HOME \(mask(env["HOME"])) · CFFIXED_USER_HOME \(mask(env["CFFIXED_USER_HOME"]))
        NSHomeDirectory \(mask(NSHomeDirectory())) · ApplicationSupport \(mask(support))
        账户主目录之外 \(isolated)
        """
    }

    @MainActor
    func testLIB09Window() async throws {
        var log = [hostIsolationReadback()]
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .indexed, .antigravity: .indexed], beta: [.codex: .indexed]
        ], roots: [], checkout: fixture.checkout)
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        let model = fixture.model()
        let probe = ExitWindowProbe(ContentView(model: model))
        defer { probe.close() }
        _ = try await probe.element("解除管理 alpha")
        try await probe.settle(model)
        let before = try invocationTree(fixture.directory)

        try await probe.press("Codex · 按需搜索")
        try await probe.press("停用此宿主")
        _ = try await probe.element("停用 alpha 在 Codex 上的入口")
        _ = try await probe.element("Codex · 撤回", exact: false)
        try await probe.press("逐宿主差异与完整路径")
        _ = try await probe.element("关联入口", exact: false)
        _ = try await probe.element("\(shared.path)", exact: false)
        add(try probe.screenshot("LIB09-单宿主停用预览"))
        try await probe.press("取消")
        XCTAssertNil(model.exitPhase)
        XCTAssertNil(probe.find { $0 == "确认停用" })
        XCTAssertEqual(try invocationTree(fixture.directory), before, "预览与取消零写")
        let chipFocused = try await probe.isFocused("Codex · 按需搜索")
        XCTAssertTrue(chipFocused, "取消后焦点回到宿主芯片")
        log.append("芯片停用预览 → 取消：零写 true · 焦点回芯片 \(chipFocused)")

        try await probe.press("全部已验证宿主 · 停用")
        _ = try await probe.element("停用 alpha 在全部宿主上的入口")
        let escape = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: probe.window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
        probe.window.sendEvent(escape)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(model.exitPhase, "Esc 取消预览")
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        let allFocused = try await probe.isFocused("全部已验证宿主 · 停用")
        XCTAssertTrue(allFocused, "Esc 后焦点回到统一停用")
        let releaseFocused = try await probe.isFocused("解除管理 alpha")
        XCTAssertFalse(releaseFocused, "Esc 后焦点不落到解除管理")
        log.append("统一停用预览 → Esc 取消：零写 true · 焦点回统一停用 \(allFocused)")

        try await probe.press("Codex · 按需搜索")
        try await probe.press("Codex · 停用")
        _ = try await probe.element("停用 alpha 在 Codex 上的入口")
        try await probe.press("重查")
        try await probe.settle(model)
        _ = try await probe.element("停用 alpha 在 Codex 上的入口")
        XCTAssertEqual(try invocationTree(fixture.directory), before, "重查零写")
        try await probe.press("确认停用")
        try await probe.settle(model)
        _ = try await probe.element("已撤回 alpha 在 Codex 上的受管入口，旧链仍可能被调用。")
        _ = try await probe.element("仍可能经 1 个独立入口调用 alpha", exact: false)
        _ = try await probe.element("仍接管 alpha。Antigravity 保持按需搜索；Claude Code、Pi 未设档。")
        try await probe.press("详情")
        _ = try await probe.element("登记 · 已保存停用档位")
        _ = try await probe.element("首轮隐式 Unknown", exact: false)
        let projection = fixture.projection(.codex, "alpha").path
        try await probe.press("复制 \(projection)")
        let copied = probe.pasteboard.string(forType: .string) == projection
        XCTAssertTrue(copied, "详情复制完整路径")
        add(try probe.screenshot("LIB09-单宿主停用结果"))
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost, [.codex: .disabled, .antigravity: .indexed])
        try await probe.press("关闭")
        log.append("详情复制 Codex 投影完整路径读回一致 \(copied)")
        log.append("档位停用 → 重查零写 → 确认：\(String(describing: model.readModel.managedSkill(for: alpha)?.levelsByHost))")

        try await probe.press("解除管理 alpha")
        _ = try await probe.element("解除 alpha 的管理")
        try await probe.press("确认解除管理")
        try await probe.settle(model)
        _ = try await probe.element("已解除 alpha 的管理，原件已保留。")
        _ = try await probe.element("仍可能经 1 个独立入口调用 alpha", exact: false)
        XCTAssertNil(probe.find { $0 == "重查" }, "解除成功无需再操作")
        XCTAssertNil(probe.find { $0 == "解除管理 alpha" }, "原行已离开受管列表")
        XCTAssertNil(model.readModel.managedSkill(for: alpha))
        XCTAssertNotNil(model.readModel.managedSkill(for: beta))
        _ = try await probe.element("交给 Reefward 接管")
        add(try probe.screenshot("LIB09-解除后列表级结果"))
        log.append("解除：原行离开受管列表，结果仍在列表级；beta 保持受管")
        recordLIB09Readback(log.joined(separator: "\n"))
    }

    @MainActor
    func testSkillCardsSurfaceButtonActivatesOnReturnAndSpace() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let probe = ExitWindowProbe(list: model)
        defer { probe.close() }
        _ = try await probe.element("调用面 alpha", enabled: true)
        try await probe.settle(model)

        func sendKey(_ characters: String, keyCode: UInt16) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: probe.window.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                ))
                probe.window.sendEvent(event)
            }
        }

        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for relativePath in ["Reefward/Views/SkillCards.swift", "Reefward/Views/SkillCardControls.swift"] {
            let source = try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
            XCTAssertFalse(source.contains(".focusable()"), "\(relativePath) 不得在 Button 上保留裸 .focusable()")
            XCTAssertTrue(source.contains(".focused("), "\(relativePath) 必须保留 .focused 绑定")
        }

        func awaitSheetDismissed() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while probe.window.attachedSheet != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertNil(probe.window.attachedSheet, "调用面 sheet 必须关闭后才能验证下一个键位")
        }

        func closeSurfaceSheet() async throws {
            try await probe.press("关闭")
            try await awaitSheetDismissed()
        }

        try await probe.press("调用面 alpha")
        _ = try await probe.element("调用面 · alpha")
        try await closeSurfaceSheet()
        let focusRestored = try await probe.isFocused("调用面 alpha")
        XCTAssertTrue(focusRestored, "关闭调用面 sheet 后焦点必须回到调用面控件")
        XCTAssertNotNil(probe.window.firstResponder, "关闭调用面 sheet 后窗口必须有第一响应者")

        for (keyName, characters, keyCode) in [("Return", "\r", UInt16(36)), ("Space", " ", UInt16(49))] {
            XCTAssertNil(probe.window.attachedSheet, "\(keyName) 验证前不得已有 sheet")
            let focusBeforeKey = try await probe.isFocused("调用面 alpha")
            XCTAssertTrue(focusBeforeKey, "\(keyName)：发送按键前调用面控件必须持有焦点")
            try sendKey(characters, keyCode: keyCode)
            _ = try await probe.element("调用面 · alpha")
            XCTAssertNotNil(probe.window.attachedSheet, "\(keyName) 键必须激活调用面 sheet")
            try await closeSurfaceSheet()
        }
    }
}
