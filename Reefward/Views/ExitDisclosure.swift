import AppKit
import SwiftUI

struct ExitDisclosure: View {
    @ObservedObject var model: AppModel
    let phase: ExitPhase
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            switch phase {
            case .review(let preview):
                ExitReview(model: model, preview: preview, dismiss: dismiss)
            case .applying:
                Label("正在撤回入口并保存登记…", systemImage: "hourglass")
            case .attention(let report):
                ExitOutcome(model: model, report: report, finished: false, dismiss: dismiss)
            case .finished(let report):
                ExitOutcome(model: model, report: report, finished: true, dismiss: dismiss)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .fixedSize(horizontal: false, vertical: true)
        .padding(DesignTokens.Space.cardPadding)
        .background(DesignTokens.Surface.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("退出确认")
        .environment(\.actionFeedback, model.feedback)
    }
}

private extension ExitIntent {
    func action(_ name: String) -> String {
        switch self {
        case .disable(let host): "停用 \(name) 在 \(host.displayName) 上的入口"
        case .disableAll: "停用 \(name) 在全部宿主上的入口"
        case .release: "解除 \(name) 的管理"
        }
    }

    var confirmTitle: String { self == .release ? "确认解除管理" : "确认停用" }
}

private extension ExposureLevel? {
    var keeping: String { self.map { "保持\($0.displayName)" } ?? "未设档" }
}

private func remainingScope(_ name: String, levels: [AgentHost: ExposureLevel], stopped: Set<AgentHost>) -> String {
    let others = AgentHost.allCases.filter { !stopped.contains($0) }
    let enabled = others.filter { levels[$0].map { $0 != .disabled } == true }
    let unset = others.filter { levels[$0] == nil }
    let parts = enabled.map { "\($0.displayName) \(levels[$0].keeping)" }
        + (unset.isEmpty ? [] : ["\(unset.map(\.displayName).joined(separator: "、")) 未设档"])
    let tail = enabled.isEmpty ? "已有主张均为停用，可从原启用入口重新设档" : parts.joined(separator: "；")
    return enabled.isEmpty && !unset.isEmpty
        ? "仍接管 \(name)。\(tail)；\(unset.map(\.displayName).joined(separator: "、")) 未设档。"
        : "仍接管 \(name)。\(tail)。"
}

private enum ExitReader {
    case independent(hosts: [AgentHost])
    case candidate([String])
    case otherCopy
    case broken
    case ownUnselected([AgentHost])
    case own

    init(_ entry: EntryImpact, identity: SkillIdentity, selected: Set<AgentHost>) {
        let confirmed = Set(entry.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)).sorted()
        let candidates = entry.hostImpacts.compactMap { impact -> String? in
            if case .candidate(let runtime, let version) = impact.reach { return "\(impact.host.displayName) \(runtime) \(version)" }
            return nil
        }
        if entry.registrations.contains(where: { $0.identity == identity }) {
            self = selected.isDisjoint(with: confirmed) ? .ownUnselected(confirmed) : .own
        } else if entry.canonicalTarget == nil {
            self = .broken
        } else if entry.identity != identity {
            self = .otherCopy
        } else if confirmed.isEmpty {
            self = .candidate(candidates)
        } else {
            self = .independent(hosts: confirmed)
        }
    }

    func note(_ name: String, _ entry: EntryImpact) -> (String, Bool)? {
        let candidates = entry.hostImpacts.compactMap { impact -> String? in
            if case .candidate(let runtime, let version) = impact.reach { return "\(impact.host.displayName) \(runtime) \(version)" }
            return nil
        }
        let extra = candidates.isEmpty ? "" : " · 候选（不计安装）\(candidates.joined(separator: "、"))"
        switch self {
        case .independent(let hosts):
            return ("独立入口 · \(hosts.map(\.displayName).joined(separator: "、")) 仍可能调用 \(name) · 未改动\(extra)", true)
        case .candidate(let list): return ("仅版本候选（不计安装）· \(list.joined(separator: "、"))", false)
        case .otherCopy: return ("同名独立副本 · 不属于 \(name)，不计入残留", false)
        case .broken: return ("断链 · 目标缺失，不可调用 · 保持原样", false)
        case .ownUnselected(let hosts):
            return ("\(hosts.map(\.displayName).joined(separator: "、")) 的受管入口 · 未选，正常保留", false)
        case .own: return nil
        }
    }
}

