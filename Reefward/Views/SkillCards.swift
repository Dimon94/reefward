import SwiftUI

struct SkillCards<Actions: View>: View {
    @ObservedObject var model: AppModel
    let open: (SkillDirectoryNode, String) -> Void
    let update: (SkillDirectoryEntry, String) -> Void
    let addScanRoot: () -> Void
    @ViewBuilder var toolbarActions: () -> Actions

    @State private var mappingInstallation: SkillInstallation?
    @State private var sourceChoice = SourceChoice.all
    @State private var hostChoice: AgentHost?
    @State private var statusChoice = StatusChoice.all
    @State private var surface: SkillSurfaceSelection?
    @State private var lastSurface: SkillDirectoryNode?
    @FocusState private var focusedSurface: SkillDirectoryNode?
    @State private var exitOrigin: ExitFocus?
    @FocusState private var focusedExit: ExitFocus?

    private var data: SkillReadModel { model.readModel }
    private var query: String { model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isFiltering: Bool {
        !query.isEmpty || sourceChoice != .all || hostChoice != nil || statusChoice != .all
    }
    private var filter: LibraryFilter {
        LibraryFilter(query: query, source: sourceChoice.filter, host: hostChoice, status: statusChoice.filter)
    }

    var body: some View {
        let matched = Set(data.matches(filter))
        let total = data.matches(LibraryFilter()).count
        let attributed = data.sources.flatMap(\.skills).filter { $0.managedRecord == nil }
        let managed = data.managedSkills.filter { matched.contains(.skill($0.id)) }
        let groups = Dictionary(grouping: managed, by: { $0.id.sourceKey })
        let discovered = attributed.filter { matched.contains(.skill($0.id)) }
        let unknown = data.unattributedInstallations.filter { matched.contains(.unattributedInstallation($0.id)) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.section) {
                Image("ReefwardLogoRounded").resizable().frame(width: DesignTokens.Size.toolbarLogo, height: DesignTokens.Size.toolbarLogo).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text("Reefward").font(DesignTokens.Fonts.heading)
                    Text("已接管 \(data.managedSkills.count) · 未接管 \(attributed.count + data.unattributedInstallations.count)")
                        .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索技能名称或描述…", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                    if !model.searchQuery.isEmpty {
                        Button("清空搜索", systemImage: "xmark.circle.fill") { model.searchQuery = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                .padding(DesignTokens.Space.row)
                .frame(maxWidth: DesignTokens.Size.skillSearchWidth)
                .background(DesignTokens.Surface.inset, in: Capsule())
                toolbarActions().fixedSize()
            }
            .padding(DesignTokens.Space.cardPadding)
            filterBar(matched: managed.count + discovered.count + unknown.count, total: total)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                    if let error = model.projectionError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DesignTokens.Status.error)
                    }
                    if let phase = model.exitPhase {
                        ExitDisclosure(model: model, phase: phase, dismiss: dismissExit)
                    }
                    if data.isEmpty {
                        WelcomePanel(addProjectScanRoot: addScanRoot)
                    } else if managed.isEmpty && discovered.isEmpty && unknown.isEmpty && isFiltering {
                        ContentUnavailableView {
                            Label("没有匹配的技能", systemImage: "magnifyingglass")
                        } actions: {
                            Button("查看全部技能") { clearFilters() }
                        }
                    }
                    if !managed.isEmpty {
                        Text("已由 Reefward 接管").font(DesignTokens.Fonts.panelTitle)
                        ForEach(groups.keys.sorted { $0.displayString < $1.displayString }, id: \.self) { key in
                            managedGroup(key, skills: groups[key, default: []])
                        }
                    }
                    if !discovered.isEmpty || !unknown.isEmpty {
                        Text("在宿主中发现 · 未接管").font(DesignTokens.Fonts.panelTitle)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(discovered) { entry in
                                discoveredRow(entry).padding(DesignTokens.Space.cardPadding)
                                Divider()
                            }
                            ForEach(unknown) { item in
                                unknownRow(item).padding(DesignTokens.Space.cardPadding)
                                Divider()
                            }
                        }
                        .background(DesignTokens.Surface.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
                    }
                    ForEach(data.invalidMappings) { mapping in
                        InvalidSourceMappingPanel(mapping: mapping) {
                            _ = await model.deleteSourceMapping(installationCanonicalPath: mapping.installationCanonicalPath)
                        }
                    }
                    if !data.entryInventory.unidentifiedGaps.isEmpty {
                        Text("无身份入口缺口").font(DesignTokens.Fonts.heading)
                        ForEach(data.entryInventory.unidentifiedGaps, id: \.asFoundPath) { entry in
                            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                                Text(entry.asFoundPath)
                                Text("受影响宿主 \(Set(entry.hostImpacts.map(\.host)).sorted().map(\.displayName).joined(separator: "、"))")
                                if let recovery = entry.recovery { Text(recovery) }
                            }
                            .font(DesignTokens.Fonts.caption).textSelection(.enabled)
                        }
                    }
                    ForEach(Array(data.issues.enumerated()), id: \.offset) { _, issue in
                        Label("\(issue.path) · \(issue.reason)", systemImage: "exclamationmark.triangle")
                            .font(DesignTokens.Fonts.caption).textSelection(.enabled)
                    }
                    LegacyMaintenanceBar(model: model)
                }
                .padding(DesignTokens.Space.section)
            }
        }
        .sheet(item: $surface, onDismiss: { focusedSurface = lastSurface }) { selection in
            SkillSurfaceSheet(model: model, selection: selection)
        }
    }

    private func filterBar(matched: Int, total: Int) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            Picker("来源", selection: $sourceChoice) {
                Text("全部来源").tag(SourceChoice.all)
                ForEach(data.sources) { source in
                    Text(source.displayName).tag(SourceChoice.source(source.id))
                }
                Text("来源不明").tag(SourceChoice.unattributed)
            }
            Picker("宿主", selection: $hostChoice) {
                Text("全部宿主").tag(AgentHost?.none)
                ForEach(AgentHost.allCases.sorted(), id: \.self) { Text($0.displayName).tag(AgentHost?.some($0)) }
            }
            Picker("状态", selection: $statusChoice) {
                ForEach(StatusChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Spacer()
            Text("匹配 \(matched) / 共 \(total)").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                .accessibilityLabel("匹配 \(matched) 个，共 \(total) 个")
            Button("清空筛选") { clearFilters() }.disabled(!isFiltering)
        }
        .fixedSize(horizontal: false, vertical: true)
        .controlSize(.small)
        .padding(.horizontal, DesignTokens.Space.cardPadding)
        .padding(.bottom, DesignTokens.Space.block)
    }

    private func clearFilters() {
        model.searchQuery = ""
        sourceChoice = .all
        hostChoice = nil
        statusChoice = .all
    }

    private func beginExit(_ intent: ExitIntent, for id: SkillIdentity, from origin: ExitFocus) {
        exitOrigin = origin
        Task { await model.previewExit(intent, for: id) }
    }

    private func dismissExit() {
        model.cancelExit()
        focusedExit = exitOrigin
    }

    private func surfaceButton(_ node: SkillDirectoryNode, _ name: String) -> some View {
        Button("调用面") {
            lastSurface = node
            surface = SkillSurfaceSelection(node: node, name: name, host: hostChoice ?? .codex)
        }
        .focusable()
        .focused($focusedSurface, equals: node)
        .accessibilityLabel("调用面 \(name)")
    }

    private func managedGroup(_ key: SkillSourceKey, skills: [ManagedSkillReadModel]) -> some View {
        let source = data.sourceItem(for: key)
        let collapsed = model.collapsedSources.contains(key) && !isFiltering
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Button {
                    model.toggleSourceCollapsed(key)
                } label: {
                    Label(source?.displayName ?? (key.displayString as NSString).lastPathComponent,
                          systemImage: collapsed ? "chevron.right" : "chevron.down")
                }
                .buttonStyle(.plain).font(DesignTokens.Fonts.heading).disabled(isFiltering)
                Text("\(skills.count) 个技能").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                Spacer()
                if let source {
                    VStack(alignment: .trailing, spacing: DesignTokens.Space.inline) {
                        ForEach(data.checkoutCards(for: key)) { card in
                            let member = source.skills(atCheckoutCanonicalPath: card.id).first
                            HStack(spacing: DesignTokens.Space.block) {
                                if source.checkouts.count > 1 {
                                    Text(card.id).truncationMode(.middle).help(card.id)
                                }
                                Text(card.summary).foregroundStyle(DesignTokens.statusColor(for: card.state))
                                Button("更新…") { if let member { update(member, card.id) } }
                                    .disabled(!model.canStartUpdateRun || card.state != .updateAvailable || member == nil)
                                    .help(model.canStartUpdateRun ? card.state.recoveryDirection : model.updateRunDisabledReason)
                            }
                            .font(DesignTokens.Fonts.caption).controlSize(.small)
                        }
                    }
                }
            }
            if !collapsed {
                ForEach(skills.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) { skill in
                    Divider()
                    ManagedRow(model: model, skill: skill, surface: surfaceButton(.skill(skill.id), skill.displayName),
                               focusedExit: $focusedExit, beginExit: beginExit) {
                        open(.skill(skill.id), skill.displayName)
                    }
                }
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .background(DesignTokens.Surface.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }

    private func discoveredRow(_ entry: SkillDirectoryEntry) -> some View {
        let node = SkillDirectoryNode.skill(entry.id)
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                SkillNameButton(name: entry.displayName, detail: data.description(for: node),
                                badge: data.nameCollision(for: entry.id)?.badgeText) { open(node, entry.displayName) }
                Spacer()
                Text(data.sourceItem(for: entry.id.sourceKey)?.displayName ?? entry.id.sourceKey.displayString)
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                surfaceButton(node, entry.displayName)
                if data.canRequestTakeover(for: entry.id) {
                    Button("交给 Reefward 接管") {
                        mappingInstallation = nil
                        model.requestTakeover(for: entry.id)
                    }
                        .disabled(model.activeRun != nil)
                } else {
                    Text("运行时未证实 — 已锁定只读").font(DesignTokens.Fonts.caption)
                }
            }
            if let preview = model.pendingTakeoverPreview, preview.skillIdentity == entry.id {
                TakeoverImpact(model: model, preview: preview)
            }
        }
    }

    private func unknownRow(_ item: UnattributedInstallationItem) -> some View {
        let node = SkillDirectoryNode.unattributedInstallation(item.id)
        let copies = item.installations.filter { $0.projectionType == .copy && $0.sourceMapping == nil }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                SkillNameButton(name: item.displayName, detail: data.description(for: node),
                                badge: data.nameCollision(forUnattributedInstallationID: item.id)?.badgeText) { open(node, item.displayName) }
                Spacer()
                Text("来源不明 · 无法检查更新或接管").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                surfaceButton(node, item.displayName)
                if copies.count == 1, let copy = copies.first {
                    Button("绑定来源…") { beginMapping(copy) }
                } else if !copies.isEmpty {
                    Menu("绑定来源…") {
                        ForEach(copies, id: \.canonicalPath) { copy in
                            Button(copy.asFoundPath) { beginMapping(copy) }
                        }
                    }.fixedSize()
                }
            }
            if let mappingInstallation, copies.contains(mappingInstallation) {
                SourceMappingEditor(model: model, installation: mappingInstallation, displayName: item.displayName) {
                    self.mappingInstallation = nil
                }.id(mappingInstallation.canonicalPath)
            }
        }
    }

    private func beginMapping(_ installation: SkillInstallation) {
        model.cancelTakeover()
        mappingInstallation = installation
    }
}

