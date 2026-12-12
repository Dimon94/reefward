import SwiftUI


struct MagpiePreview: View {
    @ObservedObject var model: AppModel
    let chooseRoot: () -> Void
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
            Button("重新核实", systemImage: "arrow.clockwise") { send(.recheck) }
                .disabled(readingToken != nil)
            Button("关闭") { send(.cancel) }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
    }

    private func failure(_ problem: MagpieImport.ReadProblem) -> some View {
        let message: String = switch problem {
        case .missingManifest: "所选目录不是 Magpie 库：没有找到清单。"
        case .unreadableManifest: "无法读取 Magpie 清单。检查权限后重新核实。"
        default: "Magpie 清单格式无法识别。"
        }
        return ContentUnavailableView {
            Label("没有生成预览", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message + "\n没有写入任何内容。")
        } actions: {
            HStack {
                Button("重新核实") { send(.recheck) }
                Button("另选目录") { chooseRoot() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("库里没有 Skill", systemImage: "tray")
        } description: {
            Text("这个 Magpie 库没有记录任何 Skill，无需迁移。")
        } actions: {
            Button("另选目录") { chooseRoot() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unreadable(_ gaps: [MagpieImport.Reason]) -> some View {
        ContentUnavailableView {
            Label("没有可预览的记录", systemImage: "exclamationmark.triangle")
        } description: {
            Text((["清单里的记录都无法读取。这不是空库。"] + gaps.map(\.detail)).joined(separator: "\n"))
        } actions: {
            HStack {
                Button("重新核实") { send(.recheck) }
                Button("另选目录") { chooseRoot() }
            }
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


extension AgentHost {
    var symbol: String {
        switch self {
        case .claude: return "asterisk"
        case .codex: return "terminal"
        case .pi: return "p.circle"
        case .antigravity: return "balloon"
        }
    }
}

private enum HostColumn {
    static let width: CGFloat = 84
}

private struct HostColumns<Cell: View>: View {
    @ViewBuilder let cell: (AgentHost) -> Cell

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AgentHost.allCases, id: \.self) { host in
                cell(host).frame(width: HostColumn.width)
            }
        }
    }
}

private struct MarkLegend: View {
    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            ForEach([HostMark.enabled, .partial, .readerOnly], id: \.self) { mark in
                HStack(spacing: DesignTokens.Space.inline) {
                    MarkShape(mark: mark).frame(width: 12, height: 12)
                    Text(mark.meaning)
                }
            }
        }
        .font(DesignTokens.Fonts.captionSmall)
        .foregroundStyle(.secondary)
        .padding(.trailing, DesignTokens.Space.block)
    }
}

private struct MarkShape: View {
    let mark: HostMark

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        ZStack {
            switch mark {
            case .enabled: shape.fill(Color.primary)
            case .partial: shape.strokeBorder(DesignTokens.Status.warning, lineWidth: 1.5)
            case .readerOnly: shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            case .none: shape.strokeBorder(.quaternary, lineWidth: 1)
            }
        }
    }
}

struct HostTile: View {
    let host: AgentHost
    let mark: HostMark

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Image(systemName: host.symbol)
            .font(.caption.weight(.semibold))
            .frame(width: 24, height: 22)
            .foregroundStyle(mark == .enabled ? Color(nsColor: .windowBackgroundColor) : .primary)
            .background { if mark == .enabled { shape.fill(Color.primary) } }
            .overlay {
                switch mark {
                case .readerOnly: shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                case .partial: shape.strokeBorder(DesignTokens.Status.warning, lineWidth: 1.5)
                case .none, .enabled: EmptyView()
                }
            }
            .opacity(mark == .none ? 0.15 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(host.displayName)：\(mark.meaning)")
    }
}

private struct HostMarkButton: View {
    let host: AgentHost
    let mark: HostMark
    let content: () -> AnyView
    @State private var shows = false

    var body: some View {
        if mark == .none {
            HostTile(host: host, mark: mark)
        } else {
            Button { shows = true } label: { HostTile(host: host, mark: mark) }
                .buttonStyle(.plain)
                .help("\(host.displayName)：\(mark.meaning)。点击查看证据")
                .popover(isPresented: $shows, arrowEdge: .bottom) {
                    ScrollView { content().padding(DesignTokens.Space.section) }
                        .frame(width: 380).frame(maxHeight: 460)
                }
        }
    }
}


private struct GroupHeader: View {
    let group: MigrationGroup
    let preview: MigrationPreview
    let send: (PreviewIntent) -> Void

    private var members: [MigrationRow] { preview.shownRows(in: group) }
    private var isFolded: Bool { preview.folded.contains(group.id) }

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            if preview.isPicking && group.id != .pending { groupCheckbox }
            Button {
                var folded = preview.folded
                if isFolded { folded.remove(group.id) } else { folded.insert(group.id) }
                send(.fold(folded))
            } label: {
                HStack(spacing: DesignTokens.Space.row) {
                    Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                        .font(DesignTokens.Fonts.disclosure)
                        .frame(width: DesignTokens.Size.disclosureHotspot)
                    Image(systemName: group.id == .pending ? "questionmark.folder" : "shippingbox")
                        .foregroundStyle(.secondary)
                    Text(group.title).font(DesignTokens.Fonts.heading)
                    Text("\(members.count) 项").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                    Text(group.id == .pending ? "逐条核对，不能整组选择" : group.caption)
                        .font(DesignTokens.Fonts.captionSmall).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.title)，\(members.count) 项，\(isFolded ? "已折叠" : "已展开")")
            Spacer()
            HostColumns { host in
                HostMarkButton(host: host, mark: HostMark.combine(members.map { $0.marks[host, default: .none] })) {
                    AnyView(GroupHostSummary(host: host, members: members))
                }
            }
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.row)
        .background(DesignTokens.Surface.inset)
    }

    private var groupCheckbox: some View {
        let shown = Set(members.map(\.id))
        let chosen = shown.intersection(preview.selection)
        return Toggle(isOn: Binding(
            get: { !shown.isEmpty && chosen.count == shown.count },
            set: { on in send(.select(on ? preview.selection.union(shown) : preview.selection.subtracting(shown))) }
        )) { EmptyView() }
            .toggleStyle(.checkbox)
            .accessibilityLabel("选择\(group.title)中当前可见的 \(shown.count) 项")
    }
}