private struct ExitReaderSummary {
    let independent: [EntryImpact]
    let hosts: [AgentHost]
    let broken: [EntryImpact]
    let lines: [(EntryImpact, String, Bool)]

    init(entries: [EntryImpact], identity: SkillIdentity, name: String, selected: Set<AgentHost>) {
        var independent: [EntryImpact] = [], hosts = Set<AgentHost>(), broken: [EntryImpact] = []
        var lines: [(EntryImpact, String, Bool)] = []
        for entry in entries where entry.isInstallation && !entry.isExpectedPath {
            let reader = ExitReader(entry, identity: identity, selected: selected)
            if case .independent(let readers) = reader { independent.append(entry); hosts.formUnion(readers) }
            if case .broken = reader { broken.append(entry) }
            if let (note, warning) = reader.note(name, entry) { lines.append((entry, note, warning)) }
        }
        self.independent = independent
        self.hosts = hosts.sorted()
        self.broken = broken
        self.lines = lines
    }

    func warning(_ name: String, done: Bool) -> String? {
        guard !independent.isEmpty else { return nil }
        let readers = hosts.map(\.displayName).joined(separator: "、")
        return done
            ? "\(readers) 仍可能经 \(independent.count) 个独立入口调用 \(name)，不能确认实际停用。这些入口未改动，请核对原分发入口。"
            : "\(readers) 仍可能经 \(independent.count) 个独立入口调用 \(name)。本次不改动它们，若要停用请核对原分发入口。"
    }
}

private struct ExitReview: View {
    @ObservedObject var model: AppModel
    let preview: ExitPreview
    let dismiss: () -> Void
    @AccessibilityFocusState private var announced: Bool

    var body: some View {
        let changing = Set(preview.impact.hosts.values.joined().compactMap { item -> String? in
            if case .withdraw(let entry) = item { entry.asFoundPath } else { nil }
        })
        let selected = Set(preview.impact.scope.selected)
        let readers = ExitReaderSummary(entries: preview.impact.scope.affected.filter { !changing.contains($0.asFoundPath) },
                                        identity: preview.identity, name: preview.displayName, selected: selected)
        let lost = preview.inventory.originals.filter { $0.identity == preview.identity && !$0.isAvailable }
        Text(preview.intent.action(preview.displayName)).font(DesignTokens.Fonts.heading)
            .accessibilityFocused($announced)
        if preview.intent == .release {
            if lost.isEmpty {
                Text("保留原件，不恢复旧链接。以后可重新接管。")
            }
            ForEach(lost, id: \.path) { original in
                Text("确认后将失去 \(preview.displayName) 在 \(original.path) 的登记定位和自动维护。")
                    .foregroundStyle(DesignTokens.Status.warning).textSelection(.enabled)
            }
            if !lost.isEmpty, readers.independent.count + readers.broken.count > 0 {
                Text("\(readers.independent.count + readers.broken.count) 个独立旧入口保持原样，解除后 Reefward 不再跟踪或提示它们。")
                    .foregroundStyle(DesignTokens.Status.warning)
            }
        } else {
            let levels = model.readModel.managedSkill(for: preview.identity)?.levelsByHost ?? [:]
            Text("保留库内条目和原件。" + remainingScope(preview.displayName, levels: levels, stopped: selected))
        }
        ForEach(preview.impact.hosts.keys.sorted(), id: \.self) { host in
            Text(hostLine(host, preview.impact.hosts[host, default: []]))
        }
        if changing.isEmpty {
            Text("只待保存登记，本次不写宿主。")
        }
        if let warning = readers.warning(preview.displayName, done: false) {
            Text(warning).foregroundStyle(DesignTokens.Status.warning)
        }
        ExitHandoffs(lines: Self.handoffs(preview))
        ExitDetailToggle(title: "逐宿主差异与完整路径") {
            ExitEntries(entries: preview.impact.scope.affected)
            ExitPlanDetail(plan: preview.impact)
        }
        HStack {
            Spacer()
            Button("取消", action: dismiss)
            Button("重查") { Task { await model.recheckExit() } }.disabled(model.activeRun != nil)
            Button(preview.intent.confirmTitle) { Task { await model.confirmExit() } }
                .buttonStyle(.borderedProminent).disabled(model.activeRun != nil)
        }
        .onAppear { announced = true }
    }

