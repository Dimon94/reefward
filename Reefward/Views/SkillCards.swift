import SwiftUI

struct SkillCards<Actions: View>: View {
    @ObservedObject var model: AppModel
    let open: (SkillDirectoryNode, String) -> Void
    let update: (SkillDirectoryEntry, String) -> Void
    let addScanRoot: () -> Void
    var addSource: () -> Void = {}
    var installSource: (SkillIdentity) -> Void = { _ in }
    @ViewBuilder var toolbarActions: () -> Actions

    @State private var batchSelection: Set<SkillIdentity>?
    @State private var showsBatchExposure = false
    @State private var mappingInstallation: SkillInstallation?
    @State private var sourceChoice = SourceChoice.all
    @State private var hostChoice: AgentHost?
    @State private var statusChoice = StatusChoice.all
    @State private var surface: SkillSurfaceSelection?
    @State private var lastSurface: SkillSurfaceSelection?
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
        let total = isFiltering ? data.totalSkillNodeCount : matched.count
        let sources = data.librarySources
        let attributed = data.sources.flatMap(\.skills).filter { $0.managedRecord == nil }
        let managed = data.managedSkills.filter { matched.contains(.skill($0.id)) }
        let groups = Dictionary(grouping: managed, by: { $0.id.sourceKey })
        let batchVisible = managed.filter {
            batchSelection?.contains($0.id) == true && (isFiltering || !model.collapsedSources.contains($0.id.sourceKey))
        }
        let discovered = attributed.filter { matched.contains(.skill($0.id)) }
        let unknown = data.unattributedInstallations.filter { matched.contains(.unattributedInstallation($0.id)) }
        let discoveredGroups = Dictionary(grouping: discovered, by: { $0.id.sourceKey })
        let managedSources = sources.filter { groups[$0.key] != nil }
            .map { (id: "managed/" + $0.key.registryValue, source: $0) }
        let unmanagedSources = sources.filter { groups[$0.key] == nil && discoveredGroups[$0.key] != nil }
            .map { (id: "unmanaged/" + $0.key.registryValue, source: $0) }
        let visiblePaths = Set(sources.filter { groups[$0.key] != nil || discoveredGroups[$0.key] != nil }
            .flatMap { data.checkoutCards(for: $0.key).map(\.id) })
        let eligiblePaths = Set(sources.flatMap { data.checkoutCards(for: $0.key) }
            .filter { $0.state == .updateAvailable }.map(\.id))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Space.section) {
                Image("ReefwardLogoRounded").resizable().frame(width: DesignTokens.Size.toolbarLogo, height: DesignTokens.Size.toolbarLogo).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text("我的 Skill").font(DesignTokens.Fonts.heading)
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
                .reefwardGlassSurface(.control, in: Capsule())
                ReefwardGlassControlGroup(spacing: DesignTokens.Space.row) {
                    toolbarActions()
                }
                .fixedSize()
            }
            .padding(DesignTokens.Space.cardPadding)
            filterBar(sources: sources, matched: managed.count + discovered.count + unknown.count, total: total,
                      canSelectBatch: !managed.isEmpty)
            updateSelectionBar(hidden: model.selectedUpdatePaths.subtracting(visiblePaths).count,
                               available: eligiblePaths.count)
            if let selected = batchSelection {
                HStack {
                    Text("已选 \(batchVisible.count) 个技能")
                    if selected.count > batchVisible.count { Text("本次跳过 \(selected.count - batchVisible.count) 个隐藏项") }
                    Spacer()
                    Button("取消选择") { batchSelection = nil }
                    Button("设置宿主和档位") { showsBatchExposure = true }
                        .buttonStyle(.borderedProminent).disabled(batchVisible.isEmpty || model.activeRun != nil)
                }.padding(.horizontal, DesignTokens.Space.cardPadding).padding(.bottom, DesignTokens.Space.row)
            }
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                        if let report = model.updateBatchResult {
                            UpdateResultsView(model: model, report: report)
                                .id("update-results")
                        }
                        if let error = model.projectionError, model.updateBatchResult?.projectionError != error {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(DesignTokens.Status.error)
                        }
                        if let phase = model.exitPhase {
                            ExitDisclosure(model: model, phase: phase, dismiss: dismissExit)
                        }
                        if data.isEmpty {
                            WelcomePanel(addProjectScanRoot: addScanRoot, addSource: addSource)
                        } else if managed.isEmpty && discovered.isEmpty && unknown.isEmpty && isFiltering {
                            ContentUnavailableView {
                                Label("没有匹配的技能", systemImage: "magnifyingglass")
                            } description: {
                                Text("共 \(total) 个技能，当前筛选全部排除。")
                            } actions: {
                                Button("查看全部技能") { clearFilters() }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        if !managed.isEmpty {
                            Text("已由 Reefward 接管").font(DesignTokens.Fonts.panelTitle)
                            ForEach(managedSources, id: \.id) { card in
                                let source = card.source
                                managedGroup(source.key, title: source.title, skills: groups[source.key, default: []],
                                             discoveredSkills: discoveredGroups[source.key, default: []])
                            }
                        }
                        if !unmanagedSources.isEmpty || !unknown.isEmpty {
                            Text("未接管").font(DesignTokens.Fonts.panelTitle)
                            ForEach(unmanagedSources, id: \.id) { card in
                                let source = card.source
                                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                                    Text(source.title).font(DesignTokens.Fonts.heading)
                                    checkoutControls(source.key)
                                    ForEach(discoveredGroups[source.key, default: []]) { entry in
                                        discoveredRow(entry)
                                    }
                                }
                                .padding(DesignTokens.Space.cardPadding)
                                .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
                            }
                            if !unknown.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(unknown) { item in
                                        unknownRow(item).padding(DesignTokens.Space.cardPadding)
                                        Divider()
                                    }
                                }
                                .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
                            }
                        }
                        ForEach(data.invalidMappings) { mapping in
                            InvalidSourceMappingPanel(mapping: mapping) {
                                _ = await model.deleteSourceMapping(installationCanonicalPath: mapping.installationCanonicalPath)
                            }
                        }
                        if !data.entryInventory.unidentifiedGaps.isEmpty {
                            Label("无身份入口缺口", systemImage: "questionmark.folder").font(DesignTokens.Fonts.heading)
                            ForEach(data.entryInventory.unidentifiedGaps, id: \.locationID) { entry in
                                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                                    Text(entry.scopeTitle).font(DesignTokens.Fonts.heading)
                                    Text(entry.asFoundPath).font(DesignTokens.Fonts.evidence).lineLimit(1).truncationMode(.middle).help(entry.asFoundPath)
                                    ForEach(entry.hostImpacts.sorted { $0.host < $1.host }) { impact in
                                        Text("\(impact.host.displayName) · \(impact.reachDescription)")
                                        ForEach(impact.reachEvidence, id: \.self) {
                                            Text("依据 \($0.location) · \($0.detail)").foregroundStyle(.secondary)
                                        }
                                    }
                                    if let recovery = entry.recovery { Text(recovery) }
                                }
                                .font(DesignTokens.Fonts.caption).textSelection(.enabled)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel("\(entry.scopeTitle) · \(entry.asFoundPath)")
                            }
                        }
                        ForEach(Array(data.issues.enumerated()), id: \.offset) { _, issue in
                            Label("\(issue.path) · \(issue.reason)", systemImage: "exclamationmark.triangle")
                                .font(DesignTokens.Fonts.caption).lineLimit(2).truncationMode(.middle)
                                .help("\(issue.path) · \(issue.reason)").textSelection(.enabled)
                        }
                        LegacyMaintenanceBar(model: model)
                    }
                    .padding(DesignTokens.Space.section)
                }
                .onChange(of: model.updateBatchResult?.items) { _, items in
                    if items != nil { scroll.scrollTo("update-results", anchor: .top) }
                }
            }
        }
        .onKeyPress(.escape) {
            switch model.exitPhase {
            case .review, .attention, .finished:
                dismissExit()
                return .handled
            case .applying, nil:
                return .ignored
            }
        }
        .sheet(isPresented: $showsBatchExposure, onDismiss: { model.cancelBatchExposure() }) {
            BatchExposurePanel(model: model, skills: batchVisible)
        }
        .sheet(item: $surface, onDismiss: { focusedSurface = lastSurface?.resolvedNode(in: data) }) { selection in
            SkillSurfaceSheet(model: model, selection: selection)
        }
    }

    private func filterBar(
        sources: [(key: SkillSourceKey, title: String)], matched: Int, total: Int, canSelectBatch: Bool
    ) -> some View {
        let pathsByTitle = Dictionary(grouping: sources, by: \.title).mapValues { Set($0.map(\.key.displayString)) }
        return HStack(spacing: DesignTokens.Space.block) {
            Picker("来源", selection: $sourceChoice) {
                Text("全部来源").tag(SourceChoice.all)
                ForEach(sources, id: \.key) { source in
                    let paths = pathsByTitle[source.title, default: []]
                    let title = paths.count > 1 ? distinctPathLabel(source.key.displayString, among: paths, minimumComponents: 2) : source.title
                    Text(title).tag(SourceChoice.source(source.key))
                }
                Text("来源不明").tag(SourceChoice.unattributed)
                if case .source(let key) = sourceChoice, !sources.contains(where: { $0.key == key }) {
                    Text("来源已消失 · \((key.displayString as NSString).lastPathComponent)").tag(sourceChoice)
                }
            }
            Picker("宿主", selection: $hostChoice) {
                Text("全部宿主").tag(AgentHost?.none)
                ForEach(AgentHost.allCases.sorted(), id: \.self) { Text($0.displayName).tag(AgentHost?.some($0)) }
            }
            Picker("状态", selection: $statusChoice) {
                ForEach(StatusChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if canSelectBatch && batchSelection == nil {
                Button("批量设档") { batchSelection = [] }
                    .accessibilityLabel("批量设档")
                    .disabled(model.activeRun != nil)
            }
            Spacer()
            if isFiltering {
                Text("匹配 \(matched) / 共 \(total)").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("匹配 \(matched) 个，共 \(total) 个")
                Button("清空筛选", systemImage: "xmark.circle") { clearFilters() }
            }
        }
        .labelsHidden()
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
        let open = { openSurface(node, name, host: hostChoice ?? .codex) }
        return Button("调用面", systemImage: "scope") { open() }
            .buttonStyle(.borderless)
            .font(DesignTokens.Fonts.caption)
            .focusable(true, interactions: .automatic)
            .focused($focusedSurface, equals: node)
            .onKeyPress(.return) { open(); return .handled }
            .onKeyPress(.space) { open(); return .handled }
            .help("只读查看 \(name) 的入口与观测")
            .accessibilityLabel("调用面 \(name)")
    }

    private func openSurface(_ node: SkillDirectoryNode, _ name: String, host: AgentHost) {
        let selection = SkillSurfaceSelection(
            node: node, name: name, host: host, originalPaths: data.unattributedEntryPaths(for: node),
            entryPaths: data.installationEntryPaths(for: node)
        )
        lastSurface = selection
        surface = selection
    }

    private func managedGroup(
        _ key: SkillSourceKey, title: String, skills: [ManagedSkillReadModel], discoveredSkills: [SkillDirectoryEntry]
    ) -> some View {
        let collapsed = model.collapsedSources.contains(key) && !isFiltering
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Button {
                    model.toggleSourceCollapsed(key)
                } label: {
                    Label(title, systemImage: collapsed ? "chevron.right" : "chevron.down")
                }
                .buttonStyle(.plain).font(DesignTokens.Fonts.heading).disabled(isFiltering)
                Text("\(skills.count + discoveredSkills.count) 个技能").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                Spacer()
            }
            checkoutControls(key)
            if !collapsed {
                ForEach(skills.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }) { skill in
                    Divider()
                    if batchSelection != nil {
                        Toggle("选择 \(skill.displayName)", isOn: Binding(get: {
                            batchSelection?.contains(skill.id) == true
                        }, set: { selected in
                            if selected { batchSelection?.insert(skill.id) }
                            else { batchSelection?.remove(skill.id) }
                        }))
                    }
                    ManagedRow(model: model, skill: skill, surface: surfaceButton(.skill(skill.id), skill.displayName),
                               focusedExit: $focusedExit, beginExit: beginExit,
                               openRetained: { retained in
                                   openSurface(.skill(skill.id), skill.displayName,
                                               host: hostChoice.flatMap { retained.contains($0) ? $0 : nil } ?? retained.sorted()[0])
                               }) {
                        open(.skill(skill.id), skill.displayName)
                    }
                    if model.retainedSourcePath(for: skill.id) != nil {
                        Button("安装到宿主…") { installSource(skill.id) }
                            .disabled(model.activeRun != nil)
                    }
                }
                ForEach(discoveredSkills) { entry in
                    Divider()
                    discoveredRow(entry)
                }
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }

    @ViewBuilder
    private func updateSelectionBar(hidden: Int, available: Int) -> some View {
        if model.activeRun == .updatePreparing || model.activeRun == .updateExecuting {
            HStack {
                ProgressView().controlSize(.small)
                Text(model.activeRun == .updatePreparing ? "正在核对检出…" : "正在更新和刷新宿主入口…")
                Spacer()
            }
            .padding(DesignTokens.Space.block)
        } else if !model.selectedUpdatePaths.isEmpty {
            HStack {
                if hidden > 0 {
                    Text("有 \(hidden) 个已选项未显示").foregroundStyle(.secondary)
                }
                Text("核对会获取上游信息。").foregroundStyle(.secondary)
                Spacer()
                Button("清空选择") { model.clearUpdateSelection() }
                    .disabled(model.activeRun != nil)
                Button("核对 \(model.selectedUpdatePaths.count) 项…") {
                    prepareSelectedUpdates()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canStartUpdateRun)
            }
            .padding(DesignTokens.Space.block)
        } else if !model.canStartUpdateRun, model.activeRun == nil {
            Text(model.updateRunDisabledReason).font(DesignTokens.Fonts.caption)
                .padding(DesignTokens.Space.block)
        } else if model.canStartUpdateRun, available > 0 {
            Text("勾选路径一起更新 · \(available) 项可选")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(.secondary)
                .padding(DesignTokens.Space.block)
        }
    }

    private func prepareSelectedUpdates() {
        Task {
            do {
                try await model.prepareSelectedUpdates()
                model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: .mainWindow)
            } catch {
                let retry: @MainActor () -> Void = if (error as? UpdateRunContractError) == .invalidRequest {
                    {
                        Task {
                            if model.canStartCheckRun {
                                await model.checkNow()
                            } else {
                                await model.rescan()
                            }
                        }
                    }
                } else {
                    { prepareSelectedUpdates() }
                }
                model.feedback.presentUpdateError(error, action: .prepareBatch, scope: .mainWindow, retry: retry)
            }
        }
    }

    @ViewBuilder
    private func checkoutControls(_ key: SkillSourceKey) -> some View {
        if let source = data.sourceItem(for: key) {
            ForEach(data.checkoutCards(for: key)) { card in
                let member = source.skills(atCheckoutCanonicalPath: card.id).first
                let eligible = model.canStartUpdateRun && card.state == .updateAvailable && member != nil
                HStack(spacing: DesignTokens.Space.block) {
                    if card.state == .updateAvailable, member != nil {
                        Toggle(isOn: Binding(
                            get: { model.selectedUpdatePaths.contains(card.id) },
                            set: { model.setUpdateSelected($0, checkoutPath: card.id) }
                        )) { Text(card.id) }
                        .toggleStyle(.checkbox)
                        .disabled(!eligible)
                        .accessibilityLabel("选择检出 \(card.id)")
                        .accessibilityIdentifier("update-select:\(card.id)")
                    } else {
                        Text(card.id)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(card.summary).foregroundStyle(DesignTokens.statusColor(for: card.state))
                        if card.state != .updateAvailable {
                            Text(card.state.recoveryDirection).foregroundStyle(.secondary)
                        }
                    }
                    if let member, card.state == .updateAvailable, model.selectedUpdatePaths.isEmpty {
                        Button("更新…") { update(member, card.id) }
                            .disabled(!eligible)
                            .accessibilityLabel("更新检出 \(card.id)")
                            .accessibilityIdentifier("update-one:\(card.id)")
                    }
                }
                .font(DesignTokens.Fonts.caption)
                .controlSize(.small)
            }
        }
    }

    private func discoveredRow(_ entry: SkillDirectoryEntry) -> some View {
        let node = SkillDirectoryNode.skill(entry.id)
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                SkillNameButton(name: entry.displayName, detail: data.description(for: node),
                                badge: data.nameCollisionBadge(for: node)) { open(node, entry.displayName) }
                Spacer()
                Text(data.sourceItem(for: entry.id.sourceKey)?.displayName ?? entry.id.sourceKey.displayString)
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                surfaceButton(node, entry.displayName)
                if model.retainedSourcePath(for: entry.id) != nil {
                    Text(model.isLocalSource(entry.id) ? "本地文件夹 · 已入库" : "已入库，未安装").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                    if model.isLocalSource(entry.id), !entry.installations.isEmpty, data.canRequestTakeover(for: entry.id) {
                        Button("交给 Reefward 接管") { model.requestTakeover(for: entry.id) }
                            .disabled(model.activeRun != nil)
                    }
                    Button("安装到宿主…") { installSource(entry.id) }
                        .disabled(model.activeRun != nil)
                } else if data.canRequestTakeover(for: entry.id) {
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
                                badge: data.nameCollisionBadge(for: node)) { open(node, item.displayName) }
                Spacer()
                Text("来源不明").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                Text("需要有效来源才能检查更新").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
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

private struct LegacyMaintenanceBar: View {
    @ObservedObject var model: AppModel
    @State private var expanded = false

    var body: some View {
        let report = model.legacyResidueReport
        if report.hasResidue {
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