private struct GroupHostSummary: View {
    let host: AgentHost
    let members: [MigrationRow]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Text(host.displayName).font(DesignTokens.Fonts.heading)
            ForEach(members) { row in
                HStack {
                    Text(row.record.name)
                    Spacer()
                    Text(row.marks[host, default: .none].meaning).foregroundStyle(.secondary)
                }
                .font(DesignTokens.Fonts.caption)
            }
        }
    }
}

private struct RecordRow: View {
    let row: MigrationRow
    let preview: MigrationPreview
    let isDetail: Bool
    let send: (PreviewIntent) -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            if preview.isPicking {
                Toggle(isOn: Binding(
                    get: { preview.selection.contains(row.id) },
                    set: { on in
                        var ids = preview.selection
                        if on { ids.insert(row.id) } else { ids.remove(row.id) }
                        send(.select(ids))
                    }
                )) { EmptyView() }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("选择 \(row.record.name)")
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    HStack(spacing: DesignTokens.Space.row) {
                        Text(row.record.name).font(DesignTokens.Fonts.rowTitle)
                        if let tag = row.tag { TagChip(tag: tag) }
                    }
                    Text(row.summary).font(DesignTokens.Fonts.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(row.record.name)，\(row.tag?.title ?? "")，\(row.summary)")
            .accessibilityHint("查看详情")
            ForEach(row.ambiguousHosts, id: \.self) { host in
                SuggestionMenu(row: row, host: host, preview: preview, send: send)
            }
            HostColumns { host in
                HostMarkButton(host: host, mark: row.marks[host, default: .none]) {
                    AnyView(HostEvidence(row: row, host: host, suggestion: preview.suggestion(row.id, host)))
                }
            }
        }
        .padding(.leading, DesignTokens.Space.sheetPadding + DesignTokens.Size.childIndent)
        .padding(.trailing, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.row)
        .background(isDetail ? DesignTokens.Brand.accent.opacity(0.12) : .clear)
    }
}

