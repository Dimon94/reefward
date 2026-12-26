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
    var directTokens: Int? = nil
    var disabledReasons: [ExposureLevel: String] = [:]
    let choose: (ExposureLevel) -> Void
    let openGuide: () -> Void
    @State private var isOpen = false
    @State private var isHovered = false
    @State private var hoveredOption: ExposureLevel?
    @State private var isGuideHovered = false
    @State private var showsKeyboardFocus = false

    private var title: String { level?.displayName ?? "各不相同" }

    var body: some View {
        Button {
            guard !isWaiting else { return }
            showsKeyboardFocus = false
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
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .foregroundStyle(level == .disabled ? .secondary : .primary)
            .padding(.horizontal, 8)
            .frame(width: 96, height: 28)
            .background(
                isHovered ? DesignTokens.Surface.hoverFill : .clear,
                in: .rect(cornerRadius: DesignTokens.Radius.inset)
            )
            .reefwardNestedSurface(.control, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
            .contentShape(.rect)
        }
        .buttonStyle(.pressFeedback)
        .onHover { isHovered = $0 }
        .disabled(isWaiting)
        .focusable(true, interactions: .automatic)
        .onKeyPress(.return) {
            guard !isWaiting else { return .ignored }
            showsKeyboardFocus = true
            isOpen = true
            return .handled
        }
        .onKeyPress(.space) {
            guard !isWaiting else { return .ignored }
            showsKeyboardFocus = true
            isOpen = true
            return .handled
        }
        .accessibilityLabel("\(subject)，\(isWaiting ? "等待中" : title)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ExposureLevel.allCases, id: \.self) { option in
                    let disabledReason = disabledReasons[option]
                    Button {
                        guard disabledReason == nil else { return }
                        isOpen = false
                        choose(option)
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 14, alignment: .leading)
                                .padding(.top, 2)
                                .opacity(option == level ? 1 : 0)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(disabledReason ?? option.usageSummary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if directTokens != nil {
                                Text(occupancy(option))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .padding(.top, 2)
                            }
                        }
                        .opacity(disabledReason == nil ? 1 : 0.55)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabledReason != nil)
                    .onHover { hoveredOption = $0 ? option : (hoveredOption == option ? nil : hoveredOption) }
                    .popoverItemFocus(
                        isHovered: hoveredOption == option && disabledReason == nil,
                        showsKeyboardFocus: $showsKeyboardFocus
                    )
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
                PrototypeHairline()
                    .padding(.vertical, 3)
                Button {
                    isOpen = false
                    openGuide()
                } label: {
                    HStack {
                        Text("四种用法怎么选？")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 20)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { isGuideHovered = $0 }
                .popoverItemFocus(isHovered: isGuideHovered, showsKeyboardFocus: $showsKeyboardFocus)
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
                .accessibilityLabel("四种用法怎么选？")
            }
            .padding(5)
            .frame(width: 266)
        }
    }

    private func occupancy(_ option: ExposureLevel) -> String {
        switch option {
        case .direct:
            return "约 \(directTokens ?? 0) token"
        case .indexed:
            return "几乎为 0"
        case .manualOnly, .disabled:
            return "0"
        }
    }
}

private struct PopoverItemFocus: ViewModifier {
    let isHovered: Bool
    @Binding var showsKeyboardFocus: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .background(
                isHovered || (showsKeyboardFocus && isFocused) ? DesignTokens.Surface.inset : .clear,
                in: .rect(cornerRadius: 6)
            )
            .focusable(true, interactions: .automatic)
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { _ in
                showsKeyboardFocus = true
                return .ignored
            }
    }
}

extension View {
    func popoverItemFocus(isHovered: Bool = false, showsKeyboardFocus: Binding<Bool>) -> some View {
        modifier(PopoverItemFocus(isHovered: isHovered, showsKeyboardFocus: showsKeyboardFocus))
    }
}

struct HostToggle: View {
    let subject: String
    let host: AgentHost
    let isOn: Bool?
    let isWaiting: Bool
    var isPresent: Bool = true
    var isSupported: Bool = true
    var stateTextOverride: String? = nil
    var helpTextOverride: String? = nil
    let toggle: () -> Void
    @State private var isHovered = false

    private var isInteractive: Bool { isPresent && isSupported && !isWaiting }

    private var fillColor: Color {
        if !isPresent { return .clear }
        if isHovered && isInteractive { return DesignTokens.Surface.inset }
        return isOn == false ? .clear : DesignTokens.Surface.pop
    }

    private var borderColor: Color {
        if !isPresent { return .clear }
        switch isOn {
        case true?: return DesignTokens.Surface.hostBorder
        case nil: return Color.secondary
        case false?: return .clear
        }
    }

    private var logoOpacity: Double {
        if !isPresent { return 0.2 }
        if !isSupported { return 0.45 }
        return isOn == false ? 0.3 : isOn == nil ? 0.7 : 1
    }

    var body: some View {
        Button {
            guard isInteractive else { return }
            toggle()
        } label: {
            HostLogo(host: host)
                .grayscale(!isPresent || isOn == false ? 1 : 0)
                .opacity(logoOpacity)
                .frame(width: 30, height: 30)
                .background(fillColor, in: .rect(cornerRadius: DesignTokens.Radius.host))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.host)
                        .strokeBorder(
                            borderColor,
                            style: StrokeStyle(lineWidth: 1, dash: isOn == nil ? [3, 2] : [])
                        )
                }
                .contentShape(.rect)
        }
        .buttonStyle(.pressFeedback)
        .onHover { isHovered = $0 }
        .disabled(!isInteractive)
        .focusable(true, interactions: .automatic)
        .onKeyPress(.return) {
            guard isInteractive else { return .ignored }
            toggle()
            return .handled
        }
        .onKeyPress(.space) {
            guard isInteractive else { return .ignored }
            toggle()
            return .handled
        }
        .help(helpTextOverride ?? "\(host.displayName)：\(stateText)")
        .accessibilityLabel("\(subject)，\(host.displayName)")
        .accessibilityValue(stateText)
    }

    private var stateText: String {
        if let stateTextOverride { return stateTextOverride }
        switch isOn {
        case true?: return "已启用"
        case false?: return "已停用"
        case nil: return "部分启用"
        }
    }
}

struct ExposureGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("四种用法")
                .font(.system(size: 14, weight: .semibold))
            Text("技能全都一直开着，AI 每次启动都要先看一遍，费 token，也容易用错。按用途给每个技能选一种用法就好。拿不准，选「按需搜索」。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(ExposureLevel.allCases.enumerated()), id: \.element) { index, level in
                    if index > 0 { PrototypeHairline() }
                    HStack(alignment: .top, spacing: 12) {
                        Text(level.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 76, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(level.usageSummary)
                                .font(.system(size: 13))
                            Text(example(level))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
            }
            .prototypeCardSurface()
            HStack {
                Spacer()
                Button("知道了") { dismiss() }
                    .buttonStyle(.prototypeSecondary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 540)
    }

    private func example(_ level: ExposureLevel) -> String {
        switch level {
        case .direct: "例：提交代码的规矩"
        case .indexed: "例：处理 PDF、写周报"
        case .manualOnly: "例：发布上线、追问方案"
        case .disabled: "例：暂时用不到的技能"
        }
    }
}
