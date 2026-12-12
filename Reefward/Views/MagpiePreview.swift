import SwiftUI


struct MagpiePreview: View {
    @ObservedObject var model: AppModel
    let chooseRoot: () -> Void
    @State private var query = ""
    @State private var detail: MagpieImport.RecordID?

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
                    empty
                } else {
                    content(preview)
                }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .background(DesignTokens.Brand.themeBackground)
    }

    private func send(_ intent: PreviewIntent) {
        Task { await model.previewMagpie(intent) }
    }


    private func header(_ preview: MigrationPreview?) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Space.section) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                Text("Magpie 迁移预览").font(DesignTokens.Fonts.panelTitle)
                if let preview {
                    Text("\(preview.rows.count) 项 · 已核实原件 \(preview.verifiedCount) 项 · 有冲突 \(preview.conflictCount) 项")
                        .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                    Text(preview.root.lastPathComponent)
                        .font(DesignTokens.Fonts.evidence).foregroundStyle(.secondary)
                        .help(preview.root.path)
                }
                Label("只读预览：不会复制、停发或写入任何宿主，也不会改动旧库。", systemImage: "lock")
                    .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("重新核实", systemImage: "arrow.clockwise") { send(.recheck) }
                .disabled({ if case .reading = model.magpieMigration { return true } else { return false } }())
            Button("关闭") { send(.cancel) }.keyboardShortcut(.cancelAction)
        }
        .padding(DesignTokens.Space.sheetPadding)
    }

    private func failure(_ problem: MagpieImport.ReadProblem) -> some View {
        let message: String = switch problem {
        case .missingManifest: "所选目录不是 Magpie 库：没有找到清单。"
        case .unreadableManifest: "无法读取 Magpie 清单。检查权限后重新核实。"
        case .invalidManifest: "Magpie 清单格式无法识别。"
        case .notImplemented: "当前版本尚不能读取 Magpie 库。"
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


    private func content(_ preview: MigrationPreview) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar(preview)
                if !preview.gaps.isEmpty { gapBanner(preview.gaps) }
                hostHeader(preview)
                Divider()
                list(preview)
                if preview.isPicking { BatchBar(preview: preview, send: send) }
            }
            if let id = detail, let row = preview.rows[id] {
                Divider()
                RecordDetail(row: row, preview: preview, close: { detail = nil })
                    .frame(width: 360)
            }
        }
    }

    private func toolbar(_ preview: MigrationPreview) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            TextField("搜索名称、来源或状态", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(width: DesignTokens.Size.skillSearchWidth)
                .onChange(of: query) { _, text in send(.filter(text, preview.filter)) }
            Picker("宿主", selection: Binding(
                get: { preview.filter.host },
                set: { send(.filter(query, MigrationFilter(host: $0, status: preview.filter.status))) }
            )) {
                Text("全部宿主").tag(AgentHost?.none)
                ForEach(AgentHost.allCases, id: \.self) { Text($0.displayName).tag(AgentHost?.some($0)) }
            }
            .fixedSize()
            Picker("状态", selection: Binding(
                get: { preview.filter.status },
                set: { send(.filter(query, MigrationFilter(host: preview.filter.host, status: $0))) }
            )) {
                ForEach(MigrationStatusFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Spacer()
            Toggle("选择", isOn: Binding(get: { preview.isPicking }, set: { send(.picking($0)) }))
                .toggleStyle(.button)
                .help("进入选择模式后可批量调整矛盾项")
        }
        .labelsHidden()
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.block)
    }

    private func gapBanner(_ gaps: [MagpieImport.Reason]) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
                Label(gap.detail, systemImage: "info.circle").font(DesignTokens.Fonts.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Space.block)
        .background(DesignTokens.Surface.bannerTint(DesignTokens.Status.warning))
    }

    private func hostHeader(_ preview: MigrationPreview) -> some View {
        HStack(spacing: 0) {
            Text("Skill").font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
            Spacer()
            HostColumns { host in
                HostTile(host: host, mark: preview.installedHosts.contains(host) ? .enabled : .none, dimmed: !preview.installedHosts.contains(host))
                    .help(host.displayName + (preview.installedHosts.contains(host) ? "（已安装）" : "（未检测到安装）"))
            }
        }
        .padding(.horizontal, DesignTokens.Space.sheetPadding)
        .padding(.vertical, DesignTokens.Space.row)
    }

    private func list(_ preview: MigrationPreview) -> some View {
        let visibleGroups = preview.groups.filter { !preview.shownRows(in: $0).isEmpty }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if visibleGroups.isEmpty {
                    Text("没有符合筛选条件的项。").foregroundStyle(.secondary).padding(DesignTokens.Space.sheetPadding)
                }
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
}