private struct SuggestionMenu: View {
    let row: MigrationRow
    let host: AgentHost
    let preview: MigrationPreview
    let send: (PreviewIntent) -> Void

    private var current: ExposureLevel? {
        if case .ambiguous(let level) = preview.suggestion(row.id, host) { return level }
        return nil
    }

    var body: some View {
        Menu {
            ForEach(ExposureLevel.allCases, id: \.self) { level in
                Button(level.displayName + (level == current ? " ✓" : "")) { send(.suggest(row.id, host, level)) }
            }
        } label: {
            Text("\(host.displayName)：\(current?.displayName ?? "—")").font(DesignTokens.Fonts.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("仅调整 \(row.record.name) 在 \(host.displayName) 的建议，并选中此项")
        .accessibilityLabel("\(row.record.name) 在 \(host.displayName) 的建议：\(current?.displayName ?? "未定")")
    }
}

private struct TagChip: View {
    let tag: MigrationRow.Tag

    var body: some View {
        let color: Color = switch tag {
        case .ruleConflict, .originalConflict: DesignTokens.Status.warning
        case .missing: DesignTokens.Status.error
        default: DesignTokens.Status.neutral
        }
        Text(tag.title)
            .font(DesignTokens.Fonts.captionSmall)
            .padding(.horizontal, DesignTokens.Space.row)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}


private enum Describe {
    static func suggestion(_ suggestion: Suggestion?) -> String {
        switch suggestion {
        case .manualOnly: return "仅手动（锁定）"
        case .ordinary(let level): return level.displayName
        case .ambiguous(let level): return "\(level.displayName)（旧规则矛盾，可调整）"
        case .inactive: return "本机已关闭，保持停用"
        case .unknown: return "未知（只列影响）"
        case nil: return "不在此宿主的目标中"
        }
    }

    static func rule(_ rule: MagpieImport.RuleEvidence) -> String {
        let effect = switch rule.effect {
        case .explicitManualOnly: "明确仅手动"
        case .implicitDisabled: "禁用隐式调用"
        case .direct: "直接分发"
        case .routed: "经路由调用"
        case .distributionSetting: "分发设置"
        case .unresolved: "含义不清"
        }
        let origin = switch rule.origin {
        case .original: "原件"
        case .library: "旧库"
        case .project: "项目"
        case .history: "历史"
        case .entry: "入口"
        }
        return "\(origin)：\(effect) — \(rule.evidence.detail)"
    }

    static func bool(_ finding: MagpieImport.Finding<Bool>) -> String {
        switch finding {
        case .known(true): return "是"
        case .known(false): return "否"
        case .unknown(let reason): return "未知（\(reason.detail)）"
        }
    }

    static func authority(_ finding: MagpieImport.Finding<MagpieImport.Distributor>) -> String {
        switch finding {
        case .known(.magpie): return "Magpie"
        case .known(.reefward): return "Reefward"
        case .unknown(let reason): return "未知（\(reason.detail)）"
        }
    }

    static func control(_ control: MagpieImport.Control) -> String {
        switch control {
        case .agentList: return "宿主名单"
        case .projectList: return "项目名单"
        case .readerOnly: return "仅共读（不赋权）"
        case .unknown: return "未知"
        }
    }

    static func scope(_ location: MagpieImport.Location) -> String {
        guard location.scope == .project else { return "个人" }
        let roots = location.projectRoots.map(\.path).joined(separator: "、")
        return roots.isEmpty ? "项目" : "项目 · \(roots)"
    }

    static func kind(_ location: MagpieImport.Location) -> String {
        let kind = switch location.kind {
        case .link: "链接"
        case .copy: "复制"
        case .directory: "目录"
        case .routerMember: "路由成员"
        case .namedEntry: "具名条目"
        case .command: "命令"
        }
        switch location.position {
        case .line(let line): return "\(kind) · 第 \(line) 行"
        case .section(let section): return "\(kind) · \(section) 段"
        case nil: return kind
        }
    }

    static func target(_ entry: MagpieImport.Entry) -> String {
        switch entry.target {
        case .known(let url): return url.path
        case .unknown(let reason):
            let text = entry.linkDestination.map { "链接文本「\($0)」" } ?? "无链接文本"
            return "未核实 · \(text) · \(reason.detail)"
        }
    }

    static func constraint(_ constraint: MagpieImport.Constraint) -> String {
        switch constraint {
        case .independent: return "独立入口"
        case .coupled(let reason):
            return "共享入口：改动会同时影响其他读者 · \(reason.detail)" + locations(reason)
        case .unknown(let reason): return "未知 · \(reason.detail)" + locations(reason)
        }
    }

    static func locations(_ reason: MagpieImport.Reason) -> String {
        reason.locations.isEmpty ? "" : "\n" + reason.locations.map(\.path).joined(separator: "\n")
    }

    static func recovery(_ entry: MagpieImport.Entry) -> String {
        if case .unknown = entry.target {
            return "目标未核实。把目标所在目录加入扫描范围后重新核实。"
        }
        switch entry.sharedConstraint {
        case .coupled: return "调整前确认其他读者是否接受同一改动。"
        case .unknown: return "共享关系未知，补齐证据后重新核实。"
        case .independent: return "无需额外处理。"
        }
    }

    static func unselectedImpact(_ fact: MagpieImport.HostFact, _ entry: MagpieImport.Entry) -> String {
        if fact.control == .readerOnly {
            if case .coupled = entry.sharedConstraint { return "仅共读，不赋权。共享入口改动会连带影响它。" }
            return "仅共读，不赋权。"
        }
        return "不选此项时保持原状，不跟改。"
    }

    static func anchor(_ anchor: SourceAnchor) -> String {
        switch anchor {
        case .git(let key, let checkout, let path): return "Git \(key.displayString) · 检出 \(checkout.path) · \(path)"
        case .folder(let root, let skill): return "本地目录 \(root.path) · \(skill.path)"
        }
    }

    static func workspaces(_ entries: [MagpieImport.Entry], host: AgentHost) -> [String] {
        var names: [String] = []
        for entry in entries where entry.byHost[host] != nil {
            let found = entry.location.scope == .project
                ? (entry.location.projectRoots.isEmpty ? ["项目（根未知）"] : entry.location.projectRoots.map { "项目 \($0.path)" })
                : ["个人"]
            for name in found where !names.contains(name) { names.append(name) }
        }
        return names
    }
}

private struct Fact: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            Text(value).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(DesignTokens.Fonts.caption)
    }
}

private struct HostFactBlock: View {
    let host: AgentHost
    let entry: MagpieImport.Entry
    let fact: MagpieImport.HostFact

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Label(host.displayName, systemImage: host.symbol).font(DesignTokens.Fonts.caption.bold())
            Fact("名单", Describe.bool(fact.listed))
            Fact("启用", Describe.bool(fact.enabled))
            Fact("分发归属", Describe.authority(fact.authority))
            Fact("控制粒度", Describe.control(fact.control))
            Fact("依据", fact.evidence.isEmpty ? "无" : fact.evidence.map(\.detail).joined(separator: "；"))
            Fact("未选影响", Describe.unselectedImpact(fact, entry))
        }
    }
}

