import Foundation


enum MigrationState {
    case library
    case reading(UUID)
    case preview(MigrationPreview)
    case failed(MagpieImport.ReadProblem)
}

enum Suggestion: Equatable, Sendable {
    case manualOnly
    case ordinary(ExposureLevel)
    case ambiguous(ExposureLevel)
    case inactive
    case unknown
}

enum MigrationStatusFilter: CaseIterable, Hashable, Sendable {
    case all, conflict, unverified

    var title: String {
        switch self {
        case .all: return "全部状态"
        case .conflict: return "有冲突"
        case .unverified: return "原件待核实"
        }
    }
}

struct MigrationFilter: Equatable, Sendable {
    var host: AgentHost?
    var status: MigrationStatusFilter = .all
}

enum PreviewIntent {
    case open(URL)
    case recheck
    case select(Set<MagpieImport.RecordID>)
    case filter(String, MigrationFilter)
    case fold(Set<MigrationGroup.ID>)
    case adjust(AgentHost, ExposureLevel)
    case suggest(MagpieImport.RecordID, AgentHost, ExposureLevel)
    case picking(Bool)
    case cancel
}

enum HostMark: Equatable, Sendable {
    case none, enabled, partial, readerOnly

    var meaning: String {
        switch self {
        case .none: return "未见相关记录"
        case .enabled: return "已列名并启用"
        case .partial: return "状态不一或未确认启用"
        case .readerOnly: return "仅共读"
        }
    }

    static func combine(_ marks: [HostMark]) -> HostMark {
        let seen = Set(marks)
        if seen.isEmpty || seen == [.none] { return .none }
        if seen.subtracting([.none]) == [.readerOnly] { return .readerOnly }
        return seen.count == 1 ? seen.first! : .partial
    }
}

struct MigrationGroup: Identifiable, Sendable {
    enum ID: Hashable, Sendable {
        case source(String)
        case pending
    }

    let id: ID
    let title: String
    let caption: String
    let recordIDs: [MagpieImport.RecordID]
}

struct MigrationRow: Identifiable, Sendable {
    enum Tag: Equatable, Sendable {
        case ruleConflict, locked, legacyOnly, missing, originalConflict, outsideScope, originalUnknown

        var title: String {
            switch self {
            case .ruleConflict: return "规则冲突"
            case .locked: return "仅手动"
            case .legacyOnly: return "仅存旧库"
            case .missing: return "原件缺失"
            case .originalConflict: return "原件冲突"
            case .outsideScope: return "范围外"
            case .originalUnknown: return "原件未知"
            }
        }
    }

    let record: MagpieImport.Record
    let original: Original
    let groupID: MigrationGroup.ID
    let entries: [MagpieImport.Entry]
    let marks: [AgentHost: HostMark]
    let base: [AgentHost: Suggestion]
    let residue: Set<AgentHost>
    let claims: [AgentHost: ExposureLevel]?
    let hasConflict: Bool

    var id: MagpieImport.RecordID { record.id }
    var isVerified: Bool { if case .verified = original { return true } else { return false } }
    var ambiguousHosts: [AgentHost] {
        AgentHost.allCases.filter { if case .ambiguous = base[$0] { return true } else { return false } }
    }

    var tag: Tag? {
        switch original {
        case .legacyOnly: return .legacyOnly
        case .missing: return .missing
        case .conflict: return .originalConflict
        case .unknown(let reason): return reason.kind == .outsideScope ? .outsideScope : .originalUnknown
        case .verified:
            if !ambiguousHosts.isEmpty { return .ruleConflict }
            return base.values.contains(.manualOnly) || !residue.isEmpty ? .locked : nil
        }
    }

