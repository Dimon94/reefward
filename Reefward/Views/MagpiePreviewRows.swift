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
    struct HostChip: View {
        let host: AgentHost
        let mark: HostMark
        var selected = false
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast

        private var usesHighContrast: Bool {
            reduceTransparency || colorSchemeContrast == .increased
        }

        var body: some View {
            let borderWidth: CGFloat = usesHighContrast ? 1.5 : 1
            let unselectedStroke: Color = usesHighContrast
                ? Color.primary.opacity(0.65)
                : (mark == .readerOnly ? Color.secondary.opacity(0.6) : Color.secondary.opacity(0.28))
            HStack(spacing: DesignTokens.Space.inline + 1) {
                dot
                Text(host.displayName)
                    .font(DesignTokens.Fonts.caption)
                    .lineLimit(1)
            }
            .padding(.horizontal, DesignTokens.Space.block)
            .padding(.vertical, DesignTokens.Space.tight + 1)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                    .fill(selected && !usesHighContrast ? DesignTokens.Brand.accent.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay {
                if mark == .readerOnly {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                        .strokeBorder(selected ? DesignTokens.Brand.accent : unselectedStroke,
                                      style: StrokeStyle(lineWidth: borderWidth, dash: [3, 2]))
                } else {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.inset)
                        .strokeBorder(selected ? DesignTokens.Brand.accent : unselectedStroke, lineWidth: borderWidth)
                }
            }
        }

        @ViewBuilder
        private var dot: some View {
            switch mark {
            case .enabled:
                Circle().fill(DesignTokens.Status.ok).frame(width: 6, height: 6)
            case .readerOnly:
                Circle().strokeBorder(.secondary, lineWidth: 1.2).frame(width: 6, height: 6)
            case .partial:
                Circle().fill(DesignTokens.Status.warning).frame(width: 6, height: 6)
            case .none:
                Circle().fill(.quaternary).frame(width: 6, height: 6)
            }
        }
    }

    private struct GroupHostChipButton: View {
        let host: AgentHost
        let mark: HostMark
        let groupTitle: String
        let content: () -> AnyView
        @State private var shows = false

        var body: some View {
            Button { shows = true } label: {
                HostChip(host: host, mark: mark)
            }
            .buttonStyle(.pressFeedback)
            .accessibilityLabel("\(groupTitle) · \(host.displayName)：\(mark.meaning)")
            .help("\(host.displayName)：\(mark.meaning)。点击查看组内依据")
            .popover(isPresented: $shows, arrowEdge: .bottom) {
                ScrollView { content().padding(DesignTokens.Space.section) }
                    .frame(width: 390)
                    .frame(maxHeight: 460)
            }
        }
    }

    struct GroupCard: View {
        let group: MigrationGroup
        let preview: MigrationPreview
        let detail: DetailTarget?
        let model: AppModel
        let exportRecord: MagpieImport.RecordID?
        let toggleExport: (MagpieImport.RecordID) -> Void
        let closeExport: () -> Void
        let send: (PreviewIntent) -> Void
        let open: (MagpieImport.RecordID, AgentHost?) -> Void

        private var members: [MigrationRow] { preview.shownRows(in: group) }
        private var isFolded: Bool { preview.folded.contains(group.id) }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                GroupHeader(group: group, members: members, preview: preview, send: send)
                if !isFolded {
                    ForEach(members) { row in
                        Divider()
                        RecordRow(
                            row: row,
                            preview: preview,
                            detail: detail?.recordID == row.id ? detail : nil,
                            send: send,
                            export: { toggleExport(row.id) },
                            exportDisabled: model.activeRun != nil,
                            open: { open(row.id, $0) }
                        )
                        if exportRecord == row.id {
                            MagpieExportPanel(model: model, row: row, close: closeExport).id(row.id)
                        }
                    }
                }
            }
            .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
    }

    struct GroupHeader: View {
        let group: MigrationGroup
        let members: [MigrationRow]
        let preview: MigrationPreview
        let send: (PreviewIntent) -> Void

        private var isFolded: Bool { preview.folded.contains(group.id) }

        private var activeHosts: [(AgentHost, HostMark)] {
            AgentHost.allCases.compactMap { host in
                let mark = HostMark.combine(members.map { $0.marks[host, default: .none] })
                return mark == .none ? nil : (host, mark)
            }
        }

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
                            .foregroundStyle(.secondary)
                            .frame(width: DesignTokens.Size.disclosureHotspot)
                        Image(systemName: group.id == .pending ? "questionmark.folder" : "shippingbox")
                            .foregroundStyle(.secondary)
                        Text(group.title).font(DesignTokens.Fonts.heading)
                        Text("\(members.count) 项")
                            .font(DesignTokens.Fonts.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, DesignTokens.Space.row)
                            .padding(.vertical, 1)
                            .reefwardGlassSurface(.inset, in: Capsule())
                        Text(group.id == .pending ? "逐条核对，不能整组选择" : group.caption)
                            .font(DesignTokens.Fonts.captionSmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.title)，\(members.count) 项，\(isFolded ? "已折叠" : "已展开")")
                Spacer()
                HStack(spacing: DesignTokens.Space.inline + 1) {
                    ForEach(activeHosts, id: \.0) { host, mark in
                        GroupHostChipButton(host: host, mark: mark, groupTitle: group.title) {
                            AnyView(GroupHostEvidence(host: host, members: members, preview: preview))
                        }
                    }
                }
            }
            .padding(.horizontal, DesignTokens.Space.cardPadding + 2)
            .padding(.vertical, DesignTokens.Space.block)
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
        let detail: DetailTarget?
        let send: (PreviewIntent) -> Void
        let export: () -> Void
        let exportDisabled: Bool
        let open: (AgentHost?) -> Void

        private var isLocked: Bool { row.base.values.contains(.manualOnly) }

        private var activeHosts: [(AgentHost, HostMark)] {
            AgentHost.allCases.compactMap { host in
                let mark = row.marks[host, default: .none]
                return mark == .none ? nil : (host, mark)
            }
        }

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
                Button { open(nil) } label: {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        HStack(spacing: DesignTokens.Space.row) {
                            Text(row.record.name).font(DesignTokens.Fonts.rowTitle.weight(.medium))
                            if isLocked {
                                Image(systemName: "lock.fill")
                                    .font(DesignTokens.Fonts.captionSmall)
                                    .foregroundStyle(.secondary)
                            }
                            if let tag = row.tag { TagChip(tag: tag) }
                        }
                        Text(row.summary)
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.record.name)，\(isLocked ? "已锁定仅手动，" : "")\(row.tag?.title ?? "")，\(row.summary)")
                .accessibilityHint("查看原件与宿主影响")

                HStack(spacing: DesignTokens.Space.inline + 1) {
                    ForEach(activeHosts, id: \.0) { host, mark in
                        Button { open(host) } label: {
                            HostChip(host: host, mark: mark, selected: detail?.host == host)
                        }
                        .buttonStyle(.pressFeedback)
                        .accessibilityLabel("\(row.record.name) · \(host.displayName)：\(mark.meaning)")
                        .help("\(host.displayName)：\(mark.meaning)。点击查看该宿主依据")
                    }
                }

                if row.original == .legacyOnly, !preview.isPicking {
                    Button("迁出原件…", action: export)
                        .disabled(exportDisabled)
                }

                ForEach(row.ambiguousHosts, id: \.self) { host in
                    if preview.isPicking {
                        if case .ambiguous(let level) = preview.suggestion(row.id, host) {
                            Text("\(host.displayName)：\(level.displayName)")
                                .font(DesignTokens.Fonts.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        SuggestionMenu(row: row, host: host, preview: preview, send: send)
                    }
                }
            }
            .padding(.horizontal, DesignTokens.Space.cardPadding + 2)
            .padding(.vertical, DesignTokens.Space.block)
            .modifier(RecordSelectionSurface(isSelected: detail != nil))
        }
    }

    private struct RecordSelectionSurface: ViewModifier {
        let isSelected: Bool
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast

        func body(content: Content) -> some View {
            let highContrast = reduceTransparency || colorSchemeContrast == .increased
            if isSelected {
                content
                    .background(highContrast ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.22) : DesignTokens.Brand.accent.opacity(0.08))
                    .overlay(alignment: .leading) {
                        if highContrast {
                            Rectangle()
                                .fill(DesignTokens.Brand.accent)
                                .frame(width: 2.5)
                        }
                    }
            } else {
                content
            }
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
                Text("\(host.displayName)：\(current?.displayName ?? "—")")
                    .font(DesignTokens.Fonts.caption)
                    .padding(.horizontal, DesignTokens.Space.row)
                    .padding(.vertical, DesignTokens.Space.tight + 1)
                    .reefwardTintedSurface(DesignTokens.Brand.accent, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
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
            case .ruleConflict, .originalConflict, .outsideScope: DesignTokens.Status.warning
            case .missing: DesignTokens.Status.error
            default: DesignTokens.Status.neutral
            }
            Text(tag.title)
                .font(DesignTokens.Fonts.captionSmall)
                .padding(.horizontal, DesignTokens.Space.row)
                .padding(.vertical, 1)
                .reefwardTintedSurface(color, in: Capsule())
                .foregroundStyle(color)
        }
    }

    struct BatchBar: View {
        let preview: MigrationPreview
        let send: (PreviewIntent) -> Void

        var body: some View {
            let targets = preview.adjustmentTargets
            let editableCount = Set(targets.flatMap(\.recordIDs)).count
            VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                HStack(spacing: DesignTokens.Space.block) {
                    Text("已选 \(preview.selection.count) 项").font(DesignTokens.Fonts.heading)
                    Text("· \(editableCount) 项可调")
                        .font(DesignTokens.Fonts.caption)
                        .foregroundStyle(.secondary)
                    if preview.hiddenSelectionCount > 0 {
                        Text("其中 \(preview.hiddenSelectionCount) 项被筛掉或折叠，不会跟着调整")
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(DesignTokens.Status.warning)
                    }
                    Spacer()
                    Button("退出选择") { send(.picking(false)) }
                        .help("清空选择并撤销本轮全部调整")
                }
                if targets.isEmpty {
                    Text("选中的可见项里没有可调整的矛盾项。明确仅手动的项保持锁定。")
                        .font(DesignTokens.Fonts.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(targets, id: \.host) { target in
                    HStack {
                        Image(systemName: target.host.symbol).font(DesignTokens.Fonts.caption)
                        Text("\(target.host.displayName) · \(target.recordIDs.count) 项")
                            .font(DesignTokens.Fonts.caption)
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
                Text("这是预览，不会写入。退出后清空本次建议。")
                    .font(DesignTokens.Fonts.captionSmall)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, DesignTokens.Space.sheetPadding)
            .padding(.vertical, DesignTokens.Space.block)
            .reefwardGlassSurface(.chrome, in: Rectangle())
            .overlay(alignment: .top) { Divider() }
        }
    }
}
