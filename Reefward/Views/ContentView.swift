import SwiftUI
import UniformTypeIdentifiers

enum MainWindowPanel {
    case publicGit, localFolder, scanRoots, skillIndex, activity, guide, loadReport
}

extension FocusedValues {
    @Entry var showMainWindowPanel: ((MainWindowPanel) -> Void)?
}

struct MainWindowCommands: Commands {
    @ObservedObject var model: AppModel
    @FocusedValue(\.showMainWindowPanel) private var show

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("从公开 Git 仓库添加…") { show?(.publicGit) }.disabled(show == nil)
            Button("从本地文件夹添加…") { show?(.localFolder) }.disabled(show == nil)
        }
        CommandMenu("技能") {
            Button("检查更新") { Task { await model.checkNow() } }.disabled(!model.canStartCheckRun)
            Divider()
            Button("扫描范围…") { show?(.scanRoots) }.disabled(show == nil)
            Button("技能索引…") { show?(.skillIndex) }.disabled(show == nil)
        }
        CommandGroup(replacing: .help) {
            Button("四种用法") { show?(.guide) }.disabled(show == nil)
            Button("少加载了多少") { show?(.loadReport) }.disabled(show == nil)
            Button("操作记录…") { show?(.activity) }.disabled(show == nil)
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var reader: SkillReaderSelection?
    @State private var showsProjectScanRoots = false
    @State private var showsSkillIndex = false
    @State private var showsRecentActivity = false
    @State private var showsGuide = false
    @State private var showsLoadReport = false
    @State private var sourceSheet: SourceSheet?
    @State private var titleBarLeadingInset: CGFloat = 0

    private enum SourceSheet: Identifiable, Hashable {
        case publicGit
        case localFolder
        case retained(SkillIdentity)

        var id: Self { self }
    }

    var body: some View {
        Group {
            if let recovery = model.registryRecovery {
                RegistryRecoveryView(recovery: recovery, quit: { model.requestQuit() }) {
                    await model.resetRegistry(confirmed: true)
                }
            } else if model.registryReady {
                skillBrowser
            } else {
                ProgressView("正在载入 App Registry…")
            }
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(DesignTokens.Brand.themeBackground, ignoresSafeAreaEdges: .all)
        .background(UnifiedTitleBarAccessor(leadingInset: $titleBarLeadingInset))
        .ignoresSafeArea(.container, edges: .top)
        .task {
            if !model.registryReady && model.registryRecovery == nil {
                await model.start()
            }
            await model.refreshDeveloperTools()
            await model.checkIfDue()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard model.needsDeveloperTools else { return }
            Task {
                await model.refreshDeveloperTools()
                await model.checkIfDue()
            }
        }
        .sheet(isPresented: $showsProjectScanRoots) {
            SettingsView(model: model, showsCloseButton: true)
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(isPresented: $showsGuide) {
            ExposureGuide()
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(isPresented: $showsSkillIndex) {
            SkillIndexSheet(model: model)
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(isPresented: $showsLoadReport) {
            LoadReportSheet(report: model.loadReport)
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(item: $sourceSheet, onDismiss: { model.cancelPreview() }) { selection in
            Group {
                switch selection {
                case .publicGit: PublicSourcePanel(model: model)
                case .localFolder: PublicSourcePanel(model: model, selectsLocalFolder: true)
                case .retained(let identity): PublicSourcePanel(model: model, retainedIdentity: identity)
                }
            }
            .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(isPresented: $showsRecentActivity) {
            RecentActivitySheet(
                history: model.auditHistory,
                clear: { await model.clearAuditHistory(confirmed: true) },
                openSkill: { sourceKey, repositoryRelativePath in
                    guard let identity = model.skillIdentity(
                        matchingSnapshotSourceKey: sourceKey,
                        repositoryRelativePath: repositoryRelativePath
                    ) else { return false }
                    showsRecentActivity = false
                    reader = SkillReaderSelection(node: .skill(identity), name: model.readModel.skillEntry(for: identity)?.displayName ?? identity.repositoryRelativePath)
                    return true
                }
            )
            .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .sheet(item: Binding(
            get: { model.pendingUpdateBatch },
            set: { batch in
                if batch == nil, let id = model.pendingUpdateBatch?.id {
                    Task { await model.cancelUpdate(id) }
                }
            }
        )) { batch in
            PreparedUpdateSheet(model: model, batch: batch)
                .reefwardGlassSurface(.modal, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
        .focusedSceneValue(\.showMainWindowPanel, panelAction)
    }

    private var panelAction: ((MainWindowPanel) -> Void)? {
        guard model.registryReady, reader == nil else { return nil }
        return { show($0) }
    }

    private var skillBrowser: some View {
        ZStack {
            SkillSourceList(
                model: model,
                titleBarLeadingInset: titleBarLeadingInset,
                open: { reader = SkillReaderSelection(node: $0, name: $1) },
                addSource: { sourceSheet = .publicGit },
                openSkillIndex: { showsSkillIndex = true },
                resultBanner: {
                    VStack(spacing: 0) {
                        if let report = model.loadReport, report.hasData {
                            LoadReportRow(report: report) { showsLoadReport = true }
                        }
                        ResultAreaView(model: model)
                    }
                }
            )
            .disabled(reader != nil)
            .accessibilityHidden(reader != nil)
            if let reader {
                Color.black.opacity(0.22).ignoresSafeArea()
                SkillFileReader(model: model, selection: reader, close: { self.reader = nil }, update: requestUpdate)
                    .id(reader.node)
                    .padding(DesignTokens.Space.section)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ActionFeedbackToastView(feedback: model.feedback)
        }
    }

    private func show(_ panel: MainWindowPanel) {
        switch panel {
        case .publicGit: sourceSheet = .publicGit
        case .localFolder: sourceSheet = .localFolder
        case .scanRoots: showsProjectScanRoots = true
        case .skillIndex: showsSkillIndex = true
        case .activity: showsRecentActivity = true
        case .guide: showsGuide = true
        case .loadReport: showsLoadReport = true
        }
    }

    private func requestUpdate(_ skill: SkillDirectoryEntry, _ path: String) {
        let fromReader = reader != nil
        let scope: ActionFeedbackScope = fromReader ? .skillReader : .mainWindow
        do {
            try model.validatePrepareUpdate(skillIdentity: skill.id, checkoutPath: path)
            model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: scope)
            reader = nil
        } catch {
            model.presentUpdateError(error, action: .prepare, scope: scope) {
                requestUpdate(skill, path)
            }
            return
        }
        Task {
            do {
                try await model.prepareUpdate(skillIdentity: skill.id, checkoutPath: path)
                model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: .mainWindow)
            } catch {
                model.presentUpdateError(error, action: .prepare, scope: .mainWindow) {
                    requestUpdate(skill, path)
                }
            }
        }
    }
}

private struct SkillIndexSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("技能索引").font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .skillIndexSheet)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    ForEach([AgentHost.codex, .claude, .pi, .antigravity], id: \.self) { host in
                        if let health = model.readModel.indexHealthByHost[host] {
                            if host != .codex { Divider() }
                            hostRow(host, health: health)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 630, height: 495)
        .task { await model.refreshIndexHealth() }
        .onDisappear { model.feedback.dismissAll(in: .skillIndexSheet) }
    }

    @ViewBuilder
    private func hostRow(_ host: AgentHost, health: SkillIndexHealth) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            HStack {
                Text(host.displayName).font(DesignTokens.Fonts.heading)
                Spacer()
                if case .locked = health.state {
                    EmptyView()
                } else {
                    Text("已选 " + modeName(health.requestedMode)).foregroundStyle(.secondary)
                }
            }
            if case .locked(let reason) = health.state {
                Label(reason, systemImage: "lock").foregroundStyle(.secondary)
            } else {
                let actual = health.actualMode.map(modeName) ?? (health.state == .notGenerated ? "未生成索引" : "未知")
                let count = health.indexedCount.map { "\($0) 条" } ?? "未知"
                Text("实际：\(actual) · 收录 \(count) · CLI \(cliStatus(health.cliStatus))")
                Text("发现预算估算　L1 \(tokens(health.l1EstimatedTokens)) · L2 \(tokens(health.l2EstimatedTokens))")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                if case .unavailable(let issue) = health.state {
                    let prefix = health.requestedMode == .catalog ? "静态索引未就绪。" : "CLI 索引不可用。"
                    Label(prefix + issue.localizedDescription + issue.recoverySuggestion, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.Status.warning)
                }
                if let error = model.indexActionErrors[host] {
                    Text(error).foregroundStyle(DesignTokens.Status.error)
                }
                HStack {
                    if health.state == .ready, health.actualMode == .catalog, (health.indexedCount ?? 0) > 50 {
                        Text("已超过 50 条，建议使用 CLI Top-5。")
                    }
                    if case .unavailable = health.state {
                        Button(health.requestedMode == .catalog ? "重试静态索引" : "修复索引") {
                            Task { await model.repairIndex(for: host) }
                        }
                    }
                    Button(health.requestedMode == .catalog ? "使用 CLI Top-5" : "切回静态") {
                        Task { await model.setIndexMode(health.requestedMode == .catalog ? .cliTop5 : .catalog, for: host) }
                    }
                }
                .disabled(model.activeRun != nil || !model.registryReady)
            }
            if host == .antigravity {
                AntigravityRequestObserverView(
                    model: model,
                    title: "宿主请求观测",
                    emptyText: "尚无宿主观测",
                    loadingText: "正在读取所选请求…",
                    showsTimestamp: true,
                    pathDisplay: .full
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func modeName(_ mode: SkillIndexMode) -> String {
        mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
    }

    private func tokens(_ count: Int?) -> String {
        count.map { "\($0) token" } ?? "未知"
    }

    private func cliStatus(_ status: SkillIndexHealth.CLIStatus?) -> String {
        switch status {
        case .available: "可执行"
        case .unavailable: "不可用"
        case .notNeeded: "无需使用"
        case .notGenerated: "未生成"
        case nil: "未知"
        }
    }
}

// 信息/警示分级、可关闭；同一动作不出现第二处反馈样式。

private struct UnifiedTitleBarAccessor: NSViewRepresentable {
    @Binding var leadingInset: CGFloat

    final class TrackingView: NSView {
        weak var configuredWindow: NSWindow?
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, configuredWindow !== window else { return }
            configuredWindow = window
            let callback = onWindow
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                callback?(window)
            }
        }
    }

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onWindow = { window in
            configure(window)
        }
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {}

    private func configure(_ window: NSWindow) {
        guard window.styleMask.contains(.titled) else {
            if leadingInset != 0 {
                leadingInset = 0
            }
            return
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        window.isMovableByWindowBackground = true
        if window.toolbar == nil {
            let toolbar = NSToolbar(identifier: NSToolbar.Identifier("reefward.unified.titlebar"))
            toolbar.showsBaselineSeparator = false
            window.toolbar = toolbar
        }
        if window.toolbarStyle != .unified {
            window.toolbarStyle = .unified
        }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .filter { !$0.isHidden }
        let maxRight = buttons.compactMap { button -> CGFloat? in
            guard let superview = button.superview else { return nil }
            return superview.convert(button.frame, to: nil).maxX
        }.max() ?? 0
        let computed = maxRight > 0 ? ceil(maxRight) + 14 : 78
        if abs(leadingInset - computed) > 0.5 {
            leadingInset = computed
        }
    }
}

private struct ResultAreaView: View {
    @ObservedObject var model: AppModel

    private var hasBanner: Bool {
        model.registryResetBackupPath != nil || model.checkRunProgress != nil
            || model.checkRunSummary != nil || model.projectScanRootError != nil
            || model.sourceMappingError != nil
            || !model.feedback.banners(in: .mainWindow).isEmpty
    }

    var body: some View {
        if hasBanner {
            VStack(spacing: DesignTokens.Space.row) {
                banners
            }
            .padding(.horizontal, DesignTokens.Space.cardPadding)
            .padding(.vertical, DesignTokens.Space.block)
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    @ViewBuilder
    private var banners: some View {
            if let backupPath = model.registryResetBackupPath {
                ResultBanner(
                    level: .success,
                    icon: "checkmark.circle",
                    text: "Registry 已重置为空。原文件备份在：\(backupPath)",
                    onDismiss: { model.dismissRegistryResetBackupPath() }
                )
            }
            if let progress = model.checkRunProgress {
                ResultBanner(
                    level: .running,
                    icon: "arrow.triangle.2.circlepath",
                    text: "检查中 \(progress.completed)/\(progress.total)",
                    onDismiss: nil
                )
            } else if let summary = model.checkRunSummary {
                ResultBanner(
                    level: summary.outcome == .complete ? .success
                        : summary.outcome == .partial ? .warning : .failure,
                    icon: summary.outcome == .complete ? "checkmark.circle"
                        : summary.outcome == .partial ? "exclamationmark.triangle" : "xmark.circle",
                    text: "检查\(summary.outcome.displayName)：成功 \(summary.succeeded) · 失败 \(summary.failed) · 不适用 \(summary.skipped)",
                    onDismiss: { model.dismissCheckRunSummary() }
                )
            }
            if let error = model.projectScanRootError {
                ResultBanner(
                    level: .warning,
                    icon: "exclamationmark.triangle",
                    text: "无法保存 App Registry：\(error.reason)",
                    onDismiss: { model.clearProjectScanRootError() }
                )
            }
            if let error = model.sourceMappingError {
                ResultBanner(
                    level: .warning,
                    icon: "exclamationmark.triangle",
                    text: "无法保存来源映射：\(error.reason)",
                    onDismiss: { model.clearSourceMappingError() }
                )
            }
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .mainWindow)
    }


}


// MARK: - Project Scan Root 管理

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var showsCloseButton = false
    @State private var showsImporter = false

    var body: some View {
        ProjectScanRootManagementView(
            model: model,
            feedback: model.feedback,
            roots: model.readModel.projectScanRoots,
            showsCloseButton: showsCloseButton,
            add: { showsImporter = true },
            remove: { canonicalPath in
                await model.removeProjectScanRoot(canonicalPath: canonicalPath)
            }
        )
        .fileImporter(
            isPresented: $showsImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                model.feedback.dismiss(dedupeKey: ActionFeedbackImportContext.projectScanRoot.dedupeKey, in: .projectScanRootsSheet)
                guard let url = urls.first else { return }
                let hasSecurityScopedAccess = url.startAccessingSecurityScopedResource()
                Task {
                    defer {
                        if hasSecurityScopedAccess { url.stopAccessingSecurityScopedResource() }
                    }
                    await model.addProjectScanRoot(url)
                }
            case .failure(let error):
                model.feedback.presentFileImportError(
                    error,
                    context: .projectScanRoot,
                    scope: .projectScanRootsSheet,
                    retry: { showsImporter = true }
                )
            }
        }
        .fileDialogMessage("选择一个项目文件夹。Reefward 会只读列出其中的技能。")
        .fileDialogConfirmationLabel("添加项目文件夹")
    }
}

private struct ProjectScanRootManagementView: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var model: AppModel
    @ObservedObject var feedback: ActionFeedbackCoordinator
    let roots: [ProjectScanRoot]
    let showsCloseButton: Bool
    let add: () -> Void
    let remove: (String) async -> Void

    private var magpieSubtitle: String {
        if model.isMagpieTakeoverRunning {
            return "\(model.magpieTakeoverCompletedCount) / \(model.magpieTakeoverTotalCount)"
        }
        if let journal = model.magpieTakeoverJournal {
            switch journal.status {
            case .interrupted:
                let details = journal.incompleteSkills
                    .map { "\($0.skillName)（\($0.phase.displayLabel)）" }
                    .joined(separator: "、")
                return details.isEmpty ? "上次接管中途退出，可继续或撤销" : "上次接管中断：\(details)"
            case .completed:
                if model.magpieTakeoverInventory.isEmpty {
                    let failed = journal.failedSkills
                    if failed.isEmpty {
                        return "已全部接管"
                    }
                    let summary = failed.map { "\($0.skillName) \($0.failureReason ?? "未完成")" }.joined(separator: "、")
                    return "已接管，剩 \(failed.count) 个：\(summary)"
                }
            case .running, .undone:
                break
            }
        }
        let count = model.magpieTakeoverInventory.actionableCount
        return count > 0 ? "管理着 \(count) 个技能" : "未检测到待接管的技能"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("接管其他工具的技能")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if showsCloseButton {
                        Button("关闭") { dismiss() }
                            .buttonStyle(.prototypeSecondary)
                            .keyboardShortcut(.cancelAction)
                    }
                }
                Text("只接管你电脑上、Reefward 支持的 AI。旧入口会清理掉，并留一份备份。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Text("M")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Magpie")
                                .font(.system(size: 13, weight: .semibold))
                            Text(magpieSubtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if model.isMagpieTakeoverRunning {
                            Button("正在接管…") {}
                                .buttonStyle(.prototypeSecondary)
                                .disabled(true)
                        } else if model.magpieTakeoverJournal?.status == .interrupted {
                            HStack(spacing: 6) {
                                Button("撤销") {
                                    Task { await model.undoMagpieOneClickTakeover() }
                                }
                                .buttonStyle(.prototypeSecondary)
                                Button("继续接管") {
                                    Task { await model.resumeMagpieOneClickTakeover() }
                                }
                                .buttonStyle(.prototypePrimary)
                            }
                        } else if !model.magpieTakeoverInventory.isEmpty {
                            Button("一键接管") {
                                Task { await model.startMagpieOneClickTakeover() }
                            }
                            .buttonStyle(.prototypeSecondary)
                            .accessibilityLabel("接管 Magpie 的技能")
                        } else if model.magpieTakeoverJournal?.canUndo == true {
                            Button("撤销") {
                                Task { await model.undoMagpieOneClickTakeover() }
                            }
                            .buttonStyle(.prototypeSecondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 46)
                }
                .prototypeCardSurface()

                if let error = model.magpieTakeoverError {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(DesignTokens.Status.warning)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("项目里的技能")
                    .font(.system(size: 13, weight: .semibold))
            Text("用这些 AI 打开过的项目会自动列出。没看到的，可以自己添加。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ActionFeedbackBannerStack(feedback: feedback, scope: .projectScanRootsSheet)

            if !roots.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(roots.enumerated()), id: \.element.id) { index, root in
                            if index > 0 { PrototypeHairline() }
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                                    Text(root.asFoundPath)
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                    if let reason = root.unavailableReason {
                                        Text("暂时无法访问：\(reason)。恢复后会自动重新列出。")
                                            .font(.system(size: 12))
                                            .foregroundStyle(DesignTokens.Status.warning)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Button("移除") {
                                    Task { await remove(root.canonicalPath) }
                                }
                                .buttonStyle(.prototypeSecondary)
                                .accessibilityLabel("移除项目文件夹 \(root.asFoundPath)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(minHeight: 46)
                        }
                    }
                    .prototypeCardSurface()
                }
                .frame(maxHeight: 240)
            }

            HStack {
                Spacer()
                Button("添加文件夹") {
                    add()
                }
                .buttonStyle(.prototypeSecondary)
                .accessibilityLabel("添加项目文件夹…")
            }
            .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(width: 540)
        .background(showsCloseButton ? Color.clear : DesignTokens.Surface.window)
        .onDisappear { feedback.dismissAll(in: .projectScanRootsSheet) }
    }
}

// MARK: - Registry 受限恢复

private struct RegistryRecoveryView: View {
    let recovery: RegistryRecovery
    let quit: () -> Void
    let reset: () async -> Void
    @State private var showsResetConfirmation = false

    var body: some View {
        ContentUnavailableView {
            Label("App Registry 需要恢复", systemImage: "exclamationmark.lock")
        } description: {
            VStack(spacing: DesignTokens.Space.block) {
                Text(description)
                Text(recovery.evidenceURL.path)
                    .font(DesignTokens.Fonts.evidenceBody)
                    .textSelection(.enabled)
            }
        } actions: {
            if recovery.kind != .migrationRequired {
                Button("重置为空 Registry", role: .destructive) {
                    showsResetConfirmation = true
                }
            }
            Button("退出自行修复") {
                quit()
            }
        }
        .alert("确认重置 App Registry？", isPresented: $showsResetConfirmation) {
            Button("取消", role: .cancel) {}
            Button("重置为空 Registry", role: .destructive) {
                Task { await reset() }
            }
        } message: {
            Text(Persistence.resetImpact)
        }
    }

    private var description: String {
        switch recovery.kind {
        case .corrupt:
            return "Registry 已损坏。原文件已保留。你可以重置为空 Registry，或退出后自行修复。"
        case .migrationRequired:
            return "Registry v2 需要迁移。请退出并使用支持迁移的 Reefward 版本。"
        case .unknownFutureVersion:
            return "Registry 来自更新版本。请升级 Reefward，或退出后自行修复。应用不会覆写该文件。"
        case .externallyModified:
            return "检测到 Registry 被外部修改。请退出并重新打开 Reefward，或确认重置。"
        case .writeFailed:
            return "Registry 写入失败。请检查磁盘空间与目录权限后重试，或退出自行修复。"
        }
    }
}

private struct HostLogoSlots: View {
    let hosts: Set<AgentHost>

    var body: some View {
        HStack(spacing: DesignTokens.Space.inline) {
            ForEach(AgentHost.allCases, id: \.self) { host in
                HostLogoDot(host: host, isActive: hosts.contains(host))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        AgentHost.allCases
            .map { host in
                host.displayName + (hosts.contains(host) ? "已安装" : "未安装")
            }
            .joined(separator: "，")
    }
}

private struct HostLogoDot: View {
    let host: AgentHost
    let isActive: Bool

    // 占位槽位：已安装 = 实心，未安装 = 描边；形状与填充双重静态提示，不依赖单一透明度，明暗两态可辨。
    var body: some View {
        Circle()
            .fill(isActive ? Color.primary : .clear)
            .overlay {
                if !isActive {
                    Circle()
                        .strokeBorder(DesignTokens.Status.neutral, lineWidth: 1)
                }
            }
            .frame(width: DesignTokens.Size.hostLogoDot, height: DesignTokens.Size.hostLogoDot)
            .help(host.displayName + (isActive ? "（已安装）" : "（未安装）"))
    }
}

struct NameCollisionBlock: View {
    let collision: NameCollisionReadModel

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack(spacing: DesignTokens.Space.inline) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(collision.badgeText)
            }
            .font(DesignTokens.Fonts.caption)
            .foregroundStyle(DesignTokens.Status.warning)
            .padding(.horizontal, DesignTokens.Space.block)
            .padding(.vertical, DesignTokens.Space.inline)
            .reefwardTintedSurface(DesignTokens.Status.warning, in: Capsule())

            ForEach(collision.diagnosticTexts, id: \.self) { diagnostic in
                Text(diagnostic)
                    .font(DesignTokens.Fonts.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 详情块：状态与检出（逐检出，不造来源级聚合状态）

struct CheckoutCard: View {
    let checkout: CheckoutCardReadModel
    var canStartUpdate: Bool = false
    var updateDisabledReason: String = ""
    var isPreparingUpdate: Bool = false
    var startUpdate: ((String?) -> Void)? = nil

    private var isEligible: Bool {
        checkout.state == .updateAvailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            HStack {
                // 状态名 + 语义状态色（静态提示之一），rawValue 保持无色以便区分
                Text(checkout.state.displayName)
                    .font(DesignTokens.Fonts.heading)
                    .foregroundStyle(DesignTokens.statusColor(for: checkout.state))
                Text(checkout.state.rawValue)
                    .font(DesignTokens.Fonts.evidence)
                    .foregroundStyle(DesignTokens.Status.neutral)
                Spacer()
                if isEligible {
                    Button {
                        startUpdate?(checkout.id)
                    } label: {
                        if isPreparingUpdate {
                            HStack(spacing: DesignTokens.Space.inline) {
                                ProgressView().controlSize(.mini)
                                Text("重查中…")
                            }
                        } else {
                            Text("更新…")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canStartUpdate || isPreparingUpdate)
                    .help(updateButtonHelp)
                }
            }
            Text(checkout.state.recoveryDirection)
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.neutral)
            if checkout.isChecking {
                Label("检查中", systemImage: "arrow.triangle.2.circlepath")
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.running)
            }
            if let outcome = checkout.checkOutcome {
                checkOutcome(outcome)
            }
            if checkout.observation?.result == .failure, checkout.checkOutcome == nil {
                Text(CheckRunFailure.fetchFailed.message)
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.error)
            }
            if let observation = checkout.observation {
                fact("观察时间", observation.completedAt.formatted(date: .abbreviated, time: .standard))
            }
            fact("检出路径", checkout.facts.checkoutPath)
            fact("Git common dir", checkout.facts.gitCommonDirectory ?? "Unknown")
            fact("HEAD", headText)
            fact("origin", checkout.facts.originRemoteURL ?? "无")
            fact("upstream", upstreamText)
            fact("相对位置", relativePositionText)
            fact("严格 dirty", dirtyText)
            fact("兄弟分支冲突", checkout.facts.siblingBranchConflict ? "是" : "否")
            fact("worktree", worktreeText)
            if let failure = checkout.facts.inspectionFailure {
                fact("检查错误", failureText(failure))
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardNestedSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }

    @ViewBuilder
    private func checkOutcome(_ outcome: CheckRunItemOutcome) -> some View {
        switch outcome {
        case .success:
            EmptyView()
        case .notApplicable:
            Text("本次检查：不适用")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.neutral)
        case .failed(let reason):
            Text(reason.message)
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.error)
        case .discarded:
            Text("检查期间检出身份已变化。本次观察已丢弃；请重新检查。")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.warning)
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        LabeledContent(name) {
            Text(value)
                .font(DesignTokens.Fonts.evidence)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        }
    }

    private var updateButtonHelp: String {
        if !canStartUpdate { return updateDisabledReason }
        return "重查并确认精确计划后执行；一次只更新一个工作树。"
    }

    private var headText: String {
        switch checkout.facts.head {
        case .branch(let name, let sha): return "\(name) @ \(sha)"
        case .detached(let sha): return "detached @ \(sha)"
        case nil: return "Unknown"
        }
    }

    private var upstreamText: String {
        guard let upstream = checkout.facts.upstream else { return "无" }
        return "\(upstream.ref) · \(upstream.remoteURL ?? "Unknown")"
    }

    private var relativePositionText: String {
        switch checkout.facts.relativePosition {
        case .unknown: return "Unknown（尚未检查）"
        case .upToDate: return "ahead 0 · behind 0"
        case .aheadOnly(let ahead): return "ahead \(ahead) · behind 0"
        case .behindOnly(let behind): return "ahead 0 · behind \(behind)"
        case .diverged(let ahead, let behind): return "ahead \(ahead) · behind \(behind)"
        }
    }

    private var dirtyText: String {
        let facts = checkout.facts.dirty
        var kinds: [String] = []
        if facts.staged { kinds.append("staged") }
        if facts.unstaged { kinds.append("unstaged") }
        if facts.untracked { kinds.append("untracked") }
        if facts.unmerged { kinds.append("unmerged") }
        if facts.submodule { kinds.append("submodule") }
        kinds.append(contentsOf: facts.operations.map(\.rawValue).sorted())
        return kinds.isEmpty ? "干净" : kinds.joined(separator: "、")
    }

    private var worktreeText: String {
        checkout.facts.worktrees
            .map { "\($0.path) [\($0.branch ?? "detached")]" }
            .joined(separator: "\n")
    }

    private func failureText(_ failure: GitInspectionFailure) -> String {
        switch failure {
        case .notAWorkTree: return "不是有效 Git 工作树"
        case .launchFailed: return "Git 启动失败"
        case .timedOut: return "Git 命令超时"
        case .commandFailed(let exitCode, _): return "Git 命令失败（exit \(exitCode)）"
        }
    }
}

// MARK: - 右侧详情：无仓库可归（来源不明）

struct InstallationsBlock: View {
    let installations: [SkillInstallation]
    var deleteMapping: ((String) async -> Void)? = nil
    @State private var mappingPathToDelete: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Text("安装位置")
                .font(DesignTokens.Fonts.heading)
            if installations.isEmpty {
                Text("未安装到任何 Agent Host（仅在扫描范围内发现）。")
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.neutral)
            }
            ForEach(installations, id: \.asFoundPath) { installation in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(installation.asFoundPath)
                        .font(DesignTokens.Fonts.evidenceBody)
                        .textSelection(.enabled)
                    // 软链接安装的解析目标（归因证据）；as-found 即 canonical 时不重复显示
                    if installation.canonicalPath != (installation.asFoundPath as NSString).expandingTildeInPath {
                        Text("→ \(installation.canonicalPath)")
                            .font(DesignTokens.Fonts.evidence)
                            .foregroundStyle(DesignTokens.Status.neutral)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: DesignTokens.Space.row) {
                        HostLogoSlots(hosts: installation.hosts)
                        Text(installation.projectionType.displayName + attributionNote(for: installation))
                    }
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.neutral)
                    if let mapping = installation.sourceMapping {
                        switch mapping.validity {
                        case .invalid(let reason):
                            Text("映射失效：\(reason.message)")
                                .font(DesignTokens.Fonts.caption)
                                .foregroundStyle(DesignTokens.Status.warning)
                        case .unverified:
                            Text("扫描不完整，暂不重验证该映射。")
                                .font(DesignTokens.Fonts.caption)
                                .foregroundStyle(DesignTokens.Status.neutral)
                        case .valid:
                            EmptyView()
                        }
                    }
                    if installation.isManuallyMapped, deleteMapping != nil {
                        Button("删除来源映射", role: .destructive) {
                            mappingPathToDelete = installation.canonicalPath
                        }
                        .font(DesignTokens.Fonts.caption)
                    }
                }
            }
        }
        .alert(
            "确认删除来源映射？",
            isPresented: Binding(
                get: { mappingPathToDelete != nil },
                set: { if !$0 { mappingPathToDelete = nil } }
            )
        ) {
            Button("取消", role: .cancel) { mappingPathToDelete = nil }
            Button("删除映射", role: .destructive) {
                guard let path = mappingPathToDelete, let deleteMapping else { return }
                mappingPathToDelete = nil
                Task { await deleteMapping(path) }
            }
        } message: {
            Text("只删除映射记录。该复制投影会回到来源不明；不会修改磁盘内容。")
        }
    }

    private func attributionNote(for installation: SkillInstallation) -> String {
        if installation.isManuallyMapped { return " · 人工映射" }
        switch installation.projectionType {
        case .symlink: return " · 已归因到本来源"
        case .repositorySelf: return " · 安装路径即来源工作树"
        case .copy: return " · 来源不明"
        case .managed: return ""
        }
    }
}

// MARK: - 详情块：来源标识

private struct MappingTargetGroup: Identifiable {
    var id: SkillSourceKey { sourceKey }

    let sourceKey: SkillSourceKey
    let entries: [SkillDirectoryEntry]
}

struct SourceMappingEditor: View {
    @ObservedObject var model: AppModel
    let installation: SkillInstallation
    let displayName: String
    let close: () -> Void
    @State private var query = ""
    @State private var selected: SkillIdentity?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text("绑定来源只记录归属，安装文件保持原样。").font(DesignTokens.Fonts.heading)
            Text(installation.asFoundPath).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            if model.readModel.mappingTargets.isEmpty {
                Text("请先添加包含来源仓库的扫描范围。")
            } else {
                HStack {
                    TextField("筛选技能或来源", text: $query)
                        .onChange(of: query) { selected = nil }
                    Picker("来源技能", selection: $selected) {
                        Text("选择已发现的技能").tag(nil as SkillIdentity?)
                        ForEach(filteredGroups) { group in
                            Section(group.sourceKey.displayString) {
                                ForEach(group.entries) { entry in
                                    Text("\(entry.displayName) · \(entry.id.repositoryRelativePath)")
                                        .tag(Optional(entry.id))
                                }
                            }
                        }
                    }
                }
                if let selected {
                    Text("\(selected.sourceKey.displayString) · \(selected.repositoryRelativePath)")
                    if model.readModel.skillEntry(for: selected)?.displayName != displayName {
                        Text("技能名称不同，请核对来源和安装位置。")
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { close() }
                Button("确认绑定") {
                    guard let selected else { return }
                    Task {
                        if await model.createSourceMapping(installationCanonicalPath: installation.canonicalPath,
                                                          targetIdentity: selected) { close() }
                    }
                }.disabled(selected == nil || model.activeRun != nil)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.cardPadding)
        .reefwardNestedSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
    }

    private var filteredGroups: [MappingTargetGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targets = model.readModel.mappingTargets.filter { target in
            needle.isEmpty || target.displayName.lowercased().contains(needle) ||
                target.id.sourceKey.registryValue.lowercased().contains(needle) ||
                target.id.repositoryRelativePath.lowercased().contains(needle)
        }
        return Dictionary(grouping: targets, by: { $0.id.sourceKey })
            .map { sourceKey, entries in
                MappingTargetGroup(
                    sourceKey: sourceKey,
                    entries: entries.sorted { $0.displayName < $1.displayName }
                )
            }
            .sorted { $0.sourceKey.registryValue < $1.sourceKey.registryValue }
    }
}

struct InvalidSourceMappingPanel: View {
    let mapping: SourceMappingProjection
    let deleteMapping: () async -> Void
    @State private var showsDeleteConfirmation = false

    var body: some View {
        ContentUnavailableView {
            Label("来源映射失效", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: DesignTokens.Space.block) {
                Text(mapping.installationCanonicalPath)
                    .font(DesignTokens.Fonts.evidenceBody)
                    .textSelection(.enabled)
                if case .invalid(let reason) = mapping.validity {
                    Text(reason.message)
                }
            }
        } actions: {
            Button("删除映射", role: .destructive) { showsDeleteConfirmation = true }
        }
        .alert("确认删除来源映射？", isPresented: $showsDeleteConfirmation) {
            Button("取消", role: .cancel) {}
            Button("删除映射", role: .destructive) {
                Task { await deleteMapping() }
            }
        } message: {
            Text("只删除映射记录。不会修改 Skill Installation、Skill Source 或 Git 工作树。")
        }
    }
}

// MARK: - 欢迎引导

struct WelcomePanel: View {
    let addProjectScanRoot: () -> Void
    let addSource: () -> Void

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: DesignTokens.Space.block) {
                Image("ReefwardLogoRounded")
                    .resizable()
                    .scaledToFit()
                    .frame(width: DesignTokens.Size.welcomeLogo, height: DesignTokens.Size.welcomeLogo)
                    .accessibilityHidden(true)
                Text("欢迎使用 Reefward")
                    .font(DesignTokens.Fonts.heading)
            }
        } description: {
            Text("粘贴公开 Git 仓库地址，选择要加入我的 Skill 的条目。")
        } actions: {
            HStack {
                Button("添加来源", systemImage: "plus", action: addSource)
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("添加公开 Git 来源")
                Button("添加扫描范围", systemImage: "folder.badge.plus", action: addProjectScanRoot)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.Brand.themeBackground)
    }
}

