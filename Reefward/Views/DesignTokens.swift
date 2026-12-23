import AppKit
import SwiftUI

// L3 COORD: Reefward/Views/DesignTokens.swift
// POS: 设计令牌唯一定义点（#28）。中性黑白主题色、语义状态色、字号梯度、间距/圆角/尺寸令牌与按压反馈集中在此；
//      目录、详情、结果区与各 sheet 一律消费令牌，不逐组件手写冲突值。
//      ChunUI 兼容性结论为不引入（repo://docs/product/chunui-compatibility.md），
//      以原生 SwiftUI 系统语义色与材质达成同等令牌化；界面采用自适应黑白画布，跟随 macOS 明暗外观，状态仍由颜色、图标和文案共同表达。
//      动效克制：唯一自定义动效是按压反馈（scale 0.96 + 0.1s ease-out）；高频交互无其他自定义动画，
//      所有状态变化另有颜色/图标/文案静态提示。
// TEST: repo://ReefwardTests/ReefwardTests.swift（pressScale、childIndent、主题与状态色语义）。

/// 设计令牌（Design Tokens）：主窗口全部视觉常量的唯一来源。
/// 约定：新增视觉常量先在这里定义并被消费；View 内不手写与之冲突的字面值。
enum DesignTokens {
    // MARK: - 主题色（原生黑白自适应：浅色白底黑字 / 深色黑底白字，跟随系统外观）

    enum Brand {
        /// 主背景（原生窗口语义色，随系统明暗外观自动切换黑白）
        static let themeBackground = Color(nsColor: .windowBackgroundColor)
        /// 交互强调色（Asset Catalog 双态高对比度黑白 AccentColor）
        static let accent = Color("AccentColor")
    }

    // MARK: - 间距（紧凑桌面密度，4pt 步进）

    enum Space {
        /// 标题与副行之间的紧凑间距
        static let tight: CGFloat = 2
        /// 同族小元素间距（宿主 logo 槽位、内联标签）
        static let inline: CGFloat = 4
        /// 行内图标与文本间距
        static let row: CGFloat = 6
        /// 详情块内部元素间距
        static let block: CGFloat = 8
        /// 详情各块之间、sheet 段落之间的分区间距
        static let section: CGFloat = 16
        /// 卡片内边距（检出卡、审计详情卡、横幅）
        static let cardPadding: CGFloat = 10
        /// sheet 统一内边距
        static let sheetPadding: CGFloat = 20
        static let popoverPadding: CGFloat = 6
        /// 目录行垂直内边距
        static let rowVertical: CGFloat = 2
        static let toastHorizontal: CGFloat = 14
        static let toastVertical: CGFloat = 8
        static let toastMargin: CGFloat = 14
    }

    enum Radius {
        static let inset: CGFloat = 7
        static let host: CGFloat = 8
        static let card: CGFloat = 9
        static let popover: CGFloat = 12
    }

    // MARK: - 尺寸

    enum Size {
        static let toolbarLogo: CGFloat = 30
        static let skillSearchWidth: CGFloat = 340
        static let readerWidth: CGFloat = 580
        static let readerHeight: CGFloat = 510
        static let gapListMaxHeight: CGFloat = 120
        /// 欢迎页品牌 Logo
        static let welcomeLogo: CGFloat = 112
        /// 宿主 logo 占位圆点直径
        static let hostLogoDot: CGFloat = 8
        /// 目录 chevron 独立热区
        static let disclosureHotspot: CGFloat = 18
        /// 目录子行缩进 = chevron 热区(18) + 行内间距(6)
        static let childIndent: CGFloat = 24
        /// 横幅关闭按钮热区
        static let bannerDismissHotspot: CGFloat = 20
    }

    // MARK: - 字号梯度

    enum Fonts {
        /// sheet 与详情面板标题
        static let panelTitle: Font = .title2.bold()
        /// 来源仓库行标题、详情块小标题
        static let heading: Font = .headline
        /// 目录子 Skill 行标题、正文强调
        static let rowTitle: Font = .callout
        /// 辅助说明
        static let caption: Font = .caption
        /// 次级辅助说明（路径、元信息）
        static let captionSmall: Font = .caption2
        /// 等宽证据值（检出事实、SHA、时间）
        static let evidence: Font = .caption.monospaced()
        /// 等宽正文证据（安装路径、Source Key、仓内相对路径）
        static let evidenceBody: Font = .body.monospaced()
        /// 详情正文（来源仓库内 Skill 名、来源不明说明）
        static let body: Font = .body
        /// SKILL.md 原文
        static let markdown: Font = .callout.monospaced()
        /// 目录展开/收起 chevron
        static let disclosure: Font = .caption2.weight(.semibold)
    }

