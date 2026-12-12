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
    @State private var openEvidence: Set<String> = []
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
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack(spacing: DesignTokens.Space.block) {
                Text("调用面 · \(selection.name)").font(DesignTokens.Fonts.panelTitle)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                Spacer()
                if model.activeRun == .invocationInspection {
                    ProgressView().controlSize(.small).accessibilityLabel("正在只读核实入口")
                }
                Button("重查", systemImage: "arrow.clockwise", action: inspect)
                    .disabled(model.activeRun != nil || !model.registryReady)
                Button("关闭") {
                    inspection?.cancel()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: DesignTokens.Space.block) {
                Picker("宿主", selection: $host) {
                    ForEach(AgentHost.allCases.sorted(), id: \.self) { Text($0.displayName).tag($0) }
                }
                .fixedSize()
                Picker("范围", selection: $workspace) {
                    Text("仅个人范围").tag("")
                    ForEach(data.invocationWorkspaces, id: \.self) { path in
                        Text(path).tag(path)
                    }
                }
                .help(workspace.isEmpty ? "仅个人范围" : workspace)
            }
            .controlSize(.small)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                    summary(report)
                    facts(report)
                    entries(report)
                    originals(report)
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

    private struct Problem: Identifiable {
        let title: String
        let recovery: String
        var id: String { title + recovery }
    }

    private func problems(_ report: SurfaceReport) -> [Problem] {
        var list: [Problem] = []
        if let issue = data.entryInventory.entryIssuesByHost[host] {
            list.append(Problem(title: "\(host.displayName) 入口盘点不完整 · \(issue.reason)", recovery: "核对 \(short(issue.path)) 的访问权限后重查。"))
        }
        if case .unknown(let reason, let recovery) = report.indexMembership {
            list.append(Problem(title: "技能索引不可读 · \(reason)", recovery: recovery))
        }
        for original in report.originals {
            if let recovery = original.recovery {
                list.append(Problem(title: "原件不可读 · \(short(original.path))", recovery: recovery))
            }
        }
        for entry in report.impacts {
            if let recovery = entry.recovery {
                list.append(Problem(title: "\(kindName(entry.kind)) · \(short(entry.asFoundPath, root: entry.projectRoot))", recovery: recovery))
            }
            for impact in entry.hostImpacts.sorted(by: { $0.host < $1.host }) {
                if case .conflict(let reason) = impact.authority {
                    list.append(Problem(title: "\(impact.host.displayName) 分发方冲突 · \(short(entry.asFoundPath, root: entry.projectRoot))", recovery: reason))
                }
            }
        }
        for dimension in SurfaceObservation.Dimension.allCases where report.deviations.contains(dimension) {
            list.append(Problem(title: "\(dimensionName(dimension)) 与主张不符", recovery: "核对可见性主张与该宿主实际入口后重查。"))
        }
        for conflict in report.nameConflicts {
            list.append(Problem(title: conflict.diagnostic.message, recovery: "在下方「同名入口」核对 \(host.displayName) 实际读取的路径。"))
        }
        return list
    }

    private func summary(_ report: SurfaceReport) -> some View {
        let found = problems(report)
        let (headline, icon, tint): (String, String, Color) = switch report.installation {
        case .present: ("\(host.displayName) 在\(scopeName)有已确认入口 · 生效待复核", "checkmark.circle", DesignTokens.Status.ok)
        case .notFound: ("\(host.displayName) 在\(scopeName)没有入口", "minus.circle", DesignTokens.Status.neutral)
        case .unknown: ("\(host.displayName) 入口未知 · 盘点不完整", "questionmark.circle", DesignTokens.Status.warning)
        }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Label(headline, systemImage: icon).font(DesignTokens.Fonts.heading).foregroundStyle(tint)
            ForEach(found) { problem in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Label(problem.title, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.Status.warning)
                    Text("恢复 · \(problem.recovery)").padding(.leading, DesignTokens.Size.childIndent)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            if nameVerified(report) {
                HStack(spacing: DesignTokens.Space.row) {
                    Text(found.isEmpty ? "下一步 · 在 \(host.displayName) 新开会话输入" : "处理后点「重查」；核实点名可输入")
                        .foregroundStyle(.secondary)
                    Text(report.nativeCommand).font(DesignTokens.Fonts.evidence)
                    copyButton("复制命令", report.nativeCommand)
                    Spacer(minLength: 0)
                }
                .help("Reefward 不执行命令，结果不计入观测。")
            } else {
                Text("命令格式 \(report.nativeCommand) · 实际名称未核实，先核对真实技能名，再按格式输入")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("结论")
    }

    private func nameVerified(_ report: SurfaceReport) -> Bool {
        report.nativeCommand != HostProfiles.all.first { $0.host == host }?.nativeCommand(name: "")
    }

    private var scopeName: String {
        workspace.isEmpty ? "个人范围" : "项目 \((workspace as NSString).lastPathComponent) "
    }

    private func facts(_ report: SurfaceReport) -> some View {
        let available = report.originals.filter(\.isAvailable).count
        let discovered = report.originals.isEmpty ? "来源不明 · 无登记原件" : "\(available)/\(report.originals.count) 个可读"
        let installed = switch report.installation {
        case .present: "已安装（\(host.displayName) 已确认入口）"
        case .notFound: "范围内未发现安装"
        case .unknown: "未知 · 入口盘点不完整"
        }
        let claim = switch report.claim {
        case nil: "未设档"
        case .disabled: "已停用"
        case .some(let level): level.displayName
        }
        let membership = switch report.indexMembership {
        case .included(let mode, _): "已收录 \(modeName(mode))"
        case .notIncluded(let mode): "未收录 \(modeName(mode))"
        case .unknown(let reason, let recovery): "未知 · \(reason) 下一步：\(recovery)"
        }
        let reasons = Array(Set([report.firstRequest, report.indexDiscovery, report.nativeCall].compactMap {
            if case .unknown(let reason) = $0 { reason } else { nil }
        })).sorted()
        return section("状态") {
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                fact("宿主程序", "Unknown · 未核实 \(host.displayName) 是否安装及版本")
                fact("已安装", installed)
                fact("可见性主张", claim)
                fact("磁盘收录", membership)
                fact("原件", discovered)
            }
            Divider()
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                observationRow("宿主观测", "期望", Text("实际"), Text("复核方式"))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                observation("首请求注入", report.firstRequest, expected: report.expected?.contains(.firstRequest),
                            deviates: report.deviations.contains(.firstRequest), short: "新会话看首请求",
                            recovery: "新开会话，查看首次请求在工具调用前是否已注入技能。")
                observation("索引发现", report.indexDiscovery, expected: report.expected?.contains(.indexDiscovery),
                            deviates: report.deviations.contains(.indexDiscovery), short: "不点名的业务任务",
                            recovery: "另开会话，用不含技能名和路径的业务任务，核对索引命中和独有资源读取。")
                observation("原生点名", report.nativeCall, expected: report.expected?.contains(.nativeCall),
                            deviates: report.deviations.contains(.nativeCall), short: nameVerified(report) ? "只输入点名命令" : "先核实技能名",
                            recovery: nameVerified(report)
                                ? "另开会话，仅输入结论区的点名命令，核对实际路径和独有资源读取。"
                                : "先核对真实技能名，另开会话按命令格式只输入点名，核对实际路径和独有资源读取。")
            }
            ForEach(reasons, id: \.self) { reason in
                Text("Unknown 原因 · \(reason) 三项各自复核，未观测不计生效。").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.section) {
            Text(title).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }

    private func observation(_ title: String, _ value: Observation, expected: Bool?, deviates: Bool,
                             short: String, recovery: String) -> some View {
        let expectation = expected.map { $0 ? "期望 是" : "期望 否" } ?? "期望未设档"
        let (actual, detail): (String, String) = switch value {
        case .yes(let ref): ("是", "\(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")")
        case .no(let ref): ("否", "\(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")")
        case .unknown(let reason): ("Unknown", reason)
        }
        return observationRow(
            title, expected.map { $0 ? "是" : "否" } ?? "未设档",
            Label(actual, systemImage: deviates ? "exclamationmark.triangle" : actual == "Unknown" ? "questionmark.circle" : "checkmark.circle")
                .foregroundStyle(deviates ? DesignTokens.Status.warning : actual == "Unknown" ? .secondary : .primary)
                .help(detail),
            Text(short).foregroundStyle(.secondary).help(recovery)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) · \(expectation) · \(actual) · \(detail) \(recovery)\(deviates ? " · 与主张不符" : "")")
    }

    private func observationRow(_ title: String, _ expected: String, _ actual: some View, _ check: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.section) {
            Text(title).frame(width: 72, alignment: .leading)
            Text(expected).frame(width: 48, alignment: .leading)
            actual.frame(width: 96, alignment: .leading)
            check
        }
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
            if report.impacts.isEmpty { Text("当前范围没有入口").foregroundStyle(.secondary) }
            ForEach(Array(report.impacts.enumerated()), id: \.offset) { index, entry in
                if index > 0 { Divider() }
                entryView(entry)
            }
        }
    }

    private func entryView(_ entry: EntryImpact) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            HStack(spacing: DesignTokens.Space.row) {
                Text("\(kindName(entry.kind)) · \(entry.scope == .personal ? "个人" : "项目 \(entry.projectRoot ?? "Unknown")")")
                    .font(DesignTokens.Fonts.heading).lineLimit(1).truncationMode(.middle)
                    .help(entry.projectRoot ?? "")
            }
            pathRow(entry.asFoundPath, display: short(entry.asFoundPath, root: entry.projectRoot))
            ForEach(entry.hostImpacts.sorted { $0.host < $1.host }) { impact in
                hostImpact(impact)
            }
            if let recovery = entry.recovery {
                Text("恢复方向 · \(recovery)").foregroundStyle(DesignTokens.Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            evidence("完整路径、归属与依据") {
                Text(entry.asFoundPath).font(DesignTokens.Fonts.evidence)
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
        let conflicted = if case .conflict = impact.authority { true } else { false }
        return Text("\(impact.host.displayName)\(selected ? "（所选）" : "（未选消费者）") · \(reach) · \(authority)")
            .foregroundStyle(conflicted ? DesignTokens.Status.warning : selected ? .primary : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func evidence<Content: View>(_ title: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        let key = title.components(separatedBy: " · ")[0]
        let expanded = Binding(get: { openEvidence.contains(key) },
                               set: { if $0 { openEvidence.insert(key) } else { openEvidence.remove(key) } })
        return DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) { content() }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Button(title) { expanded.wrappedValue.toggle() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityValue(expanded.wrappedValue ? "已展开" : "已收起")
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
            HStack {
                Text("此记录不填写三项观测。").foregroundStyle(.secondary)
                Spacer()
                Button("选择 Antigravity 会话记录…") { showsRequestImporter = true }
                    .disabled(requestFile != nil && requestResult == nil)
            }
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

    private func pathRow(_ path: String, display: String? = nil) -> some View {
        HStack {
            Text(display ?? path).font(DesignTokens.Fonts.evidence).lineLimit(1).truncationMode(.middle).help(path)
            copyButton("复制路径", path)
        }
    }

    private func short(_ path: String, root: String? = nil) -> String {
        if let root, path.hasPrefix(root + "/") {
            return (root as NSString).lastPathComponent + String(path.dropFirst(root.count))
        }
        let parts = (path as NSString).pathComponents
        return parts.count > 4 ? "…/" + parts.suffix(3).joined(separator: "/") : path
    }

    private func copyButton(_ title: String, _ value: String) -> some View {
        Button(title, systemImage: "doc.on.doc") {
            let destination = pasteboard ?? .general
            destination.clearContents()
            destination.setString(value, forType: .string)
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel("\(title) \(value)")
    }

    private func dimensionName(_ dimension: SurfaceObservation.Dimension) -> String {
        switch dimension {
        case .firstRequest: "首请求注入"
        case .indexDiscovery: "索引发现"
        case .nativeCall: "原生点名"
        }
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