// MARK: - 最近活动（ADR-0007 §7 三语义面：摘要列表、单条详情、清空动作）
// 历史快照标注「当时记录」，与当前实时状态明确区分；历史永不覆盖或参与当前状态呈现。
// 失败详情不提供原始 stderr、不生成/复制终端命令、不提供一键重试，只导航到相关 Skill。

private struct RecentActivitySheet: View {
    @Environment(\.dismiss) private var dismiss

    let history: AuditHistoryProjection
    let clear: () async -> Void
    let openSkill: (String, String) -> Bool
    @State private var selectedItemID: AuditActivityItem.ID?
    @State private var showsClearConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Text("操作记录")
                    .font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if history.isUnavailable {
                ContentUnavailableView(
                    AuditHistoryProjection.unavailableMessage,
                    systemImage: "exclamationmark.triangle",
                    description: Text("审计历史已损坏并丢弃重建。这不会影响任何功能；此后的动作会重新记录。")
                )
            } else if history.items.isEmpty {
                ContentUnavailableView(
                    "暂无记录",
                    systemImage: "clock",
                    description: Text("检查、更新与来源映射维护会记录在这里。")
                )
            } else {
                List(history.items, selection: $selectedItemID) { item in
                    AuditActivityRow(item: item)
                        .tag(item.id)
                }
                .scrollContentBackground(.hidden)

                if let item = history.items.first(where: { $0.id == selectedItemID }) {
                    AuditRecordDetailView(item: item, openSkill: openSkill)
                }
            }