    // MARK: - 动效（唯一自定义动效：按压反馈；高频交互无其它自定义动画）

    enum Motion {
        /// better-ui 按压缩放，固定 0.96；小于 0.95 会夸张
        static let pressScale: CGFloat = 0.96
        /// 可打断的 ease-out 时长（秒）
        static let pressDuration: TimeInterval = 0.1
        /// 减少动态效果时的按压透明度（替代缩放）
        static let pressReducedOpacity: Double = 0.7
        static let toastAutoDismiss: TimeInterval = 2.5
    }

    // MARK: - 语义状态色（系统动态色，明暗两态可辨；状态变化另有图标/文案静态提示）

    enum Status {
        /// 成功、已是最新、可更新通路
        static let ok: Color = .green
        /// 需要人工处理的阻断态、部分完成、取消后果
        static let warning: Color = .orange
        /// 失败、检查错误
        static let error: Color = .red
        /// 进行中（检查中、重查中）
        static let running: Color = .blue
        /// 中性信息（仅本地、未配置上游、尚未检查、本地领先）
        static let neutral: Color = .secondary
    }

    // MARK: - 表面材质

    enum Surface {
        private static func dynamic(light: NSColor, dark: NSColor) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            })
        }

        static var window: Color {
            dynamic(
                light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                dark: NSColor(srgbRed: 0x1B / 255.0, green: 0x1B / 255.0, blue: 0x1D / 255.0, alpha: 1)
            )
        }
        static var card: Color {
            dynamic(
                light: NSColor(srgbRed: 0xFA / 255.0, green: 0xFA / 255.0, blue: 0xFA / 255.0, alpha: 1),
                dark: NSColor(srgbRed: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x25 / 255.0, alpha: 1)
            )
        }
        static var line: Color {
            dynamic(
                light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0x1F / 255.0),
                dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0x21 / 255.0)
            )
        }
        static var inset: Color {
            dynamic(
                light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0x0D / 255.0),
                dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0x14 / 255.0)
            )
        }
        static var hoverFill: Color {
            dynamic(
                light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0x14 / 255.0),
                dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0x1E / 255.0)
            )
        }
        static var pop: Color {
            dynamic(
                light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                dark: NSColor(srgbRed: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x30 / 255.0, alpha: 1)
            )
        }
        static var hostBorder: Color {
            dynamic(
                light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0x2E / 255.0),
                dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0x38 / 255.0)
            )
        }
        static var solid: Color {
            dynamic(
                light: NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x16 / 255.0, alpha: 1),
                dark: NSColor(srgbRed: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF2 / 255.0, alpha: 1)
            )
        }
        static var onSolid: Color {
            dynamic(
                light: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                dark: NSColor(srgbRed: 0x16 / 255.0, green: 0x16 / 255.0, blue: 0x16 / 255.0, alpha: 1)
            )
        }
        /// 横幅着色底（叠加状态色）
        static func bannerTint(_ status: Color) -> some ShapeStyle { status.opacity(0.12) }
        /// 横幅状态描边（结构分工：描边表达状态归属，不伪造高度）
        static func bannerStroke(_ status: Color) -> some ShapeStyle { status.opacity(0.30) }
        static var toastBackground: Color { solid }
        static var toastStroke: some ShapeStyle { Color.clear }
        static var toastShadow: Color { Color.black.opacity(0.16) }
    }

    // MARK: - Checkout Git State → 语义状态色（纯呈现映射，不裁决状态；状态本身是 AppModel 投影）

    static func statusColor(for state: CheckoutGitState) -> Color {
        switch state {
        case .upToDate, .updateAvailable: return Status.ok
        case .inspectionFailed, .upstreamMismatch: return Status.error
        case .detached, .siblingConflict, .dirty, .diverged: return Status.warning
        case .noRemote, .noUpstream, .checkUnknown, .aheadOnly: return Status.neutral
        }
    }
}

// MARK: - 按压反馈（better-ui：scale 0.96；plain 图标配 0.1s ease-out 过渡，可被打断）

