import SwiftUI

struct SkillSourceList<ResultBanner: View>: View {
    @ObservedObject var model: AppModel
    var titleBarLeadingInset: CGFloat = 0
    var open: (SkillDirectoryNode, String) -> Void = { _, _ in }
    var addSource: () -> Void = {}
    var discoverCatalog: () -> Void = {}
    var openStarterRepository: (StarterRepository) -> Void = { _ in }
    var openSkillIndex: () -> Void = {}
    @ViewBuilder var resultBanner: () -> ResultBanner

    init(
        model: AppModel,
        titleBarLeadingInset: CGFloat = 0,
        open: @escaping (SkillDirectoryNode, String) -> Void = { _, _ in },
        addSource: @escaping () -> Void = {},
        discoverCatalog: @escaping () -> Void = {},
        openStarterRepository: @escaping (StarterRepository) -> Void = { _ in },
        openSkillIndex: @escaping () -> Void = {},
        @ViewBuilder resultBanner: @escaping () -> ResultBanner
    ) {
        self.model = model
        self.titleBarLeadingInset = titleBarLeadingInset
        self.open = open
        self.addSource = addSource
        self.discoverCatalog = discoverCatalog
        self.openStarterRepository = openStarterRepository
        self.openSkillIndex = openSkillIndex
        self.resultBanner = resultBanner
    }

    init(
        model: AppModel,
        titleBarLeadingInset: CGFloat = 0,
        open: @escaping (SkillDirectoryNode, String) -> Void = { _, _ in },
        addSource: @escaping () -> Void = {},
        discoverCatalog: @escaping () -> Void = {},
        openStarterRepository: @escaping (StarterRepository) -> Void = { _ in },
        openSkillIndex: @escaping () -> Void = {}
    ) where ResultBanner == EmptyView {
        self.init(
            model: model,
            titleBarLeadingInset: titleBarLeadingInset,
            open: open,
            addSource: addSource,
            discoverCatalog: discoverCatalog,
            openStarterRepository: openStarterRepository,
            openSkillIndex: openSkillIndex,
            resultBanner: { EmptyView() }
        )
    }
    @State private var query = ""
    @State private var statusChoice: StatusChoice = .all
    @State private var scopeLayer: ScopeLayer = .personal
    @State private var userSelectedScope = false
    @State private var openSources: Set<SkillSourceKey> = []
    @State private var openSkills: Set<SkillIdentity> = []
    @State private var collapsedProjects: Set<String> = []
    @State private var openProjectSkills: Set<String> = []
    @State private var pendingProjectPaths: Set<String> = []
    @State private var projectIssues: [String: String] = [:]
    @State private var pending: ExposureChanges = [:]
    @State private var issues: [SkillIdentity: [String]] = [:]
    @State private var distributed: Set<SkillIdentity> = []
    @State private var asking: SharedEntryQuestion?
    @State private var approvedSources: Set<SkillSourceKey> = []
    @State private var toast: ExposureToast?
    @State private var showsGuide = false
    @State private var installIssue: String?
    @State private var updating: Set<String> = []
    @State private var updateIssues: [SkillSourceKey: String] = [:]
    @State private var surface: SkillSurfaceSelection?
    @State private var lastSurface: SkillSurfaceSelection?
    @State private var lastSurfaceFocus: RowFocusTarget?
    @FocusState private var focusedRow: RowFocusTarget?

