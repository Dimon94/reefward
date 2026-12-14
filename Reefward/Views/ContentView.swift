import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var reader: SkillReaderSelection?
    @State private var showsProjectScanRoots = false
    @State private var showsProjectRootImporter = false
    @State private var showsSkillIndex = false
    @State private var showsRecentActivity = false
    @State private var updateRequest: UpdateRequest?
    @State private var showsMagpieImporter = false
    @State private var magpieAccess: MagpieLibraryAccess?
    @State private var sourceSheet: SourceSheet?

    private enum SourceSheet: Identifiable, Hashable {
        case publicGit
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
        .task {
            await model.start()
        }
        .fileImporter(
            isPresented: $showsProjectRootImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            let hasSecurityScopedAccess = url.startAccessingSecurityScopedResource()
            Task {
                defer {
                    if hasSecurityScopedAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                await model.addProjectScanRoot(url)
            }
        }
        .fileDialogMessage("选择一个项目父目录。Reefward 会递归发现其中的 Skill。")
        .fileDialogConfirmationLabel("添加扫描范围")
        .sheet(isPresented: $showsProjectScanRoots) {
            ProjectScanRootManagementView(
                roots: model.readModel.projectScanRoots,
                add: { showsProjectRootImporter = true },
                remove: { canonicalPath in
                    await model.removeProjectScanRoot(canonicalPath: canonicalPath)
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { if case .library = model.magpieMigration { return false } else { return true } },
            set: { if !$0 { Task { await model.previewMagpie(.cancel) } } }
        )) {
            MagpiePreview(model: model, openRoot: openMagpie)
        }
        .onChange(of: { if case .library = model.magpieMigration { return true } else { return false } }()) { _, closed in
            if closed { magpieAccess = nil }
        }
        .sheet(isPresented: $showsSkillIndex) {
            SkillIndexSheet(model: model)
        }
        .sheet(item: $sourceSheet, onDismiss: { model.cancelPreview() }) { selection in
            switch selection {
            case .publicGit: PublicSourcePanel(model: model)
            case .retained(let identity): PublicSourcePanel(model: model, retainedIdentity: identity)
            }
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
        }
        .sheet(item: $updateRequest) { request in
            UpdateConfirmationSheet(
                model: model,
                skill: request.skill,
                eligibleCheckoutPaths: request.eligibleCheckoutPaths,
                preselectedCheckoutPath: request.preselectedCheckoutPath
            )
        }
        .sheet(item: Binding(
            get: { model.pendingUpdatePlan.map(PreparedUpdatePlanBox.init(plan:)) },
            set: { _ in }
        )) { box in
            PreparedUpdateSheet(model: model, plan: box.plan)
        }
    }

    private var skillBrowser: some View {
        ZStack {
            VStack(spacing: 0) {
                ResultAreaView(model: model)
                SkillCards(
                    model: model,
                    open: { reader = SkillReaderSelection(node: $0, name: $1) },
                    update: requestUpdate,
                    addScanRoot: { showsProjectRootImporter = true },
                    addSource: { sourceSheet = .publicGit },
                    installSource: { sourceSheet = .retained($0) },
                    toolbarActions: { toolbarActions }
                )
            }
            .disabled(reader != nil)
            .accessibilityHidden(reader != nil)
            .fileImporter(isPresented: $showsMagpieImporter, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { openMagpie(url) }
            }
            .fileDialogMessage("选择 Magpie 库目录。Reefward 只读预览，不改动旧库。")
            .fileDialogConfirmationLabel("预览迁移")
            if let reader {
                Color.black.opacity(0.22).ignoresSafeArea()
                SkillFileReader(model: model, selection: reader, close: { self.reader = nil }, update: requestUpdate)
                    .id(reader.node)
                    .padding(DesignTokens.Space.section)
            }
        }
        .toolbarBackground(DesignTokens.Brand.themeBackground, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
    }

    @ViewBuilder
    private var toolbarActions: some View {
        if let progress = model.checkRunProgress {
            ProgressView().controlSize(.small)
            Text("检查中 \(progress.completed)/\(progress.total)").monospacedDigit()
        } else {
            Button("检查更新", systemImage: "arrow.triangle.2.circlepath") {
                Task { await model.checkNow() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canStartCheckRun)
            .help(model.canStartCheckRun ? "检查全部来源仓库的更新" : model.checkRunDisabledReason)
        }
        Menu("添加来源", systemImage: "plus") {
            Button("从公开 Git 仓库添加…") { sourceSheet = .publicGit }
            Button("预览 Magpie 迁移…") { showsMagpieImporter = true }
        }
        Button("扫描范围", systemImage: "folder.badge.gearshape") { showsProjectScanRoots = true }
        Button("技能索引", systemImage: "list.bullet.rectangle") { showsSkillIndex = true }
        Button("最近活动", systemImage: "clock.arrow.circlepath") { showsRecentActivity = true }
    }

    private func openMagpie(_ url: URL) {
        let access = MagpieLibraryAccess(url)
        magpieAccess = access
        Task {
            defer { withExtendedLifetime(access) {} }
            await model.previewMagpie(.open(access.root))
        }
    }

    private func requestUpdate(_ skill: SkillDirectoryEntry, _ path: String) {
        reader = nil
        updateRequest = UpdateRequest(
            skill: skill, eligibleCheckoutPaths: [path], preselectedCheckoutPath: path
        )
    }
}

private struct SkillIndexSheet: View {
    private struct RequestSelection {
        let id = UUID()
        let file: URL
    }

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsRequestImporter = false
    @State private var requestSelection: RequestSelection?
    @State private var requestResult: Result<AntigravityRequestObservation, AntigravityRequestFailure>?

    private var isReadingRequest: Bool { requestSelection != nil && requestResult == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("技能索引").font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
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
        .fileImporter(isPresented: $showsRequestImporter, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { requestSelection = RequestSelection(file: url) }
        }
        .task(id: requestSelection?.id) {
            guard let capture = requestSelection?.file else { return }
            requestResult = nil
            let scoped = capture.startAccessingSecurityScopedResource()
            defer { if scoped { capture.stopAccessingSecurityScopedResource() } }
            let result = await model.inspectAntigravityRequestResult(at: capture)
            guard !Task.isCancelled else { return }
            requestResult = result
        }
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
                antigravityRequest
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var antigravityRequest: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            Text("宿主请求观测").font(DesignTokens.Fonts.heading)
            switch requestResult {
            case .success(let observation):
                Text(observation.rulePresent ? "个人短规则已进入请求" : "个人短规则未进入请求")
                switch observation.indexStatus {
                case .included: Text("普通索引已进入技能段")
                case .trimmed: Text("普通索引已被预算裁剪")
                case .notListed: Text("普通索引未列入技能段")
                }
                if let time = observation.requestedAt {
                    Text("请求时间 \(time.formatted(date: .abbreviated, time: .standard))")
                } else {
                    Text("请求时间未知")
                }
                Text("\(observation.source.path) · 请求 \(observation.requestIndex)").textSelection(.enabled)
            case .failure(let failure):
                Text(failure.localizedDescription).foregroundStyle(DesignTokens.Status.error)
            case nil:
                Text(isReadingRequest ? "正在读取所选请求…" : "尚无宿主观测").foregroundStyle(.secondary)
            }
            Button("选择 Antigravity 会话记录…") { showsRequestImporter = true }
                .disabled(isReadingRequest)
        }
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

private struct ResultAreaView: View {
    @ObservedObject var model: AppModel

    private var hasBanner: Bool {
        model.registryResetBackupPath != nil || model.checkRunProgress != nil
            || model.checkRunSummary != nil || model.updateResult != nil
            || model.updateRefreshFailure != nil || model.projectScanRootError != nil
            || model.sourceMappingError != nil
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
                    text: "检查\(summary.outcome.rawValue)：成功 \(summary.succeeded) · 失败 \(summary.failed) · 不适用 \(summary.skipped)",
                    onDismiss: { model.dismissCheckRunSummary() }
                )
            }
            if let result = model.updateResult {
                updateResultBanner(result)
            }
            if let refreshFailure = model.updateRefreshFailure {
                ResultBanner(
                    level: .warning,
                    icon: "exclamationmark.triangle",
                    text: refreshFailure.outcome == .partial
                        ? "更新后的完整刷新部分完成（\(refreshFailure.issueCount) 个 Scan Issue）。更新本身已成功；可稍后重新扫描。"
                        : "更新后的完整刷新失败。更新本身已成功；请重新扫描。",
                    onDismiss: nil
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
    }

    @ViewBuilder
    private func updateResultBanner(_ result: UpdateResult) -> some View {
        switch result {
        case .success(_, let targetSHA):
            ResultBanner(
                level: .success,
                icon: "checkmark.circle",
                text: "更新成功。已 fast-forward 到目标提交（\(String(targetSHA.prefix(7)))）。",
                onDismiss: { model.dismissUpdateResult() }
            )
        case .upToDate:
            ResultBanner(
                level: .success,
                icon: "checkmark.circle",
                text: "已是最新：重查发现远端没有新提交，未做任何修改。",
                onDismiss: { model.dismissUpdateResult() }
            )
        case .cancelled:
            ResultBanner(
                level: .warning,
                icon: "exclamationmark.triangle",
                text: UpdateResult.cancellationConsequence,
                onDismiss: { model.dismissUpdateResult() }
            )
        case .failed(let failure):
            ResultBanner(
                level: .failure,
                icon: "xmark.circle",
                text: "更新失败：\(failure.reason.displayName)。\(failure.recoveryDirection)",
                onDismiss: { model.dismissUpdateResult() }
            )
        }
    }
}

private struct ResultBanner: View {
    /// 横幅语气分级：成功 / 进行中 / 警示 / 失败；颜色是状态提示之一，图标与文案为并存的静态提示。
    enum Level {
        case success
        case running
        case warning
        case failure
    }

    let level: Level
    let icon: String
    let text: String
    let onDismiss: (() -> Void)?

    private var color: Color {
        switch level {
        case .success: return DesignTokens.Status.ok
        case .running: return DesignTokens.Status.running
        case .warning: return DesignTokens.Status.warning
        case .failure: return DesignTokens.Status.error
        }
    }

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .font(DesignTokens.Fonts.rowTitle)
                // 横幅文案含恢复指引，必须完整可读，不截断
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let onDismiss {
                Button("关闭", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.pressFeedback)
                    .frame(
                        width: DesignTokens.Size.bannerDismissHotspot,
                        height: DesignTokens.Size.bannerDismissHotspot
                    )
                    .contentShape(Rectangle())
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .background(
            DesignTokens.Surface.bannerTint(color),
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
        )
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
                .strokeBorder(DesignTokens.Surface.bannerStroke(color), lineWidth: 1)
        }
    }
}

// MARK: - 更新确认（多检出当次选择 + 冻结计划确认）

private struct UpdateRequest: Identifiable {
    var id: String { skill.id.sourceKey.registryValue + "|" + skill.id.repositoryRelativePath }

    let skill: SkillDirectoryEntry
    let eligibleCheckoutPaths: [String]
    var preselectedCheckoutPath: String?
}

private struct PreparedUpdatePlanBox: Identifiable {
    var id: String { plan.runID }

    let plan: UpdatePlan
}

// MARK: - 更新确认 sheet：重查前选择目标检出（多 Eligible 时）

private struct UpdateConfirmationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let skill: SkillDirectoryEntry
    let eligibleCheckoutPaths: [String]
    @State private var selectedCheckoutPath: String?
    @State private var isPreparing = false
    var preselectedCheckoutPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("更新 \(skill.displayName)")
                    .font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if eligibleCheckoutPaths.count > 1 {
                Text("该来源有 \(eligibleCheckoutPaths.count) 个可更新检出。当次选择一个，不持久化。")
                    .font(DesignTokens.Fonts.rowTitle)
                    .foregroundStyle(DesignTokens.Status.neutral)
                Picker("目标检出", selection: $selectedCheckoutPath) {
                    ForEach(eligibleCheckoutPaths, id: \.self) { path in
                        Text(path).tag(Optional(path))
                    }
                }
                .pickerStyle(.radioGroup)
            } else {
                Text("目标检出：\(eligibleCheckoutPaths.first ?? "Unknown")")
                    .font(DesignTokens.Fonts.evidenceBody)
                    .foregroundStyle(DesignTokens.Status.neutral)
            }

            Text("确认后 Reefward 会先 fetch 并重查该检出，再给出精确计划。")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.neutral)

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button {
                    guard let path = selectedCheckoutPath ?? eligibleCheckoutPaths.first else { return }
                    isPreparing = true
                    Task {
                        do {
                            try await model.prepareUpdate(skillIdentity: skill.id, checkoutPath: path)
                            dismiss()
                        } catch {
                            isPreparing = false
                        }
                    }
                } label: {
                    if isPreparing {
                        HStack(spacing: DesignTokens.Space.row) {
                            ProgressView().controlSize(.small)
                            Text("正在重查…")
                        }
                    } else {
                        Text("重查并确认")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPreparing)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(minWidth: 560, minHeight: 240)
        .background(DesignTokens.Brand.themeBackground)
        .onAppear {
            selectedCheckoutPath = preselectedCheckoutPath ?? eligibleCheckoutPaths.first
        }
    }
}

// 确认页「当前 HEAD → 目标」必须展示完整 Git 对象名（40/64 位），不得截成 7 位前缀。
// TEST: repo://ReefwardTests/ReefwardTests.swift::testPreparedUpdateConfirmationShowsFullSHAAndRejectsSevenCharPrefix
func updateConfirmationHeadToTargetText(currentHeadSHA: String, targetSHA: String) -> String {
    "\(currentHeadSHA) → \(targetSHA)"
}

// MARK: - 冻结计划确认 sheet（S5：列出 Skill Identity、目标检出、branch/upstream、HEAD→SHA、behind、影响范围）

private struct PreparedUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AppModel
    let plan: UpdatePlan
    @State private var isExecuting = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("确认更新")
                    .font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("关闭") { Task { await model.cancelUpdate(); dismiss() } }
                    .keyboardShortcut(.cancelAction)
            }

            GroupBox("计划") {
                VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
                    LabeledContent("Skill") {
                        Text("\(plan.skillIdentity.sourceKey.registryValue) · \(plan.skillIdentity.repositoryRelativePath.isEmpty ? "（仓库根目录）" : plan.skillIdentity.repositoryRelativePath)")
                            .font(DesignTokens.Fonts.evidence)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("目标检出") {
                        Text(plan.checkoutCanonicalPath)
                            .font(DesignTokens.Fonts.evidence)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("分支 / upstream") {
                        Text("\(plan.branchName) / \(plan.upstreamRefName)")
                            .font(DesignTokens.Fonts.evidence)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("当前 HEAD → 目标") {
                        Text(updateConfirmationHeadToTargetText(
                            currentHeadSHA: plan.currentHeadSHA,
                            targetSHA: plan.targetSHA
                        ))
                            .font(DesignTokens.Fonts.evidence)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("落后") {
                        Text("\(plan.behindCount) 个提交")
                            .font(DesignTokens.Fonts.caption)
                    }
                }
            }

            Text(plan.impactStatement)
                .font(DesignTokens.Fonts.rowTitle)
                .foregroundStyle(DesignTokens.Status.neutral)

            if plan.affectedSkills.count > 1 {
                GroupBox("影响范围") {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                        Text("同一仓库的 \(plan.affectedSkills.count) 个 Skill 将一起前进：")
                            .font(DesignTokens.Fonts.caption)
                        ForEach(plan.affectedSkills, id: \.identity.repositoryRelativePath) { affected in
                            Text("\(affected.displayName)（\(affected.identity.repositoryRelativePath.isEmpty ? "仓库根目录" : affected.identity.repositoryRelativePath)）")
                                .font(DesignTokens.Fonts.evidence)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack {
                Spacer()
                Button("取消", role: .cancel) {
                    Task { await model.cancelUpdate(); dismiss() }
                }
                Button {
                    isExecuting = true
                    Task {
                        do {
                            try await model.confirmUpdate()
                            dismiss()
                        } catch {
                            isExecuting = false
                        }
                    }
                } label: {
                    if isExecuting {
                        HStack(spacing: DesignTokens.Space.row) {
                            ProgressView().controlSize(.small)
                            Text("正在执行…")
                        }
                    } else {
                        Text("确认更新")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExecuting)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(minWidth: 620, minHeight: 360)
        .background(DesignTokens.Brand.themeBackground)
    }
}

// MARK: - Project Scan Root 管理

private struct ProjectScanRootManagementView: View {
    @Environment(\.dismiss) private var dismiss

    let roots: [ProjectScanRoot]
    let add: () -> Void
    let remove: (String) async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("扫描范围")
                    .font(DesignTokens.Fonts.panelTitle)
                Spacer()
                Button("关闭") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            if roots.isEmpty {
                ContentUnavailableView(
                    "尚未添加 Project Scan Root",
                    systemImage: "folder.badge.plus",
                    description: Text("添加项目父目录后，Reefward 会保存顺序并执行一次完整 Discovery Scan。")
                )
            } else {
                List(roots) { root in
                    HStack(spacing: DesignTokens.Space.block) {
                        Image(systemName: root.isAvailable ? "folder" : "folder.badge.questionmark")
                            .foregroundStyle(root.isAvailable ? DesignTokens.Status.neutral : DesignTokens.Status.warning)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                            Text(root.asFoundPath)
                                .font(DesignTokens.Fonts.evidenceBody)
                                .textSelection(.enabled)
                            if let reason = root.unavailableReason {
                                Text("不可用：\(reason)。路径恢复后会自动复活。")
                                    .font(DesignTokens.Fonts.caption)
                                    .foregroundStyle(DesignTokens.Status.warning)
                            }
                        }

                        Spacer()

                        Button("删除", systemImage: "trash", role: .destructive) {
                            Task { await remove(root.canonicalPath) }
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("删除扫描范围 \(root.asFoundPath)")
                    }
                }
                .scrollContentBackground(.hidden)
                .background(DesignTokens.Brand.themeBackground)
            }

            HStack {
                Text("删除只移除主张记录，不会触碰目录、Skill Source 或 Git 工作树。")
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.neutral)
                Spacer()
                Button("添加 Project Scan Root", systemImage: "plus") {
                    add()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(minWidth: 660, minHeight: 420)
        .background(DesignTokens.Brand.themeBackground)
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
            .background(
                DesignTokens.Surface.bannerTint(DesignTokens.Status.warning),
                in: Capsule()
            )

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
        .background(
            DesignTokens.Surface.card,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
        )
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
        .background(DesignTokens.Surface.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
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
                Text("最近活动")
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
                .background(DesignTokens.Brand.themeBackground)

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
        .background(DesignTokens.Brand.themeBackground)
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
        .background(
            DesignTokens.Surface.card,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card)
        )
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
    private enum Destination: Hashable {
        case choose, library, host(AgentHost)
    }

    @ObservedObject var model: AppModel
    var retainedIdentity: SkillIdentity?
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var skill: SelectedSkill?
    @State private var destination = Destination.choose
    @State private var level = ExposureLevel.indexed
    @State private var activity: Task<Void, Never>?
    @State private var fetching = false
    @State private var choosingMagpieLibrary = false
    @State private var issue: String?
    @State private var result: InstallResult?

    private var installedHosts: [AgentHost] {
        AgentHost.allCases.filter { model.availability(for: $0) == .installed }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            Text(retainedIdentity == nil ? "添加来源" : "安装到宿主").font(DesignTokens.Fonts.heading)
            if retainedIdentity == nil && result == nil {
                HStack {
                    TextField("公开 Git 仓库地址", text: $address, prompt: Text("https://…"))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { fetch() }
                        .onChange(of: address) { _, _ in
                            activity?.cancel()
                            fetching = false
                            model.cancelPreview()
                            skill = nil
                            issue = nil
                        }
                    Button("预览仓库") { fetch() }
                        .disabled(fetching || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if fetching { ProgressView("正在读取仓库…").controlSize(.small) }
            if let issue { Text(issue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled) }
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    if let result {
                        resultView(result)
                    } else if !model.sourceChoices.isEmpty {
                        ForEach(model.sourceChoices) { candidate in
                            Button {
                                skill = candidate
                                destination = .choose
                                level = .indexed
                                refresh()
                            } label: {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(candidate.name).fontWeight(.semibold)
                                        Text(candidate.description).foregroundStyle(.secondary)
                                        Text(candidate.id.repositoryRelativePath.isEmpty ? "仓库根目录" : candidate.id.repositoryRelativePath)
                                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: skill?.id == candidate.id ? "largecircle.fill.circle" : "circle")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("选择 \(candidate.name)")
                        }
                        if skill != nil {
                            Divider()
                            Picker("安装到", selection: $destination) {
                                Text("选择已安装宿主").tag(Destination.choose)
                                if retainedIdentity == nil { Text("仅加入我的 Skill").tag(Destination.library) }
                                ForEach(installedHosts, id: \.self) { Text($0.displayName).tag(Destination.host($0)) }
                            }
                            .onChange(of: destination) { _, _ in refresh() }
                            if installedHosts.isEmpty { Text("未检测到已安装的宿主。安装后可从条目启用。").foregroundStyle(.secondary) }
                            if case .host = destination {
                                Picker("调用面档位", selection: $level) {
                                    ForEach([ExposureLevel.indexed, .direct, .manualOnly], id: \.self) { Text($0.displayName).tag($0) }
                                }
                                .onChange(of: level) { _, _ in refresh() }
                            }
                            if let preview = currentPreview { disclosure(preview) }
                            else if destination != .choose && issue != nil { Button("重新核对当前选择") { refresh() } }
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
                if result == nil, let preview = currentPreview, preview.blockedPaths.isEmpty {
                    Button(preview.impact == nil ? "仅加入我的 Skill" : "确认安装") {
                        activity = Task {
                            do {
                                result = try await model.confirm(preview)
                                issue = nil
                            } catch {
                                issue = error.localizedDescription
                                skill = model.sourceChoices.first { $0.id == skill?.id }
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
            if let retainedIdentity { await reopen(retainedIdentity) }
        }
        .onDisappear { activity?.cancel() }
    }

    private var currentPreview: InstallPreview? {
        guard let preview = model.pendingInstallPreview, preview.selection.skill == skill else { return nil }
        switch destination {
        case .choose: return nil
        case .library: return preview.impact == nil ? preview : nil
        case .host(let host):
            return preview.impact?.target.host == host && preview.impact?.target.level == level ? preview : nil
        }
    }

    private func fetch() {
        guard !fetching else { return }
        activity?.cancel()
        skill = nil
        issue = nil
        fetching = true
        activity = Task {
            do { _ = try await model.previewSource(address) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
            if !Task.isCancelled { fetching = false }
        }
    }

    private func refresh() {
        activity?.cancel()
        model.clearInstallSelection()
        issue = nil
        guard let skill, destination != .choose else { return }
        let targets: [AgentHost: TargetChoice] = if case .host(let host) = destination { [host: .enabled(level)] } else { [:] }
        activity = Task {
            do { _ = try await model.preview(Selection(skill: skill, targets: targets)) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    private func reopen(_ identity: SkillIdentity) async {
        do {
            skill = try await model.previewRetainedSource(identity)
            issue = nil
            result = nil
            destination = .choose
        } catch {
            issue = error.localizedDescription
        }
    }

    private func disclosure(_ preview: InstallPreview) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            if let impact = preview.impact {
                Text(impact.maintainsProjection ? "核对并补齐受管投影" : "新增受管投影")
                Text(impact.target.entryPath).font(.caption.monospaced()).textSelection(.enabled)
                Text("以\(impact.indexMode == .catalog ? "静态表" : "CLI Top-5")核对索引 · \(impact.indexPath)")
                if let rule = impact.rule {
                    Text("个人规则 · \(rule.file.path)")
                    Text(rule.instruction)
                    Text("此宿主最后一项退出按需搜索后移除受管段。")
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
                            guard case .success(let url) = result else { return }
                            activity?.cancel()
                            issue = nil
                            activity = Task {
                                do { _ = try await model.checkMagpieDistribution(at: url, for: preview) }
                                catch { if !Task.isCancelled { issue = error.localizedDescription } }
                            }
                        }
                        .fileDialogMessage("选择 Magpie 库目录。Reefward 只读核对本次预览中的入口。")
                        .fileDialogConfirmationLabel("核对分发")
                    if let review = preview.magpieReview {
                        switch review {
                        case .checked(let root, let entries):
                            Text(entries == impact.preservedEntries ? "没有可补充的分发证据 · \(root.lastPathComponent)"
                                 : "已核对分发 · \(root.lastPathComponent)")
                                .font(.caption).foregroundStyle(.secondary).help(root.path)
                        case .failed(let root, let problem):
                            Text("\(problem.localizedDescription) · \(root.path)")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                if let blocked = preview.blockedPaths.first {
                    Text(SourceInstallationError.sharedEntry(blocked).localizedDescription)
                        .foregroundStyle(DesignTokens.Status.error)
                }
            } else {
                Text("保存原件供搜索和阅读。安装宿主后可从条目启用。")
            }
            DisclosureGroup("原件保存位置与版本") {
                Text((preview.destination as NSString).appendingPathComponent(preview.selection.skill.id.repositoryRelativePath))
                    .font(.caption.monospaced()).textSelection(.enabled)
                Text(preview.selection.skill.revision).font(.caption.monospaced()).textSelection(.enabled)
                Text("保存完整检出，只登记所选 Skill。以后更新会影响整个检出。")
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
        }
    }
}