            HStack {
                Text("清空只删除历史记录，不影响 Skill、Registry 与 Git 仓库。")
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.neutral)
                Spacer()
                Button("清空历史", systemImage: "trash", role: .destructive) {
                    showsClearConfirmation = true
                }
                .disabled(history.items.isEmpty && !history.isUnavailable)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(minWidth: 660, minHeight: 480)
        .alert("确认清空审计历史？", isPresented: $showsClearConfirmation) {
            Button("取消", role: .cancel) {}
            Button("清空历史", role: .destructive) {
                Task { await clear() }
            }
        } message: {
            Text("将删除全部审计历史记录，且无法恢复。不会修改 Registry、Skill Source、Skill Installation 或 Git 工作树。")
        }
    }
}

private struct AuditActivityRow: View {
    let item: AuditActivityItem

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            Text(item.title)
                .font(DesignTokens.Fonts.rowTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            if let identity = item.skillIdentity {
                Text(identity.repositoryRelativePath.isEmpty
                     ? identity.sourceKey
                     : "\(identity.sourceKey)/\(identity.repositoryRelativePath)")
                    .font(DesignTokens.Fonts.evidence)
                    .foregroundStyle(DesignTokens.Status.neutral)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(item.outcomeDisplayName)
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(outcomeColor)
            Text(item.recordedAt.formatted(date: .abbreviated, time: .standard))
                .font(DesignTokens.Fonts.captionSmall)
                .foregroundStyle(DesignTokens.Status.neutral)
                .lineLimit(1)
        }
        .padding(.vertical, DesignTokens.Space.rowVertical)
    }