    var summary: String {
        switch original {
        case .legacyOnly: return "只有旧库保留完整文件，需要另行迁出。"
        case .missing: return "原件已不存在。找回原件后重新核实。"
        case .conflict: return "多个候选指向不同原件，请核对。"
        case .unknown(let reason):
            return reason.kind == .outsideScope ? "超出扫描范围 · 尚未读取原件" : "证据不足：\(reason.detail)"
        case .verified:
            let ambiguous = ambiguousHosts
            if !ambiguous.isEmpty {
                return ambiguous.map(\.displayName).joined(separator: "、") + " 的旧规则互相矛盾，默认仅手动。"
            }
            if !residue.isEmpty {
                return AgentHost.allCases.filter(residue.contains).map(\.displayName).joined(separator: "、")
                    + " 锁定仅手动，但旧库仍有路由指向它。"
            }
            if base.values.contains(.manualOnly) { return "明确要求手动调用，已锁定。" }
            if base.values.contains(where: { if case .ordinary = $0 { return true } else { return false } }) {
                return "沿用原来的宿主。"
            }
            if base.values.contains(.inactive) { return "本机已关闭，保持停用。" }
            return "启用情况未知，只列影响。"
        }
    }

    var recovery: String? {
        switch original {
        case .verified: return nil
        case .legacyOnly: return "需要先迁出原件。本次不会复制文件。"
        case .missing: return "找回原件后重新核实。"
        case .conflict(let reasons):
            return (["请对照检出位置核对原件，保留未选宿主的入口。"] + reasons.map(\.detail)).joined(separator: "\n")
        case .unknown(let reason):
            if reason.kind == .outsideScope {
                return "旧记录指向未选目录。选择 Magpie 库不会授权读取外部原件。关闭预览后，在「我的 Skill → 扫描范围 → 添加 Project Scan Root」另选项目父目录。此操作会保存范围。再打开预览核实。"
            }
            return "补齐证据后重新核实：\(reason.detail)"
        }
    }

    func searchText(groupTitle: String) -> String {
        [record.name, groupTitle, tag?.title ?? "", summary, record.sourceHint?.location ?? ""].joined(separator: " ")
    }

    init(
        record: MagpieImport.Record, original: Original, entries: [MagpieImport.Entry],
        claims: [AgentHost: ExposureLevel]?
    ) {
        self.record = record
        self.original = original
        self.entries = entries
        self.claims = claims
        if case .verified(let anchor) = original {
            groupID = .source(Self.groupKey(anchor))
        } else {
            groupID = .pending
        }
        var marks: [AgentHost: HostMark] = [:]
        var base: [AgentHost: Suggestion] = [:]
        var residue: Set<AgentHost> = []
        for host in AgentHost.allCases {
            let facts = entries.compactMap { $0.hostsByRecord[record.id]?[host] }.filter { !$0.reach.isVersionCandidate }
            let mark = HostMark.combine(facts.map(Self.mark))
            let hasRule = record.rules.contains { $0.host == host }
            marks[host] = mark == .none && hasRule ? .partial : mark
            let targets = facts.filter { $0.reach == .profile && $0.listed == .known(true) && $0.control != .readerOnly }
            guard !targets.isEmpty else { continue }
            let rules = record.rules.filter { $0.host == nil || $0.host == host }
            var suggestion = Self.suggestion(targets, rules: rules, host: host)
            if claims?[host] == .manualOnly, suggestion != .inactive, suggestion != .unknown { suggestion = .manualOnly }
            base[host] = suggestion
            let routed = rules.contains { $0.effect == .routed }
                || entries.contains { $0.location.kind == .routerMember && $0.hostsByRecord[record.id]?[host] != nil }
            if suggestion == .manualOnly, routed { residue.insert(host) }
        }
        self.marks = marks
        self.base = base
        self.residue = residue
        let entryConflict = entries.contains { entry in
            entry.hostsByRecord[record.id]?.values.contains { fact in
                fact.evidence.contains { $0.kind == .conflict }
            } == true
        }
        let originalConflict: Bool
        if case .conflict = original { originalConflict = true } else { originalConflict = false }
        hasConflict = originalConflict || !residue.isEmpty || base.values.contains { if case .ambiguous = $0 { return true } else { return false } }
            || entryConflict
    }

    static func groupKey(_ anchor: SourceAnchor) -> String {
        switch anchor {
        case .git(let sourceKey, _, _): return sourceKey.displayString
        case .folder(let root, _): return root.path
        }
    }