struct PressFeedbackButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressFeedbackLabel(configuration: configuration)
    }
}

private struct PressFeedbackLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? DesignTokens.Motion.pressScale : 1))
            .opacity(reduceMotion && configuration.isPressed ? DesignTokens.Motion.pressReducedOpacity : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: DesignTokens.Motion.pressDuration),
                value: configuration.isPressed
            )
    }
}

extension ButtonStyle where Self == PressFeedbackButtonStyle {
    /// plain 图标按钮的按压反馈（chevron、横幅关闭、行内动作）。
    static var pressFeedback: PressFeedbackButtonStyle { PressFeedbackButtonStyle() }
}

struct PrototypePillButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        PrototypePillLabel(configuration: configuration, prominent: prominent)
    }
}

private struct PrototypePillLabel: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(prominent ? DesignTokens.Surface.onSolid : Color.primary)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(
                prominent
                    ? DesignTokens.Surface.solid.opacity(isHovered ? 0.88 : 1)
                    : (isHovered ? DesignTokens.Surface.hoverFill : DesignTokens.Surface.inset),
                in: .rect(cornerRadius: DesignTokens.Radius.inset)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? DesignTokens.Motion.pressScale : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: DesignTokens.Motion.pressDuration), value: configuration.isPressed)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}

extension ButtonStyle where Self == PrototypePillButtonStyle {
    static var prototypeSecondary: PrototypePillButtonStyle { PrototypePillButtonStyle(prominent: false) }
    static var prototypePrimary: PrototypePillButtonStyle { PrototypePillButtonStyle(prominent: true) }
}

struct PrototypeHairline: View {
    var body: some View {
        Rectangle()
            .fill(DesignTokens.Surface.line)
            .frame(height: 0.5)
    }
}

enum ReefwardSurfaceRole: String, CaseIterable, Sendable, Hashable {
    case chrome
    case popover
    case modal
    case card
    case inset
    case control
}

enum ReefwardSurfaceFillKind: Equatable, Sendable {
    case nativeGlass
    case ultraThinMaterial
    case thinMaterial
    case regularMaterial
    case windowBackground
    case controlBackground
}

enum ReefwardSurfaceStrokeKind: Equatable, Sendable {
    case subtle
    case elevated
    case highContrast
}

struct ReefwardSurfaceResolution: Equatable, Sendable {
    let fill: ReefwardSurfaceFillKind
    let stroke: ReefwardSurfaceStrokeKind
    let usesNativeLiquidGlass: Bool
    let usesSolidFallback: Bool

    static func resolve(
        role: ReefwardSurfaceRole,
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast,
        supportsNativeLiquidGlass: Bool
    ) -> ReefwardSurfaceResolution {
        if reduceTransparency || colorSchemeContrast == .increased {
            let fill: ReefwardSurfaceFillKind = switch role {
            case .chrome, .popover, .modal: .windowBackground
            case .card, .inset, .control: .controlBackground
            }
            return ReefwardSurfaceResolution(
                fill: fill,
                stroke: .highContrast,
                usesNativeLiquidGlass: false,
                usesSolidFallback: true
            )
        }

        if supportsNativeLiquidGlass {
            switch role {
            case .chrome, .popover, .modal, .control:
                return ReefwardSurfaceResolution(
                    fill: .nativeGlass,
                    stroke: .elevated,
                    usesNativeLiquidGlass: true,
                    usesSolidFallback: false
                )
            case .card:
                return ReefwardSurfaceResolution(
                    fill: .thinMaterial,
                    stroke: .subtle,
                    usesNativeLiquidGlass: false,
                    usesSolidFallback: false
                )
            case .inset:
                return ReefwardSurfaceResolution(
                    fill: .ultraThinMaterial,
                    stroke: .subtle,
                    usesNativeLiquidGlass: false,
                    usesSolidFallback: false
                )
            }
        }

        switch role {
        case .chrome, .popover, .modal:
            return ReefwardSurfaceResolution(
                fill: .regularMaterial,
                stroke: .elevated,
                usesNativeLiquidGlass: false,
                usesSolidFallback: false
            )
        case .card:
            return ReefwardSurfaceResolution(
                fill: .thinMaterial,
                stroke: .subtle,
                usesNativeLiquidGlass: false,
                usesSolidFallback: false
            )
        case .inset, .control:
            return ReefwardSurfaceResolution(
                fill: .ultraThinMaterial,
                stroke: .subtle,
                usesNativeLiquidGlass: false,
                usesSolidFallback: false
            )
        }
    }
}

