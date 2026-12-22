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
        self.init(ExitDisclosureHost(model: model))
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
        let roots = (window.attachedSheet?.contentView.map { [$0] } ?? [])
            + (window.childWindows ?? []).filter(\.isVisible).compactMap(\.contentView)
            + [host]
        for root in roots {
            if let match = walk(root, { strings($0).contains(where: matches) }) { return match }
        }
        return nil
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

private struct ExitDisclosureHost: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            if let phase = model.exitPhase {
                ExitDisclosure(model: model, phase: phase, dismiss: { model.cancelExit() })
                    .padding(DesignTokens.Space.section)
            }
        }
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
        try fixture.install("codex")
        let model = fixture.model()
        await model.start()
        let probe = ExitWindowProbe(ContentView(model: model))
        defer { probe.close() }
        let sourceTitle = try XCTUnwrap(model.readModel.sourceItem(for: alpha.sourceKey)?.displayName)
        try await probe.press("展开 \(sourceTitle)")
        _ = try await probe.element("更多操作 alpha", enabled: true)
        try await probe.settle(model)

        try await probe.press("alpha，Codex")
        let deadline1 = ContinuousClock.now + .seconds(5)
        while model.readModel.managedSkill(for: alpha)?.levelsByHost != [.codex: .disabled, .antigravity: .indexed],
              ContinuousClock.now < deadline1 {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await probe.settle(model)
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost, [.codex: .disabled, .antigravity: .indexed])
        log.append("单宿主停用：\(String(describing: model.readModel.managedSkill(for: alpha)?.levelsByHost))")

        try await probe.press("更多操作 alpha")
        try await probe.press("移除 alpha")
        let deadline2 = ContinuousClock.now + .seconds(5)
        while model.readModel.managedSkill(for: alpha) != nil, ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await probe.settle(model)
        XCTAssertNil(model.readModel.managedSkill(for: alpha))
        XCTAssertNotNil(model.readModel.managedSkill(for: beta))
        try await probe.press("撤销")
        let deadline3 = ContinuousClock.now + .seconds(5)
        while model.readModel.managedSkill(for: alpha) == nil, ContinuousClock.now < deadline3 {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await probe.settle(model)
        XCTAssertNotNil(model.readModel.managedSkill(for: alpha))
        log.append("移除与撤销：alpha 已恢复，beta 保持受管")
        recordLIB09Readback(log.joined(separator: "\n"))
    }

    @MainActor
    func testSkillCardsSurfaceButtonActivatesOnReturnAndSpace() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let probe = ExitWindowProbe(ContentView(model: model))
        defer { probe.close() }
        _ = try await probe.element("更多操作 alpha", enabled: true)
        try await probe.settle(model)

        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repoRoot.appendingPathComponent("Reefward/Views/SkillSourceList.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains(".focusable()"), "SkillSourceList.swift 不得在 Button 上保留裸 .focusable()")
        XCTAssertTrue(source.contains(".focused("), "SkillSourceList.swift 必须保留 .focused 绑定")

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

        func awaitSheetDismissed() async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while probe.window.attachedSheet != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertNil(probe.window.attachedSheet, "调用面 sheet 必须关闭后才能验证下一个键位")
        }

        try await probe.press("更多操作 alpha")
        try await probe.press("调用面 alpha")
        _ = try await probe.element("调用面 · alpha")
        try await probe.press("关闭")
        try await awaitSheetDismissed()
        let focusRestored = try await probe.isFocused("更多操作 alpha")
        XCTAssertTrue(focusRestored, "关闭调用面 sheet 后焦点必须回到更多操作控件")
        XCTAssertNotNil(probe.window.firstResponder, "关闭调用面 sheet 后窗口必须有第一响应者")

        for (keyName, characters, keyCode) in [("Return", "\r", UInt16(36)), ("Space", " ", UInt16(49))] {
            let focusBeforeKey = try await probe.isFocused("更多操作 alpha")
            XCTAssertTrue(focusBeforeKey, "\(keyName)：发送按键前更多操作控件必须持有焦点")
            try sendKey(characters, keyCode: keyCode)
            _ = try await probe.element("调用面 alpha")
            try await probe.press("调用面 alpha")
            _ = try await probe.element("调用面 · alpha")
            try await probe.press("关闭")
            try await awaitSheetDismissed()
        }
    }
}