    private static func mark(_ fact: MagpieImport.HostFact) -> HostMark {
        if fact.reach == .ruleOnly { return .partial }
        if fact.control == .readerOnly || fact.listed == .known(false) { return .readerOnly }
        return fact.listed == .known(true) && fact.enabled == .known(true) ? .enabled : .partial
    }

    private static func suggestion(
        _ targets: [MagpieImport.HostFact], rules: [MagpieImport.RuleEvidence], host: AgentHost
    ) -> Suggestion {
        if targets.allSatisfy({ $0.enabled == .known(false) }) { return .inactive }
        guard targets.contains(where: \.hasEnabledDistribution) else { return .unknown }
        let effects = Set(rules.map(\.effect))
        if rules.contains(where: { $0.effect == .explicitManualOnly && ($0.origin == .original || $0.host == host) }) {
            return .manualOnly
        }
        if effects.contains(.unresolved) || effects.contains(.implicitDisabled) || effects.contains(.explicitManualOnly)
            || (effects.contains(.routed) && effects.contains(.direct)) {
            return .ambiguous(.manualOnly)
        }
        return .ordinary(.indexed)
    }
}

struct AdjustmentTarget: Equatable, Sendable {
    let host: AgentHost
    let recordIDs: [MagpieImport.RecordID]
    let level: ExposureLevel?
}

struct MigrationPreview: Sendable {
    let root: URL
    let groups: [MigrationGroup]
    let rows: [MagpieImport.RecordID: MigrationRow]
    let gaps: [MagpieImport.Reason]
    let detectedHosts: Set<AgentHost>

    private(set) var query = ""
    private(set) var filter = MigrationFilter()
    private(set) var folded: Set<MigrationGroup.ID>
    private(set) var isPicking = false
    private(set) var selection: Set<MagpieImport.RecordID> = []
    private(set) var adjustments: [MagpieImport.RecordID: [AgentHost: ExposureLevel]] = [:]

    init(
        root: URL, facts: MagpieImport.Facts, detectedHosts: Set<AgentHost>,
        original: (MagpieImport.OriginalEvidence) -> Original,
        claims: (Original) -> [AgentHost: ExposureLevel]?
    ) {
        self.root = root
        self.detectedHosts = detectedHosts
        gaps = facts.gaps
        var rows: [MagpieImport.RecordID: MigrationRow] = [:]
        for record in facts.records {
            let verdict = original(record.originalEvidence)
            let entries = facts.entries.filter { $0.hostsByRecord[record.id] != nil }
            var claimOriginal = verdict
            if case .verified(.folder) = verdict,
               let managedOriginal = entries.lazy.flatMap({ $0.hostsByRecord[record.id, default: [:]].values })
                   .compactMap(\.verifiedManagedOriginal).first {
                claimOriginal = .verified(managedOriginal)
            }
            rows[record.id] = MigrationRow(
                record: record, original: verdict, entries: entries, claims: claims(claimOriginal)
            )
        }
        self.rows = rows
        let byGroup = Dictionary(grouping: rows.values, by: \.groupID)
        let sources = byGroup.keys.compactMap { key -> MigrationGroup? in
            guard case .source(let path) = key, let members = byGroup[key] else { return nil }
            return MigrationGroup(
                id: key, title: Self.shortTitle(path), caption: Self.caption(members[0].original),
                recordIDs: members.sorted { $0.record.name < $1.record.name }.map(\.id)
            )
        }.sorted { $0.title < $1.title }
        let pending = byGroup[.pending].map {
            MigrationGroup(
                id: .pending, title: "原件待核实", caption: "仅有旧记录",
                recordIDs: $0.sorted { $0.record.name < $1.record.name }.map(\.id)
            )
        }
        groups = sources + (pending.map { [$0] } ?? [])
        folded = sources.isEmpty ? [] : [.pending]
    }