struct ReefwardGlassSurface<S: InsettableShape>: ViewModifier {
    let role: ReefwardSurfaceRole
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    nonisolated static func resolve(
        role: ReefwardSurfaceRole,
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast,
        supportsNativeLiquidGlass: Bool
    ) -> ReefwardSurfaceResolution {
        ReefwardSurfaceResolution.resolve(
            role: role,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast,
            supportsNativeLiquidGlass: supportsNativeLiquidGlass
        )
    }

    private var runtimeSupportsNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    func body(content: Content) -> some View {
        let resolution = Self.resolve(
            role: role,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast,
            supportsNativeLiquidGlass: runtimeSupportsNativeLiquidGlass
        )
        switch resolution.fill {
        case .nativeGlass:
            nativeGlassSurface(content, stroke: resolution.stroke)
        case .ultraThinMaterial:
            materialSurface(content, material: .ultraThinMaterial, stroke: resolution.stroke)
        case .thinMaterial:
            materialSurface(content, material: .thinMaterial, stroke: resolution.stroke)
        case .regularMaterial:
            materialSurface(content, material: .regularMaterial, stroke: resolution.stroke)
        case .windowBackground:
            solidSurface(content, color: Color(nsColor: .windowBackgroundColor))
        case .controlBackground:
            solidSurface(content, color: Color(nsColor: .controlBackgroundColor))
        }
    }

    @ViewBuilder
    private func nativeGlassSurface(_ content: Content, stroke: ReefwardSurfaceStrokeKind) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            materialSurface(content, material: fallbackMaterial(for: role), stroke: stroke)
        }
        #else
        materialSurface(content, material: fallbackMaterial(for: role), stroke: stroke)
        #endif
    }

    private func materialSurface(_ content: Content, material: Material, stroke: ReefwardSurfaceStrokeKind) -> some View {
        content
            .background(material, in: shape)
            .overlay(
                shape.strokeBorder(strokeColor(for: stroke), lineWidth: stroke == .highContrast ? 1.5 : 1)
            )
    }

    private func solidSurface(_ content: Content, color: Color) -> some View {
        content
            .background(color, in: shape)
            .overlay(
                shape.strokeBorder(strokeColor(for: .highContrast), lineWidth: 1.5)
            )
    }

    private func fallbackMaterial(for role: ReefwardSurfaceRole) -> Material {
        switch role {
        case .chrome, .popover, .modal: .regularMaterial
        case .card: .thinMaterial
        case .inset, .control: .ultraThinMaterial
        }
    }

    private func strokeColor(for stroke: ReefwardSurfaceStrokeKind) -> Color {
        switch stroke {
        case .subtle: Color(nsColor: .separatorColor).opacity(0.65)
        case .elevated: Color(nsColor: .separatorColor)
        case .highContrast: Color.primary.opacity(0.55)
        }
    }
}

enum ReefwardNestedSurfaceRole: String, CaseIterable, Sendable, Hashable {
    case card
    case inset
    case control
    case bar
}

enum ReefwardNestedSurfaceFillKind: Equatable, Sendable {
    case tonalCard
    case tonalInset
    case controlBackground
}

struct ReefwardNestedSurfaceResolution: Equatable, Sendable {
    let fill: ReefwardNestedSurfaceFillKind
    let stroke: ReefwardSurfaceStrokeKind
    let strokeWidth: CGFloat
    let usesBlur: Bool
    let usesSolidFallback: Bool

