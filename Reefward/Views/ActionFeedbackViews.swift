import SwiftUI

struct ResultBanner: View {
    enum Level {
        case success
        case running
        case warning
        case failure

        init(_ feedbackLevel: ActionFeedbackLevel) {
            switch feedbackLevel {
            case .success: self = .success
            case .running: self = .running
            case .warning: self = .warning
            case .failure: self = .failure
            }
        }
    }

    let level: Level
    let icon: String
    let text: String
    var actionTitle: String? = nil
    var onAction: (() -> Void)? = nil
    let onDismiss: (() -> Void)?

    private var color: Color {
        switch level {
        case .success: return DesignTokens.Status.ok
        case .running: return DesignTokens.Status.running
        case .warning: return DesignTokens.Status.warning
        case .failure: return DesignTokens.Status.error
        }
    }

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(text)
                .font(DesignTokens.Fonts.rowTitle)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("feedback-banner-retry")
            }
            if let onDismiss {
                Button("关闭", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.pressFeedback)
                    .frame(
                        width: DesignTokens.Size.bannerDismissHotspot,
                        height: DesignTokens.Size.bannerDismissHotspot
                    )
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("feedback-banner-dismiss")
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardTintedSurface(color, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }
}

struct ActionFeedbackBannerStack: View {
    @ObservedObject var feedback: ActionFeedbackCoordinator
    let scope: ActionFeedbackScope

    var body: some View {
        let scoped = feedback.banners(in: scope)
        if !scoped.isEmpty {
            VStack(spacing: DesignTokens.Space.row) {
                ForEach(scoped) { banner in
                    ResultBanner(
                        level: ResultBanner.Level(banner.level),
                        icon: banner.icon,
                        text: banner.message,
                        actionTitle: banner.retryAction?.title,
                        onAction: banner.retryAction == nil ? nil : {
                            feedback.performRetry(id: banner.id)
                        },
                        onDismiss: {
                            feedback.dismiss(id: banner.id)
                        }
                    )
                }
            }
        }
    }
}

struct ActionFeedbackToastView: View {
    @ObservedObject var feedback: ActionFeedbackCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    nonisolated static func showsElevationShadow(
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> Bool {
        !ReefwardGlassSurface<Capsule>.resolve(
            role: .popover,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast,
            supportsNativeLiquidGlass: false
        ).usesSolidFallback
    }

    var body: some View {
        if let toast = feedback.activeToast {
            let isInteractive = toast.action != nil || toast.showsDismissButton
            HStack(spacing: DesignTokens.Space.block) {
                Image(systemName: toast.icon)
                    .foregroundStyle(toast.icon.hasPrefix("checkmark") ? DesignTokens.Status.ok : DesignTokens.Status.neutral)
                    .accessibilityHidden(true)
                HStack(spacing: DesignTokens.Space.inline) {
                    Text(toast.message)
                        .font(DesignTokens.Fonts.caption)
                    if let detail = toast.detail, !detail.isEmpty {
                        Text("·")
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(.secondary)
                        Text(detail)
                            .font(DesignTokens.Fonts.evidence)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if let action = toast.action {
                    Button {
                        feedback.performToastAction()
                    } label: {
                        Text(action.title)
                            .font(DesignTokens.Fonts.caption.weight(.semibold))
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("action-feedback-toast-action")
                }
                if toast.showsDismissButton {
                    Button("关闭通知", systemImage: "xmark") {
                        feedback.dismissToast()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.pressFeedback)
                    .foregroundStyle(.secondary)
                    .frame(
                        width: DesignTokens.Size.bannerDismissHotspot,
                        height: DesignTokens.Size.bannerDismissHotspot
                    )
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("action-feedback-toast-dismiss")
                }
            }
            .padding(.horizontal, DesignTokens.Space.toastHorizontal)
            .padding(.vertical, DesignTokens.Space.toastVertical)
            .reefwardGlassSurface(.popover, in: Capsule())
            .shadow(
                color: Self.showsElevationShadow(
                    reduceTransparency: reduceTransparency,
                    colorSchemeContrast: colorSchemeContrast
                ) ? DesignTokens.Surface.toastShadow : .clear,
                radius: 12,
                x: 0,
                y: 4
            )
            .padding(DesignTokens.Space.toastMargin)
            .allowsHitTesting(isInteractive)
            .accessibilityElement(children: isInteractive ? .contain : .combine)
            .accessibilityIdentifier("action-feedback-toast")
            .transition(reduceMotion ? .identity : .opacity)
        }
    }
}
