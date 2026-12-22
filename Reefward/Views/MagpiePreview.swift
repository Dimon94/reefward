import SwiftUI

struct MagpiePreview: View {
    struct DetailTarget: Hashable {
        let recordID: MagpieImport.RecordID
        var host: AgentHost?
    }

    @ObservedObject var model: AppModel
    let openRoot: (URL) -> Void
    @State private var choosingRoot = false
    @State private var query = ""
    @State private var showsGaps = false
    @State private var detail: DetailTarget?
    @State private var exportRecord: MagpieImport.RecordID?

    private var readingToken: UUID? {
        if case .reading(let token) = model.magpieMigration { return token }
        return nil
    }

    @ViewBuilder
    private var sheetFeedbackBanner: some View {
        if !model.feedback.banners(in: .magpiePreviewSheet).isEmpty {
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .magpiePreviewSheet)
                .padding(.horizontal, DesignTokens.Space.sheetPadding)
                .padding(.top, DesignTokens.Space.block)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            switch model.magpieMigration {
            case .library:
                EmptyView()
            case .reading:
                header(nil, isReading: true)
                Divider()
                sheetFeedbackBanner
                ProgressView("正在只读读取 Magpie 库…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let problem):
                header(nil, isReading: false)
                Divider()
                sheetFeedbackBanner
                failure(problem)
            case .preview(let preview):
                header(preview, isReading: false)
                Divider()
                sheetFeedbackBanner
                if preview.rows.isEmpty {
                    if preview.gaps.isEmpty { empty } else { unreadable(preview.gaps) }
                } else {
                    content(preview)
                }
            }
        }
        .frame(minWidth: 1040, minHeight: 640)
        .background(DesignTokens.Brand.themeBackground)
        .interactiveDismissDisabled(model.activeRun == .sourceInstall)
        .onDisappear { model.feedback.dismissAll(in: .magpiePreviewSheet) }
        .onChange(of: readingToken) { _, token in
            if token != nil {
                query = ""
                showsGaps = false
                detail = nil
                closeExport()
            }
        }
        .onChange(of: query) { _, text in
            if case .preview(let current) = model.magpieMigration, current.query != text {
                send(.filter(text, current.filter))
            }
        }
    }

    private func send(_ intent: PreviewIntent) {
        Task { await model.previewMagpie(intent) }
    }

    private func showAll() {
        query = ""
        send(.filter("", MigrationFilter()))
    }

    private func header(_ preview: MigrationPreview?, isReading: Bool) -> some View {
        HStack(alignment: .center, spacing: DesignTokens.Space.block) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                Text("预览 Magpie 迁移").font(DesignTokens.Fonts.panelTitle)
                HStack(spacing: DesignTokens.Space.row) {
                    if let preview {
                        Text(preview.root.lastPathComponent)
                            .font(DesignTokens.Fonts.evidence)
                            .foregroundStyle(.secondary)
                            .help(preview.root.path)
                        Text("·").foregroundStyle(.secondary)
                    }
                    Label("旧库只读", systemImage: "lock")
                        .font(DesignTokens.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .help("预览不会写入。确认迁出时，只将所选原件复制到指定位置。")
                }
            }
            Spacer()
            if isReading {
                Button("取消读取") { send(.cancel) }.keyboardShortcut(.cancelAction)
            } else {
                if preview != nil {
                    Button("重新核实", systemImage: "arrow.clockwise") { send(.recheck) }
                }
                Button("关闭") { send(.cancel) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block + 4)
        .fileImporter(isPresented: $choosingRoot, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                model.feedback.dismiss(dedupeKey: ActionFeedbackImportContext.magpieLibrary.dedupeKey, in: .magpiePreviewSheet)
                openRoot(url)
            case .failure(let error):
                model.feedback.presentFileImportError(
                    error,
                    context: .magpieLibrary,
                    scope: .magpiePreviewSheet,
                    retry: { choosingRoot = true }
                )
            }
        }
    }