    private var outcomeColor: Color {
        switch item.outcome {
        case .interruptedUnknown: return DesignTokens.Status.warning
        case .record(let outcome):
            switch outcome {
            case .success, .complete, .created: return DesignTokens.Status.ok
            case .partial, .cancelled: return DesignTokens.Status.warning
            case .failed, .deleted: return DesignTokens.Status.error
            }
        }
    }
}

private struct AuditRecordDetailView: View {
    let item: AuditActivityItem
    let openSkill: (String, String) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Label("当时记录：以下为该动作发生时的历史快照，不代表当前实时状态。",
                  systemImage: "clock.arrow.circlepath")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.neutral)

            LabeledContent("动作") { detailText(item.title) }
            LabeledContent("时间") {
                detailText(item.recordedAt.formatted(date: .abbreviated, time: .standard))
            }
            LabeledContent("结果") { detailText(item.outcomeDisplayName) }

            if let scope = item.record.checkRunScope {
                LabeledContent("检查范围") {
                    detailText("应检查 \(scope.checkableCount) · 成功 \(scope.succeededCount) · 失败 \(scope.failedCount) · 不适用 \(scope.skippedCount)")
                }
            }

            if let summary = item.record.takeoverSummary {
                LabeledContent("接管工具") { detailText(summary.toolName) }
                LabeledContent("接管统计") {
                    detailText("成功 \(summary.succeededCount) · 未完成 \(summary.failedCount)")
                }
                LabeledContent("备份位置") { detailText(summary.backupPath) }
            }

            if let path = item.record.installationCanonicalPath {
                LabeledContent("Installation") { detailText(path) }
            }
            if let target = item.record.target {
                LabeledContent("映射目标") {
                    detailText("\(target.skillSourceKey) · \(target.repositoryRelativePath)")
                }
            }

            if let plan = item.record.updateRunPlan {
                LabeledContent("Skill") {
                    detailText("\(plan.skillIdentity.skillSourceKey) · \(plan.skillIdentity.repositoryRelativePath)")
                }
                LabeledContent("目标检出") { detailText(plan.checkoutCanonicalPath) }
                LabeledContent("分支 / upstream") {
                    detailText("\(plan.branchName) / \(plan.upstreamRefName)")
                }
                LabeledContent("当前 HEAD") { detailText(plan.currentHeadSHA) }
                LabeledContent("目标 SHA") { detailText(plan.targetSHA) }
                LabeledContent("behind") { detailText(String(plan.behindCount)) }
                if plan.affectedSkills.count > 1 {
                    LabeledContent("影响范围") {
                        detailText("同一仓库的 \(plan.affectedSkills.count) 个 Skill 一起前进：" +
                            plan.affectedSkills.map(\.repositoryRelativePath).joined(separator: "、"))
                    }
                }
            } else if let target = item.record.updateRunTarget {
                LabeledContent("Skill") {
                    detailText("\(target.skillIdentity.skillSourceKey) · \(target.skillIdentity.repositoryRelativePath)")
                }
                LabeledContent("目标检出") { detailText(target.checkoutCanonicalPath) }
                LabeledContent("分支 / upstream") {
                    detailText("\(target.branchName) / \(target.upstreamRefName)")
                }
            }

            if let reasonCode = item.failureReasonCode,
               let reason = UpdateRunFailureReason(rawValue: reasonCode) {
                LabeledContent("原因") { detailText(reason.displayName) }
                Text(reason.recoveryDirection)
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.neutral)
            }

            if item.action == .updateRun, let identity = item.skillIdentity {
                Button("查看相关 Skill") {
                    _ = openSkill(identity.sourceKey, identity.repositoryRelativePath)
                }
                .font(DesignTokens.Fonts.rowTitle)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardNestedSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }

    private func detailText(_ value: String) -> some View {
        Text(value)
            .font(DesignTokens.Fonts.evidence)
            .textSelection(.enabled)
            .multilineTextAlignment(.trailing)
    }
}

