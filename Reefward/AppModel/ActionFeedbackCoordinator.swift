import AppKit
import Combine
import Foundation
import SwiftUI

enum ActionFeedbackScope: Hashable, Sendable {
    case mainWindow
    case sheet(String)

    static let skillIndexSheet = Self.sheet("skill-index")
    static let publicSourceSheet = Self.sheet("public-source")
    static let skillSurfaceSheet = Self.sheet("skill-surface")
    static let magpiePreviewSheet = Self.sheet("magpie-preview")
    static let updateConfirmationSheet = Self.sheet("update-confirmation")
    static let projectScanRootsSheet = Self.sheet("project-scan-roots")
    static let skillReader = Self.sheet("skill-reader")
    static let recentActivitySheet = Self.sheet("recent-activity")
}

enum ActionFeedbackLevel: Equatable, Sendable {
    case success
    case running
    case warning
    case failure
}

struct ActionFeedbackAction {
    let title: String
    let handler: @MainActor () -> Void
}

struct ActionFeedbackBanner: Identifiable {
    let id: UUID
    let dedupeKey: String
    let scope: ActionFeedbackScope
    let level: ActionFeedbackLevel
    let icon: String
    let message: String
    let retryAction: ActionFeedbackAction?
}

struct ActionFeedbackToast: Identifiable, Equatable, Sendable {
    let id: UUID
    let icon: String
    let message: String
    let detail: String?
}

enum ActionFeedbackUpdateAction: Sendable {
    case prepare
    case prepareBatch
    case confirm
}

enum ActionFeedbackImportContext: String, Sendable {
    case projectScanRoot
    case localSkillFolder
    case magpieLibrary
    case antigravityRequest
    case magpieDistribution
    case magpieHandoff

    var subject: String {
        switch self {
        case .projectScanRoot:
            return "项目扫描目录"
        case .localSkillFolder:
            return "本地技能文件夹"
        case .magpieLibrary, .magpieDistribution, .magpieHandoff:
            return "Magpie 库目录"
        case .antigravityRequest:
            return "Antigravity 会话记录"
        }
    }

    var dedupeKey: String {
        "file-import.\(rawValue)"
    }
}

@MainActor
enum ActionFeedbackAccessibility {
    static func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .high) {
        guard !message.isEmpty, let target: Any = NSApp?.mainWindow ?? NSApp else { return }
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: priority.rawValue,
            ]
        )
    }
}

@MainActor
final class ActionFeedbackCoordinator: ObservableObject {
    static let updateErrorKey = "update.action"
    static let projectScanRootErrorKey = "project-scan-root.action"
    static let sourceMappingErrorKey = "source-mapping.action"
    static let recentActivityMissingSkillKey = "recent-activity.missing-skill"

    @Published private(set) var banners: [ActionFeedbackBanner] = []
    @Published private(set) var activeToast: ActionFeedbackToast?

    private let toastDuration: TimeInterval
    private let announce: @MainActor (String) -> Void
    private var toastDismissTask: Task<Void, Never>?

    init(
        toastDuration: TimeInterval = DesignTokens.Motion.toastAutoDismiss,
        announce: (@MainActor (String) -> Void)? = nil
    ) {
        self.toastDuration = toastDuration
        self.announce = announce ?? { message in
            ActionFeedbackAccessibility.announce(message)
        }
    }

    func banners(in scope: ActionFeedbackScope) -> [ActionFeedbackBanner] {
        banners.filter { $0.scope == scope }
    }

    func presentBanner(
        scope: ActionFeedbackScope,
        dedupeKey: String,
        level: ActionFeedbackLevel,
        icon: String,
        message: String,
        retryAction: ActionFeedbackAction? = nil
    ) {
        let banner = ActionFeedbackBanner(
            id: UUID(),
            dedupeKey: dedupeKey,
            scope: scope,
            level: level,
            icon: icon,
            message: message,
            retryAction: retryAction
        )
        if let index = banners.firstIndex(where: { $0.scope == scope && $0.dedupeKey == dedupeKey }) {
            banners[index] = banner
        } else {
            banners.append(banner)
        }
        announce(message)
    }