    private func hostLine(_ host: AgentHost, _ items: [WithdrawalItem]) -> String {
        let withdraw = items.filter { if case .withdraw = $0 { true } else { false } }.count
        let retain = items.filter { if case .retain = $0 { true } else { false } }.count
        let blocked = items.filter { if case .blocked = $0 { true } else { false } }.count
        var parts: [String] = []
        if withdraw > 0 { parts.append("撤回 \(withdraw) 项受管产物") }
        if retain > 0 { parts.append("保留 \(retain) 个其他入口") }
        if blocked > 0 { parts.append("\(blocked) 项阻断") }
        return "\(host.displayName) · " + (parts.isEmpty ? "已核实无待撤产物" : parts.joined(separator: "，"))
    }

    static func handoffs(_ preview: ExitPreview) -> [(String, String, Bool)] {
        let ending = preview.impact.endHandoffs
        let kept = Set(preview.record.confirmedSharedLinks ?? []).subtracting(ending)
        return ending.map(\.path).sorted().map { ($0, "将结束此链接的移除授权，链接本身保留", false) }
            + kept.map(\.path).sorted().map { ($0, "此链接的移除授权保持不变", false) }
    }
}

private struct ExitOutcome: View {
    @ObservedObject var model: AppModel
    let report: ExitReport
    let finished: Bool
    let dismiss: () -> Void

