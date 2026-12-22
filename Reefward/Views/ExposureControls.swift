import SwiftUI

extension ExposureLevel {
    var usageSummary: String {
        switch self {
        case .direct: "AI 每次启动都会看到。适合每次都要守的规矩"
        case .indexed: "用到时 AI 自己找，平时几乎不占 token。适合大多数技能"
        case .manualOnly: "只有你点名才用。适合要你来决定时机的事"
        case .disabled: "不给 AI 用，随时可以恢复"
        }
    }
}

struct HostLogo: View {
    let host: AgentHost

    var body: some View {
        Image(assetName).resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
    }

    private var assetName: String {
        switch host {
        case .claude: "HostLogo-claude"
        case .codex: "HostLogo-codex"
        case .pi: "HostLogo-pi"
        case .antigravity: "HostLogo-antigravity"
        }
    }
}

struct ExposureLevelMenu: View {
    let subject: String
    let level: ExposureLevel?
    let isWaiting: Bool
    let choose: (ExposureLevel) -> Void
    let openGuide: () -> Void
    @State private var isOpen = false

    private var title: String { level?.displayName ?? "各不相同" }

    var body: some View {
        Button {
            guard !isWaiting else { return }
            isOpen = true
        } label: {
            HStack(spacing: DesignTokens.Space.inline) {
                if isWaiting {
                    ProgressView().controlSize(.mini)
                    Text("等待中")
                } else {
                    Text(title)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(DesignTokens.Fonts.captionSmall).foregroundStyle(.secondary)
            }
            .foregroundStyle(level == .disabled ? .secondary : .primary)
            .padding(.horizontal, DesignTokens.Space.block)
            .frame(width: 96, height: 28)
            .reefwardNestedSurface(.control, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
            .contentShape(.rect)
        }
        .buttonStyle(.pressFeedback)
        .disabled(isWaiting)
        .focusable(true, interactions: .automatic)
        .onKeyPress(.return) {
            guard !isWaiting else { return .ignored }
            isOpen = true
            return .handled
        }
        .onKeyPress(.space) {
            guard !isWaiting else { return .ignored }
            isOpen = true
            return .handled
        }
        .accessibilityLabel("\(subject)，\(isWaiting ? "等待中" : title)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ExposureLevel.allCases, id: \.self) { option in
                    Button {
                        isOpen = false
                        choose(option)
                    } label: {
                        HStack(alignment: .top, spacing: DesignTokens.Space.block) {
                            Image(systemName: "checkmark").opacity(option == level ? 1 : 0)
                            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                                Text(option.displayName).fontWeight(.semibold)
                                Text(option.usageSummary).font(DesignTokens.Fonts.caption)
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(DesignTokens.Space.block)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focusable(true, interactions: .automatic)
                    .onKeyPress(.return) {
                        isOpen = false
                        choose(option)
                        return .handled
                    }
                    .onKeyPress(.space) {
                        isOpen = false
                        choose(option)
                        return .handled
                    }
                    .accessibilityLabel(option.displayName)
                    .accessibilityHint(option.usageSummary)
                    .accessibilityAddTraits(option == level ? .isSelected : [])
                }
                Divider()
                Button("四种用法怎么选？") {
                    isOpen = false
                    openGuide()
                }
                .buttonStyle(.plain)
                .focusable(true, interactions: .automatic)
                .onKeyPress(.return) {
                    isOpen = false
                    openGuide()
                    return .handled
                }
                .onKeyPress(.space) {
                    isOpen = false
                    openGuide()
                    return .handled
                }
                .foregroundStyle(.secondary)
                .padding(DesignTokens.Space.block)
            }
            .padding(DesignTokens.Space.inline)
            .frame(width: 280)
        }
    }
}

struct HostToggle: View {
    let subject: String
    let host: AgentHost
    let isOn: Bool?
    let isWaiting: Bool
    let toggle: () -> Void

    var body: some View {
        Button {
            guard !isWaiting else { return }
            toggle()
        } label: {
            HostLogo(host: host)
                .grayscale(isOn == false ? 1 : 0)
                .opacity(isOn == false ? 0.3 : isOn == nil ? 0.7 : 1)
                .frame(width: 30, height: 30)
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
                        .strokeBorder(.secondary.opacity(isOn == false ? 0 : 0.5),
                                      style: StrokeStyle(lineWidth: 1, dash: isOn == nil ? [3] : []))
                }
                .contentShape(.rect)
        }
        .buttonStyle(.pressFeedback)
        .disabled(isWaiting)
        .focusable(true, interactions: .automatic)
        .onKeyPress(.return) {
            guard !isWaiting else { return .ignored }
            toggle()
            return .handled
        }
        .onKeyPress(.space) {
            guard !isWaiting else { return .ignored }
            toggle()
            return .handled
        }
        .help("\(host.displayName)：\(stateText)")
        .accessibilityLabel("\(subject)，\(host.displayName)")
        .accessibilityValue(stateText)
    }

    private var stateText: String {
        switch isOn {
        case true?: "已启用"
        case false?: "已停用"
        case nil: "部分启用"
        }
    }
}

struct ExposureGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("四种用法").font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ForEach(ExposureLevel.allCases, id: \.self) { level in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(level.displayName).font(DesignTokens.Fonts.heading)
                    Text(level.usageSummary)
                    Text(example(level)).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 480)
    }

    private func example(_ level: ExposureLevel) -> String {
        switch level {
        case .direct: "例：提交代码的规矩"
        case .indexed: "例：处理 PDF、画画布"
        case .manualOnly: "例：发布到线上"
        case .disabled: "例：暂时用不到的技能"
        }
    }
}