    func dismiss(id: UUID) {
        banners.removeAll { $0.id == id }
    }

    func dismiss(dedupeKey: String, in scope: ActionFeedbackScope) {
        banners.removeAll { $0.scope == scope && $0.dedupeKey == dedupeKey }
    }

    func dismissAll(in scope: ActionFeedbackScope) {
        banners.removeAll { $0.scope == scope }
    }

    func performRetry(id: UUID) {
        guard let index = banners.firstIndex(where: { $0.id == id }) else { return }
        let banner = banners.remove(at: index)
        banner.retryAction?.handler()
    }

    func presentUpdateError(
        _ error: Error,
        action: ActionFeedbackUpdateAction,
        scope: ActionFeedbackScope = .mainWindow,
        retry: (@MainActor () -> Void)? = nil,
        recheck: (@MainActor () -> Void)? = nil
    ) {
        let mapped = Self.mapUpdateError(error, action: action)
        let handler = (error as? UpdateRunContractError) == .invalidRequest ? (recheck ?? retry) : retry
        let retryAction = handler.map { ActionFeedbackAction(title: mapped.retryTitle, handler: $0) }
        presentBanner(
            scope: scope,
            dedupeKey: Self.updateErrorKey,
            level: mapped.level,
            icon: mapped.icon,
            message: mapped.message,
            retryAction: retryAction
        )
    }

    func presentFileImportError(
        _ error: Error,
        context: ActionFeedbackImportContext,
        scope: ActionFeedbackScope,
        retry: (@MainActor () -> Void)? = nil
    ) {
        let mapped = Self.mapFileImportError(error, context: context)
        let retryAction = retry.map { ActionFeedbackAction(title: mapped.retryTitle, handler: $0) }
        presentBanner(
            scope: scope,
            dedupeKey: context.dedupeKey,
            level: mapped.level,
            icon: mapped.icon,
            message: mapped.message,
            retryAction: retryAction
        )
    }

    func presentProjectScanRootError(
        _ error: ProjectScanRootError,
        scope: ActionFeedbackScope = .projectScanRootsSheet,
        retry: (@MainActor () -> Void)? = nil
    ) {
        let retryAction = retry.map { ActionFeedbackAction(title: "重试", handler: $0) }
        presentBanner(
            scope: scope,
            dedupeKey: Self.projectScanRootErrorKey,
            level: .warning,
            icon: "exclamationmark.triangle",
            message: "无法保存 App Registry：\(error.reason)",
            retryAction: retryAction
        )
    }

    func presentSourceMappingError(
        _ error: SourceMappingError,
        scope: ActionFeedbackScope = .mainWindow,
        retry: (@MainActor () -> Void)? = nil
    ) {
        let retryAction = retry.map { ActionFeedbackAction(title: "重试", handler: $0) }
        presentBanner(
            scope: scope,
            dedupeKey: Self.sourceMappingErrorKey,
            level: .warning,
            icon: "exclamationmark.triangle",
            message: "无法保存来源映射：\(error.reason)",
            retryAction: retryAction
        )
    }

    func presentMissingAuditSkillWarning(
        skillReference: String,
        scope: ActionFeedbackScope = .recentActivitySheet
    ) {
        let trimmed = skillReference.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = trimmed.isEmpty
            ? "该 Skill 已不在当前技能库中，无法打开详情。"
            : "该 Skill（\(trimmed)）已不在当前技能库中，无法打开详情。"
        presentBanner(
            scope: scope,
            dedupeKey: Self.recentActivityMissingSkillKey,
            level: .warning,
            icon: "exclamationmark.triangle",
            message: message
        )
    }