#Preview {
    ContentView(model: AppModel())
}

private struct PublicSourcePanel: View {
    @ObservedObject var model: AppModel
    var retainedIdentity: SkillIdentity?
    var selectsLocalFolder = false
    @State private var choosingLocalFolder = false
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var selectedSkillIDs: Set<SkillIdentity> = []
    @State private var libraryOnly = false
    @State private var selectedHosts: Set<AgentHost> = []
    @State private var level = ExposureLevel.indexed
    @State private var activity: Task<Void, Never>?
    @State private var fetching = false
    @State private var choosingMagpieLibrary = false
    @State private var issue: String?
    @State private var issueRecovery: String?
    @State private var result: InstallResult?

    private var installedHosts: [AgentHost] {
        AgentHost.allCases.filter { model.availability(for: $0) == .installed }
    }

    private var selectedSkills: [SelectedSkill] {
        model.sourceChoices.filter { selectedSkillIDs.contains($0.id) }
    }

    private var hasTargetChoice: Bool {
        libraryOnly || !selectedHosts.isEmpty
    }

    private var desiredTargets: [AgentHost: TargetChoice] {
        if libraryOnly { return [:] }
        return Dictionary(uniqueKeysWithValues: selectedHosts.map { ($0, .enabled(level)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            Text(retainedIdentity == nil ? "添加来源" : "安装到宿主").font(DesignTokens.Fonts.heading)
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .publicSourceSheet)
            if retainedIdentity == nil && result == nil {
                VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                    HStack(spacing: 8) {
                        TextField(
                            "HTTPS / SSH 仓库地址、owner/repo 或本机文件夹",
                            text: $address,
                            prompt: Text("粘贴 HTTPS / SSH 仓库地址、owner/repo 或本机文件夹路径")
                        )
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .padding(.horizontal, 10)
                            .frame(minHeight: 28, maxHeight: 28)
                            .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                            .onSubmit { fetch() }
                            .onChange(of: address) { _, _ in
                                activity?.cancel()
                                fetching = false
                                model.cancelPreview()
                                selectedSkillIDs.removeAll()
                                issue = nil
                                issueRecovery = nil
                            }
                        Button("选择文件夹…") { choosingLocalFolder = true }
                            .buttonStyle(.prototypeSecondary)
                            .fileImporter(isPresented: $choosingLocalFolder, allowedContentTypes: [.folder]) { result in
                                switch result {
                                case .success(let url):
                                    address = url.path
                                    fetch(folder: url)
                                case .failure(let error):
                                    issue = error.localizedDescription
                                    issueRecovery = (error as? LocalizedError)?.recoverySuggestion
                                }
                            }
                        Button("预览") { fetch() }
                            .buttonStyle(.prototypePrimary)
                            .disabled(fetching || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("支持公开与私有 HTTPS / SSH 仓库（使用本机 SSH 密钥或 Git 凭据）、owner/repo 简写及本机文件夹")
                        .font(DesignTokens.Fonts.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if fetching { ProgressView(selectsLocalFolder ? "正在读取文件夹…" : "正在读取仓库…").controlSize(.small) }
            if let issue {
                if let issueRecovery {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(DesignTokens.Status.error)
                            .font(DesignTokens.Fonts.caption.weight(.medium))
                            .textSelection(.enabled)
                        Text(issueRecovery)
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DesignTokens.Space.cardPadding)
                    .background(
                        DesignTokens.Surface.bannerTint(DesignTokens.Status.error),
                        in: .rect(cornerRadius: DesignTokens.Radius.inset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                            .strokeBorder(DesignTokens.Surface.bannerStroke(DesignTokens.Status.error), lineWidth: 1)
                    )
                } else {
                    Text(issue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    if let result {
                        resultView(result)
                    } else if !model.sourceChoices.isEmpty {
                        if retainedIdentity == nil {
                            HStack(spacing: DesignTokens.Space.inline) {
                                Text("已选 \(selectedSkills.count) / \(model.sourceChoices.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let mode = model.sourceCredentialMode, mode != .anonymous {
                                    Label(
                                        mode == .sshSystemCredentials ? "SSH · 本机凭据" : "HTTPS · 本机凭据",
                                        systemImage: "lock"
                                    )
                                    .font(DesignTokens.Fonts.captionSmall.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        DesignTokens.Surface.inset,
                                        in: .rect(cornerRadius: DesignTokens.Radius.inset)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                                            .strokeBorder(DesignTokens.Surface.line, lineWidth: 1)
                                    )
                                }
                                if let subpath = model.sourcePreferredSubpath {
                                    Text("路径：\(subpath)")
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("全选") {
                                    selectedSkillIDs = Set(model.sourceChoices.map(\.id))
                                    refresh()
                                }
                                .buttonStyle(.borderless)
                                .disabled(selectedSkillIDs.count == model.sourceChoices.count)
                                Button("清空") {
                                    selectedSkillIDs.removeAll()
                                    refresh()
                                }
                                .buttonStyle(.borderless)
                                .disabled(selectedSkillIDs.isEmpty)
                            }
                        }
                        ForEach(model.sourceChoices) { candidate in
                            Button {
                                guard retainedIdentity == nil else { return }
                                if selectedSkillIDs.contains(candidate.id) {
                                    selectedSkillIDs.remove(candidate.id)
                                } else {
                                    selectedSkillIDs.insert(candidate.id)
                                }
                                refresh()
                            } label: {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(candidate.name).fontWeight(.semibold)
                                        Text(candidate.description).foregroundStyle(.secondary)
                                        Text(candidate.localDirectory == nil
                                             ? (candidate.id.repositoryRelativePath.isEmpty ? "仓库根目录" : candidate.id.repositoryRelativePath)
                                             : candidate.originalPath)
                                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: selectedSkillIDs.contains(candidate.id) ? "checkmark.square.fill" : "square")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("选择 \(candidate.name)")
                        }
                        if !selectedSkills.isEmpty {
                            Divider()
                            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                                Text("安装目标").font(.subheadline.weight(.semibold))
                                if retainedIdentity == nil {
                                    Button {
                                        libraryOnly.toggle()
                                        if libraryOnly { selectedHosts.removeAll() }
                                        refresh()
                                    } label: {
                                        Label("仅加入我的 Skill", systemImage: libraryOnly ? "checkmark.square.fill" : "square")
                                    }
                                    .buttonStyle(.plain)
                                }
                                ForEach(installedHosts, id: \.self) { host in
                                    let checked = !libraryOnly && selectedHosts.contains(host)
                                    Button {
                                        libraryOnly = false
                                        if selectedHosts.contains(host) {
                                            selectedHosts.remove(host)
                                        } else {
                                            selectedHosts.insert(host)
                                        }
                                        refresh()
                                    } label: {
                                        Label(host.displayName, systemImage: checked ? "checkmark.square.fill" : "square")
                                    }
                                    .buttonStyle(.plain)
                                }
                                if installedHosts.isEmpty {
                                    Text("未检测到已安装的宿主。安装后可从条目启用。").foregroundStyle(.secondary)
                                }
                            }
                            if !libraryOnly && !selectedHosts.isEmpty {
                                Picker("调用面档位", selection: $level) {
                                    ForEach([ExposureLevel.indexed, .direct, .manualOnly], id: \.self) { Text($0.displayName).tag($0) }
                                }
                                .onChange(of: level) { _, _ in refresh() }
                            }
                            if let preview = currentPreview { disclosure(preview) }
                            else if hasTargetChoice && issue != nil { Button("重新核对当前选择") { refresh() } }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(result == nil ? "取消" : "返回我的 Skill") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.activeRun == .sourceInstall)
                if result == nil, let preview = currentPreview, preview.canConfirm {
                    Button(preview.items.isEmpty ? "仅加入我的 Skill" : "确认安装") {
                        activity = Task {
                            do {
                                result = try await model.confirm(preview)
                                issue = nil
                                issueRecovery = nil
                            } catch {
                                issue = error.localizedDescription
                                issueRecovery = (error as? LocalizedError)?.recoverySuggestion
                                selectedSkillIDs = selectedSkillIDs.intersection(Set(model.sourceChoices.map(\.id)))
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.activeRun != nil)
                }
                if model.activeRun == .sourceInstall { ProgressView().controlSize(.small) }
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(width: 640, height: 540)
        .interactiveDismissDisabled(model.activeRun == .sourceInstall)
        .task {
            selectedHosts = model.rememberedInstallHosts
            if let retainedIdentity {
                await reopen(retainedIdentity)
            } else if selectsLocalFolder {
                choosingLocalFolder = true
            }
        }
        .onDisappear {
            activity?.cancel()
            model.feedback.dismissAll(in: .publicSourceSheet)
        }
    }

    private var currentPreview: InstallPreview? {
        guard !selectedSkills.isEmpty, hasTargetChoice,
              let preview = model.pendingInstallPreview,
              preview.selection.skills == selectedSkills,
              preview.selection.targets == desiredTargets else { return nil }
        return preview
    }

    private func fetch() {
        guard !fetching else { return }
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let localURL = resolvedLocalFolderURL(trimmed) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                issue = "找不到这个本地文件夹，请检查路径后重试。"
                issueRecovery = nil
                return
            }
            fetch(folder: localURL)
            return
        }
        activity?.cancel()
        selectedSkillIDs.removeAll()
        issue = nil
        issueRecovery = nil
        fetching = true
        activity = Task {
            do {
                _ = try await model.previewSource(trimmed)
                if !Task.isCancelled {
                    applyInitialSelection(preselected: model.preselectedSourceChoices)
                }
            } catch {
                if !Task.isCancelled {
                    issue = error.localizedDescription
                    issueRecovery = (error as? LocalizedError)?.recoverySuggestion
                }
            }
            if !Task.isCancelled { fetching = false }
        }
    }

    private func resolvedLocalFolderURL(_ input: String) -> URL? {
        if input.hasPrefix("file://"), let url = URL(string: input), url.isFileURL {
            return url
        }
        if input.hasPrefix("/") || input.hasPrefix("~") {
            return URL(fileURLWithPath: (input as NSString).expandingTildeInPath)
        }
        return nil
    }

    private func fetch(folder: URL) {
        activity?.cancel()
        selectedSkillIDs.removeAll()
        issue = nil
        issueRecovery = nil
        fetching = true
        activity = Task {
            let hasAccess = folder.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { folder.stopAccessingSecurityScopedResource() }
                if !Task.isCancelled { fetching = false }
            }
            do {
                let choices = try await model.previewLocalFolder(folder)
                if !Task.isCancelled {
                    applyInitialSelection(preselected: choices.count == 1 ? choices : [])
                }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func applyInitialSelection(preselected: [SelectedSkill]) {
        selectedSkillIDs = Set(preselected.map(\.id))
        selectedHosts = model.rememberedInstallHosts
        libraryOnly = false
        if !selectedSkillIDs.isEmpty && hasTargetChoice {
            refresh()
        }
    }

    private func refresh() {
        activity?.cancel()
        model.clearInstallSelection()
        issue = nil
        let skills = selectedSkills
        guard !skills.isEmpty, hasTargetChoice else { return }
        let targets = desiredTargets
        activity = Task {
            do { _ = try await model.preview(Selection(skills: skills, targets: targets)) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func reopen(_ identity: SkillIdentity) async {
        do {
            let retained = try await model.previewRetainedSource(identity)
            selectedSkillIDs = [retained.id]
            issue = nil
            result = nil
            libraryOnly = false
            selectedHosts = model.rememberedInstallHosts
            if !selectedHosts.isEmpty { refresh() }
        } catch {
            issue = error.localizedDescription
        }
    }

    private func disclosure(_ preview: InstallPreview) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            if !preview.items.isEmpty {
                if preview.items.count > 1 {
                    let hostCount = Set(preview.items.map(\.host)).count
                    Text("计划安装 \(preview.selection.skills.count) 个 Skill 到 \(hostCount) 个宿主（共 \(preview.items.count) 项投影）")
                        .fontWeight(.semibold)
                }
                ForEach(preview.items) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        if preview.items.count > 1 {
                            Text("\(item.skill.name) · \(item.host.displayName) · \(item.level.displayName)")
                                .fontWeight(.medium)
                        }
                        if let impact = item.impact {
                            Text(impact.maintainsProjection ? "核对并补齐受管投影" : "新增受管投影")
                            Text(impact.target.entryPath).font(.caption.monospaced()).textSelection(.enabled)
                            Text("以\(impact.indexMode == .catalog ? "静态表" : "CLI Top-5")核对索引 · \(impact.indexPath)")
                            if let rule = impact.rule {
                                Text("个人规则 · \(rule.file.path)")
                                Text(rule.instruction)
                                Text("此宿主最后一项退出按需搜索后移除受管段。")
                            }
                        }
                        if let itemIssue = item.issue {
                            Text(itemIssue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
                        }
                        ForEach(item.blockedPaths, id: \.self) { blocked in
                            Text(SourceInstallationError.sharedEntry(blocked).localizedDescription)
                                .foregroundStyle(DesignTokens.Status.error)
                        }
                    }
                }
                if !preview.disclosedEntries.isEmpty {
                    DisclosureGroup("保留的旧入口") {
                        ForEach(Array(preview.disclosedEntries.enumerated()), id: \.offset) { _, entry in
                            Text("\(entry.scope == .personal ? "个人" : "项目") · \(entry.asFoundPath)")
                            if let project = entry.projectRoot { Text(project) }
                            Text("关联目标 · \(entry.canonicalTarget ?? "Unknown")")
                            ForEach(entry.hostImpacts) { host in
                                Text("\(host.host.displayName) · \(reach(host.reach)) · \(authority(host.authority))")
                                ForEach(host.reachEvidence + host.authorityEvidence, id: \.self) {
                                    Text("\($0.detail) · \($0.location)").foregroundStyle(.secondary)
                                }
                            }
                            if let recovery = entry.recovery { Text(recovery) }
                        }
                    }
                    Button("核对 Magpie 分发…") { choosingMagpieLibrary = true }
                        .disabled(model.activeRun != nil)
                        .fileImporter(isPresented: $choosingMagpieLibrary, allowedContentTypes: [.folder]) { result in
                            switch result {
                            case .success(let url):
                                model.feedback.dismiss(dedupeKey: ActionFeedbackImportContext.magpieDistribution.dedupeKey, in: .publicSourceSheet)
                                activity?.cancel()
                                issue = nil
                                activity = Task {
                                    do { _ = try await model.checkMagpieDistribution(at: url, for: preview) }
                                    catch { if !Task.isCancelled { issue = error.localizedDescription } }
                                }
                            case .failure(let error):
                                model.feedback.presentFileImportError(
                                    error,
                                    context: .magpieDistribution,
                                    scope: .publicSourceSheet,
                                    retry: { choosingMagpieLibrary = true }
                                )
                            }
                        }
                        .fileDialogMessage("选择 Magpie 库目录。Reefward 只读核对本次预览中的入口。")
                        .fileDialogConfirmationLabel("核对分发")
                    if let review = preview.magpieReview {
                        let baseEntries = preview.impacts.flatMap(\.preservedEntries)
                        switch review {
                        case .checked(let root, let entries):
                            Text(entries == baseEntries ? "没有可补充的分发证据 · \(root.lastPathComponent)"
                                 : "已核对分发 · \(root.lastPathComponent)")
                                .font(.caption).foregroundStyle(.secondary).help(root.path)
                        case .failed(let root, let problem):
                            Text("\(problem.localizedDescription) · \(root.path)")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            } else {
                Text(preview.selection.skills.count == 1
                     ? "保存原件供搜索和阅读。安装宿主后可从条目启用。"
                     : "保存 \(preview.selection.skills.count) 个原件供搜索和阅读。安装宿主后可从条目启用。")
            }
            DisclosureGroup("原件保存位置与版本") {
                ForEach(preview.selection.skills) { selected in
                    let path = selected.localDirectory != nil
                        ? selected.originalPath
                        : (preview.destination as NSString).appendingPathComponent(selected.id.repositoryRelativePath)
                    Text(path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if preview.selection.skill.localDirectory != nil {
                    Text("保留本地原件，只登记所选 Skill。此来源没有 Git 更新。")
                } else {
                    Text(preview.selection.skill.revision).font(.caption.monospaced()).textSelection(.enabled)
                    Text("保存完整检出，只登记所选 Skill。以后更新会影响整个检出。")
                }
            }
        }
    }

    private func authority(_ value: Authority) -> String {
        switch value {
        case .verified(.reefward): "Reefward 分发"
        case .verified(.user): "用户维护"
        case .verified(.external(let name)): name
        case .unknown(let reason), .conflict(let reason): "Unknown · \(reason)"
        }
    }

    private func reach(_ value: HostReach) -> String {
        switch value {
        case .confirmed: "已核实可读"
        case .candidate(let runtime, let version): "候选读者 · \(runtime) \(version)"
        }
    }

    @ViewBuilder
    private func resultView(_ result: InstallResult) -> some View {
        switch result {
        case .stored(let selected):
            Text("\(selected.name) · 已入库，未安装")
            Text("返回我的 Skill 搜索并阅读原件。")
            Button("安装到宿主…") { activity = Task { await reopen(selected.id) } }
        case .storedBatch(let skills):
            Text("已入库 \(skills.count) 个 Skill，未安装").font(.headline)
            Text("返回我的 Skill 搜索并阅读原件。")
            ForEach(skills) { selected in
                Text(selected.name).font(.caption)
            }
        case .installed(let readback):
            let target = readback.impact.target
            Text("\(readback.selection.skill.name) · \(target.host.displayName) · \(target.level.displayName)")
            Text("投影与索引读回相符。新会话实际调用 · Unknown")
            if target.level == .indexed { Text("新开会话，描述业务需要，让宿主通过技能索引查找。") }
            if let profile = HostProfiles.all.first(where: { $0.host == target.host }) {
                Text("也可在新会话输入 \(profile.nativeCommand(name: readback.selection.skill.name))")
                    .textSelection(.enabled)
            }
        case .incomplete(let readback):
            Text("选择已保存 · 安装待修复").font(.headline)
            Text("投影 \(readback.projectionVerified ? "已核实" : "待核实") · 索引 \(readback.indexVerified ? "已核实" : "待核实")")
            if readback.impact.rule != nil { Text("个人规则 \(readback.ruleVerified ? "已核实" : "待核实")") }
            ForEach(readback.issues, id: \.self) { Text($0).textSelection(.enabled) }
            Button("重新预览安装") { activity = Task { await reopen(readback.selection.skill.id) } }
        case .batchInstalled(let batch):
            Text("已完成 \(batch.items.count) 项安装").font(.headline)
            Text("投影与索引读回相符。新会话实际调用 · Unknown")
            ForEach(Array(batch.items.enumerated()), id: \.offset) { _, readback in
                let target = readback.impact.target
                Text("\(readback.selection.skill.name) · \(target.host.displayName) · \(target.level.displayName)")
            }
        case .batchIncomplete(let batch):
            Text("选择已保存 · 部分安装待修复").font(.headline)
            ForEach(Array(batch.items.enumerated()), id: \.offset) { _, readback in
                let target = readback.impact.target
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(readback.selection.skill.name) · \(target.host.displayName) · 投影 \(readback.projectionVerified ? "已核实" : "待核实") · 索引 \(readback.indexVerified ? "已核实" : "待核实")")
                    ForEach(readback.issues, id: \.self) { Text($0).textSelection(.enabled) }
                }
            }
        }
    }
}
