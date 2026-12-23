import AppKit
import SwiftUI

extension EntryImpact {
    var scopeTitle: String {
        scope == .personal ? "个人范围" : "项目 \(projectRoot ?? "Unknown")"
    }
}

extension EnvironmentValues {
    var skillSurfacePasteboard: NSPasteboard? {
        get { self[SkillSurfacePasteboardKey.self] }
        set { self[SkillSurfacePasteboardKey.self] = newValue }
    }
}

private struct SkillSurfacePasteboardKey: EnvironmentKey {
    static var defaultValue: NSPasteboard? { nil }
}

struct SkillSurfaceSelection: Identifiable {
    let node: SkillDirectoryNode
    let name: String
    let host: AgentHost
    let originalPaths: Set<String>
    let entryPaths: Set<String>
    let id = UUID()

    func resolvedNode(in data: SkillReadModel) -> SkillDirectoryNode? {
        if !originalPaths.isEmpty {
            return data.unattributedNode(at: originalPaths)
        }
        switch node {
        case .skill(let identity):
            let inLibrary = data.skillEntry(for: identity) != nil || data.managedSkill(for: identity) != nil
            let brokenEntry = data.entryInventory.unidentifiedGaps.contains { entryPaths.contains($0.asFoundPath) }
            return inLibrary || brokenEntry ? node : nil
        case .unattributedInstallation(let id):
            return data.unattributedItem(for: id) == nil ? nil : node
        case .source, .invalidMapping:
            return nil
        }
    }
}