    private func failure(_ problem: MagpieImport.ReadProblem) -> some View {
        let message: String = switch problem {
        case .missingManifest: "所选目录不是 Magpie 库：没有找到清单。"
        case .unreadableManifest: "无法读取 Magpie 清单。检查权限后另选目录。"
        default: "Magpie 清单格式无法识别。"
        }
        return ContentUnavailableView {
            Label("没有生成预览", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message + "\n没有写入任何内容。")
        } actions: {
            Button("另选目录") { choosingRoot = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("库里没有 Skill", systemImage: "tray")
        } description: {
            Text("这个 Magpie 库没有记录任何 Skill，无需迁移。可以另选其他 Magpie 库。")
        } actions: {
            Button("另选目录") { choosingRoot = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unreadable(_ gaps: [MagpieImport.Reason]) -> some View {
        VStack(spacing: 0) {
            gapBanner(gaps)
            ContentUnavailableView {
                Label("没有可预览的记录", systemImage: "exclamationmark.triangle")
            } description: {
                Text("清单里的记录都无法读取。这不是空库。")
            } actions: {
                Button("另选目录") { choosingRoot = true }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func content(_ preview: MigrationPreview) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                statusTabs(preview)
                Divider()
                toolbar(preview)
                if preview.detectedHosts.isEmpty {
                    banner("未发现宿主配置。仍可查看旧库记录，实际调用未知。")
                }
                if !preview.gaps.isEmpty { gapBanner(preview.gaps) }
                list(preview)
                if preview.isPicking && !preview.selection.isEmpty {
                    BatchBar(preview: preview, send: send)
                } else {
                    footerBar(preview)
                }
            }
            if let target = detail, let row = preview.rows[target.recordID] {
                Divider()
                RecordDetail(
                    row: row,
                    focusedHost: target.host,
                    preview: preview,
                    selectHost: { detail = DetailTarget(recordID: row.id, host: $0) },
                    close: { detail = nil }
                )
                .id(target)
                .frame(width: 420)
            }
        }
    }

    private func statusTabs(_ preview: MigrationPreview) -> some View {
        let tabs: [(MigrationStatusFilter, String, Int)] = [
            (.all, "全部", preview.rows.count),
            (.unverified, "待核实", preview.rows.count - preview.verifiedCount),
            (.conflict, "有冲突", preview.conflictCount),
        ]
        return HStack(spacing: DesignTokens.Space.section) {
            ForEach(tabs, id: \.0) { status, title, count in
                let active = preview.filter.status == status
                Button {
                    send(.filter(preview.query, MigrationFilter(host: preview.filter.host, status: status)))
                } label: {
                    VStack(spacing: DesignTokens.Space.row) {
                        HStack(spacing: DesignTokens.Space.inline) {
                            Text(title)
                                .font(active ? DesignTokens.Fonts.rowTitle.weight(.semibold) : DesignTokens.Fonts.rowTitle)
                                .foregroundStyle(active ? DesignTokens.Brand.accent : .secondary)
                            Text("\(count)")
                                .font(DesignTokens.Fonts.captionSmall.monospacedDigit())
                                .foregroundStyle(active ? DesignTokens.Brand.accent : .secondary)
                                .padding(.horizontal, DesignTokens.Space.inline + 1)
                                .padding(.vertical, 1)
                                .reefwardGlassSurface(.inset, in: Capsule())
                        }
                        Rectangle()
                            .fill(active ? DesignTokens.Brand.accent : .clear)
                            .frame(height: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("\(title)，\(count) 项")
                .accessibilityAddTraits(active ? [.isSelected] : [])
            }
            Spacer()
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.top, DesignTokens.Space.block)
    }

    private func toolbar(_ preview: MigrationPreview) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            HStack(spacing: DesignTokens.Space.row) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索 Skill、来源或原件提示", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, DesignTokens.Space.block)
            .padding(.vertical, DesignTokens.Space.row)
            .frame(minWidth: 160, maxWidth: DesignTokens.Size.skillSearchWidth)
            .reefwardGlassSurface(.control, in: Capsule())

            Picker("宿主", selection: Binding(
                get: { preview.filter.host },
                set: { send(.filter(preview.query, MigrationFilter(host: $0, status: preview.filter.status))) }
            )) {
                Text("全部宿主").tag(AgentHost?.none)
                ForEach(AgentHost.allCases, id: \.self) { Text($0.displayName).tag(AgentHost?.some($0)) }
            }
            .labelsHidden()
            .fixedSize()

            Spacer()

            Toggle(preview.isPicking ? "结束选择" : "选择", isOn: Binding(
                get: { preview.isPicking },
                set: { send(.picking($0)) }
            ))
            .toggleStyle(.button)
            .fixedSize()
            .help("进入选择模式后可批量调整歧义项")
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
    }

    private func banner(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(DesignTokens.Fonts.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.Space.sheetPadding)
            .padding(.vertical, DesignTokens.Space.block)
            .reefwardTintedSurface(DesignTokens.Status.warning, in: Rectangle())
    }

    private func gapBanner(_ gaps: [MagpieImport.Reason]) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            HStack {
                Label("\(gaps.count) 条记录缺口", systemImage: "info.circle")
                Spacer()
                Button(showsGaps ? "收起缺口" : "展开缺口") { showsGaps.toggle() }
            }
            if showsGaps {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        ForEach(gaps.indices, id: \.self) { Text(gaps[$0].detail) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: DesignTokens.Size.gapListMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
        .reefwardTintedSurface(DesignTokens.Status.warning, in: Rectangle())
    }

    private func list(_ preview: MigrationPreview) -> some View {
        let visibleGroups = preview.groups.filter { !preview.shownRows(in: $0).isEmpty }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignTokens.Space.block + 4) {
                if visibleGroups.isEmpty { noMatch(preview) }
                ForEach(visibleGroups) { group in
                    GroupCard(
                        group: group,
                        preview: preview,
                        detail: detail,
                        model: model,
                        exportRecord: exportRecord,
                        toggleExport: toggleExport,
                        closeExport: closeExport,
                        send: send,
                        open: { id, host in detail = DetailTarget(recordID: id, host: host) }
                    )
                }
            }
            .padding(.horizontal, DesignTokens.Space.sheetPadding)
            .padding(.vertical, DesignTokens.Space.block)
        }
    }

    private func toggleExport(_ id: MagpieImport.RecordID) {
        let wasOpen = exportRecord == id
        closeExport()
        if !wasOpen { exportRecord = id }
    }

    private func closeExport() {
        model.cancelMagpieExport()
        exportRecord = nil
    }

    private func footerBar(_ preview: MigrationPreview) -> some View {
        HStack {
            Text(preview.isPicking ? "勾选来源或技能以批量调整歧义项" : "退出后清空本次建议")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("预览不写入，迁出需确认")
                .font(DesignTokens.Fonts.captionSmall)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.row + 2)
        .reefwardGlassSurface(.chrome, in: Rectangle())
        .overlay(alignment: .top) { Divider() }
    }

    private func noMatch(_ preview: MigrationPreview) -> some View {
        let message: String
        if !preview.query.trimmingCharacters(in: .whitespaces).isEmpty {
            message = "没有符合「\(preview.query)」的项。"
        } else if let host = preview.filter.host, preview.filter.status != .all {
            message = "\(host.displayName) + \(preview.filter.status.title)：当前组合没有匹配项。"
        } else if preview.filter.status == .conflict {
            message = "没有冲突项。"
        } else if preview.filter.status == .unverified {
            message = "所有原件均已核实。"
        } else {
            message = "\(preview.filter.host?.displayName ?? "所选宿主")没有相关记录。"
        }
        return VStack(spacing: DesignTokens.Space.block) {
            Text(message).foregroundStyle(.secondary)
            Button("显示全部", action: showAll)
        }
        .frame(maxWidth: .infinity)
        .padding(DesignTokens.Space.sheetPadding * 2)
    }
}