private struct EntryCard: View {
    let entry: MagpieImport.Entry
    var only: AgentHost?

    private var hosts: [AgentHost] {
        AgentHost.allCases.filter { host in
            guard let fact = entry.byHost[host], only == nil || only == host else { return false }
            if case .versionCandidate = fact.reach { return false }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Text(entry.location.asFoundURL.path).font(DesignTokens.Fonts.evidence)
            Fact("范围", Describe.scope(entry.location))
            Fact("入口", Describe.kind(entry.location))
            Fact("目标", Describe.target(entry))
            Fact("共享约束", Describe.constraint(entry.sharedConstraint))
            Fact("恢复", Describe.recovery(entry))
            ForEach(hosts, id: \.self) { host in
                Divider()
                HostFactBlock(host: host, entry: entry, fact: entry.byHost[host]!)
            }
        }
        .padding(DesignTokens.Space.block)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.inset).fill(DesignTokens.Surface.inset))
    }
}

private struct InvocationFacts: View {
    let row: MigrationRow
    let host: AgentHost

    var body: some View {
        let workspaces = Describe.workspaces(row.entries, host: host)
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text("\(host.displayName) 实际调用证据").font(DesignTokens.Fonts.caption.bold())
            if workspaces.isEmpty {
                Text("没有该宿主的入口。").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            }
            ForEach(workspaces, id: \.self) { workspace in
                Text(workspace).font(DesignTokens.Fonts.caption)
                Fact("首轮曝光", "未知（无会话证据）")
                Fact("索引发现", "未知（无会话证据）")
                Fact("显式调用", "未知（无会话证据）")
            }
        }
    }
}