private enum HostColumn {
    static let width: CGFloat = 34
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

struct HostTile: View {
    let host: AgentHost
    let mark: HostMark
    var dimmed = false

    private var letter: String {
        switch host {
        case .claude: return "C"
        case .codex: return "X"
        case .pi: return "π"
        case .antigravity: return "A"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        Text(letter)
            .font(.caption.weight(.semibold))
            .frame(width: 20, height: 20)
            .foregroundStyle(mark == .enabled ? Color(nsColor: .windowBackgroundColor) : .primary)
            .background { shape.fill(mark == .enabled ? Color.primary : .clear) }
            .overlay {
                switch mark {
                case .readerOnly: shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                case .partial: shape.strokeBorder(.secondary, lineWidth: 1)
                case .none, .enabled: EmptyView()
                }
            }
            .overlay(alignment: .bottom) {
                if mark == .partial { Rectangle().fill(DesignTokens.Status.warning).frame(height: 2).padding(.horizontal, 3) }
            }
            .opacity(mark == .none ? 0.18 : (dimmed ? 0.45 : 1))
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
                    content().padding(DesignTokens.Space.section).frame(width: 340)
                }
        }
    }
}


private struct GroupHeader: View {
    let group: MigrationGroup
    let preview: MigrationPreview
    let send: (PreviewIntent) -> Void

    private var members: [MigrationRow] { group.recordIDs.compactMap { preview.rows[$0] } }
    private var isFolded: Bool { preview.folded.contains(group.id) }

