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
    let preview: TakeoverPreview

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text("接管后将在以下专属目录生成入口，上游仓库保持原样。").font(DesignTokens.Fonts.heading)
            ForEach(AgentHost.allCases, id: \.self) { host in
                if let path = preview.targetProjectionPathsByHost[host], let level = preview.targetLevelsByHost[host] {
                    Text("\(host.displayName) · \(level.displayName) · \(path)")
                }
            }
            ForEach(preview.replacedPersonalInstallations, id: \.asFoundPath) { link in
                if link.isSharedAgentsRoot {
                    let hosts = AgentHost.allCases.filter(link.affectedHosts.contains).map(\.displayName)
                    Text("将移除共享旧链接 \(link.asFoundPath)。\(hosts.joined(separator: "、")) 共读此链接，移除后将失去这个入口。")
                } else {
                    Text("将替换个人旧链接 \(link.asFoundPath)。")
                }
            }
            if let impact = model.takeoverDiscoveryRuleImpact {
                DiscoveryRuleDisclosure(impact: impact)
            }
            HStack {
                Spacer()
                Button("取消") { model.cancelTakeover() }
                Button("确认接管") { Task { await model.confirmTakeover() } }
                    .buttonStyle(.borderedProminent).disabled(model.activeRun != nil)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.cardPadding)
        .background(DesignTokens.Surface.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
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
                levelButtons(selection: uniform ? levels.first : nil, host: nil)
                ForEach(AgentHost.allCases, id: \.self) { host in
                    hostChip(host)
                }
                surface
                Button("解除管理…") { beginExit(.release, skill.id, .release(skill.id)) }
                    .disabled(model.activeRun != nil)
                    .focusable()
                    .focused(focusedExit, equals: .release(skill.id))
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
                let button = Button {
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
                    button.focusable().focused(focusedExit, equals: .disableAll(skill.id))
                } else {
                    button
                }
            }
        }
        .font(DesignTokens.Fonts.caption)
        .background(DesignTokens.Surface.inset, in: Capsule())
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
        return Button {
            selectedHost = selectedHost == host ? nil : host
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
            .background(DesignTokens.Surface.inset, in: Capsule())
        }
        .fixedSize().buttonStyle(.plain)
        .focusable()
        .focused(focusedExit, equals: .host(skill.id, host))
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
