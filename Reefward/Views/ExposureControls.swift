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
    @State private var showsKeyboardFocus = false

    private var title: String { level?.displayName ?? "各不相同" }

    nonisolated static func accessibilityHint(for option: ExposureLevel, disabledReason: String?) -> String {
        disabledReason ?? option.usageSummary
    }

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
                    PopoverMenuItem(
                        isDisabled: disabledReason != nil,
                        contentPadding: EdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8),
                        showsKeyboardFocus: $showsKeyboardFocus
                    ) {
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
                    }
                    .accessibilityLabel(option.displayName)
                    .accessibilityHint(Self.accessibilityHint(for: option, disabledReason: disabledReason))
                    .accessibilityAddTraits(option == level ? .isSelected : [])
                }
                PrototypeHairline()
                    .padding(.vertical, 3)
                PopoverMenuItem(
                    contentPadding: EdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8),
                    showsKeyboardFocus: $showsKeyboardFocus
                ) {
                    isOpen = false
                    openGuide()
                } label: {
                    Text("四种用法怎么选？")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 20)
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

struct PopoverMenuItem<Label: View>: View {
    let isDisabled: Bool
    let contentPadding: EdgeInsets
    @Binding var showsKeyboardFocus: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(
        isDisabled: Bool = false,
        contentPadding: EdgeInsets = EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8),
        showsKeyboardFocus: Binding<Bool>,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.isDisabled = isDisabled
        self.contentPadding = contentPadding
        self._showsKeyboardFocus = showsKeyboardFocus
        self.action = action
        self.label = label
    }

    nonisolated static func activate(isDisabled: Bool, action: () -> Void) -> KeyPress.Result {
        guard !isDisabled else { return .ignored }
        action()
        return .handled
    }

    private var resolution: PopoverItemFocusResolution {
        PopoverItemFocusResolution.resolve(
            isHovered: isHovered,
            isKeyboardFocused: showsKeyboardFocus && isFocused,
            isDisabled: isDisabled,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Button {
            _ = Self.activate(isDisabled: isDisabled, action: action)
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(contentPadding)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .background(resolution.fillColor, in: shape)
        .overlay {
            if resolution.borderWidth > 0 {
                shape.strokeBorder(resolution.borderColor, lineWidth: resolution.borderWidth)
            }
        }
        .onHover { isHovered = $0 }
        .focusable(true, interactions: .automatic)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.return) {
            Self.activate(isDisabled: isDisabled, action: action)
        }
        .onKeyPress(.space) {
            Self.activate(isDisabled: isDisabled, action: action)
        }
        .onKeyPress(phases: .down) { _ in
            showsKeyboardFocus = true
            return .ignored
        }
    }
}

struct HostToggle: View {
    let subject: String
    let host: AgentHost
    let isOn: Bool?
    let isWaiting: Bool
    let toggle: () -> Void
    @State private var isHovered = false

    private var fillColor: Color {
        if isHovered { return DesignTokens.Surface.inset }
        return isOn == false ? .clear : DesignTokens.Surface.pop
    }

    private var borderColor: Color {
        switch isOn {
        case true?: DesignTokens.Surface.hostBorder
        case nil: Color.secondary
        case false?: .clear
        }
    }

    var body: some View {
        Button {
            guard !isWaiting else { return }
            toggle()
        } label: {
            HostLogo(host: host)
                .grayscale(isOn == false ? 1 : 0)
                .opacity(isOn == false ? 0.3 : isOn == nil ? 0.7 : 1)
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
