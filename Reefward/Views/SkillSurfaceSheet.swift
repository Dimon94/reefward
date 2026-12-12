import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
    var id: SkillDirectoryNode { node }
}

struct SkillSurfaceSheet: View {
    @ObservedObject var model: AppModel
    let selection: SkillSurfaceSelection
    @Environment(\.dismiss) private var dismiss
    @Environment(\.skillSurfacePasteboard) private var pasteboard
    @State private var host: AgentHost
    @State private var workspace = ""
    @State private var inspection: Task<Void, Never>?
    @State private var showsRequestImporter = false
    @State private var requestFile: RequestFile?
    @State private var requestResult: Result<AntigravityRequestObservation, AntigravityRequestFailure>?

    init(model: AppModel, selection: SkillSurfaceSelection) {
        self.model = model
        self.selection = selection
        _host = State(initialValue: selection.host)
    }

    private var data: SkillReadModel { model.readModel }
    private var scope: SurfaceScope {
        SurfaceScope(host: host, version: nil, workspace: workspace, mode: data.entryInventory.indexes[host]?.actualMode)
    }

    var body: some View {
        let report = data.surface(for: selection.node, in: scope, observations: [])
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("调用面 · \(selection.name)").font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("重查", action: inspect)
                    .disabled(model.activeRun != nil || !model.registryReady)
                Button("关闭") {
                    inspection?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("宿主", selection: $host) {
                    ForEach(AgentHost.allCases.sorted(), id: \.self) { Text($0.displayName).tag($0) }
                }
                .fixedSize()
                Picker("工作区", selection: $workspace) {
                    Text("仅个人范围").tag("")
                    ForEach(data.invocationWorkspaces, id: \.self) { path in
                        Text(path).tag(path)
                    }
                }
                .frame(maxWidth: 420)
                Spacer()
            }
            if model.activeRun == .invocationInspection {
                ProgressView("正在只读核实入口…").controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                    facts(report)
                    observations(report)
                    command(report)
                    originals(report)
                    entries(report)
                    nameConflicts(report)
                    hostHints
                    if host == .antigravity { antigravityRequest }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 720, height: 600)
        .font(DesignTokens.Fonts.caption)
        .onAppear(perform: inspect)
        .onDisappear { inspection?.cancel() }
        .onChange(of: host) { requestFile = nil; requestResult = nil }
        .onChange(of: workspace) { requestFile = nil; requestResult = nil }
        .fileImporter(isPresented: $showsRequestImporter, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { requestFile = RequestFile(url: url) }
        }
        .task(id: requestFile?.id) {
            guard let url = requestFile?.url else { return }
            requestResult = nil
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let result = await model.inspectAntigravityRequestResult(at: url)
            guard !Task.isCancelled else { return }
            requestResult = result
        }
    }

    private func inspect() {
        inspection = Task { await model.inspectInvocationSurface() }
    }

    private func facts(_ report: SurfaceReport) -> some View {
        let available = report.originals.filter(\.isAvailable).count
        let discovered = report.originals.isEmpty ? "来源不明 · 无登记原件" : "\(available)/\(report.originals.count) 个原件可读"
        let installed = switch report.installation {
        case .present: "已安装（\(host.displayName) 已确认入口）"
        case .notFound: "未安装"
        case .unknown: "未知 · 入口盘点不完整"
        }
        let claim = switch report.claim {
        case nil: "未设档"
        case .disabled: "已停用"
        case .some(let level): level.displayName
        }
        return section("磁盘与主张") {
            line("已发现", discovered)
            line("宿主程序", "Unknown · 请核实 \(host.displayName) 是否已安装及其版本。")
            line("已安装", installed)
            line("可见性主张", claim)
            switch report.indexMembership {
            case .included(let mode, let paths): line("磁盘收录", "已收录 \(modeName(mode)) · \(paths.joined(separator: "、"))")
            case .notIncluded(let mode): line("磁盘收录", "未收录 \(modeName(mode))")
            case .unknown(let reason, let recovery): line("磁盘收录", "未知 · \(reason) 下一步：\(recovery)")
            }
            if let issue = data.entryInventory.entryIssuesByHost[host] {
                line("入口问题", "未知 · \(issue.path) · \(issue.reason)")
            }
        }
    }

