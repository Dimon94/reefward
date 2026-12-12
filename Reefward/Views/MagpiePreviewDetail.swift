import SwiftUI

extension MagpiePreview {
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

    struct HostEvidence: View {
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

    struct RecordDetail: View {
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
                case .missing:
                    Fact("状态", "原件已不存在")
                    if let absence = row.record.originalEvidence.absence {
                        Fact("核实路径", absence.detail + Describe.locations(absence))
                    }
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
                if !row.record.historicalLocations.isEmpty {
                    Fact("旧位置线索", row.record.historicalLocations.map(\.path).joined(separator: "\n"))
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
}