extension CheckoutCardReadModel {
    var summary: String {
        if isChecking { return "正在检查…" }
        if facts.dirty.isDirty { return "本地有未提交修改 · 暂停更新" }
        if state == .updateAvailable, case .behindOnly(let count) = facts.relativePosition {
            return "可安全更新（\(count) 个新提交）"
        }
        return state.displayName
    }
}

private enum SourceChoice: Hashable {
    case all, unattributed
    case source(SkillSourceKey)

    var filter: LibraryFilter.Source? {
        switch self {
        case .all: nil
        case .unattributed: .unattributed
        case .source(let key): .source(key)
        }
    }
}

private enum StatusChoice: Hashable, CaseIterable {
    case all, sourceOnly, installed, unclaimed, direct, indexed, manualOnly, disabled, residueOrConflict, insufficientEvidence

    var title: String {
        switch self {
        case .all: "全部状态"
        case .sourceOnly: "仅来源"
        case .installed: "已安装"
        case .unclaimed: "未设档"
        case .direct: ExposureLevel.direct.displayName
        case .indexed: ExposureLevel.indexed.displayName
        case .manualOnly: ExposureLevel.manualOnly.displayName
        case .disabled: "已停用"
        case .residueOrConflict: "残留或冲突"
        case .insufficientEvidence: "证据不足"
        }
    }