    func showToast(
        message: String,
        detail: String? = nil,
        icon: String = "checkmark.circle.fill",
        announcement: String? = nil
    ) {
        toastDismissTask?.cancel()
        let toast = ActionFeedbackToast(id: UUID(), icon: icon, message: message, detail: detail)
        activeToast = toast
        let spoken = announcement ?? (detail.map { "\(message)：\($0)" } ?? message)
        announce(spoken)

        let duration = toastDuration
        let toastID = toast.id
        toastDismissTask = Task { [weak self] in
            let nanoseconds = UInt64(max(0, duration) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.clearToast(matching: toastID)
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        activeToast = nil
    }

    @discardableResult
    func copyToPasteboard(
        _ value: String,
        label: String = "已复制路径",
        pasteboard: NSPasteboard? = nil
    ) -> Bool {
        let destination = pasteboard ?? .general
        destination.clearContents()
        let copied = destination.setString(value, forType: .string)
        if copied {
            showToast(
                message: label,
                detail: Self.abbreviatedPath(value),
                icon: "checkmark.circle.fill",
                announcement: "\(label)：\(value)"
            )
        }
        return copied
    }

    private func clearToast(matching id: UUID) {
        guard activeToast?.id == id else { return }
        activeToast = nil
        toastDismissTask = nil
    }

    static func mapUpdateError(
        _ error: Error,
        action: ActionFeedbackUpdateAction
    ) -> (level: ActionFeedbackLevel, icon: String, message: String, retryTitle: String) {
        let isConfirm = action == .confirm
        if let contractError = error as? UpdateRunContractError {
            switch contractError {
            case .runInProgress:
                let message = isConfirm
                    ? "无法确认更新：另一个操作正在运行，请稍后重试。"
                    : "无法准备更新：另一个操作正在运行，请稍后重试。"
                return (.failure, "exclamationmark.circle", message, "重试")
            case .invalidRequest:
                let message = isConfirm
                    ? "无法确认更新：当前确认已失效，请重新检查后再试。"
                    : "无法准备更新：当前检出状态已变化或请求无效，请重新检查后再试。"
                return (.failure, "exclamationmark.circle", message, "重新检查")
            }
        }
        if isCancellationError(error) {
            let message = isConfirm
                ? "已取消更新确认。如需继续，请重试。"
                : "已取消准备更新。如需继续，请重试。"
            return (.warning, "exclamationmark.triangle", message, "重试")
        }
        let prefix = isConfirm ? "无法确认更新" : "无法准备更新"
        return (.failure, "exclamationmark.circle", "\(prefix)：\(error.localizedDescription)", "重试")
    }

    static func mapFileImportError(
        _ error: Error,
        context: ActionFeedbackImportContext
    ) -> (level: ActionFeedbackLevel, icon: String, message: String, retryTitle: String) {
        if isCancellationError(error) {
            return (.warning, "exclamationmark.triangle", "已取消选择\(context.subject)。", "重新选择")
        }
        if isPermissionError(error) {
            return (
                .failure,
                "exclamationmark.circle",
                "无法访问所选\(context.subject)：没有读取权限，请检查权限后重试。",
                "重试"
            )
        }
        return (
            .failure,
            "exclamationmark.circle",
            "无法打开\(context.subject)：\(error.localizedDescription)",
            "重试"
        )
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain &&
            (nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError) {
            return true
        }
        return nsError.domain == NSPOSIXErrorDomain &&
            (nsError.code == Int(EACCES) || nsError.code == Int(EPERM))
    }

    static func abbreviatedPath(_ value: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if !home.isEmpty, value.hasPrefix(home + "/") {
            return "~" + value.dropFirst(home.count)
        }
        return value
    }
}

private struct ActionFeedbackEnvironmentKey: EnvironmentKey {
    static var defaultValue: ActionFeedbackCoordinator? { nil }
}

extension EnvironmentValues {
    var actionFeedback: ActionFeedbackCoordinator? {
        get { self[ActionFeedbackEnvironmentKey.self] }
        set { self[ActionFeedbackEnvironmentKey.self] = newValue }
    }
}
