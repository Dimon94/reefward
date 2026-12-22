import SwiftUI

struct SkillNameButton: View {
    let name: String
    let detail: String?
    let badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                HStack(spacing: DesignTokens.Space.row) {
                    Text(name).font(DesignTokens.Fonts.heading)
                    if let badge {
                        Text(badge).font(DesignTokens.Fonts.captionSmall).foregroundStyle(DesignTokens.Status.warning)
                    }
                }
                if let detail {
                    Text(detail).font(DesignTokens.Fonts.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("阅读 \(name)")
    }
}

struct TakeoverImpact: View {
    @ObservedObject var model: AppModel
    let preview: TakeoverSelectionPreview
    @State private var choosingLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            if preview.originalChoices.count > 1 {
                Picker("原件", selection: Binding(get: { preview.selectedOriginal }, set: { path in
                    model.requestTakeover(for: preview.skillIdentity, original: path,
                                          host: preview.host)
                })) {
                    Text("请选择实际原件").tag(String?.none)
                    ForEach(preview.originalChoices, id: \.self) { Text($0).tag(Optional($0)) }
                }
            } else if let path = preview.selectedOriginal {
                Text(path).textSelection(.enabled)
            }
            if preview.selectedOriginal != nil {
                Picker("接管到", selection: Binding(get: { preview.host }, set: { host in
                    model.requestTakeover(for: preview.skillIdentity, original: preview.selectedOriginal, host: host)
                })) {
                    Text("选择一个宿主").tag(AgentHost?.none)
                    ForEach(HostProfiles.all.filter { $0.verificationStatus.isWritable }, id: \.host) {
                        Text($0.host.displayName).tag(Optional($0.host))
                    }
                }
            }
            if let host = preview.host {
                Picker("档位", selection: Binding(get: { preview.level }, set: { level in
                    model.requestTakeover(for: preview.skillIdentity, original: preview.selectedOriginal,
                                          host: host, initialLevel: level)
                })) {
                    ForEach([ExposureLevel.direct, .indexed, .manualOnly], id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            if let impact = preview.installation {
                Text("\(impact.target.level.displayName) · \(impact.target.entryPath)").textSelection(.enabled)
                if impact.replacedLink != nil && model.magpieHandoff == nil { Text("在所选宿主的专属路径替换旧链接。") }
            }
            if let issue = preview.issue {
                Text(issue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
            }
            ForEach(Array((model.magpieHandoff?.entries.isEmpty == false ? [] : preview.entries).enumerated()), id: \.offset) { _, entry in
                Text(entry.asFoundPath).textSelection(.enabled)
                ForEach(entry.hostImpacts) { impact in
                    Text("\(impact.host.displayName) · \(impact.reachDescription) · \(takeoverAuthority(impact.authority))")
                        .foregroundStyle(.secondary)
                }
            }
            if preview.host != nil {
                HStack {
                    Button("核对 Magpie 分发…") { choosingLibrary = true }
                        .fileImporter(isPresented: $choosingLibrary, allowedContentTypes: [.folder]) { result in
                            switch result {
                            case .success(let url):
                                model.feedback.dismiss(dedupeKey: ActionFeedbackImportContext.magpieHandoff.dedupeKey, in: .mainWindow)
                                Task { await model.reviewMagpieHandoff(at: url) }
                            case .failure(let error):
                                model.feedback.presentFileImportError(
                                    error,
                                    context: .magpieHandoff,
                                    scope: .mainWindow,
                                    retry: { choosingLibrary = true }
                                )
                            }
                        }
                        .fileDialogMessage("选择 Magpie 库目录。Reefward 只读取分发事实。")
                    if let handoff = model.magpieHandoff {
                        Button("复核停发") { Task { await model.recheckMagpieStop() } }
                            .disabled(!handoff.state.canRecheckStop)
                    }
                }.disabled(model.activeRun != nil)
                if let handoff = model.magpieHandoff {
                    ForEach(handoff.entries, id: \.self) { row in
                        Text("核对时 · " + row).textSelection(.enabled)
                    }
                    Text(handoff.state.message).textSelection(.enabled)
                    Text("取消 Reefward 预览不会撤销你在 Magpie 内已执行的停发。如需恢复，请在 Magpie 内重新启用该宿主。")
                        .foregroundStyle(.secondary)
                }
            }
            if let impact = model.takeoverDiscoveryRuleImpact {
                DiscoveryRuleDisclosure(impact: impact)
            }
            HStack {
                Spacer()
                Button("取消") { model.cancelTakeover() }
                Button("确认接管") { Task { await model.confirmTakeover() } }
                    .buttonStyle(.borderedProminent).disabled(!model.canConfirmTakeover)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.cardPadding)
        .reefwardGlassSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
    }
}

private func takeoverAuthority(_ authority: Authority) -> String {
    switch authority {
    case .verified(.reefward): "Reefward 分发"
    case .verified(.user): "用户维护"
    case .verified(.external(let name)): name
    case .unknown(let reason), .conflict(let reason): "待核对 · \(reason)"
    }
}

private struct DiscoveryRuleDisclosure: View {
    let impact: DiscoveryRuleImpact

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            Text("Antigravity 个人规则将添加一行指引")
            Text(impact.file.path).textSelection(.enabled)
            Text(impact.instruction).textSelection(.enabled)
            Text("最后一个技能退出按需搜索时，Reefward 会移除这段指引，保留已有正文。")
        }
        .font(DesignTokens.Fonts.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum ExitFocus: Hashable {
    case release(SkillIdentity)
    case disableAll(SkillIdentity)
    case host(SkillIdentity, AgentHost)
}

struct ManagedRow<Surface: View>: View {
    @ObservedObject var model: AppModel
    let skill: ManagedSkillReadModel
    let surface: Surface
    var focusedExit: FocusState<ExitFocus?>.Binding
    let beginExit: (ExitIntent, SkillIdentity, ExitFocus) -> Void
    let openRetained: (Set<AgentHost>) -> Void
    let open: () -> Void
    @State private var selectedHost: AgentHost?

    private var canChange: Bool { skill.isUpstreamAvailable && model.activeRun == nil }
    private var sourceConflict: HostProjectionConflict? {
        skill.conflicts.first { $0.reason == .upstreamSourceMismatch }
    }

    var body: some View {
        let syncConflicts = Set(model.projectionConflicts.filter { $0.skillIdentity == skill.id })
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                SkillNameButton(name: skill.displayName, detail: model.readModel.description(for: .skill(skill.id)),
                                badge: model.readModel.nameCollisionBadge(for: .skill(skill.id)), action: open)
                Spacer()
                let levels = Set(skill.levelsByHost.values)
                let allVerified = HostProfiles.all.filter { $0.verificationStatus.isWritable }
                let uniform = levels.count == 1 && skill.levelsByHost.count == allVerified.count
                ReefwardGlassControlGroup(spacing: DesignTokens.Space.row) {
                    levelButtons(selection: uniform ? levels.first : nil, host: nil)
                    ForEach(AgentHost.allCases, id: \.self) { host in
                        hostChip(host)
                    }
                }
                surface
                let beginRelease = { beginExit(.release, skill.id, .release(skill.id)) }
                Button("解除管理…") { beginRelease() }
                    .disabled(model.activeRun != nil)
                    .focusable(true, interactions: .automatic)
                    .focused(focusedExit, equals: .release(skill.id))
                    .onKeyPress(.return) { beginRelease(); return .handled }
                    .onKeyPress(.space) { beginRelease(); return .handled }
                    .accessibilityLabel("解除管理 \(skill.displayName)")
                    .help("移除 Reefward 的接管记录与受管入口，原件和其他入口保持原样")
            }
            let retainedHosts = model.readModel.retainedEntryHosts(for: skill.id)
            if !retainedHosts.isEmpty {
                let text = "还有旧入口 · \(retainedHosts.sorted().map(\.displayName).joined(separator: "、"))"
                Button { openRetained(Set(retainedHosts)) } label: {
                    HStack(spacing: DesignTokens.Space.inline) {
                        Label(text, systemImage: "link")
                        Text("查看").underline()
                    }
                }
                .buttonStyle(.plain)
                .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
                .help("只读查看这些旧入口的路径、归属与恢复方向")
                .accessibilityLabel(text)
            }
            if let host = selectedHost {
                HStack {
                    if case .unverified(let reason) = skill.verificationStatus(for: host) {
                        Label("\(reason)。通过真实登录态验证后开放调控。", systemImage: "lock")
                    } else {
                        Text("单独设置 \(host.displayName)")
                        let level = skill.levelsByHost[host]
                        if let level {
                            levelButtons(selection: level, host: host)
                        }
                        Button(level == nil || level == .disabled ? "启用" : "停用此宿主") {
                            selectedHost = nil
                            if level == nil || level == .disabled {
                                Task { _ = await model.toggleVerifiedHost(host, for: skill.id) }
                            } else {
                                beginExit(.disable(host), skill.id, .host(skill.id, host))
                            }
                        }.disabled(!canChange)
                    }
                    Spacer()
                    Button("收起") { selectedHost = nil }
                }
                .font(DesignTokens.Fonts.caption).controlSize(.small)
            }
            if let preview = model.pendingExposureChange, preview.identity == skill.id {
                DiscoveryRuleDisclosure(impact: preview.discoveryRule)
                HStack {
                    Spacer()
                    Button("取消") { model.cancelExposureChange() }
                    Button("确认切换") { Task { await model.confirmExposureChange() } }
                        .buttonStyle(.borderedProminent).disabled(!canChange)
                }
            }
            if !skill.isUpstreamAvailable {
                Text(sourceConflict.map { syncConflicts.contains($0) ? $0.recoverySuggestion : $0.inspectionReview }
                     ?? "上游目录未找到 · 保留现有投影")
                    .foregroundStyle(DesignTokens.Status.warning)
                Text(skill.upstreamSkillCanonicalPath).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            }
            if let handoff = skill.handoff, !skill.conflicts.contains(where: { $0.host == handoff.host }) {
                Text("\(handoff.host.displayName) · 已交接 · Magpie 停发读回 \(handoff.stoppedAt.formatted()) · \(handoff.entryPath)")
                    .font(DesignTokens.Fonts.caption).textSelection(.enabled)
            }
            ForEach(skill.conflicts.filter { $0.reason != .upstreamMissing && $0.reason != .upstreamSourceMismatch }, id: \.self) { conflict in
                let review = syncConflicts.contains(conflict) ? conflict.recoverySuggestion : conflict.inspectionReview
                Text("\(conflict.host.displayName) · \(conflict.targetPath)\n\(review)")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning).textSelection(.enabled)
            }
            if !syncConflicts.isEmpty {
                Button("重试同步") { Task { await model.rescan() } }.disabled(model.activeRun != nil)
            }
        }
    }

    private func levelButtons(selection: ExposureLevel?, host: AgentHost?) -> some View {
        HStack(spacing: DesignTokens.Space.tight) {
            ForEach(ExposureLevel.allCases, id: \.self) { level in
                let applyLevel = {
                    if level == .disabled {
                        selectedHost = nil
                        if let host {
                            beginExit(.disable(host), skill.id, .host(skill.id, host))
                        } else {
                            beginExit(.disableAll, skill.id, .disableAll(skill.id))
                        }
                    } else if let host {
                        selectedHost = nil
                        Task { _ = await model.setExposureLevel(level, for: skill.id, host: host) }
                    } else {
                        Task { _ = await model.setExposureLevelForAllVerifiedHosts(level, for: skill.id) }
                    }
                }
                let button = Button {
                    applyLevel()
                } label: {
                    Text(level.displayName)
                        .padding(.horizontal, DesignTokens.Space.row).padding(.vertical, DesignTokens.Space.inline)
                        .foregroundStyle(selection == level ? DesignTokens.Brand.themeBackground : .primary)
                        .background(selection == level ? Color.primary : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(host?.displayName ?? "全部已验证宿主") · \(level.displayName)")
                .accessibilityAddTraits(selection == level ? .isSelected : [])
                .help("\(host?.displayName ?? "全部已验证宿主")：\(level.explanation)")
                if host == nil, level == .disabled {
                    button.focusable(true, interactions: .automatic).focused(focusedExit, equals: .disableAll(skill.id))
                        .onKeyPress(.return) { applyLevel(); return .handled }
                        .onKeyPress(.space) { applyLevel(); return .handled }
                } else {
                    button
                }
            }
        }
        .font(DesignTokens.Fonts.caption)
        .reefwardGlassSurface(.control, in: Capsule())
        .fixedSize().disabled(!canChange)
    }

    private func hostChip(_ host: AgentHost) -> some View {
        let locked = skill.verificationStatus(for: host)?.isWritable == false
        let level = skill.levelsByHost[host]
        let conflict = skill.conflicts.first {
            $0.host == host && $0.reason != .upstreamMissing && $0.reason != .upstreamSourceMismatch
        }
        let status: String = if locked {
            "运行时未证实 — 已锁定只读"
        } else if let conflict {
            conflict.reason == .discoveryRuleConflict ? "个人规则冲突" : "目录冲突"
        } else {
            level?.displayName ?? "未启用"
        }
        let toggleHost = { selectedHost = selectedHost == host ? nil : host }
        return Button {
            toggleHost()
        } label: {
            HStack(spacing: DesignTokens.Space.tight) {
                if locked { Image(systemName: "lock.fill") }
                if conflict != nil { Image(systemName: "exclamationmark.triangle") }
                Text(host.displayName)
                if Set(skill.levelsByHost.values).count > 1, let level {
                    Text(level.displayName)
                } else if level == nil, !locked {
                    Text("未启用")
                }
            }
            .font(DesignTokens.Fonts.captionSmall)
            .foregroundStyle(conflict != nil ? DesignTokens.Status.warning : level == .disabled || locked ? .secondary : .primary)
            .padding(.horizontal, DesignTokens.Space.row).padding(.vertical, DesignTokens.Space.inline)
            .reefwardGlassSurface(.control, in: Capsule())
        }
        .fixedSize().buttonStyle(.plain)
        .focusable(true, interactions: .automatic)
        .focused(focusedExit, equals: .host(skill.id, host))
        .onKeyPress(.return) { toggleHost(); return .handled }
        .onKeyPress(.space) { toggleHost(); return .handled }
        .accessibilityLabel("\(host.displayName) · \(status)")
        .help(locked ? "\(status)。通过真实登录态验证后开放调控。" : "\(host.displayName) · \(status)，点击设置")
        .disabled(!locked && !canChange)
    }
}

private extension ExposureLevel {
    var explanation: String {
        switch self {
        case .direct: "自动调用时可直接使用"
        case .indexed: "需要时搜索技能索引"
        case .manualOnly: "仅在手动点名时调用"
        case .disabled: "移除此宿主的受管入口"
        }
    }
}

struct BatchExposurePanel: View {
    @ObservedObject var model: AppModel
    let skills: [ManagedSkillReadModel]
    @Environment(\.dismiss) private var dismiss
    @State private var defaults: [AgentHost: TargetChoice] = [:]
    @State private var overrides: [SkillIdentity: [AgentHost: TargetChoice]] = [:]
    @State private var showIndividual = false
    @State private var applying = false
    @State private var result: [String]?

    private let hosts = HostProfiles.all.filter(\.verificationStatus.isWritable).map(\.host).sorted()

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            Text("批量设置宿主与档位").font(DesignTokens.Fonts.heading)
            if let result {
                if result.isEmpty {
                    Label("已应用所选变更", systemImage: "checkmark.circle")
                } else {
                    Text("部分变更未完成").font(.headline)
                    ForEach(Array(result.enumerated()), id: \.offset) { _, issue in
                        Text(issue).textSelection(.enabled)
                    }
                }
                Button("返回我的 Skill") { dismiss() }
            } else if let preview = model.pendingBatchExposure {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
                        if preview.rows.isEmpty {
                            Text("当前选择没有需要修改的档位。")
                        }
                        ForEach(Array(preview.rows.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                                Text("\(row.name) · \(row.host.displayName)").font(.headline)
                                Text("\(row.previous?.displayName ?? "未设档") → \(row.level.displayName)")
                                if let path = row.path { Text(path).textSelection(.enabled) }
                                if let issue = row.issue {
                                    Text(issue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
                                } else if let rule = row.installation?.rule {
                                    Text("核对个人规则 · \(rule.file.path)").textSelection(.enabled)
                                }
                                if let withdrawal = row.withdrawal {
                                    ForEach(Array(withdrawal.hosts[row.host, default: []].enumerated()), id: \.offset) { _, item in
                                        switch item {
                                        case .withdraw(let entry): Text("撤回 · \(entry.asFoundPath)")
                                        case .retain(let entry, _): Text("保留 · \(entry.asFoundPath)")
                                        case .absent(let path): Text("已缺失 · \(path)")
                                        case .blocked: EmptyView()
                                        }
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("返回选择") { model.cancelBatchExposure() }.disabled(applying)
                    Spacer()
                    Button("应用 \(preview.eligible.count) 项变更") {
                        applying = true
                        Task {
                            result = await model.confirmBatchExposure(preview)
                            applying = false
                        }
                    }.buttonStyle(.borderedProminent).disabled(applying || preview.eligible.isEmpty)
                }
            } else if applying {
                ProgressView("正在应用已确认的变更…")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
                        Text("为 \(skills.count) 个技能设置默认档位").font(.headline)
                        ForEach(hosts, id: \.self) { host in
                            Picker(host.displayName, selection: Binding(get: {
                                defaults[host, default: .unselected]
                            }, set: { defaults[host] = $0 })) {
                                choices
                            }
                        }
                        DisclosureGroup("改单个技能的档位", isExpanded: $showIndividual) {
                            ForEach(skills) { skill in
                                Text(skill.displayName).font(.headline).help(skill.upstreamSkillCanonicalPath)
                                ForEach(hosts, id: \.self) { host in
                                    Picker(host.displayName, selection: Binding(get: {
                                        overrides[skill.id]?[host]
                                    }, set: { overrides[skill.id, default: [:]][host] = $0 })) {
                                        Text("使用默认值").tag(TargetChoice?.none)
                                        choicesWithOptionalValues
                                    }
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("取消") { dismiss() }
                    Spacer()
                    Button("核对变更") {
                        let selected = Dictionary(uniqueKeysWithValues: skills.map { skill in
                            (skill.id, defaults.merging(overrides[skill.id, default: [:]]) { _, individual in individual })
                        })
                        Task { await model.previewBatchExposure(selected) }
                    }.buttonStyle(.borderedProminent).disabled(model.activeRun != nil)
                }
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(width: 620, height: 500)
        .interactiveDismissDisabled(applying)
        .onAppear { model.cancelBatchExposure() }
    }

    @ViewBuilder
    private var choices: some View {
        Text("不修改").tag(TargetChoice.unselected)
        Text("停用").tag(TargetChoice.disabled)
        ForEach([ExposureLevel.direct, .indexed, .manualOnly], id: \.self) { level in
            Text(level.displayName).tag(TargetChoice.enabled(level))
        }
    }

    @ViewBuilder
    private var choicesWithOptionalValues: some View {
        Text("不修改").tag(Optional(TargetChoice.unselected))
        Text("停用").tag(Optional(TargetChoice.disabled))
        ForEach([ExposureLevel.direct, .indexed, .manualOnly], id: \.self) { level in
            Text(level.displayName).tag(Optional(TargetChoice.enabled(level)))
        }
    }
}
