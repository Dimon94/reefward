import AppKit
import SwiftUI
import XCTest
@testable import Reefward

@MainActor
final class ActionFeedbackCoordinatorTests: XCTestCase {
    func testBannerDeduplicationByScopeAndKey() {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { announced.append($0) })

        coordinator.presentBanner(
            scope: .mainWindow,
            dedupeKey: "update.action",
            level: .failure,
            icon: "exclamationmark.circle",
            message: "第一次错误"
        )
        coordinator.presentBanner(
            scope: .mainWindow,
            dedupeKey: "update.action",
            level: .failure,
            icon: "exclamationmark.circle",
            message: "第二次错误"
        )
        coordinator.presentBanner(
            scope: .skillSurfaceSheet,
            dedupeKey: "update.action",
            level: .failure,
            icon: "exclamationmark.circle",
            message: "面板错误"
        )

        XCTAssertEqual(coordinator.banners(in: .mainWindow).count, 1)
        XCTAssertEqual(coordinator.banners(in: .mainWindow).first?.message, "第二次错误")
        XCTAssertEqual(coordinator.banners(in: .skillSurfaceSheet).count, 1)
        XCTAssertEqual(coordinator.banners(in: .skillSurfaceSheet).first?.message, "面板错误")
        XCTAssertEqual(announced, ["第一次错误", "第二次错误", "面板错误"])
    }

    func testUpdateErrorMessageMapping() {
        let runInProgressPrepare = ActionFeedbackCoordinator.mapUpdateError(
            UpdateRunContractError.runInProgress,
            action: .prepare
        )
        XCTAssertEqual(runInProgressPrepare.level, .failure)
        XCTAssertEqual(runInProgressPrepare.retryTitle, "重试")
        XCTAssertTrue(runInProgressPrepare.message.contains("另一个操作正在运行"))

        let runInProgressConfirm = ActionFeedbackCoordinator.mapUpdateError(
            UpdateRunContractError.runInProgress,
            action: .confirm
        )
        XCTAssertEqual(runInProgressConfirm.level, .failure)
        XCTAssertEqual(runInProgressConfirm.retryTitle, "重试")
        XCTAssertTrue(runInProgressConfirm.message.contains("无法确认更新"))

        let invalidPrepare = ActionFeedbackCoordinator.mapUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .prepareBatch
        )
        XCTAssertEqual(invalidPrepare.level, .failure)
        XCTAssertEqual(invalidPrepare.retryTitle, "重新检查")
        XCTAssertTrue(invalidPrepare.message.contains("重新检查"))

        let invalidConfirm = ActionFeedbackCoordinator.mapUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .confirm
        )
        XCTAssertEqual(invalidConfirm.level, .failure)
        XCTAssertEqual(invalidConfirm.retryTitle, "重新检查")
        XCTAssertTrue(invalidConfirm.message.contains("确认已失效"))

        let cancelled = ActionFeedbackCoordinator.mapUpdateError(
            CancellationError(),
            action: .prepare
        )
        XCTAssertEqual(cancelled.level, .warning)
        XCTAssertEqual(cancelled.retryTitle, "重试")
        XCTAssertTrue(cancelled.message.contains("已取消"))
    }

    func testFileImportErrorMessageMapping() {
        let permissionError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadNoPermissionError,
            userInfo: nil
        )
        let mappedPermission = ActionFeedbackCoordinator.mapFileImportError(
            permissionError,
            context: .projectScanRoot
        )
        XCTAssertEqual(mappedPermission.level, .failure)
        XCTAssertEqual(mappedPermission.retryTitle, "重试")
        XCTAssertTrue(mappedPermission.message.contains("项目扫描目录"))
        XCTAssertTrue(mappedPermission.message.contains("权限"))

        let cancelledError = NSError(
            domain: NSCocoaErrorDomain,
            code: NSUserCancelledError,
            userInfo: nil
        )
        let mappedCancelled = ActionFeedbackCoordinator.mapFileImportError(
            cancelledError,
            context: .antigravityRequest
        )
        XCTAssertEqual(mappedCancelled.level, .warning)
        XCTAssertEqual(mappedCancelled.retryTitle, "重新选择")
        XCTAssertTrue(mappedCancelled.message.contains("Antigravity 会话记录"))

        let genericError = NSError(
            domain: "TestErrorDomain",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "磁盘不可用"]
        )
        let mappedGeneric = ActionFeedbackCoordinator.mapFileImportError(
            genericError,
            context: .magpieLibrary
        )
        XCTAssertEqual(mappedGeneric.level, .failure)
        XCTAssertEqual(mappedGeneric.retryTitle, "重试")
        XCTAssertTrue(mappedGeneric.message.contains("Magpie 库目录"))
        XCTAssertTrue(mappedGeneric.message.contains("磁盘不可用"))
    }

    func testRetryCallbackInvocationDismissesBanner() {
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { _ in })
        var retriedCount = 0

        coordinator.presentFileImportError(
            NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError),
            context: .magpieHandoff,
            scope: .mainWindow,
            retry: { retriedCount += 1 }
        )

        let banner = try? XCTUnwrap(coordinator.banners(in: .mainWindow).first)
        XCTAssertNotNil(banner)
        if let banner {
            XCTAssertEqual(banner.retryAction?.title, "重试")
            coordinator.performRetry(id: banner.id)
        }

        XCTAssertEqual(retriedCount, 1)
        XCTAssertTrue(coordinator.banners(in: .mainWindow).isEmpty)
    }

    func testPresentUpdateErrorRoutesInvalidRequestToRecheckAndOthersToRetry() throws {
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { _ in })
        var retryCount = 0
        var recheckCount = 0

        coordinator.presentUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .prepare,
            scope: .mainWindow,
            retry: { retryCount += 1 },
            recheck: { recheckCount += 1 }
        )
        let invalidBanner = try XCTUnwrap(coordinator.banners(in: .mainWindow).first)
        XCTAssertEqual(invalidBanner.retryAction?.title, "重新检查")
        coordinator.performRetry(id: invalidBanner.id)
        XCTAssertEqual(recheckCount, 1)
        XCTAssertEqual(retryCount, 0)
        XCTAssertTrue(coordinator.banners(in: .mainWindow).isEmpty)

        coordinator.presentUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .prepareBatch,
            scope: .mainWindow,
            retry: { retryCount += 1 }
        )
        let fallbackBanner = try XCTUnwrap(coordinator.banners(in: .mainWindow).first)
        XCTAssertEqual(fallbackBanner.retryAction?.title, "重新检查")
        coordinator.performRetry(id: fallbackBanner.id)
        XCTAssertEqual(recheckCount, 1)
        XCTAssertEqual(retryCount, 1)

        coordinator.presentUpdateError(
            UpdateRunContractError.runInProgress,
            action: .confirm,
            scope: .updateConfirmationSheet,
            retry: { retryCount += 1 },
            recheck: { recheckCount += 1 }
        )
        let inProgressBanner = try XCTUnwrap(coordinator.banners(in: .updateConfirmationSheet).first)
        XCTAssertEqual(inProgressBanner.retryAction?.title, "重试")
        coordinator.performRetry(id: inProgressBanner.id)
        XCTAssertEqual(recheckCount, 1)
        XCTAssertEqual(retryCount, 2)

        coordinator.presentUpdateError(
            CancellationError(),
            action: .prepare,
            scope: .skillReader,
            retry: { retryCount += 1 },
            recheck: { recheckCount += 1 }
        )
        let cancelledBanner = try XCTUnwrap(coordinator.banners(in: .skillReader).first)
        XCTAssertEqual(cancelledBanner.retryAction?.title, "重试")
        coordinator.performRetry(id: cancelledBanner.id)
        XCTAssertEqual(recheckCount, 1)
        XCTAssertEqual(retryCount, 3)
    }

    func testToastAutoDismissal() async throws {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 0.05, announce: { announced.append($0) })

        coordinator.showToast(
            message: "已复制路径",
            detail: "~/.codex/skills/review/SKILL.md",
            announcement: "已复制路径：~/.codex/skills/review/SKILL.md"
        )

        XCTAssertNotNil(coordinator.activeToast)
        XCTAssertEqual(coordinator.activeToast?.message, "已复制路径")
        XCTAssertEqual(announced, ["已复制路径：~/.codex/skills/review/SKILL.md"])

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(coordinator.activeToast)
    }

    func testCopyToPasteboardWritesAndTriggersToastAndAnnouncement() {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { announced.append($0) })
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let targetPath = "/tmp/reefward-test/skills/demo/SKILL.md"
        let copied = coordinator.copyToPasteboard(targetPath, label: "已复制路径", pasteboard: pasteboard)

        XCTAssertTrue(copied)
        XCTAssertEqual(pasteboard.string(forType: .string), targetPath)
        XCTAssertEqual(coordinator.activeToast?.message, "已复制路径")
        XCTAssertEqual(coordinator.activeToast?.detail, targetPath)
        XCTAssertEqual(announced, ["已复制路径：\(targetPath)"])
    }

    func testAppModelExposesFeedbackCoordinatorAndValidatesPrepareUpdate() {
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(
                directoryURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            )
        )
        let dummyIdentity = SkillIdentity(
            sourceKey: .remoteURL("github.com/acme/skills"),
            repositoryRelativePath: "demo"
        )

        XCTAssertThrowsError(try model.validatePrepareUpdate(skillIdentity: dummyIdentity, checkoutPath: "/tmp/missing")) { error in
            XCTAssertEqual(error as? UpdateRunContractError, .invalidRequest)
        }
        XCTAssertTrue(model.feedback.banners.isEmpty)
    }

    func testMagpieTakeoverErrorDeduplicationAndRetryDispatch() throws {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { announced.append($0) })
        var mainRetryCount = 0
        var sheetRetryCount = 0

        coordinator.presentMagpieTakeoverError(
            MagpieTakeoverError.originalMissing("code-review"),
            action: .start,
            scope: .mainWindow,
            retry: { mainRetryCount += 1 }
        )
        coordinator.presentMagpieTakeoverError(
            MagpieTakeoverError.cliNotFound,
            action: .resume,
            scope: .mainWindow,
            retry: { mainRetryCount += 10 }
        )
        coordinator.presentMagpieTakeoverError(
            MagpieTakeoverError.backupMissing("doc-writer"),
            action: .undo,
            scope: .projectScanRootsSheet,
            retry: { sheetRetryCount += 1 }
        )

        let mainBanners = coordinator.banners(in: .mainWindow)
        XCTAssertEqual(mainBanners.count, 1)
        let mainBanner = try XCTUnwrap(mainBanners.first)
        XCTAssertEqual(mainBanner.dedupeKey, ActionFeedbackCoordinator.magpieTakeoverErrorKey)
        XCTAssertEqual(mainBanner.level, .failure)
        XCTAssertEqual(mainBanner.retryAction?.title, "重试")
        XCTAssertTrue(mainBanner.message.contains("继续 Magpie 接管失败"))
        XCTAssertTrue(mainBanner.message.contains("未找到 Magpie 命令行工具"))

        let sheetBanners = coordinator.banners(in: .projectScanRootsSheet)
        XCTAssertEqual(sheetBanners.count, 1)
        let sheetBanner = try XCTUnwrap(sheetBanners.first)
        XCTAssertTrue(sheetBanner.message.contains("撤销 Magpie 接管失败"))
        XCTAssertTrue(sheetBanner.message.contains("找不到 doc-writer 的备份文件"))

        XCTAssertEqual(announced.count, 3)

        coordinator.performRetry(id: mainBanner.id)
        XCTAssertEqual(mainRetryCount, 10)
        XCTAssertTrue(coordinator.banners(in: .mainWindow).isEmpty)
        XCTAssertEqual(coordinator.banners(in: .projectScanRootsSheet).count, 1)

        coordinator.dismiss(dedupeKey: ActionFeedbackCoordinator.magpieTakeoverErrorKey, in: .projectScanRootsSheet)
        XCTAssertTrue(coordinator.banners(in: .projectScanRootsSheet).isEmpty)
        XCTAssertEqual(sheetRetryCount, 0)
    }

    func testToastActionDismissalAndReplacement() async throws {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 0.05, announce: { announced.append($0) })
        var takeoverUndoCount = 0
        var exposureUndoCount = 0

        coordinator.showToast(
            message: "已接管 3 个技能",
            action: ActionFeedbackAction(title: "撤销") { takeoverUndoCount += 1 },
            showsDismissButton: true,
            duration: 1.0
        )
        XCTAssertEqual(coordinator.activeToast?.message, "已接管 3 个技能")
        XCTAssertEqual(coordinator.activeToast?.action?.title, "撤销")
        XCTAssertEqual(coordinator.activeToast?.showsDismissButton, true)

        coordinator.showToast(
            message: "code-review · Claude Code 已启用",
            action: ActionFeedbackAction(title: "撤销") { exposureUndoCount += 1 },
            showsDismissButton: true,
            duration: 0.05
        )
        XCTAssertEqual(coordinator.activeToast?.message, "code-review · Claude Code 已启用")
        XCTAssertEqual(announced, ["已接管 3 个技能", "code-review · Claude Code 已启用"])

        coordinator.performToastAction()
        XCTAssertEqual(takeoverUndoCount, 0)
        XCTAssertEqual(exposureUndoCount, 1)
        XCTAssertNil(coordinator.activeToast)

        coordinator.showToast(
            message: "已撤销接管，恢复 3 个技能",
            showsDismissButton: true,
            duration: 0.05
        )
        XCTAssertEqual(coordinator.activeToast?.showsDismissButton, true)
        XCTAssertNil(coordinator.activeToast?.action)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNil(coordinator.activeToast)
    }

    func testDismissMagpieTakeoverBannerPublishesReplaceableToast() {
        var announced: [String] = []
        let coordinator = ActionFeedbackCoordinator(toastDuration: 2.5, announce: { announced.append($0) })
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(
                directoryURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            ),
            feedback: coordinator
        )

        model.dismissMagpieTakeoverBanner()

        XCTAssertTrue(model.magpieTakeoverBannerDismissed)
        XCTAssertEqual(model.feedback.activeToast?.message, "需要时可在设置里接管")
        XCTAssertEqual(model.feedback.activeToast?.showsDismissButton, true)
        XCTAssertNil(model.feedback.activeToast?.action)
        XCTAssertEqual(announced, ["需要时可在设置里接管"])

        model.feedback.showToast(
            message: "已移除 demo",
            action: ActionFeedbackAction(title: "撤销") {},
            showsDismissButton: true
        )
        XCTAssertEqual(model.feedback.activeToast?.message, "已移除 demo")
        XCTAssertEqual(model.feedback.activeToast?.action?.title, "撤销")
    }
}