    static func resolve(
        role: ReefwardNestedSurfaceRole,
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> ReefwardNestedSurfaceResolution {
        if reduceTransparency || colorSchemeContrast == .increased {
            return ReefwardNestedSurfaceResolution(
                fill: .controlBackground,
                stroke: .highContrast,
                strokeWidth: 1.5,
                usesBlur: false,
                usesSolidFallback: true
            )
        }

        switch role {
        case .card, .bar:
            return ReefwardNestedSurfaceResolution(
                fill: .tonalCard,
                stroke: .subtle,
                strokeWidth: 1,
                usesBlur: false,
                usesSolidFallback: false
            )
        case .inset, .control:
            return ReefwardNestedSurfaceResolution(
                fill: .tonalInset,
                stroke: .subtle,
                strokeWidth: 1,
                usesBlur: false,
                usesSolidFallback: false
            )
        }
    }
}

struct ReefwardNestedSurface<S: InsettableShape>: ViewModifier {
    let role: ReefwardNestedSurfaceRole
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    nonisolated static func resolve(
        role: ReefwardNestedSurfaceRole,
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> ReefwardNestedSurfaceResolution {
        ReefwardNestedSurfaceResolution.resolve(
            role: role,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    func body(content: Content) -> some View {
        let resolution = Self.resolve(
            role: role,
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
        surface(content, resolution: resolution)
    }

    @ViewBuilder
    private func surface(_ content: Content, resolution: ReefwardNestedSurfaceResolution) -> some View {
        switch resolution.fill {
        case .tonalCard:
            content
                .background(DesignTokens.Surface.card, in: shape)
                .overlay(shape.strokeBorder(strokeColor(for: resolution.stroke), lineWidth: resolution.strokeWidth))
        case .tonalInset:
            content
                .background(DesignTokens.Surface.inset, in: shape)
                .overlay(shape.strokeBorder(strokeColor(for: resolution.stroke), lineWidth: resolution.strokeWidth))
        case .controlBackground:
            content
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(strokeColor(for: resolution.stroke), lineWidth: resolution.strokeWidth))
        }
    }

    private func strokeColor(for stroke: ReefwardSurfaceStrokeKind) -> Color {
        switch stroke {
        case .subtle: Color(nsColor: .separatorColor).opacity(0.65)
        case .elevated: Color(nsColor: .separatorColor)
        case .highContrast: Color.primary.opacity(0.55)
        }
    }
}

struct ReefwardTintedSurfaceResolution: Equatable, Sendable {
    let usesHighContrastSolid: Bool
    let strokeWidth: CGFloat

    static func resolve(
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> ReefwardTintedSurfaceResolution {
        let usesSolid = reduceTransparency || colorSchemeContrast == .increased
        return ReefwardTintedSurfaceResolution(
            usesHighContrastSolid: usesSolid,
            strokeWidth: usesSolid ? 1.5 : 1
        )
    }
}

struct ReefwardTintedSurface<S: InsettableShape>: ViewModifier {
    let tint: Color
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    nonisolated static func resolve(
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> ReefwardTintedSurfaceResolution {
        ReefwardTintedSurfaceResolution.resolve(
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    func body(content: Content) -> some View {
        let resolution = Self.resolve(
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
        if resolution.usesHighContrastSolid {
            content
                .background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(
                    shape.strokeBorder(tint.opacity(0.85), lineWidth: resolution.strokeWidth)
                )
        } else {
            content
                .background(DesignTokens.Surface.bannerTint(tint), in: shape)
                .overlay(
                    shape.strokeBorder(DesignTokens.Surface.bannerStroke(tint), lineWidth: resolution.strokeWidth)
                )
        }
    }
}

struct ReefwardModalSheet<Title: View, HeaderTrailing: View, Content: View>: View {
    @Environment(\.dismiss) private var dismiss

    let spacing: CGFloat
    let showsCloseButton: Bool
    let usesModalSurface: Bool
    let closeTitle: String
    let onClose: (() -> Void)?
    @ViewBuilder let title: () -> Title
    @ViewBuilder let headerTrailing: () -> HeaderTrailing
    @ViewBuilder let content: () -> Content

    init(
        spacing: CGFloat = DesignTokens.Space.section,
        showsCloseButton: Bool = true,
        usesModalSurface: Bool? = nil,
        closeTitle: String = "关闭",
        onClose: (() -> Void)? = nil,
        @ViewBuilder title: @escaping () -> Title,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.spacing = spacing
        self.showsCloseButton = showsCloseButton
        self.usesModalSurface = usesModalSurface ?? showsCloseButton
        self.closeTitle = closeTitle
        self.onClose = onClose
        self.title = title
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
        let layout = VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: DesignTokens.Space.block) {
                title()
                    .font(DesignTokens.Fonts.panelTitle)
                Spacer()
                headerTrailing()
                if showsCloseButton {
                    Button(closeTitle) {
                        if let onClose {
                            onClose()
                        } else {
                            dismiss()
                        }
                    }
                    .buttonStyle(.prototypeSecondary)
                    .keyboardShortcut(.cancelAction)
                }
            }
            content()
        }
        .padding(DesignTokens.Space.sheetPadding)

        if usesModalSurface {
            layout
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        } else {
            layout
                .background(DesignTokens.Surface.window)
        }
    }
}

extension ReefwardModalSheet where Title == Text, HeaderTrailing == EmptyView {
    init(
        title: String,
        spacing: CGFloat = DesignTokens.Space.section,
        showsCloseButton: Bool = true,
        usesModalSurface: Bool? = nil,
        closeTitle: String = "关闭",
        onClose: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            spacing: spacing,
            showsCloseButton: showsCloseButton,
            usesModalSurface: usesModalSurface,
            closeTitle: closeTitle,
            onClose: onClose,
            title: { Text(title) },
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}

extension ReefwardModalSheet where HeaderTrailing == EmptyView {
    init(
        spacing: CGFloat = DesignTokens.Space.section,
        showsCloseButton: Bool = true,
        usesModalSurface: Bool? = nil,
        closeTitle: String = "关闭",
        onClose: (() -> Void)? = nil,
        @ViewBuilder title: @escaping () -> Title,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            spacing: spacing,
            showsCloseButton: showsCloseButton,
            usesModalSurface: usesModalSurface,
            closeTitle: closeTitle,
            onClose: onClose,
            title: title,
            headerTrailing: { EmptyView() },
            content: content
        )
    }
}

struct ReefwardGlassControlGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(spacing: CGFloat = DesignTokens.Space.row, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        let usesSolid = reduceTransparency || colorSchemeContrast == .increased
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !usesSolid {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
        #else
        HStack(spacing: spacing) {
            content()
        }
        #endif
    }
}

extension View {
    func reefwardGlassSurface<S: InsettableShape>(_ role: ReefwardSurfaceRole, in shape: S) -> some View {
        modifier(ReefwardGlassSurface(role: role, shape: shape))
    }

    func reefwardGlassSurface(_ role: ReefwardSurfaceRole) -> some View {
        modifier(ReefwardGlassSurface(role: role, shape: Rectangle()))
    }

    func reefwardTintedSurface<S: InsettableShape>(_ tint: Color, in shape: S) -> some View {
        modifier(ReefwardTintedSurface(tint: tint, shape: shape))
    }

    func reefwardNestedSurface<S: InsettableShape>(_ role: ReefwardNestedSurfaceRole = .inset, in shape: S) -> some View {
        modifier(ReefwardNestedSurface(role: role, shape: shape))
    }

    func prototypeCardSurface() -> some View {
        self
            .background(DesignTokens.Surface.card, in: .rect(cornerRadius: DesignTokens.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
                    .strokeBorder(DesignTokens.Surface.line, lineWidth: 1)
            }
    }

    func cardSegmentSurface(_ position: CardSegmentPosition) -> some View {
        modifier(CardSegmentSurfaceModifier(position: position))
    }
}

enum CardSegmentPosition: Equatable {
    case single
    case top
    case middle
    case bottom
}

private struct CardSegmentSurfaceModifier: ViewModifier {
    let position: CardSegmentPosition

    func body(content: Content) -> some View {
        let r = DesignTokens.Radius.card
        switch position {
        case .single:
            content.prototypeCardSurface()
        case .top:
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: r, bottomLeadingRadius: 0,
                bottomTrailingRadius: 0, topTrailingRadius: r
            )
            content
                .background(DesignTokens.Surface.card, in: shape)
                .overlay {
                    shape.strokeBorder(DesignTokens.Surface.line, lineWidth: 1)
                        .padding(.bottom, -1)
                }
                .clipped()
        case .middle:
            content
                .background(DesignTokens.Surface.card)
                .overlay(alignment: .leading) {
                    DesignTokens.Surface.line.frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    DesignTokens.Surface.line.frame(width: 1)
                }
        case .bottom:
            let shape = UnevenRoundedRectangle(
                topLeadingRadius: 0, bottomLeadingRadius: r,
                bottomTrailingRadius: r, topTrailingRadius: 0
            )
            content
                .background(DesignTokens.Surface.card, in: shape)
                .overlay {
                    shape.strokeBorder(DesignTokens.Surface.line, lineWidth: 1)
                        .padding(.top, -1)
                }
                .clipped()
        }
    }
}