    var body: some View {
        let outcomes = report.withdrawal?.hosts.values.joined().map { $0 } ?? []
        let selected = Set(report.preview?.impact.scope.selected ?? [])
        let gone = Set(outcomes.compactMap { outcome -> String? in
            switch outcome {
            case .withdrawn(let entry): entry.asFoundPath
            case .absent(let path): path
            default: nil
            }
        })
        let readers = ExitReaderSummary(
            entries: finished ? (report.preview?.impact.scope.affected ?? []).filter { !gone.contains($0.asFoundPath) } : [],
            identity: report.identity, name: report.displayName, selected: selected
        )
        let lost = (report.preview?.inventory ?? report.inventory).originals.filter { $0.identity == report.identity && !$0.isAvailable }
        Text(headline(residue: !readers.independent.isEmpty, lost: !lost.isEmpty)).font(DesignTokens.Fonts.heading)
        if case .disabled(let hosts) = report.registration {
            Text(remainingScope(report.displayName, levels: report.levelsByHost, stopped: hosts))
        }
        if let recovery = report.recovery {
            Text(recovery).foregroundStyle(DesignTokens.Status.warning).textSelection(.enabled)
        }
        if let warning = readers.warning(report.displayName, done: true) {
            Text(warning).foregroundStyle(DesignTokens.Status.warning)
        }
        if report.registration == .released, !lost.isEmpty {
            Text("原件定位已移除" + (readers.broken.isEmpty ? "。" : "，\(readers.broken.count) 个旧入口仍断开。") + "请核对原分发入口。")
                .foregroundStyle(DesignTokens.Status.warning)
        } else if report.registration != .released {
            ForEach(lost, id: \.path) { original in
                Text("原件失联 · \(original.path) · \(original.recovery ?? "")").foregroundStyle(DesignTokens.Status.warning)
                    .textSelection(.enabled)
            }
        }
        if let handoff = report.handoffRecovery {
            Text(handoff).foregroundStyle(DesignTokens.Status.warning)
        }
        ExitDetailToggle(title: "详情") {
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                Text("登记 · \(registration)")
                if !report.levelsByHost.isEmpty {
                    Text("档位 · " + report.levelsByHost.sorted { $0.key < $1.key }
                        .map { "\($0.key.displayName) \($0.value.displayName)" }.joined(separator: "、"))
                }
                ExitHandoffs(lines: handoffs)
                ForEach(outcomes.indices, id: \.self) { index in ExitOutcomeLine(outcome: outcomes[index]) }
                ForEach(readers.lines.indices, id: \.self) { index in
                    let line = readers.lines[index]
                    ExitPathLine(path: line.0.asFoundPath, note: line.1, warning: line.2)
                }
                if report.registration == .released {
                    ForEach(lost, id: \.path) { original in
                        ExitPathLine(path: original.path, note: "失联原件 · 登记定位已移除")
                    }
                }
                if !finished, let plan = report.preview?.impact {
                    ExitPlanDetail(plan: plan)
                }
                ForEach(hints, id: \.asFoundPath) { hint in
                    ExitPathLine(path: hint.asFoundPath, note: "宿主级旧线索 · \(hint.hostImpacts.map(\.host.displayName).joined(separator: "、")) · 不归属单个技能，不作为来源或写权 · \(hint.recovery ?? "分发方 Unknown")")
                }
                ExitObservations(model: model, report: report)
            }
        }
        HStack {
            Spacer()
            if !finished || report.registration == .unverified {
                Button("重查") { Task { await model.recheckExit() } }.disabled(model.activeRun != nil)
            }
            Button("关闭", action: dismiss)
        }
    }

    private func headline(residue: Bool, lost: Bool) -> String {
        switch report.registration {
        case .released: lost ? "已解除 \(report.displayName) 的管理，原件仍失联。" : "已解除 \(report.displayName) 的管理，原件已保留。"
        case .disabled(let hosts):
            residue
                ? "已撤回 \(report.displayName) 在 \(hosts.sorted().map(\.displayName).joined(separator: "、")) 上的受管入口，旧链仍可能被调用。"
                : "已停用 \(report.displayName) 在 \(hosts.sorted().map(\.displayName).joined(separator: "、")) 上的入口。"
        case .unverified: "\(report.displayName) 的登记结果待核实。"
        case .unchanged: report.withdrawal == nil ? "未执行：\(report.intent.action(report.displayName))。" : "未完成：\(report.intent.action(report.displayName))。"
        }
    }

    private var registration: String {
        switch report.registration {
        case .unchanged: "未改变，仍保留原接管关系和档位"
        case .disabled: "已保存停用档位"
        case .released: "已移除接管记录和主张"
        case .unverified: "待核实"
        }
    }

    private var handoffs: [(String, String, Bool)] {
        let still = report.handoffsMayStillRun
        let ended: Set<ManagedSkillRecord.ConfirmedSharedLink> = switch report.registration {
        case .released: Set(report.preview?.record.confirmedSharedLinks ?? [])
        case .disabled: report.preview?.impact.endHandoffs ?? []
        case .unchanged, .unverified: []
        }
        return ended.subtracting(still).map(\.path).sorted().map { ($0, "已结束此链接的移除授权，链接本身保留", false) }
            + still.map(\.path).sorted().map { ($0, "旧链接移除授权仍可能生效，启动或重扫可能移除此旧链", true) }
    }

    private var hints: [EntryImpact] {
        report.inventory.entries.filter { $0.kind == .legacyHint }
    }
}

private struct ExitDetailToggle<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            Label(title, systemImage: expanded ? "chevron.down" : "chevron.right")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "收起\(title)" : title)
        if expanded { content() }
    }
}

private struct ExitObservations: View {
    @ObservedObject var model: AppModel
    let report: ExitReport

    var body: some View {
        let hosts = (report.preview?.impact.scope.selected).map { $0.sorted() } ?? []
        Text("实际调用仍需另开会话独立验证。").foregroundStyle(.secondary)
        ForEach(hosts, id: \.self) { host in
            let surface = model.readModel.surface(
                for: .skill(report.identity), in: SurfaceScope(host: host, version: nil, workspace: "", mode: nil), observations: []
            )
            Text("\(host.displayName) · 首轮隐式 \(text(surface.firstRequest)) · 索引发现 \(text(surface.indexDiscovery)) · 原生点名 \(text(surface.nativeCall))")
        }
    }

