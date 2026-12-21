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
        .background(
            DesignTokens.Surface.bannerTint(color),
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
                .strokeBorder(DesignTokens.Surface.bannerStroke(color), lineWidth: 1)
        }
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

    var body: some View {
        if let toast = feedback.activeToast {
            HStack(spacing: DesignTokens.Space.block) {
                Image(systemName: toast.icon)
                    .foregroundStyle(DesignTokens.Status.ok)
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
            }
            .padding(.horizontal, DesignTokens.Space.toastHorizontal)
            .padding(.vertical, DesignTokens.Space.toastVertical)
            .background(DesignTokens.Surface.toastBackground, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(DesignTokens.Surface.toastStroke, lineWidth: 1)
            }
            .shadow(color: DesignTokens.Surface.toastShadow, radius: 12, x: 0, y: 4)
            .padding(DesignTokens.Space.toastMargin)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("action-feedback-toast")
            .transition(reduceMotion ? .identity : .opacity)
        }
    }
}