    private func observations(_ report: SurfaceReport) -> some View {
        section("宿主观测（三项独立）") {
            observation("首请求注入", report.firstRequest, expected: report.expected?.contains(.firstRequest),
                        deviates: report.deviations.contains(.firstRequest),
                        recovery: "新开会话，查看首次请求在工具调用前是否已注入技能。")
            observation("索引发现", report.indexDiscovery, expected: report.expected?.contains(.indexDiscovery),
                        deviates: report.deviations.contains(.indexDiscovery),
                        recovery: "另开会话，用不含技能名和路径的业务任务，核对索引命中和独有资源读取。")
            observation("原生点名", report.nativeCall, expected: report.expected?.contains(.nativeCall),
                        deviates: report.deviations.contains(.nativeCall),
                        recovery: "另开会话，仅输入下方命令，核对实际路径和独有资源读取。")
        }
    }

    private func observation(_ title: String, _ value: Observation, expected: Bool?, deviates: Bool, recovery: String) -> some View {
        let expectation = expected.map { $0 ? "期望 是" : "期望 否" } ?? "期望未设档"
        let text: String = switch value {
        case .yes(let ref): "是 · \(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")"
        case .no(let ref): "否 · \(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")"
        case .unknown(let reason): "Unknown · \(reason) \(recovery)"
        }
        return line(title, "\(expectation) · \(text)\(deviates ? " · 与主张不符" : "")")
    }

    @ViewBuilder
    private func nameConflicts(_ report: SurfaceReport) -> some View {
        if !report.nameConflicts.isEmpty {
            section("同名入口") {
                ForEach(report.nameConflicts, id: \.name) { conflict in
                    Text(conflict.diagnostic.message).foregroundStyle(DesignTokens.Status.warning)
                    ForEach(conflict.paths, id: \.self) { pathRow($0) }
                    Text("请核对所选宿主实际读取的路径。")
                }
            }
        }
    }

    private func command(_ report: SurfaceReport) -> some View {
        section("点名") {
            HStack {
                Text(report.nativeCommand).font(DesignTokens.Fonts.evidence)
                copyButton("复制命令", report.nativeCommand)
            }
            Text("请在 \(host.displayName) 中手动输入。Reefward 不执行命令，结果不计入观测。").foregroundStyle(.secondary)
        }
    }

    private func originals(_ report: SurfaceReport) -> some View {
        section("原件") {
            if report.originals.isEmpty { Text("无登记原件").foregroundStyle(.secondary) }
            ForEach(report.originals, id: \.path) { original in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    pathRow(original.path)
                    Text("检出 \(original.checkout)\(original.isRegistered ? " · 已登记" : "")").foregroundStyle(.secondary)
                    ForEach(original.discoveredPaths.filter { $0 != original.path }, id: \.self) { Text("发现于 \($0)") }
                    if let recovery = original.recovery {
                        Text("原件不可读 · \(recovery)").foregroundStyle(DesignTokens.Status.warning)
                    }
                }
            }
        }
    }

    private func entries(_ report: SurfaceReport) -> some View {
        section("入口与影响") {
            if report.impacts.isEmpty { Text("当前范围没有入口").foregroundStyle(.secondary) }
            ForEach(Array(report.impacts.enumerated()), id: \.offset) { _, entry in
                entryView(entry)
                Divider()
            }
        }
    }

    private func entryView(_ entry: EntryImpact) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text("\(kindName(entry.kind)) · \(entry.scope == .personal ? "个人" : "项目 \(entry.projectRoot ?? "Unknown")")")
                .font(DesignTokens.Fonts.heading)
            pathRow(entry.asFoundPath)
            if let target = entry.canonicalTarget, target != entry.asFoundPath {
                Text("实际去向 \(target)")
            } else if entry.canonicalTarget == nil {
                Text("实际去向 Unknown").foregroundStyle(DesignTokens.Status.warning)
            }
            if let checkout = entry.checkout { Text("检出 \(checkout)").foregroundStyle(.secondary) }
            if let identity = entry.identity {
                Text("实际身份 \(identity.sourceKey.displayString) · \(identity.repositoryRelativePath)").foregroundStyle(.secondary)
            }
            ForEach(entry.registrations.indices, id: \.self) { index in
                let registration = entry.registrations[index]
                Text("登记 \(registration.identity.sourceKey.displayString) · \(registration.identity.repositoryRelativePath) · \(registration.checkout)")
                    .foregroundStyle(.secondary)
            }
            ForEach(entry.pathEvidence, id: \.self) { Text("依据 \($0.location) · \($0.detail)").foregroundStyle(.secondary) }
            ForEach(entry.hostImpacts.sorted { $0.host < $1.host }) { impact in
                hostImpact(impact)
            }
            if let recovery = entry.recovery {
                Text("恢复方向 · \(recovery)").foregroundStyle(DesignTokens.Status.warning)
            }
        }
    }

    private func hostImpact(_ impact: HostImpact) -> some View {
        let reach = switch impact.reach {
        case .confirmed: "已确认可达"
        case .candidate(let runtime, let version): "候选 \(runtime) \(version) · 不计安装、不授予写权"
        }
        let authority = switch impact.authority {
        case .verified(.reefward): "分发方 Reefward"
        case .verified(.user): "分发方 用户"
        case .verified(.external(let name)): "分发方 外部 \(name)"
        case .unknown(let reason): "分发方 Unknown · \(reason)"
        case .conflict(let reason): "分发方冲突 · \(reason)"
        }
        let selected = impact.host == host
        return VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text("\(impact.host.displayName)\(selected ? "（所选）" : "（未选消费者）") · \(reach) · \(authority)")
                .foregroundStyle(selected ? .primary : .secondary)
            ForEach(impact.reachEvidence + impact.authorityEvidence, id: \.self) {
                Text("　依据 \($0.location) · \($0.detail)").foregroundStyle(.secondary)
            }
        }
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

    private var antigravityRequest: some View {
        section("Antigravity 选定记录 · 仅解释规则与裁剪") {
            switch requestResult {
            case .success(let observation):
                Text(observation.rulePresent ? "个人短规则已进入请求" : "个人短规则未进入请求")
                switch observation.indexStatus {
                case .included: Text("普通索引已进入技能段")
                case .trimmed: Text("普通索引已被预算裁剪")
                case .notListed: Text("普通索引未列入技能段")
                }
                Text("\(observation.source.lastPathComponent) · 请求 \(observation.requestIndex)")
            case .failure(let failure):
                Text(failure.localizedDescription).foregroundStyle(DesignTokens.Status.error)
            case nil:
                Text(requestFile == nil ? "尚未选择记录" : "正在读取所选记录…").foregroundStyle(.secondary)
            }
            Text("此记录不填写三项观测。").foregroundStyle(.secondary)
            Button("选择 Antigravity 会话记录…") { showsRequestImporter = true }
                .disabled(requestFile != nil && requestResult == nil)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text(title).font(DesignTokens.Fonts.heading)
            content()
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 84, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func pathRow(_ path: String) -> some View {
        HStack {
            Text(path).font(DesignTokens.Fonts.evidence).lineLimit(1).truncationMode(.middle).help(path)
            copyButton("复制路径", path)
        }
    }

    private func copyButton(_ title: String, _ value: String) -> some View {
        Button(title, systemImage: "doc.on.doc") {
            let destination = pasteboard ?? .general
            destination.clearContents()
            destination.setString(value, forType: .string)
        }
        .labelStyle(.iconOnly).buttonStyle(.plain)
        .accessibilityLabel("\(title) \(value)")
    }

    private func kindName(_ kind: EntryKind) -> String {
        switch kind {
        case .installation(let type): "安装 · \(type.displayName)"
        case .indexRow: "索引行"
        case .ruleSegment: "规则段"
        case .legacyHint: "宿主级线索"
        }
    }

    private func modeName(_ mode: SkillIndexMode) -> String {
        mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
    }
}

private struct RequestFile: Identifiable {
    let id = UUID()
    let url: URL
}