    var body: some View {
        HStack(spacing: DesignTokens.Space.block) {
            if preview.isPicking { groupCheckbox }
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
                    if !group.caption.isEmpty {
                        Text(group.caption).font(DesignTokens.Fonts.captionSmall).foregroundStyle(.secondary)
                    }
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
        let shown = Set(preview.shownRows(in: group).map(\.id))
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
            fact("预览建议", Self.describe(suggestion))
            if row.residue.contains(host) { fact("残留", "原件要求手动调用，但仍有路由指向它。") }
            fact("已有主张", row.claims.map { $0[host]?.displayName ?? "无" } ?? "Unknown（未对应到 Reefward 已接管身份）")
            fact("实际调用", "Unknown（无逐会话调用证据）")
            ForEach(Array(row.entries.enumerated()), id: \.offset) { _, entry in
                if let fact = entry.byHost[host] { EntryFact(entry: entry, fact: fact) }
            }
            let rules = row.record.rules.filter { $0.host == nil || $0.host == host }
            if !rules.isEmpty {
                Text("旧规则").font(DesignTokens.Fonts.caption.bold())
                ForEach(Array(rules.enumerated()), id: \.offset) { _, rule in
                    Text("· \(Self.describe(rule))").font(DesignTokens.Fonts.caption)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value)
        }
        .font(DesignTokens.Fonts.caption)
    }

    static func describe(_ suggestion: Suggestion?) -> String {
        switch suggestion {
        case .manualOnly: return "仅手动（锁定）"
        case .ordinary(let level): return level.displayName
        case .ambiguous(let level): return "\(level.displayName)（旧规则矛盾，可调整）"
        case .inactive: return "本机已关闭，保持停用"
        case .unknown: return "Unknown（只列影响）"
        case nil: return "不在此宿主的目标中"
        }
    }

    static func describe(_ rule: MagpieImport.RuleEvidence) -> String {
        let effect = switch rule.effect {
        case .explicitManualOnly: "明确仅手动"
        case .implicitDisabled: "禁用隐式调用"
        case .direct: "常驻"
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
}

private struct EntryFact: View {
    let entry: MagpieImport.Entry
    let fact: MagpieImport.HostFact

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text(entry.location.asFoundURL.lastPathComponent + " · " + scope)
                .font(DesignTokens.Fonts.evidence)
                .help(entry.location.asFoundURL.path)
            Text([reach, "名单 \(bool(fact.listed))", "启用 \(bool(fact.enabled))", "分发 \(authority)", control, shared]
                .joined(separator: " · "))
            ForEach(Array(fact.evidence.enumerated()), id: \.offset) { _, reason in
                Text("· " + reason.detail).foregroundStyle(.secondary)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.block)
        .background(RoundedRectangle(cornerRadius: DesignTokens.Radius.inset).fill(DesignTokens.Surface.inset))
    }

    private var scope: String { entry.location.scope == .personal ? "个人" : "项目" }

    private var reach: String {
        switch fact.reach {
        case .profile: return "宿主可见"
        case .versionCandidate(let version): return "版本候选 \(version)（不赋权）"
        case .ruleOnly: return "仅规则提及"
        }
    }

    private var control: String {
        switch fact.control {
        case .agentList: return "宿主名单控制"
        case .projectList: return "项目名单控制"
        case .readerOnly: return "仅共读（不赋权）"
        case .unknown: return "控制方式 Unknown"
        }
    }

    private var shared: String {
        switch entry.sharedConstraint {
        case .independent: return "独立入口"
        case .coupled: return "共享入口：改动会同时影响其他宿主"
        case .unknown: return "共享约束 Unknown"
        }
    }

    private var authority: String {
        switch fact.authority {
        case .known(.magpie): return "Magpie"
        case .known(.reefward): return "Reefward"
        case .unknown: return "Unknown"
        }
    }

    private func bool(_ finding: MagpieImport.Finding<Bool>) -> String {
        switch finding {
        case .known(true): return "是"
        case .known(false): return "否"
        case .unknown: return "Unknown"
        }
    }
}

private struct RecordDetail: View {
    let row: MigrationRow
    let preview: MigrationPreview
    let close: () -> Void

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
                if let hint = row.record.sourceHint {
                    Text("旧来源线索：\(hint.location)\(hint.relativePath.map { " · \($0)" } ?? "")（仅线索，不作身份）")
                        .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                }
                ForEach(AgentHost.allCases, id: \.self) { host in
                    if row.marks[host, default: .none] != .none || row.base[host] != nil {
                        HostEvidence(row: row, host: host, suggestion: preview.suggestion(row.id, host))
                        Divider()
                    }
                }
                let candidates = row.entries.flatMap { entry in
                    entry.byHost.compactMap { host, fact -> String? in
                        guard case .versionCandidate(let version) = fact.reach else { return nil }
                        return "\(host.displayName) · \(version) · \(entry.location.asFoundURL.lastPathComponent)"
                    }
                }
                if !candidates.isEmpty {
                    Text("历史与版本候选（不赋权）").font(DesignTokens.Fonts.heading)
                    ForEach(candidates.sorted(), id: \.self) { Text($0).font(DesignTokens.Fonts.caption) }
                }
            }
            .padding(DesignTokens.Space.section)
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
                    HostTile(host: target.host, mark: .enabled)
                    Text("\(target.host.displayName) · \(target.recordIDs.count) 项").font(DesignTokens.Fonts.caption)
                        .frame(width: 140, alignment: .leading)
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