private struct HostEvidence: View {
    let row: MigrationRow
    let host: AgentHost
    let suggestion: Suggestion?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                HostTile(host: host, mark: row.marks[host, default: .none])
                Text("\(row.record.name) · \(host.displayName)").font(DesignTokens.Fonts.heading)
            }
            Fact("预览建议", Describe.suggestion(suggestion))
            if row.residue.contains(host) { Fact("残留", "已锁定仅手动，但旧库仍有路由指向它。") }
            Fact("已有主张", row.claims.map { $0[host]?.displayName ?? "无" } ?? "未知（未对应到 Reefward 已接管身份）")
            ForEach(Array(row.entries.enumerated()), id: \.offset) { _, entry in
                if entry.byHost[host] != nil { EntryCard(entry: entry, only: host) }
            }
            let rules = row.record.rules.filter { $0.host == nil || $0.host == host }
            if !rules.isEmpty {
                Text("旧规则").font(DesignTokens.Fonts.caption.bold())
                ForEach(Array(rules.enumerated()), id: \.offset) { _, rule in
                    Text("· \(Describe.rule(rule))").font(DesignTokens.Fonts.caption)
                }
            }
            InvocationFacts(row: row, host: host)
        }
        .textSelection(.enabled)
    }
}

private struct RecordDetail: View {
    let row: MigrationRow
    let preview: MigrationPreview
    let close: () -> Void

    private var hosts: [AgentHost] {
        AgentHost.allCases.filter { row.marks[$0, default: .none] != .none || row.base[$0] != nil }
    }