    var verifiedCount: Int { rows.values.filter(\.isVerified).count }
    var conflictCount: Int { rows.values.filter(\.hasConflict).count }
    var isFiltering: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty || filter != MigrationFilter() }

    func shownRows(in group: MigrationGroup) -> [MigrationRow] {
        group.recordIDs.compactMap { rows[$0] }.filter { isShown($0, groupTitle: group.title) }
    }

    func isVisible(_ id: MagpieImport.RecordID) -> Bool {
        guard let row = rows[id], let group = groups.first(where: { $0.id == row.groupID }) else { return false }
        return !folded.contains(group.id) && isShown(row, groupTitle: group.title)
    }

    var hiddenSelectionCount: Int { selection.filter { !isVisible($0) }.count }

    func suggestion(_ id: MagpieImport.RecordID, _ host: AgentHost) -> Suggestion? {
        guard let base = rows[id]?.base[host] else { return nil }
        if case .ambiguous = base, let level = adjustments[id]?[host] { return .ambiguous(level) }
        return base
    }

    enum EntryImpact {
        case candidate, readerOnly, sharedReader, locked, inactive, unconfirmed
        case unchanged, unselected, hidden, adjusted(ExposureLevel), eligible
    }

    func entryImpact(_ id: MagpieImport.RecordID, host: AgentHost, fact: MagpieImport.HostFact,
                     constraint: MagpieImport.Constraint) -> EntryImpact {
        if fact.reach.isVersionCandidate { return .candidate }
        if fact.control == .readerOnly {
            if case .coupled = constraint { return .sharedReader }
            return .readerOnly
        }
        let suggestion = suggestion(id, host)
        if suggestion == .inactive { return .inactive }
        guard fact.hasEnabledDistribution else { return .unconfirmed }
        if suggestion == .manualOnly { return .locked }
        guard case .ambiguous(let level) = suggestion else { return .unchanged }
        if !selection.contains(id) { return .unselected }
        if !isVisible(id) { return .hidden }
        if adjustments[id]?[host] != nil { return .adjusted(level) }
        return .eligible
    }

    var adjustmentTargets: [AdjustmentTarget] {
        let visible = selection.filter(isVisible).sorted { $0.rawValue < $1.rawValue }
        return AgentHost.allCases.compactMap { host in
            let ids = visible.filter { rows[$0]?.ambiguousHosts.contains(host) == true }
            guard !ids.isEmpty else { return nil }
            let levels = Set(ids.compactMap { id -> ExposureLevel? in
                if case .ambiguous(let level) = suggestion(id, host) { return level } else { return nil }
            })
            return AdjustmentTarget(host: host, recordIDs: ids, level: levels.count == 1 ? levels.first : nil)
        }
    }


    mutating func apply(_ intent: PreviewIntent) {
        switch intent {
        case .select(let ids):
            isPicking = true
            for removed in selection.subtracting(ids) { adjustments[removed] = nil }
            for added in ids.subtracting(selection) {
                if let group = rows[added]?.groupID { folded.remove(group) }
            }
            selection = ids
        case .filter(let text, let filter):
            query = text
            self.filter = filter
            folded = []
        case .fold(let groups):
            folded = groups
        case .adjust(let host, let level):
            for target in adjustmentTargets where target.host == host {
                for id in target.recordIDs { adjustments[id, default: [:]][host] = level }
            }
        case .suggest(let id, let host, let level):
            guard !isPicking, isVisible(id), rows[id]?.ambiguousHosts.contains(host) == true else { return }
            isPicking = true
            selection.insert(id)
            adjustments[id, default: [:]][host] = level
        case .picking(let on):
            isPicking = on
            if !on {
                selection = []
                adjustments = [:]
            }
        case .open, .recheck, .cancel:
            return
        }
    }


    private func isShown(_ row: MigrationRow, groupTitle: String) -> Bool {
        switch filter.status {
        case .all: break
        case .conflict: guard row.hasConflict else { return false }
        case .unverified: guard !row.isVerified else { return false }
        }
        if let host = filter.host, row.marks[host, default: .none] == .none { return false }
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || row.searchText(groupTitle: groupTitle).localizedCaseInsensitiveContains(text)
    }

    private static func shortTitle(_ key: String) -> String {
        let parts = key.split(separator: "/")
        return parts.count >= 2 ? parts.suffix(2).joined(separator: "/") : key
    }

    private static func caption(_ original: Original) -> String {
        guard case .verified(let anchor) = original else { return "" }
        switch anchor {
        case .git: return "Git 来源"
        case .folder: return "本地目录"
        }
    }
}
