import SwiftUI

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

extension MagpiePreview {
    enum HostColumn {
        static let width: CGFloat = 84
    }

    struct HostColumns<Cell: View>: View {
        @ViewBuilder let cell: (AgentHost) -> Cell

        var body: some View {
            HStack(spacing: 0) {
                ForEach(AgentHost.allCases, id: \.self) { host in
                    cell(host).frame(width: HostColumn.width)
                }
            }
        }
    }

    struct MarkLegend: View {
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
                case .partial: shape.strokeBorder(.quaternary, lineWidth: 1).overlay(alignment: .bottom) { Underline() }
                case .readerOnly: shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                case .none: shape.strokeBorder(.quaternary, lineWidth: 1)
                }
            }
        }
    }

    private struct Underline: View {
        var body: some View {
            Capsule().fill(.secondary).frame(width: 11, height: 3).offset(y: 3)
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
                    case .none, .enabled, .partial: EmptyView()
                    }
                }
                .overlay(alignment: .bottom) { if mark == .partial { Underline() } }
                .opacity(mark == .none ? 0.15 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(host.displayName)：\(mark.meaning)")
        }
    }

    private struct HostMarkButton: View {
        let host: AgentHost
        let mark: HostMark
        var groupTitle: String?
        let content: () -> AnyView
        @State private var shows = false

        var body: some View {
            if mark == .none {
                HostTile(host: host, mark: mark)
            } else {
                Button { shows = true } label: { HostTile(host: host, mark: mark) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(groupTitle.map { "\($0) · " } ?? "")\(host.displayName)：\(mark.meaning)")
                    .help("\(host.displayName)：\(mark.meaning)。点击查看证据")
                    .popover(isPresented: $shows, arrowEdge: .bottom) {
                        ScrollView { content().padding(DesignTokens.Space.section) }
                            .frame(width: 380).frame(maxHeight: 460)
                    }
            }
        }
    }


    struct GroupHeader: View {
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
                    HostMarkButton(host: host, mark: HostMark.combine(members.map { $0.marks[host, default: .none] }),
                                   groupTitle: group.title) {
                        AnyView(GroupHostEvidence(host: host, members: members, preview: preview))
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

    struct RecordRow: View {
        let row: MigrationRow
        let preview: MigrationPreview
        let isDetail: Bool
        let send: (PreviewIntent) -> Void
        let open: () -> Void

        private var isLocked: Bool { row.base.values.contains(.manualOnly) }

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
                            if isLocked { Image(systemName: "lock.fill").font(DesignTokens.Fonts.captionSmall).foregroundStyle(.secondary) }
                            if let tag = row.tag { TagChip(tag: tag) }
                        }
                        Text(row.summary).font(DesignTokens.Fonts.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.record.name)，\(isLocked ? "已锁定仅手动，" : "")\(row.tag?.title ?? "")，\(row.summary)")
                .accessibilityHint("查看详情")
                ForEach(row.ambiguousHosts, id: \.self) { host in
                    if preview.isPicking {
                        if case .ambiguous(let level) = preview.suggestion(row.id, host) {
                            Text("\(host.displayName)：\(level.displayName)")
                                .font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        SuggestionMenu(row: row, host: host, preview: preview, send: send)
                    }
                }
                HostColumns { host in
                    HostMarkButton(host: host, mark: row.marks[host, default: .none]) {
                        AnyView(HostEvidence(row: row, host: host, preview: preview))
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

    struct TagChip: View {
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


    struct BatchBar: View {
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
}