    private func text(_ observation: Observation) -> String {
        switch observation {
        case .yes: "是"
        case .no: "否"
        case .unknown: "Unknown"
        }
    }
}

private struct ExitHandoffs: View {
    let lines: [(String, String, Bool)]

    var body: some View {
        ForEach(lines.indices, id: \.self) { index in
            ExitPathLine(path: lines[index].0, note: lines[index].1, warning: lines[index].2)
        }
    }
}

private struct ExitEntries: View {
    let entries: [EntryImpact]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text("关联入口 \(entries.filter { !$0.isExpectedPath }.count) 个 · 全部读者").font(DesignTokens.Fonts.disclosure)
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                let confirmed = Set(entry.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)).sorted()
                let candidates = entry.hostImpacts.compactMap { impact -> String? in
                    if case .candidate(let runtime, let version) = impact.reach {
                        return "\(impact.host.displayName) \(runtime) \(version)"
                    }
                    return nil
                }
                let expected = entry.expectedHosts.sorted().map(\.displayName).joined(separator: "、")
                let readers = entry.isExpectedPath
                    ? "预期路径 · 尚未核实入口"
                    : "读者 \(confirmed.isEmpty ? "无已确认" : confirmed.map(\.displayName).joined(separator: "、"))"
                ExitPathLine(path: entry.asFoundPath,
                             note: readers
                                + (expected.isEmpty ? "" : " · 预期宿主 \(expected)")
                                + (entry.projectRoot.map { " · 工作区 \($0)" } ?? "")
                                + (candidates.isEmpty ? "" : " · 候选（不计安装）\(candidates.joined(separator: "、"))"))
            }
        }
    }
}

private struct ExitPlanDetail: View {
    let plan: WithdrawalPlan

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            ForEach(plan.hosts.keys.sorted(), id: \.self) { host in
                Text(host.displayName).font(DesignTokens.Fonts.disclosure)
                let items = plan.hosts[host, default: []]
                ForEach(items.indices, id: \.self) { index in
                    switch items[index] {
                    case .withdraw(let entry): ExitPathLine(path: entry.asFoundPath, note: "撤回")
                    case .retain(let entry, let reason): ExitPathLine(path: entry.asFoundPath, note: "保留 · \(reason)")
                    case .absent(let path): ExitPathLine(path: path, note: "已确证缺失")
                    case .blocked(let path, let recovery): ExitPathLine(path: path, note: "阻断 · \(recovery)", warning: true)
                    }
                }
            }
        }
    }
}

private struct ExitOutcomeLine: View {
    let outcome: WithdrawalReport.Outcome

    var body: some View {
        switch outcome {
        case .withdrawn(let entry): ExitPathLine(path: entry.asFoundPath, note: "已撤回")
        case .retained(let entry, let reason): ExitPathLine(path: entry.asFoundPath, note: "保留 · \(reason)", warning: true)
        case .absent(let path): ExitPathLine(path: path, note: "已确证缺失")
        case .failed(let path, let recovery): ExitPathLine(path: path, note: "失败 · \(recovery)", warning: true)
        case .notExecuted(let item): ExitPathLine(path: item.path, note: "未执行", warning: true)
        }
    }
}

private extension WithdrawalItem {
    var path: String {
        switch self {
        case .withdraw(let entry), .retain(let entry, _): entry.asFoundPath
        case .absent(let path), .blocked(let path, _): path
        }
    }
}

private struct ExitPathLine: View {
    let path: String
    let note: String
    var warning = false
    @Environment(\.skillSurfacePasteboard) private var pasteboard
    @Environment(\.actionFeedback) private var feedback

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(note).foregroundStyle(warning ? DesignTokens.Status.warning : .primary)
                Text(path).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            }
            Spacer()
            Button("复制") {
                if let feedback {
                    feedback.copyToPasteboard(path, label: "已复制路径", pasteboard: pasteboard)
                } else {
                    let board = pasteboard ?? .general
                    board.clearContents()
                    board.setString(path, forType: .string)
                }
            }
            .controlSize(.small)
            .accessibilityLabel("复制 \(path)")
        }
        .accessibilityElement(children: .contain)
    }
}