struct SkillSurfaceSheet: View {
    @ObservedObject var model: AppModel
    let selection: SkillSurfaceSelection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skillSurfacePasteboard) private var pasteboard
    @State private var openEvidence: Set<String> = []
    @State private var showsTechnicalDetails = false
    @State var host: AgentHost
    @State var workspace = ""
    @State private var inspection: Task<Void, Never>?
    @State private var refreshAfterRun = false

    init(model: AppModel, selection: SkillSurfaceSelection) {
        self.model = model
        self.selection = selection
        _host = State(initialValue: selection.host)
    }

    var data: SkillReadModel { model.readModel }
    var vanishedWorkspace: Bool { !workspace.isEmpty && !data.invocationWorkspaces.contains(workspace) }
    private var scope: SurfaceScope {
        SurfaceScope(host: host, version: nil, workspace: workspace, mode: data.entryInventory.indexes[host]?.actualMode)
    }

    var body: some View {
        let node = selection.resolvedNode(in: data)
        let report = data.surface(for: node, selectedPaths: selection.originalPaths.union(selection.entryPaths), in: scope)
        let currentName: String? = switch node {
        case .skill(let identity):
            data.managedSkill(for: identity)?.displayName ?? data.skillEntry(for: identity)?.displayName
        case .unattributedInstallation(let id):
            data.unattributedItem(for: id)?.displayName
        default:
            nil
        }
        let skillTitle = currentName ?? selection.name
        VStack(alignment: .leading, spacing: DesignTokens.Space.block + 4) {
            HStack(spacing: DesignTokens.Space.block) {
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.block) {
                    Text(report == nil ? "使用检查" : skillTitle)
                        .font(DesignTokens.Fonts.panelTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                    if report != nil {
                        Text("使用检查")
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(report == nil ? "使用检查" : "\(skillTitle) 使用检查")
                Spacer()
                if model.activeRun == .invocationInspection {
                    ProgressView().controlSize(.small).accessibilityLabel("正在只读核实入口")
                }
                Button("重查", systemImage: "arrow.clockwise", action: inspect)
                    .buttonStyle(.prototypeSecondary)
                    .disabled(!model.canInspectInvocationSurface)
                Button("关闭") {
                    cancelInspection()
                    dismiss()
                }
                .buttonStyle(.prototypeSecondary)
                .keyboardShortcut(.cancelAction)
            }
            HStack(spacing: DesignTokens.Space.block + 2) {
                Picker("AI 宿主", selection: $host) {
                    ForEach(AgentHost.allCases.sorted(), id: \.self) { Text($0.displayName).tag($0) }
                }
                .fixedSize()
                Picker("检查范围", selection: $workspace) {
                    Text("仅个人范围").tag("")
                    if vanishedWorkspace {
                        Text("范围已消失 · \(URL(fileURLWithPath: workspace).lastPathComponent)").tag(workspace)
                    }
                    ForEach(data.invocationWorkspaces, id: \.self) { path in
                        Text(scopeMenuTitle(path, among: data.invocationWorkspaces)).tag(path)
                    }
                }
                .help(workspace.isEmpty ? "仅个人范围" : workspace)
            }
            .controlSize(.small)
            if vanishedWorkspace {
                Text("所选范围 \(workspace) 本轮未见入口或扫描根。结果仍按该范围计算，改选后此项消失。")
                    .foregroundStyle(DesignTokens.Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(DesignTokens.Space.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .reefwardTintedSurface(DesignTokens.Status.warning, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
            }
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .skillSurfaceSheet)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block + 4) {
                    if let report {
                        summary(report)
                        alerts(report)
                        minimalSummary(report)
                        technicalDetails(report)
                    } else {
                        section("无法定位原选择") {
                            Text("请关闭详情并从列表重新选择技能。")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 620, height: 560)
        .font(DesignTokens.Fonts.caption)
        .background(DesignTokens.Surface.window)
        .overlay(alignment: .bottomTrailing) {
            ActionFeedbackToastView(feedback: model.feedback)
        }
        .onAppear(perform: inspect)
        .onDisappear {
            cancelInspection()
            model.feedback.dismissAll(in: .skillSurfaceSheet)
        }
        .onChange(of: model.canInspectInvocationSurface) {
            guard model.canInspectInvocationSurface, refreshAfterRun else { return }
            refreshAfterRun = false
            inspect()
        }
    }

    private func inspect() {
        inspection = Task {
            guard !Task.isCancelled else { return }
            guard model.canInspectInvocationSurface else {
                refreshAfterRun = true
                return
            }
            await model.inspectInvocationSurface()
        }
    }

    private func cancelInspection() {
        refreshAfterRun = false
        inspection?.cancel()
    }

    private func technicalDetails(_ report: SurfaceReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showsTechnicalDetails.toggle()
            } label: {
                HStack(spacing: DesignTokens.Space.block) {
                    Image(systemName: showsTechnicalDetails ? "chevron.down" : "chevron.right")
                        .font(DesignTokens.Fonts.captionSmall)
                        .foregroundStyle(.secondary)
                    Text(showsTechnicalDetails ? "收起技术详情" : "查看技术详情")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("路径、软链接、宿主观测与依据")
                        .font(DesignTokens.Fonts.captionSmall)
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsTechnicalDetails ? "收起技术详情" : "查看技术详情")
            if showsTechnicalDetails {
                VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                    PrototypeHairline()
                        .padding(.top, DesignTokens.Space.block)
                    facts(report)
                    entries(report)
                    expectedPaths(report)
                    blockedPaths(report)
                    originals(report)
                    nameConflicts(report)
                    hostHints
                    if host == .antigravity {
                        section("Antigravity 选定记录 · 仅解释规则与裁剪") {
                            AntigravityRequestObserverView(
                                model: model,
                                emptyText: "尚未选择记录",
                                loadingText: "正在读取所选记录…",
                                pathDisplay: .fileName,
                                footerNote: "此记录不填写三项观测。",
                                resetKey: [host.rawValue, workspace]
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, DesignTokens.Space.tight)
            }
        }
        .padding(DesignTokens.Space.cardPadding + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prototypeCardSurface()
    }

    @ViewBuilder
    private func nameConflicts(_ report: SurfaceReport) -> some View {
        if !report.nameConflicts.isEmpty {
            section("同名入口") {
                ForEach(Array(report.nameConflicts.enumerated()), id: \.element.id) { index, conflict in
                    let earlierLocations = Set(report.nameConflicts.prefix(index).flatMap(\.entries).map(\.locationID))
                    if let diagnostic = conflict.diagnostic {
                        Text(diagnostic.message).foregroundStyle(DesignTokens.Status.warning)
                    } else {
                        Text("\(conflict.name) · 有待核实的同名入口").foregroundStyle(.secondary)
                    }
                    ForEach(conflict.entries, id: \.locationID) { entry in
                        if report.impacts.contains(entry) ||
                            (entry.unattributedInstallationReview != nil && earlierLocations.contains(entry.locationID)) {
                            pathRow(entry.asFoundPath, display: short(entry.asFoundPath, root: entry.projectRoot))
                        } else {
                            entryView(entry)
                        }
                    }
                    Text("请核对各宿主实际读取的路径。")
                }
            }
        }
    }

    private func originals(_ report: SurfaceReport) -> some View {
        section("原件") {
            if report.originals.isEmpty { Text("无登记原件").foregroundStyle(.secondary) }
            ForEach(report.originals, id: \.path) { original in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    pathRow(original.path)
                    if let recovery = original.recovery {
                        Text("原件不可读 · \(recovery)").foregroundStyle(DesignTokens.Status.warning)
                    }
                    let discovered = original.discoveredPaths.filter { $0 != original.path }
                    evidence("检出与发现位置 · \(discovered.count) 处") {
                        Text("检出 \(original.checkout)\(original.isRegistered ? " · 已登记" : "")")
                        ForEach(discovered, id: \.self) { Text("发现于 \($0)") }
                    }
                }
            }
        }
    }

    private func entries(_ report: SurfaceReport) -> some View {
        let personal = report.impacts.filter { $0.scope == .personal }.count
        let consumers = Set(report.impacts.flatMap { $0.hostImpacts.map(\.host) }).sorted().map(\.displayName)
        let subtitle = report.impacts.isEmpty ? "" :
            " · 个人 \(personal) · 项目 \(report.impacts.count - personal) · 消费者 \(consumers.joined(separator: "、"))"
        return section("入口 \(report.impacts.count) 个\(subtitle)") {
            if report.impacts.isEmpty, case .unknown = report.installation {
                let gaps = data.entryInventory.unidentifiedGaps.filter { $0.isInWorkspace(workspace) }
                let guidance = if !gaps.isEmpty {
                    "以下无身份缺口未关联本技能，修复后重查。"
                } else if !data.entryInventory.issues.isEmpty {
                    "关闭详情，在主窗查看扫描问题和路径。处理后重新打开使用检查。"
                } else {
                    "核对上方问题后重查。"
                }
                Text("入口盘点不完整，不能断言当前范围没有入口。\(guidance)")
                    .foregroundStyle(DesignTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
                ForEach(gaps, id: \.locationID) { gap in
                    Divider()
                    entryView(gap)
                }
            } else if report.impacts.isEmpty {
                Text("当前范围没有入口").foregroundStyle(.secondary)
            }
            ForEach(Array(report.impacts.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Divider() }
                entryView(entry)
            }
            if !report.impacts.isEmpty || report.installation != .unknown {
                ForEach(report.selectedGaps, id: \.locationID) { gap in
                    Divider()
                    Text("选中时所见路径已成无身份缺口 · 不计入口").foregroundStyle(DesignTokens.Status.warning)
                    entryView(gap)
                }
            }
        }
    }

    @ViewBuilder
    private func expectedPaths(_ report: SurfaceReport) -> some View {
        let missing = report.expectedPaths.filter { data.entryInventory.blockedParent(of: $0.asFoundPath) == nil }
        if !missing.isEmpty {
            section("登记的预期路径 · 未见实物") {
                ForEach(missing, id: \.locationID) { entry in
                    let hosts = entry.expectedHosts.sorted().map(\.displayName).joined(separator: "、")
                    pathRow(entry.asFoundPath)
                    if entry.kind == .ruleSegment {
                        Text("\(hosts) \(expectedPathIssue(entry)) · 不计入口、未确认可达").foregroundStyle(DesignTokens.Status.warning)
                        ForEach(entry.pathEvidence, id: \.self) { Text("依据 \($0.location) · \($0.detail)").foregroundStyle(.secondary) }
                    }
                    if let recovery = entry.recovery {
                        if entry.kind != .ruleSegment {
                            Text("\(hosts) \(expectedPathIssue(entry)) · 不计入口、未确认可达").foregroundStyle(DesignTokens.Status.warning)
                        }
                        Text("恢复方向 · \(recovery)").foregroundStyle(DesignTokens.Status.warning)
                    } else {
                        Text("\(hosts) 已登记停用 · 不计入口、未确认可达").foregroundStyle(.secondary)
                    }
                    ForEach(entry.registrations.indices, id: \.self) { index in
                        let registration = entry.registrations[index]
                        Text("登记 \(registration.identity.sourceKey.displayString) · \(registration.identity.repositoryRelativePath) · \(registration.checkout)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func entryView(_ entry: EntryImpact) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            HStack(spacing: DesignTokens.Space.row) {
                Text("\(kindName(entry.kind)) · \(entry.scopeTitle)")
                    .font(DesignTokens.Fonts.heading).lineLimit(1).truncationMode(.middle)
                    .help(entry.projectRoot ?? "")
            }
            pathRow(entry.asFoundPath, display: short(entry.asFoundPath, root: entry.projectRoot))
            ForEach(entry.hostImpacts.sorted { $0.host < $1.host }) { impact in
                hostImpact(impact)
            }
            if let guidance = entry.recovery.map({ "恢复方向 · \($0)" }) ?? entry.unattributedInstallationReview {
                Text(guidance).foregroundStyle(entry.recovery == nil ? .secondary : DesignTokens.Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            evidence("完整路径、归属与依据") {
                Text(entry.asFoundPath).font(DesignTokens.Fonts.evidence)
                if case .indexRow(let rowTarget) = entry.kind {
                    Text("索引行目标")
                    pathRow(rowTarget)
                }
                if let target = entry.canonicalTarget, target != entry.asFoundPath {
                    Text("实际去向 \(target)")
                } else if entry.canonicalTarget == nil {
                    Text("实际去向 Unknown").foregroundStyle(DesignTokens.Status.warning)
                }
                if let checkout = entry.checkout { Text("检出 \(checkout)") }
                if let identity = entry.identity {
                    Text("实际身份 \(identity.sourceKey.displayString) · \(identity.repositoryRelativePath)")
                }
                ForEach(entry.registrations.indices, id: \.self) { index in
                    let registration = entry.registrations[index]
                    Text("登记 \(registration.identity.sourceKey.displayString) · \(registration.identity.repositoryRelativePath) · \(registration.checkout)")
                }
                ForEach(entry.pathEvidence, id: \.self) { Text("依据 \($0.location) · \($0.detail)") }
                ForEach(entry.hostImpacts.sorted { $0.host < $1.host }) { impact in
                    ForEach(impact.reachEvidence + impact.authorityEvidence, id: \.self) {
                        Text("\(impact.host.displayName) 依据 \($0.location) · \($0.detail)")
                    }
                }
            }
        }
    }

    private func hostImpact(_ impact: HostImpact) -> some View {
        let reach = impact.reachDescription
        let authority = switch impact.authority {
        case .verified(.reefward): "分发方 Reefward"
        case .verified(.user): "分发方 用户"
        case .verified(.external(let name)): "分发方 外部 \(name)"
        case .unknown(let reason): "分发方 Unknown · \(reason)"
        case .conflict(let reason): "分发方冲突 · \(reason)"
        }
        let selected = impact.host == host
        let conflicted = if case .conflict = impact.authority { true } else { false }
        return Text("\(impact.host.displayName)\(selected ? "（所选）" : "（未选消费者）") · \(reach) · \(authority)")
            .foregroundStyle(conflicted ? DesignTokens.Status.warning : selected ? .primary : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func evidence<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        let key = title.components(separatedBy: " · ")[0]
        let expanded = Binding(get: { openEvidence.contains(key) },
                               set: { if $0 { openEvidence.insert(key) } else { openEvidence.remove(key) } })
        return DisclosureGroup(title, isExpanded: expanded) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var hostHints: some View {
        let hints = data.entryInventory.entries.filter { $0.kind == .legacyHint && $0.hostImpacts.contains { $0.host == host } }
        if !hints.isEmpty {
            section("宿主级线索 · 不归属单个技能") {
                ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in entryView(hint) }
                Text("逐技能外部分发与导入来源缺证时为 Unknown。").foregroundStyle(.secondary)
            }
        }
    }

    func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text(title).font(DesignTokens.Fonts.heading)
            content()
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reefwardNestedSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    func pathRow(_ path: String, display: String? = nil) -> some View {
        HStack {
            Text(display ?? path).font(DesignTokens.Fonts.evidence).lineLimit(1).truncationMode(.middle).help(path)
            copyButton("复制路径", path)
        }
    }

    func short(_ path: String, root: String? = nil) -> String {
        if let root, path.hasPrefix(root + "/") {
            return (root as NSString).lastPathComponent + String(path.dropFirst(root.count))
        }
        let parts = (path as NSString).pathComponents
        return parts.count > 4 ? "…/" + parts.suffix(3).joined(separator: "/") : path
    }

    func copyButton(_ title: String, _ value: String) -> some View {
        Button(title, systemImage: "doc.on.doc") {
            let label = title == "复制命令" ? "已复制命令" : "已复制路径"
            model.feedback.copyToPasteboard(value, label: label, pasteboard: pasteboard)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel("\(title) \(value)")
    }

    func copyCommandButton(_ command: String, prominent: Bool) -> some View {
        Button("复制命令") {
            model.feedback.copyToPasteboard(command, label: "已复制命令", pasteboard: pasteboard)
        }
        .buttonStyle(PrototypePillButtonStyle(prominent: prominent))
        .help("复制调用命令")
        .accessibilityLabel("复制命令 \(command)")
    }

    func kindName(_ kind: EntryKind) -> String {
        switch kind {
        case .installation(let type): "安装 · \(type.displayName)"
        case .indexRow: "索引行"
        case .ruleSegment: "规则段"
        case .legacyHint: "宿主级线索"
        }
    }
}

extension HostImpact {
    var reachDescription: String {
        switch reach {
        case .confirmed: "已确认可达"
        case .candidate(let runtime, let version): "候选 \(runtime) \(version) · 不计安装、不授予写权"
        }
    }
}