    private enum StatusChoice: String, CaseIterable, Identifiable {
        case all
        case updateAvailable

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "全部"
            case .updateAvailable: "可更新"
            }
        }
    }

    private enum ScopeLayer: Hashable {
        case personal
        case project
    }

    private enum RowFocusTarget: Hashable {
        case personal(SkillDirectoryNode)
        case project(String)
    }
    @State private var mappingInstallation: SkillInstallation?
    @State private var showsAttention = false
    @State private var showsLegacySteps = false

    typealias ExposureChanges = [SkillIdentity: [AgentHost: ExposureLevel]]

    private struct SharedEntryQuestion {
        let source: SkillSourceKey
        let changes: ExposureChanges
        let message: String
    }

    private struct ExposureToast: Identifiable {
        let id = UUID()
        let message: String
        let undo: () -> Void
    }

    private var hosts: [AgentHost] { model.cachedInstalledHosts }

    var body: some View {
        let hosts = hosts
        let sources = visibleSources
        let eligibleUpdates = model.eligibleUpdateCheckoutPaths
        let lostManaged = visibleLostManaged
        let projectGroups = visibleProjectGroups
        let unattributed = visibleUnattributed
        let abnormalHosts = abnormalIndexHosts(hosts: hosts)
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.Space.block) {
                scopeSegmentControl
                TextField("搜索技能", text: $query, prompt: Text("搜索 \(model.readModel.totalSkillNodeCount) 个技能"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: 240, minHeight: 28, maxHeight: 28)
                    .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                Picker("状态", selection: $statusChoice) {
                    ForEach(StatusChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("状态筛选")
                if let progress = model.checkRunProgress {
                    ProgressView().controlSize(.small)
                    Text("检查中 \(progress.completed)/\(progress.total)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else {
                    Button {
                        Task { await model.checkNow() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13))
                            .frame(width: 24, height: 28)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.pressFeedback)
                    .foregroundStyle(.secondary)
                    .disabled(!model.canStartCheckRun)
                    .help(model.canStartCheckRun ? "检查更新" : model.checkRunDisabledReason)
                    .accessibilityLabel("检查更新")
                }
                Spacer()
                let updates = model.readModel.allUpdatePaths
                if !updates.isEmpty {
                    Button("全部更新") { update(updates) }
                        .buttonStyle(.prototypePrimary)
                        .disabled(!updating.isEmpty)
                }
                Button("添加", action: addSource)
                    .buttonStyle(.prototypeSecondary)
            }
            .padding(.leading, max(14, titleBarLeadingInset))
            .padding(.trailing, 14)
            .frame(height: 52)
            resultBanner()
            if model.canStartUpdateRun, !eligibleUpdates.isEmpty {
                updateSelectionBar(eligibleUpdates)
                    .padding(.horizontal, 14)
                    .padding(.bottom, DesignTokens.Space.block)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.needsDeveloperTools {
                        developerToolsNotice
                            .padding(.bottom, DesignTokens.Space.block)
                    }
                    if !abnormalHosts.isEmpty {
                        skillIndexNotice(abnormalHosts: abnormalHosts)
                            .padding(.bottom, DesignTokens.Space.block)
                    }
                    if model.showsMagpieTakeoverBanner {
                        magpieTakeoverNotice
                            .padding(.bottom, DesignTokens.Space.block)
                    }
                    if query.isEmpty, statusChoice == .all {
                        let hasPersonalContent = !sources.isEmpty || !lostManaged.isEmpty || !unattributed.isEmpty
                        if activeLayer == .personal {
                            if !hasPersonalContent {
                                welcomeView
                            } else {
                                ForEach(sources, id: \.source.id) { entry in
                                    sourceCardRows(entry.source, skills: entry.skills, hosts: hosts)
                                }
                                if !lostManaged.isEmpty {
                                    lostManagedCardRows(lostManaged)
                                }
                                if !unattributed.isEmpty {
                                    unattributedCardRows(unattributed, hosts: hosts)
                                }
                            }
                        } else {
                            if !model.readModel.projectRecordWarnings.isEmpty {
                                projectRecordWarningsNotice
                                    .padding(.bottom, DesignTokens.Space.block)
                            }
                            if projectGroups.isEmpty {
                                projectEmptyView
                            } else {
                                Text("项目技能，只在各自的项目里用")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .padding(.bottom, DesignTokens.Space.row)
                                ForEach(projectGroups) { group in
                                    projectCard(group, hosts: hosts)
                                }
                            }
                        }
                    } else {
                        let hasPersonal = !sources.isEmpty || !lostManaged.isEmpty || !unattributed.isEmpty
                        let hasProject = !projectGroups.isEmpty
                        if !hasPersonal && !hasProject {
                            HStack(spacing: DesignTokens.Space.block) {
                                Text(statusChoice == .updateAvailable && query.isEmpty
                                     ? "当前没有可更新的技能。"
                                     : "没有找到“\(query)”。")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Button("清除筛选") {
                                    query = ""
                                    statusChoice = .all
                                }
                                .buttonStyle(.prototypeSecondary)
                            }
                            .padding(.top, 4)
                        } else {
                            if hasPersonal {
                                Text("个人技能，所有项目都能用")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.bottom, DesignTokens.Space.row)
                                ForEach(sources, id: \.source.id) { entry in
                                    sourceCardRows(entry.source, skills: entry.skills, hosts: hosts)
                                }
                                if !lostManaged.isEmpty {
                                    lostManagedCardRows(lostManaged)
                                }
                                if !unattributed.isEmpty {
                                    unattributedCardRows(unattributed, hosts: hosts)
                                }
                            }
                            if hasProject {
                                Text("项目技能，只在各自的项目里用")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.top, hasPersonal ? DesignTokens.Space.block : 0)
                                    .padding(.bottom, DesignTokens.Space.row)
                                ForEach(projectGroups) { group in
                                    projectCard(group, hosts: hosts)
                                }
                            }
                        }
                    }
                    if hasAttentionItems {
                        attentionSection
                            .padding(.bottom, DesignTokens.Space.block)
                    }
                }
                .padding(.top, 2)
                .padding(.horizontal, 14)
                .padding(.bottom, 60)
            }
        }
        .background(DesignTokens.Surface.window, ignoresSafeAreaEdges: .all)
        .overlay(alignment: .bottom) { toastView }
        .sheet(isPresented: $showsGuide) {
            ExposureGuide()
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(item: $surface, onDismiss: {
            let target: RowFocusTarget?
            if case .project = lastSurfaceFocus {
                target = lastSurfaceFocus
            } else {
                target = lastSurface?.resolvedNode(in: model.readModel).map { .personal($0) }
            }
            focusedRow = nil
            Task { @MainActor in
                await Task.yield()
                focusedRow = target
            }
        }) { selection in
            SkillSurfaceSheet(model: model, selection: selection)
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
    }

    private var welcomeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("还没有找到技能")
                    .font(.system(size: 20, weight: .bold))
                Text("以后在这一个列表里，决定哪个 AI 能用、什么时候用。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)

            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("搜索 skills.sh 目录").font(.system(size: 13, weight: .semibold))
                        Text("按关键词发现公开 Skill，预览后安全安装").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("搜索目录", action: discoverCatalog)
                        .buttonStyle(.prototypePrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 52)
                .prototypeCardSurface()

                HStack(spacing: 12) {
                    Text("+")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("添加技能").font(.system(size: 13, weight: .semibold))
                        Text("链接或本机文件夹").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("添加", action: addSource)
                        .buttonStyle(.prototypeSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 52)
                .prototypeCardSurface()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("精选入门仓库")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(StarterRepository.defaults) { repo in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(repo.title)
                                    .font(.system(size: 13, weight: .semibold))
                                Text(repo.address)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(repo.summary)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button("预览") { openStarterRepository(repo) }
                            .buttonStyle(.prototypeSecondary)
                            .accessibilityLabel("预览 \(repo.address)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .prototypeCardSurface()
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func abnormalIndexHosts(hosts: [AgentHost]) -> [AgentHost] {
        hosts.filter {
            if case .unavailable = model.readModel.indexHealthByHost[$0]?.state { return true }
            return false
        }
    }

    private func skillIndexNotice(abnormalHosts: [AgentHost]) -> some View {
        let names = abnormalHosts.map(\.displayName).joined(separator: "、")
        return HStack(spacing: DesignTokens.Space.block) {
            Text("\(names) 的技能索引异常，按需搜索可能无法生效。")
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("查看详情", action: openSkillIndex)
                .buttonStyle(.prototypeSecondary)
            Button("修复") {
                let targets = abnormalHosts
                Task {
                    for host in targets { await model.repairIndex(for: host) }
                }
            }
            .buttonStyle(.prototypePrimary)
            .disabled(model.activeRun != nil || !model.registryReady)
            .accessibilityLabel("修复技能索引")
        }
        .padding(DesignTokens.Space.cardPadding)
        .prototypeCardSurface()
    }

    private var developerToolsNotice: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            HStack(spacing: DesignTokens.Space.block) {
                Text(DeveloperTools.requirement)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("安装") {
                    do { try DeveloperTools.requestInstall() } catch {
                        installIssue = "没有打开安装窗口：\(error.localizedDescription)。请在终端运行 xcode-select --install。"
                    }
                }
                .buttonStyle(.prototypePrimary)
                .accessibilityLabel("安装 Apple 命令行工具")
            }
            if let installIssue {
                Text(installIssue).font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .prototypeCardSurface()
    }

    private func updateSelectionBar(_ eligibleUpdates: Set<String>) -> some View {
        let selectedCount = model.selectedUpdatePaths.count
        return ReefwardGlassControlGroup(spacing: DesignTokens.Space.block) {
            Label(
                selectedCount > 0
                    ? "可更新 \(eligibleUpdates.count) 份检出 · 已选 \(selectedCount) 项"
                    : "可更新 \(eligibleUpdates.count) 份检出",
                systemImage: "arrow.down.circle"
            )
            .font(DesignTokens.Fonts.caption)
            .foregroundStyle(DesignTokens.Status.ok)
            Spacer()
            if selectedCount > 0 {
                Button("清除选择") { model.clearUpdateSelection() }
                    .buttonStyle(.bordered)
                Button("审查已选 (\(selectedCount))") { prepareSelectedUpdates() }
                    .buttonStyle(.bordered)
            }
            Button("全选可更新") { model.selectAllEligibleUpdates() }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("update-select-all-eligible")
            Button("全部更新 (\(eligibleUpdates.count))") { prepareAllEligibleUpdates() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("update-prepare-all-eligible")
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardGlassSurface(.control, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }

    private func prepareSelectedUpdates() {
        Task {
            do {
                try await model.prepareSelectedUpdates()
                model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: .mainWindow)
            } catch {
                presentPrepareError(error) { prepareSelectedUpdates() }
            }
        }
    }

    private func prepareAllEligibleUpdates() {
        Task {
            do {
                try await model.prepareAllEligibleUpdates()
                model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: .mainWindow)
            } catch {
                presentPrepareError(error) { prepareAllEligibleUpdates() }
            }
        }
    }

    private func presentPrepareError(_ error: Error, retryAction: @escaping @MainActor () -> Void) {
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
            retryAction
        }
        model.feedback.presentUpdateError(error, action: .prepare, scope: .mainWindow, retry: retry)
    }

    private var activeLayer: ScopeLayer {
        let data = model.readModel
        let hasPersonalContent = !data.personalSources.isEmpty || !data.lostManagedSkills.isEmpty
            || !data.personalUnattributedInstallations.isEmpty
        return !userSelectedScope && !hasPersonalContent && !data.projectSkillGroups.isEmpty ? .project : scopeLayer
    }

    private var visibleSources: [(source: SkillSourceItem, skills: [SkillDirectoryEntry])] {
        let base = statusChoice == .updateAvailable
            ? model.readModel.personalSources.filter { !updatePaths($0.source.id).isEmpty }
            : model.readModel.personalSources
        if query.isEmpty { return base }
        return base.compactMap { entry in
            let sourceMatches = entry.source.displayName.localizedCaseInsensitiveContains(query)
            let skills = sourceMatches ? entry.skills : entry.skills.filter { skill in
                skill.displayName.localizedCaseInsensitiveContains(query)
                    || summary(of: skill).localizedCaseInsensitiveContains(query)
            }
            return skills.isEmpty ? nil : (entry.source, skills)
        }
    }

    private var visibleLostManaged: [ManagedSkillReadModel] {
        guard statusChoice == .all else { return [] }
        if query.isEmpty { return model.readModel.lostManagedSkills }
        return model.readModel.lostManagedSkills.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
        }
    }

    private var visibleUnattributed: [UnattributedInstallationItem] {
        guard statusChoice == .all else { return [] }
        if query.isEmpty { return model.readModel.personalUnattributedInstallations }
        return model.readModel.personalUnattributedInstallations.filter { item in
            let summary = model.readModel.descriptionsByPath[item.canonicalPath] ?? ""
            return item.displayName.localizedCaseInsensitiveContains(query)
                || summary.localizedCaseInsensitiveContains(query)
        }
    }

    private var visibleProjectGroups: [ProjectSkillGroup] {
        guard statusChoice == .all else { return [] }
        if query.isEmpty { return model.readModel.projectSkillGroups }
        return model.readModel.projectSkillGroups.compactMap { group in
            let titleMatches = group.title.localizedCaseInsensitiveContains(query)
            let skills = titleMatches ? group.skills : group.skills.filter { skill in
                skill.displayName.localizedCaseInsensitiveContains(query)
                    || skill.summary.localizedCaseInsensitiveContains(query)
            }
            return skills.isEmpty ? nil : ProjectSkillGroup(
                id: group.id,
                title: group.title,
                rootPath: group.rootPath,
                isAutomatic: group.isAutomatic,
                skills: skills
            )
        }
    }

    private var hasAttentionItems: Bool {
        !model.readModel.invalidMappings.isEmpty
            || !model.readModel.entryInventory.unidentifiedGaps.isEmpty
            || !model.readModel.issues.isEmpty
            || model.legacyResidueReport.hasResidue
            || model.legacyResidueError != nil
    }

    private func summary(of skill: SkillDirectoryEntry) -> String {
        model.readModel.descriptionsByPath[skill.canonicalPath] ?? ""
    }

    private func openSurface(_ node: SkillDirectoryNode, _ name: String, focus: RowFocusTarget? = nil) {
        let selection = SkillSurfaceSelection(
            node: node,
            name: name,
            host: hosts.first ?? .codex,
            originalPaths: model.readModel.unattributedEntryPaths(for: node),
            entryPaths: model.readModel.installationEntryPaths(for: node)
        )
        lastSurface = selection
        lastSurfaceFocus = focus ?? .personal(node)
        focusedRow = nil
        surface = selection
    }

    @ViewBuilder
    private func sourceCardRows(_ source: SkillSourceItem, skills: [SkillDirectoryEntry], hosts: [AgentHost]) -> some View {
        let single = source.skills.count == 1
        let isOpen = openSources.contains(source.id) || (!query.isEmpty && !single)
        let closedIssueSkills = (!isOpen && !single)
            ? source.skills.filter { issues[$0.id] != nil || distributed.contains($0.id) }
            : []
        let hasBody = isOpen || !closedIssueSkills.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            row(
                source.displayName, detail: single ? summary(of: source.skills[0]) : "\(source.skills.count) 个技能",
                source: source.id, skills: source.skills, hosts: hosts, isOpen: isOpen,
                updates: updatePaths(source.id),
                menuSkill: single ? source.skills[0] : nil,
                showAvatar: true
            ) { openSources.formSymmetricDifference([source.id]) }
            .task(id: source.id) { await model.loadAvatarIfNeeded(for: source.id) }
            if let asking, asking.source == source.id { question(asking) }
            let selectablePaths = updatePaths(source.id).sorted()
            if model.canStartUpdateRun, !selectablePaths.isEmpty {
                checkoutSelectionControls(selectablePaths)
            }
            if let note = updateNote(source.id) { issueLine(note) }
            if single { issueLines(source.skills[0]) }
        }
        .cardSegmentSurface(hasBody ? .top : .single)
        .padding(.bottom, hasBody ? 0 : DesignTokens.Space.block)

        if isOpen {
            if single {
                hostRows(source.skills[0], source: source.id, hosts: hosts, indent: 48)
                    .cardSegmentSurface(.middle)
            } else {
                ForEach(skills) { skill in
                    VStack(alignment: .leading, spacing: 0) {
                        PrototypeHairline()
                        row(
                            skill.displayName, detail: summary(of: skill), source: source.id, skills: [skill],
                            hosts: hosts, isOpen: openSkills.contains(skill.id),
                            menuSkill: skill,
                            leadingPadding: 48,
                            minHeight: 46
                        ) { openSkills.formSymmetricDifference([skill.id]) }
                            .contextMenu {
                                Button("查看内容") { open(.skill(skill.id), skill.displayName) }
                                Button("使用位置") { openSurface(.skill(skill.id), skill.displayName) }
                            }
                        issueLines(skill)
                        if openSkills.contains(skill.id) { hostRows(skill, source: source.id, hosts: hosts, indent: 64) }
                    }
                    .cardSegmentSurface(.middle)
                }
            }
            footer(source)
                .cardSegmentSurface(.bottom)
                .padding(.bottom, DesignTokens.Space.block)
        } else if !closedIssueSkills.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(closedIssueSkills) { issueLines($0, named: true) }
            }
            .cardSegmentSurface(.bottom)
            .padding(.bottom, DesignTokens.Space.block)
        }
    }

    private func row(
        _ title: String, detail: String, source: SkillSourceKey, skills: [SkillDirectoryEntry],
        hosts: [AgentHost], isOpen: Bool, updates: Set<String>? = nil,
        menuSkill: SkillDirectoryEntry? = nil, showAvatar: Bool = false,
        leadingPadding: CGFloat = 10, minHeight: CGFloat = 52, toggleOpen: @escaping () -> Void
    ) -> some View {
        let waiting = skills.contains { pending[$0.id] != nil }
        return HStack(spacing: 12) {
            HStack(spacing: 10) {
                if showAvatar {
                    SourceAvatarBadge(title: title, data: model.avatarData(for: source))
                }
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture(perform: toggleOpen)
            if let menuSkill {
                RowMoreMenu(
                    name: menuSkill.displayName,
                    focusTarget: .personal(.skill(menuSkill.id)),
                    focusedRow: $focusedRow,
                    canRemove: model.readModel.managedSkill(for: menuSkill.id) != nil,
                    removeDisabled: model.activeRun != nil,
                    openContent: { open(.skill(menuSkill.id), menuSkill.displayName) },
                    openSurface: { openSurface(.skill(menuSkill.id), menuSkill.displayName) },
                    remove: { remove([menuSkill.id], title: menuSkill.displayName) }
                )
            }
            if let updates, !updates.isEmpty {
                Button("更新") { update(updates) }
                    .buttonStyle(.prototypeSecondary)
                    .disabled(!updating.isEmpty)
                    .accessibilityLabel("更新 \(title)")
            }
            ExposureLevelMenu(
                subject: title, level: level(of: skills, hosts: hosts), isWaiting: waiting,
                directTokens: {
                    let tokens = skills.compactMap { model.startupTokens(for: $0.id) }
                    return tokens.isEmpty ? nil : tokens.reduce(0, +)
                }(),
                choose: { set($0, title: title, source: source, skills: skills, hosts: hosts) },
                openGuide: { showsGuide = true }
            )
            .disabled(hosts.isEmpty)
            HStack(spacing: DesignTokens.Space.inline) {
                ForEach(hosts, id: \.self) { host in
                    HostToggle(subject: title, host: host, isOn: isOn(skills, host: host), isWaiting: waiting) {
                        toggle(host, title: title, source: source, skills: skills)
                    }
                }
            }
            Button(action: toggleOpen) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 22, height: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(isOpen ? "收起" : "展开") \(title)")
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .frame(minHeight: minHeight)
    }

    @ViewBuilder
    private func lostManagedCardRows(_ items: [ManagedSkillReadModel]) -> some View {
        HStack(spacing: 10) {
            SourceAvatarBadge(title: "!", data: nil)
            VStack(alignment: .leading, spacing: 2) {
                Text("来源已失联").font(.system(size: 13, weight: .semibold))
                Text("\(items.count) 个技能").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .cardSegmentSurface(.top)

        let lastID = items.last?.id
        ForEach(items) { skill in
            let isLast = skill.id == lastID
            VStack(alignment: .leading, spacing: 0) {
                PrototypeHairline()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        Text(skill.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text("原件位置不可达，可查看使用位置或移除。")
                            .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RowMoreMenu(
                        name: skill.displayName,
                        focusTarget: .personal(.skill(skill.id)),
                        focusedRow: $focusedRow,
                        canRemove: true,
                        removeDisabled: model.activeRun != nil,
                        openContent: { open(.skill(skill.id), skill.displayName) },
                        openSurface: { openSurface(.skill(skill.id), skill.displayName) },
                        remove: { remove([skill.id], title: skill.displayName) }
                    )
                }
                .padding(.leading, 48)
                .padding(.trailing, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 46)
            }
            .cardSegmentSurface(isLast ? .bottom : .middle)
            .padding(.bottom, isLast ? DesignTokens.Space.block : 0)
        }
    }

    private var scopeSegmentControl: some View {
        HStack(spacing: 2) {
            ForEach([(ScopeLayer.personal, "个人"), (ScopeLayer.project, "项目")], id: \.0) { layer, title in
                let selected = activeLayer == layer
                Button(title) {
                    userSelectedScope = true
                    scopeLayer = layer
                    if layer == .project { statusChoice = .all }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    selected ? DesignTokens.Surface.pop : .clear,
                    in: .rect(cornerRadius: 5)
                )
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("技能范围")
    }

    private var projectRecordWarningsNotice: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            ForEach(model.readModel.projectRecordWarnings, id: \.self) { warning in
                Text(warning)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Space.cardPadding)
        .prototypeCardSurface()
    }

    private var projectEmptyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有找到项目技能")
                .font(.system(size: 15, weight: .semibold))
            Text("用 Claude Code 或 Codex 打开过且包含技能的项目会自动列出；其余项目可在设置页手动添加。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Space.cardPadding)
        .prototypeCardSurface()
    }

    private func projectCard(_ group: ProjectSkillGroup, hosts: [AgentHost]) -> some View {
        ProjectSkillCard(
            group: group,
            hosts: hosts,
            isExpanded: !query.isEmpty || !collapsedProjects.contains(group.id),
            expandedSkills: openProjectSkills,
            pendingPaths: pendingProjectPaths,
            issues: projectIssues,
            focusTarget: { RowFocusTarget.project($0) },
            focusedRow: $focusedRow,
            toggleGroup: {
                if collapsedProjects.contains(group.id) {
                    collapsedProjects.remove(group.id)
                } else {
                    collapsedProjects.insert(group.id)
                }
            },
            toggleSkill: { skillID in
                if openProjectSkills.contains(skillID) {
                    openProjectSkills.remove(skillID)
                } else {
                    openProjectSkills.insert(skillID)
                }
            },
            openSkill: { node, name in open(node, name) },
            openSurface: { node, name, skillID in openSurface(node, name, focus: .project(skillID)) },
            openGuide: { showsGuide = true },
            setExposure: { issueID, items, targetHosts, level in
                let paths = items.map(\.canonicalPath)
                pendingProjectPaths.formUnion(paths)
                projectIssues[issueID] = nil
                Task { @MainActor in
                    let error = await model.setProjectExposure(
                        skillCanonicalPaths: paths,
                        hosts: targetHosts,
                        level: level
                    )
                    pendingProjectPaths.subtract(paths)
                    if let error {
                        projectIssues[issueID] = error
                    }
                }
            }
        )
    }

    @ViewBuilder
    private func unattributedCardRows(_ items: [UnattributedInstallationItem], hosts: [AgentHost]) -> some View {
        HStack(spacing: 10) {
            SourceAvatarBadge(title: "我", data: nil)
            VStack(alignment: .leading, spacing: 2) {
                Text("本机个人技能").font(.system(size: 13, weight: .semibold))
                Text("\(items.count) 个技能").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .cardSegmentSurface(.top)

        let lastID = items.last?.id
        ForEach(items) { item in
            let isLast = item.id == lastID
            VStack(alignment: .leading, spacing: 0) {
                PrototypeHairline()
                unattributedRow(item, hosts: hosts)
            }
            .cardSegmentSurface(isLast ? .bottom : .middle)
            .padding(.bottom, isLast ? DesignTokens.Space.block : 0)
        }
    }

    private func unattributedRow(_ item: UnattributedInstallationItem, hosts: [AgentHost]) -> some View {
        let node = SkillDirectoryNode.unattributedInstallation(item.id)
        let detail = model.readModel.description(for: node) ?? ""
        let copies = item.installations.filter { $0.projectionType == .copy && $0.sourceMapping == nil }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(item.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { open(node, item.displayName) }
                RowMoreMenu(
                    name: item.displayName,
                    focusTarget: .personal(node),
                    focusedRow: $focusedRow,
                    canRemove: false,
                    removeDisabled: true,
                    bindableCopies: copies,
                    openContent: { open(node, item.displayName) },
                    openSurface: { openSurface(node, item.displayName) },
                    bindSource: { mappingInstallation = $0 },
                    remove: {}
                )
                HStack(spacing: DesignTokens.Space.inline) {
                    ForEach(hosts, id: \.self) { host in
                        let present = item.hosts.contains(host)
                        HostLogo(host: host)
                            .grayscale(present ? 0 : 1)
                            .opacity(present ? 1 : 0.3)
                            .frame(width: 30, height: 30)
                            .background(present ? DesignTokens.Surface.pop : .clear, in: .rect(cornerRadius: DesignTokens.Radius.host))
                            .overlay {
                                RoundedRectangle(cornerRadius: DesignTokens.Radius.host)
                                    .strokeBorder(present ? DesignTokens.Surface.hostBorder : .clear, lineWidth: 1)
                            }
                            .accessibilityLabel("\(item.displayName)，\(host.displayName)")
                            .accessibilityValue(present ? "已启用" : "已停用")
                    }
                }
            }
            .padding(.leading, 48)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 46)
            if let mappingInstallation, copies.contains(mappingInstallation) {
                SourceMappingEditor(model: model, installation: mappingInstallation, displayName: item.displayName) {
                    self.mappingInstallation = nil
                }
                .id(mappingInstallation.canonicalPath)
                .padding(.leading, 48)
                .padding(.trailing, 10)
                .padding(.bottom, DesignTokens.Space.row)
            }
        }
    }

    private var attentionSection: some View {
        let data = model.readModel
        let report = model.legacyResidueReport
        return DisclosureGroup("需要处理", isExpanded: $showsAttention) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                ForEach(data.invalidMappings) { mapping in
                    InvalidSourceMappingPanel(mapping: mapping) {
                        _ = await model.deleteSourceMapping(installationCanonicalPath: mapping.installationCanonicalPath)
                    }
                }
                if !data.entryInventory.unidentifiedGaps.isEmpty {
                    Label("无身份入口缺口", systemImage: "questionmark.folder").font(DesignTokens.Fonts.heading)
                }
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
                ForEach(Array(data.issues.enumerated()), id: \.offset) { _, issue in
                    Label("\(issue.path) · \(issue.reason)", systemImage: "exclamationmark.triangle")
                        .font(DesignTokens.Fonts.caption).lineLimit(2).truncationMode(.middle)
                        .help("\(issue.path) · \(issue.reason)").textSelection(.enabled)
                }
                if report.hasResidue {
                    HStack {
                        Label("发现旧版扩展或配置残留", systemImage: "archivebox")
                        Spacer()
                        if report.hasRemovablePiArtifacts {
                            Button("卸载旧扩展") { Task { _ = await model.uninstallLegacyPiExtension() } }
                                .disabled(model.activeRun != nil)
                        }
                        if !report.sharedConfigHints.isEmpty || report.unrecognizedPiExtensionPath != nil {
                            Button(showsLegacySteps ? "收起步骤" : "手动清理步骤") { showsLegacySteps.toggle() }
                        }
                    }
                    .font(DesignTokens.Fonts.caption).controlSize(.small)
                    if showsLegacySteps {
                        if let path = report.unrecognizedPiExtensionPath { Text("\(path) · 请先核对扩展归属。") }
                        ForEach(report.sharedConfigHints) { hint in
                            Text("\(hint.host.displayName) · \(hint.path)\n\(hint.manualCleanupSteps)")
                        }
                    }
                }
                if let error = model.legacyResidueError {
                    Text(error).foregroundStyle(DesignTokens.Status.error)
                }
            }
            .padding(.top, DesignTokens.Space.row)
        }
        .padding(DesignTokens.Space.cardPadding)
        .prototypeCardSurface()
    }

    private func hostRows(_ skill: SkillDirectoryEntry, source: SkillSourceKey, hosts: [AgentHost], indent: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PrototypeHairline()
            VStack(spacing: 0) {
                ForEach(hosts, id: \.self) { host in
                    HStack(spacing: 10) {
                        HostLogo(host: host)
                        Text(host.displayName).font(.system(size: 13))
                        Spacer()
                        ExposureLevelMenu(
                            subject: "\(skill.displayName) · \(host.displayName)", level: level(skill, host: host),
                            isWaiting: pending[skill.id]?[host] != nil,
                            directTokens: model.startupTokens(for: skill.id),
                            choose: {
                                request([skill.id: [host: $0]], source: source,
                                        message: "\(skill.displayName) · \(host.displayName) 已设为\($0.displayName)")
                            },
                            openGuide: { showsGuide = true }
                        )
                    }
                    .frame(minHeight: 36)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 8)
            .padding(.leading, indent)
            .padding(.trailing, 10)
        }
    }

    private func question(_ question: SharedEntryQuestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PrototypeHairline()
            HStack(spacing: DesignTokens.Space.block) {
                Text("其他工具也在用这份文件。Reefward 会保留它，只改你选的 AI。")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("取消") { asking = nil }
                    .buttonStyle(.prototypeSecondary)
                Button("继续") {
                    approvedSources.insert(question.source)
                    asking = nil
                    request(question.changes, source: question.source, message: question.message)
                }
                .buttonStyle(.prototypePrimary)
            }
            .padding(10)
        }
    }

    @ViewBuilder
    private func issueLines(_ skill: SkillDirectoryEntry, named: Bool = false) -> some View {
        if distributed.contains(skill.id), model.readModel.managedSkill(for: skill.id) == nil {
            VStack(alignment: .leading, spacing: 0) {
                PrototypeHairline()
                HStack(spacing: DesignTokens.Space.block) {
                    Text((named ? "\(skill.displayName)：" : "") + "这个技能由 Magpie 分发。点一键接管即可清理旧分发并交由 Reefward 管理。")
                        .font(.system(size: 13))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("一键接管") {
                        Task { await model.startMagpieOneClickTakeover() }
                    }
                    .buttonStyle(.prototypePrimary)
                    .disabled(model.isMagpieTakeoverRunning)
                    .accessibilityLabel("一键接管 \(skill.displayName)")
                }
                .padding(10)
            }
        }
        ForEach(issues[skill.id] ?? [], id: \.self) { issue in
            issueLine(named ? "\(skill.displayName)：\(issue)" : issue)
        }
    }

    private func issueLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12)).foregroundStyle(DesignTokens.Status.warning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 48)
            .padding(.trailing, 10)
            .padding(.bottom, 6)
    }

    private func footer(_ source: SkillSourceItem) -> some View {
        let managed = source.skills.map(\.id).filter { model.readModel.managedSkill(for: $0) != nil }
        return VStack(alignment: .leading, spacing: 0) {
            PrototypeHairline()
            HStack(spacing: 10) {
                Text("\(source.skills.count) 个技能来自 \(source.displayName)")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !managed.isEmpty {
                    Button("移除") { remove(managed, title: source.displayName) }
                        .buttonStyle(.prototypeSecondary)
                        .disabled(model.activeRun != nil)
                        .focusable(true, interactions: .automatic)
                        .onKeyPress(.return) {
                            guard model.activeRun == nil else { return .ignored }
                            remove(managed, title: source.displayName)
                            return .handled
                        }
                        .onKeyPress(.space) {
                            guard model.activeRun == nil else { return .ignored }
                            remove(managed, title: source.displayName)
                            return .handled
                        }
                        .help("Reefward 不再管理这些技能，原件保留。")
                        .accessibilityLabel("移除 \(source.displayName)")
                }
            }
            .padding(.leading, 48)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
        }
    }

    private func checkoutSelectionControls(_ paths: [String]) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            ForEach(paths, id: \.self) { path in
                Toggle(
                    isOn: Binding(
                        get: { model.selectedUpdatePaths.contains(path) },
                        set: { model.setUpdateSelected($0, checkoutPath: path) }
                    )
                ) {
                    Text("勾选更新 · \(URL(fileURLWithPath: path).lastPathComponent)")
                        .font(DesignTokens.Fonts.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
                .help(path)
            }
            Spacer()
        }
        .padding(.horizontal, DesignTokens.Space.cardPadding)
        .padding(.bottom, DesignTokens.Space.row)
    }

    private func updatePaths(_ source: SkillSourceKey) -> Set<String> {
        Set(model.readModel.checkoutCards(for: source).filter { $0.state == .updateAvailable }.map(\.id))
    }

    private func updateNote(_ source: SkillSourceKey) -> String? {
        if let issue = updateIssues[source] { return issue }
        for card in model.readModel.checkoutCards(for: source) {
            switch (card.state, card.facts.relativePosition) {
            case (.dirty, .behindOnly), (.dirty, .diverged), (.diverged, _):
                return "不会更新：\(card.state.displayName)。\(card.state.recoveryDirection)"
            default: continue
            }
        }
        return nil
    }

    private func update(_ paths: Set<String>) {
        let owners = Dictionary(
            model.readModel.sources.flatMap { source in
                model.readModel.checkoutCards(for: source.id).filter { paths.contains($0.id) }.map { ($0.id, source.id) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        for source in owners.values { updateIssues[source] = nil }
        updating = paths
        Task {
            defer { updating = [] }
            do {
                try await model.updateDisclosed(paths)
                for item in model.updateBatchResult?.items ?? [] {
                    guard case .failed(let failure) = item.outcome, let source = owners[item.checkoutPath] else { continue }
                    let reason = failure.changedImpact ? "使用位置已变化" : failure.actualTipSHA != nil
                        ? "远端又有新版本" : failure.blockingState?.displayName ?? failure.displayName
                    updateIssues[source] = "没有更新：\(reason)。\(failure.recoveryDirection)"
                }
            } catch {
                let recovery = (error as? UpdateRunContractError)?.recoveryDirection ?? error.localizedDescription
                for source in owners.values { updateIssues[source] = "没有更新。\(recovery)" }
            }
        }
    }

    private func remove(_ identities: [SkillIdentity], title: String) {
        guard model.activeRun == nil else { return }
        toast = nil
        for identity in identities { issues[identity] = nil }
        Task {
            let result = await model.release(identities)
            issues.merge(result.issues) { $1 }
            guard !result.released.isEmpty else { return }
            toast = ExposureToast(message: "已移除 \(title)") {
                Task { issues.merge(await model.restore(result.released)) { $1 } }
            }
        }
    }

    @ViewBuilder
    private var magpieTakeoverNotice: some View {
        if model.magpieTakeoverJournal?.status == .interrupted, let journal = model.magpieTakeoverJournal {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: DesignTokens.Space.block) {
                    Text("上次 Magpie 接管中途退出，以下技能尚未完成：")
                        .font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("撤销") {
                        Task { await model.undoMagpieOneClickTakeover() }
                    }
                    .buttonStyle(.prototypeSecondary)
                    .disabled(model.isMagpieTakeoverRunning)
                    Button("继续接管") {
                        Task { await model.resumeMagpieOneClickTakeover() }
                    }
                    .buttonStyle(.prototypePrimary)
                    .disabled(model.isMagpieTakeoverRunning)
                }
                ForEach(journal.incompleteSkills) { skill in
                    Text("• \(skill.skillName)：\(skill.phase.displayLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .prototypeCardSurface()
        } else {
            HStack(spacing: DesignTokens.Space.block) {
                Text(
                    model.isMagpieTakeoverRunning
                        ? "正在接管 \(model.magpieTakeoverCompletedCount) / \(model.magpieTakeoverTotalCount)"
                        : "\(model.magpieTakeoverInventory.actionableCount) 个技能还由 Magpie 管理。接管后旧的会清理掉，并留备份。"
                )
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if !model.isMagpieTakeoverRunning {
                    Button("以后再说") { model.dismissMagpieTakeoverBanner() }
                        .buttonStyle(.prototypeSecondary)
                }
                Button(model.isMagpieTakeoverRunning ? "正在接管…" : "一键接管") {
                    Task { await model.startMagpieOneClickTakeover() }
                }
                .buttonStyle(.prototypePrimary)
                .disabled(model.isMagpieTakeoverRunning)
                .accessibilityLabel("接管 Magpie 的技能")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .prototypeCardSurface()
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let message = model.magpieTakeoverToast {
            HStack(spacing: 14) {
                Text(message)
                    .font(.system(size: 13))
                if model.magpieTakeoverJournal?.canUndo == true, !message.hasPrefix("已撤销") {
                    Button {
                        model.clearMagpieTakeoverToast()
                        Task { await model.undoMagpieOneClickTakeover() }
                    } label: {
                        Text("撤销")
                            .font(.system(size: 13, weight: .bold))
                            .underline()
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(DesignTokens.Surface.onSolid)
            .padding(.horizontal, DesignTokens.Space.toastHorizontal)
            .padding(.vertical, DesignTokens.Space.toastVertical)
            .background(DesignTokens.Surface.solid, in: .rect(cornerRadius: DesignTokens.Radius.card))
            .shadow(color: DesignTokens.Surface.toastShadow, radius: 12, y: 4)
            .padding(.bottom, DesignTokens.Space.toastMargin)
        } else if let toast {
            HStack(spacing: 14) {
                Text(toast.message)
                    .font(.system(size: 13))
                Button {
                    self.toast = nil
                    toast.undo()
                } label: {
                    Text("撤销")
                        .font(.system(size: 13, weight: .bold))
                        .underline()
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(DesignTokens.Surface.onSolid)
            .padding(.horizontal, DesignTokens.Space.toastHorizontal)
            .padding(.vertical, DesignTokens.Space.toastVertical)
            .background(DesignTokens.Surface.solid, in: .rect(cornerRadius: DesignTokens.Radius.card))
            .shadow(color: DesignTokens.Surface.toastShadow, radius: 12, y: 4)
            .padding(.bottom, DesignTokens.Space.toastMargin)
            .task(id: toast.id) {
                guard (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                self.toast = nil
            }
        }
    }

    private func level(_ skill: SkillDirectoryEntry, host: AgentHost) -> ExposureLevel {
        if let managed = model.readModel.managedSkill(for: skill.id) { return managed.levelsByHost[host] ?? .disabled }
        return skill.hosts.contains(host) ? .direct : .disabled
    }

    private func level(of skills: [SkillDirectoryEntry], hosts: [AgentHost]) -> ExposureLevel? {
        let enabled = Set(skills.flatMap { skill in hosts.map { level(skill, host: $0) } }).subtracting([.disabled])
        return enabled.isEmpty ? .disabled : enabled.count == 1 ? enabled.first : nil
    }

    private func isOn(_ skills: [SkillDirectoryEntry], host: AgentHost) -> Bool? {
        let states = Set(skills.map { level($0, host: host) != .disabled })
        return states.count == 1 ? states.first : nil
    }

    private func set(
        _ target: ExposureLevel, title: String, source: SkillSourceKey,
        skills: [SkillDirectoryEntry], hosts: [AgentHost]
    ) {
        var changes: ExposureChanges = [:]
        for skill in skills {
            let allOff = hosts.allSatisfy { level(skill, host: $0) == .disabled }
            for host in hosts where allOff || level(skill, host: host) != .disabled {
                changes[skill.id, default: [:]][host] = target
            }
        }
        request(changes, source: source, message: "\(title) 已设为\(target.displayName)")
    }

    private func toggle(_ host: AgentHost, title: String, source: SkillSourceKey, skills: [SkillDirectoryEntry]) {
        let enabling = isOn(skills, host: host) != true
        var changes: ExposureChanges = [:]
        for skill in skills where (level(skill, host: host) == .disabled) == enabling {
            changes[skill.id] = [host: enabling ? model.readModel.restoredLevel(for: skill.id, host: host) : .disabled]
        }
        request(changes, source: source, message: "\(title) · \(host.displayName) 已\(enabling ? "启用" : "停用")")
    }

    private func request(_ requested: ExposureChanges, source: SkillSourceKey, message: String?) {
        var changes: ExposureChanges = [:]
        var previous: ExposureChanges = [:]
        for (identity, targets) in requested {
            guard let skill = model.readModel.skillEntry(for: identity) else { continue }
            for (host, target) in targets where level(skill, host: host) != target {
                changes[identity, default: [:]][host] = target
                previous[identity, default: [:]][host] = level(skill, host: host)
            }
        }
        guard !changes.isEmpty else { return }
        let delta = changes.reduce(0) { sum, entry in
            let t = model.startupTokens(for: entry.key) ?? 0
            return sum + entry.value.reduce(0) { $0 + ((previous[entry.key]?[$1.key] == .direct ? t : 0) - ($1.value == .direct ? t : 0)) }
        }
        asking = nil
        toast = nil
        for identity in changes.keys { issues[identity] = nil }
        distributed.subtract(changes.keys)
        pending.merge(changes) { $1 }
        Task {
            let outcome = await model.changeExposure(changes, sharedEntryApproved: approvedSources.contains(source))
            for identity in changes.keys { pending[identity] = nil }
            switch outcome {
            case .needsSharedEntryApproval:
                asking = SharedEntryQuestion(source: source, changes: changes, message: message ?? "已撤销")
            case .finished(let found, let blocked):
                issues.merge(found) { $1 }
                distributed.formUnion(blocked)
                let undo = previous.filter { found[$0.key] == nil && !blocked.contains($0.key) }
                if let message, !undo.isEmpty {
                    let text = delta == 0 ? message : message + (delta > 0 ? " · 每次启动少加载约 \(delta) token" : " · 每次启动多加载约 \(-delta) token")
                    toast = ExposureToast(message: text) { request(undo, source: source, message: nil) }
                }
            }
        }
    }
}

private struct SourceAvatarBadge: View {
    let title: String
    let data: Data?

    private var initial: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    var body: some View {
        if let data, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
                .accessibilityLabel("\(title) 头像")
        } else {
            Text(initial)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                .accessibilityLabel("\(title) 首字母 \(initial)")
        }
    }
}

struct RowMoreMenu<Target: Hashable>: View {
    let name: String
    let focusTarget: Target
    var focusedRow: FocusState<Target?>.Binding
    let canRemove: Bool
    let removeDisabled: Bool
    var bindableCopies: [SkillInstallation] = []
    let openContent: () -> Void
    let openSurface: () -> Void
    var bindSource: (SkillInstallation) -> Void = { _ in }
    let remove: () -> Void
    @State private var isOpen = false
    @State private var isHovered = false
    @State private var showsKeyboardFocus = false

    private var isVisible: Bool {
        isHovered || isOpen || focusedRow.wrappedValue == focusTarget
    }

    var body: some View {
        Button {
            showsKeyboardFocus = false
            isOpen = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12))
                .frame(width: 24, height: 26)
                .background(isHovered ? DesignTokens.Surface.inset : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
                .opacity(isVisible ? 1 : 0)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { isHovered = $0 }
        .focusable(true, interactions: .automatic)
        .focused(focusedRow, equals: focusTarget)
        .onKeyPress(.return) {
            showsKeyboardFocus = true
            isOpen = true
            return .handled
        }
        .onKeyPress(.space) {
            showsKeyboardFocus = true
            isOpen = true
            return .handled
        }
        .help("更多操作")
        .accessibilityLabel("更多操作 \(name)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                Button("查看内容") {
                    isOpen = false
                    openContent()
                }
                .buttonStyle(.plain)
                .padding(DesignTokens.Space.row)
                Button("使用位置") {
                    isOpen = false
                    openSurface()
                }
                .buttonStyle(.plain)
                .padding(DesignTokens.Space.row)
                .accessibilityLabel("调用面 \(name)")
                if bindableCopies.count == 1, let copy = bindableCopies.first {
                    Button("绑定来源…") {
                        isOpen = false
                        bindSource(copy)
                    }
                    .buttonStyle(.plain)
                    .padding(DesignTokens.Space.row)
                } else if !bindableCopies.isEmpty {
                    ForEach(bindableCopies, id: \.canonicalPath) { copy in
                        Button("绑定来源 · \(copy.asFoundPath)") {
                            isOpen = false
                            bindSource(copy)
                        }
                        .buttonStyle(.plain)
                        .padding(DesignTokens.Space.row)
                    }
                }
                if canRemove {
                    Divider()
                    Button("移除") {
                        guard !removeDisabled else { return }
                        isOpen = false
                        remove()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(DesignTokens.Status.warning)
                    .disabled(removeDisabled)
                    .padding(DesignTokens.Space.row)
                    .popoverItemFocus(showsKeyboardFocus: $showsKeyboardFocus)
                    .onKeyPress(.return) {
                        guard !removeDisabled else { return .ignored }
                        isOpen = false
                        remove()
                        return .handled
                    }
                    .onKeyPress(.space) {
                        guard !removeDisabled else { return .ignored }
                        isOpen = false
                        remove()
                        return .handled
                    }
                    .accessibilityLabel("移除 \(name)")
                }
            }
            .padding(DesignTokens.Space.inline)
        }
    }
}
