import AppKit
import SwiftUI

// L3 COORD: Reefward/App/ReefwardApp.swift
// POS: App 生命周期与单一 AppModel composition root；所有窗口共享同一业务投影与 intent owner；
//      退出时经 AppModel/Git seam 尽力终止在途 Git 子进程，不持久化或恢复 run。
//      生产注入 terminateApplication → NSApplication.terminate，使受限恢复 requestQuit 走同一退出路径。
//      主窗口与状态栏入口均采用自适应黑白主题并消费统一强调色，跟随系统明暗外观；状态栏入口消费模板 Logo。
// TEST: repo://ReefwardTests/AppModelTests.swift、repo://ReefwardTests/GitEligibilityTests.swift、
//       repo://ReefwardTests/ReefwardTests.swift；启动 smoke 走 repo://script/build_and_run.sh --verify。

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.terminateInFlightGitProcesses()
    }
}

@main
struct ReefwardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel(
        terminateApplication: { NSApplication.shared.terminate(nil) }
    )

    var body: some Scene {
        WindowGroup(AppIdentity.displayName, id: AppIdentity.mainWindowID) {
            ContentView(model: model)
                .tint(DesignTokens.Brand.accent)
                .onAppear { appDelegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 640)
        .commands { MainWindowCommands(model: model) }

        MenuBarExtra(AppIdentity.displayName, image: "MenuBarIcon") {
            MenuBarView()
                .tint(DesignTokens.Brand.accent)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: model)
                .tint(DesignTokens.Brand.accent)
        }
    }
}
