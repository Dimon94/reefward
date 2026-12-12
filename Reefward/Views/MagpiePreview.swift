import SwiftUI


struct MagpiePreview: View {
    @ObservedObject var model: AppModel
    let openRoot: (URL) -> Void
    @State private var choosingRoot = false
    @State private var query = ""
    @State private var detail: MagpieImport.RecordID?

    private var readingToken: UUID? {
        if case .reading(let token) = model.magpieMigration { return token }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            switch model.magpieMigration {
            case .library:
                EmptyView()
            case .reading:
                header(nil)
                Divider()
                ProgressView("正在只读读取 Magpie 库…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let problem):
                header(nil)
                Divider()
                failure(problem)
            case .preview(let preview):
                header(preview)
                Divider()
                if preview.rows.isEmpty {
                    if preview.gaps.isEmpty { empty } else { unreadable(preview.gaps) }
                } else {
                    content(preview)
                }
            }
        }
        .frame(minWidth: 1040, minHeight: 640)
        .background(DesignTokens.Brand.themeBackground)
        .fileImporter(isPresented: $choosingRoot, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { openRoot(url) }
        }
        .onChange(of: readingToken) { _, token in
            if token != nil {
                query = ""
                detail = nil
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


    private func header(_ preview: MigrationPreview?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.block) {
            Text("Magpie 迁移预览").font(DesignTokens.Fonts.heading)
            if let preview {
                Text(preview.root.lastPathComponent)
                    .font(DesignTokens.Fonts.evidence).foregroundStyle(.secondary)
                    .help(preview.root.path)
                Text("\(preview.rows.count) 项 · 已核实原件 \(preview.verifiedCount) · 有冲突 \(preview.conflictCount)")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            }
            Label("只读", systemImage: "lock")
                .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                .help("只读预览：不会复制、停发或写入任何宿主，也不会改动旧库。")
            Spacer()
            if preview != nil {
                Button("重新核实", systemImage: "arrow.clockwise") { send(.recheck) }
            }
            Button("关闭") { send(.cancel) }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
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
        ContentUnavailableView {
            Label("没有可预览的记录", systemImage: "exclamationmark.triangle")
        } description: {
            Text((["清单里的记录都无法读取。这不是空库。"] + gaps.map(\.detail)).joined(separator: "\n"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }


    private func content(_ preview: MigrationPreview) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar(preview)
                if preview.detectedHosts.isEmpty {
                    banner("本机未检测到任何宿主的配置目录。仍可查看旧记录和每个入口的影响。")
                }
                if !preview.gaps.isEmpty { gapBanner(preview.gaps) }
                hostHeader(preview)
                Divider()
                list(preview)
                Divider()
                MarkLegend()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DesignTokens.Space.sheetPadding)
                    .padding(.vertical, DesignTokens.Space.row)
                if preview.isPicking && !preview.selection.isEmpty { BatchBar(preview: preview, send: send) }
            }
            if let id = detail, let row = preview.rows[id] {
                Divider()
                RecordDetail(row: row, preview: preview, close: { detail = nil })
                    .frame(width: 400)
            }
        }
    }

    private func toolbar(_ preview: MigrationPreview) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            TextField("搜索名称、来源或状态", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 140, maxWidth: DesignTokens.Size.skillSearchWidth)
            Picker("宿主", selection: Binding(
                get: { preview.filter.host },
                set: { send(.filter(preview.query, MigrationFilter(host: $0, status: preview.filter.status))) }
            )) {
                Text("全部宿主").tag(AgentHost?.none)
                ForEach(AgentHost.allCases, id: \.self) { Text($0.displayName).tag(AgentHost?.some($0)) }
            }
            .fixedSize()
            Picker("状态", selection: Binding(
                get: { preview.filter.status },
                set: { send(.filter(preview.query, MigrationFilter(host: preview.filter.host, status: $0))) }
            )) {
                ForEach(MigrationStatusFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Spacer()
            Toggle("选择", isOn: Binding(get: { preview.isPicking }, set: { send(.picking($0)) }))
                .toggleStyle(.button)
                .fixedSize()
                .help("进入选择模式后可批量调整矛盾项")
        }
        .labelsHidden()
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
    }

    private func banner(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(DesignTokens.Fonts.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.Space.sheetPadding)
            .padding(.vertical, DesignTokens.Space.block)
            .background(DesignTokens.Surface.bannerTint(DesignTokens.Status.warning))
    }

    private func gapBanner(_ gaps: [MagpieImport.Reason]) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
                Label(gap.detail, systemImage: "info.circle").font(DesignTokens.Fonts.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
        .background(DesignTokens.Surface.bannerTint(DesignTokens.Status.warning))
    }

    private func hostHeader(_ preview: MigrationPreview) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            Text("Skill").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            Spacer()
            HostColumns { host in
                let detected = preview.detectedHosts.contains(host)
                VStack(spacing: DesignTokens.Space.tight) {
                    Image(systemName: host.symbol).font(DesignTokens.Fonts.caption)
                    Text(host.displayName).font(DesignTokens.Fonts.captionSmall).lineLimit(1)
                }
                .foregroundStyle(detected ? .primary : .secondary)
                .help(host.displayName + (detected ? "：检测到配置目录（不代表已启用）" : "：未检测到配置目录"))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(host.displayName + (detected ? "，检测到配置目录" : "，未检测到配置目录"))
            }
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.row)
    }

    private func list(_ preview: MigrationPreview) -> some View {
        let visibleGroups = preview.groups.filter { !preview.shownRows(in: $0).isEmpty }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if visibleGroups.isEmpty { noMatch(preview) }
                ForEach(visibleGroups) { group in
                    GroupHeader(group: group, preview: preview, send: send)
                    if !preview.folded.contains(group.id) {
                        ForEach(preview.shownRows(in: group)) { row in
                            RecordRow(
                                row: row, preview: preview, isDetail: detail == row.id,
                                send: send, open: { detail = row.id }
                            )
                        }
                    }
                }
            }
            .padding(.bottom, DesignTokens.Space.section)
        }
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