    private var candidates: [(AgentHost, String, URL)] {
        row.entries.flatMap { entry in
            AgentHost.allCases.compactMap { host -> (AgentHost, String, URL)? in
                guard case .versionCandidate(let version)? = entry.byHost[host]?.reach else { return nil }
                return (host, version, entry.location.asFoundURL)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                HStack {
                    Text(row.record.name).font(DesignTokens.Fonts.panelTitle)
                    if let tag = row.tag { TagChip(tag: tag) }
                    Spacer()
                    Button("关闭详情", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain)
                }
                Text(row.summary).font(DesignTokens.Fonts.body)
                if let recovery = row.recovery {
                    Text(recovery).font(DesignTokens.Fonts.caption)
                        .padding(DesignTokens.Space.block)
                        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                            .fill(DesignTokens.Surface.bannerTint(DesignTokens.Status.warning)))
                }
                original
                section("预览建议与已有主张") {
                    ForEach(hosts, id: \.self) { host in
                        Label(host.displayName, systemImage: host.symbol).font(DesignTokens.Fonts.caption.bold())
                        Fact("预览建议", Describe.suggestion(preview.suggestion(row.id, host)))
                        Fact("已有主张", row.claims.map { $0[host]?.displayName ?? "无" } ?? "未知（未对应到已接管身份）")
                        if row.residue.contains(host) { Fact("残留", "已锁定仅手动，但旧库仍有路由指向它。") }
                    }
                }
                section("入口（\(row.entries.count)）") {
                    ForEach(Array(row.entries.enumerated()), id: \.offset) { _, entry in EntryCard(entry: entry) }
                }
                if !candidates.isEmpty {
                    section("版本候选（不赋权）") {
                        ForEach(Array(candidates.enumerated()), id: \.offset) { _, item in
                            Fact(item.0.displayName, "\(item.1) · \(item.2.path)")
                        }
                    }
                }
                if !row.record.rules.isEmpty {
                    section("旧规则") {
                        ForEach(Array(row.record.rules.enumerated()), id: \.offset) { _, rule in
                            Text("· \((rule.host?.displayName).map { "\($0) " } ?? "")\(Describe.rule(rule))")
                                .font(DesignTokens.Fonts.caption)
                        }
                    }
                }
                section("实际调用") {
                    ForEach(hosts, id: \.self) { host in InvocationFacts(row: row, host: host) }
                }
            }
            .padding(DesignTokens.Space.section)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var original: some View {
        section("原件") {
            switch row.original {
            case .verified(let anchor): Fact("已核实", Describe.anchor(anchor))
            case .legacyOnly: Fact("状态", "仅旧库保留完整文件")
            case .missing: Fact("状态", "原件已不存在")
            case .conflict(let reasons):
                ForEach(Array(reasons.enumerated()), id: \.offset) { _, reason in
                    Fact("冲突", reason.detail + Describe.locations(reason))
                }
            case .unknown(let reason): Fact("未知", reason.detail + Describe.locations(reason))
            }
            ForEach(Array(row.record.originalEvidence.candidates.enumerated()), id: \.offset) { _, candidate in
                Fact("候选", Describe.anchor(candidate.anchor)
                    + "\n来源 \(Describe.bool(candidate.sourceMatches)) · 路径 \(Describe.bool(candidate.relativePathMatches)) · 正文 \(Describe.bool(candidate.bodyMatches))")
            }
            if let hint = row.record.sourceHint {
                Fact("旧来源线索", "\(hint.location)\(hint.relativePath.map { " · \($0)" } ?? "")（仅线索，不作身份）")
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Text(title).font(DesignTokens.Fonts.heading)
            content()
        }
    }
}


private struct BatchBar: View {
    let preview: MigrationPreview
    let send: (PreviewIntent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Text("已选 \(preview.selection.count) 项").font(DesignTokens.Fonts.heading)
                if preview.hiddenSelectionCount > 0 {
                    Text("其中 \(preview.hiddenSelectionCount) 项被筛掉或折叠，不会跟着调整")
                        .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
                }
                Spacer()
                Button("退出选择") { send(.picking(false)) }
                    .help("清空选择并撤销本轮全部调整")
            }
            let targets = preview.adjustmentTargets
            if targets.isEmpty {
                Text("选中的可见项里没有可调整的矛盾项。明确仅手动的项保持锁定。")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            }
            ForEach(targets, id: \.host) { target in
                HStack {
                    Image(systemName: target.host.symbol).font(DesignTokens.Fonts.caption)
                    Text("\(target.host.displayName) · \(target.recordIDs.count) 项").font(DesignTokens.Fonts.caption)
                        .frame(width: 120, alignment: .leading)
                    Picker(target.host.displayName, selection: Binding(
                        get: { target.level },
                        set: { if let level = $0 { send(.adjust(target.host, level)) } }
                    )) {
                        if target.level == nil { Text("混合").tag(ExposureLevel?.none) }
                        ForEach(ExposureLevel.allCases, id: \.self) { Text($0.displayName).tag(ExposureLevel?.some($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("批量调整 \(target.host.displayName)")
                }
            }
            Text("这是预览，不会写入。").font(DesignTokens.Fonts.captionSmall).foregroundStyle(.secondary)
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