    var filter: LibraryFilter.Status? {
        switch self {
        case .all: nil
        case .sourceOnly: .sourceOnly
        case .installed: .installed
        case .unclaimed: .unclaimed
        case .direct: .exposure(.direct)
        case .indexed: .exposure(.indexed)
        case .manualOnly: .exposure(.manualOnly)
        case .disabled: .exposure(.disabled)
        case .residueOrConflict: .residueOrConflict
        case .insufficientEvidence: .insufficientEvidence
        }
    }
}

private struct SkillNameButton: View {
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

private struct TakeoverImpact: View {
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

private enum ExitFocus: Hashable {
    case release(SkillIdentity)
    case disableAll(SkillIdentity)
    case host(SkillIdentity, AgentHost)
}

private struct ManagedRow<Surface: View>: View {
    @ObservedObject var model: AppModel
    let skill: ManagedSkillReadModel
    let surface: Surface
    var focusedExit: FocusState<ExitFocus?>.Binding
    let beginExit: (ExitIntent, SkillIdentity, ExitFocus) -> Void
    let open: () -> Void
    @State private var selectedHost: AgentHost?

    private var canChange: Bool { skill.isUpstreamAvailable && model.activeRun == nil }
    private var sourceConflict: HostProjectionConflict? {
        skill.conflicts.first { $0.reason == .upstreamSourceMismatch }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                SkillNameButton(name: skill.displayName, detail: model.readModel.description(for: .skill(skill.id)),
                                badge: model.readModel.nameCollision(for: skill.id)?.badgeText, action: open)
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
                Label("还有旧入口 · \(retainedHosts.sorted().map(\.displayName).joined(separator: "、"))", systemImage: "link")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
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
                Text(sourceConflict?.recoverySuggestion ?? "上游目录未找到 · 保留现有投影")
                    .foregroundStyle(DesignTokens.Status.warning)
                Text(skill.upstreamSkillCanonicalPath).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            }
            ForEach(skill.conflicts.filter { $0.reason != .upstreamMissing && $0.reason != .upstreamSourceMismatch }, id: \.targetPath) { conflict in
                Text("\(conflict.host.displayName) · \(conflict.targetPath)\n\(conflict.recoverySuggestion)")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning).textSelection(.enabled)
            }
            if !skill.isUpstreamAvailable || !skill.conflicts.isEmpty {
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

private struct LegacyMaintenanceBar: View {
    @ObservedObject var model: AppModel
    @State private var expanded = false

    var body: some View {
        let report = model.legacyResidueReport
        if !report.isEmpty {
            Divider()
            HStack {
                Label("发现旧版扩展或配置残留", systemImage: "archivebox")
                Spacer()
                if report.hasRemovablePiArtifacts {
                    Button("卸载旧扩展") { Task { _ = await model.uninstallLegacyPiExtension() } }
                        .disabled(model.activeRun != nil)
                }
                if !report.sharedConfigHints.isEmpty || report.unrecognizedPiExtensionPath != nil {
                    Button(expanded ? "收起步骤" : "手动清理步骤") { expanded.toggle() }
                }
            }.font(DesignTokens.Fonts.caption).controlSize(.small)
            if expanded {
                if let path = report.unrecognizedPiExtensionPath { Text("\(path) · 请先核对扩展归属。") }
                ForEach(report.sharedConfigHints) { hint in
                    Text("\(hint.host.displayName) · \(hint.path)\n\(hint.manualCleanupSteps)")
                }
            }
        }
        if let error = model.legacyResidueError { Text(error).foregroundStyle(DesignTokens.Status.error) }
    }
}
