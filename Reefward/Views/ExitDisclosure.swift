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

private struct ExitReview: View {
    @ObservedObject var model: AppModel
    let preview: ExitPreview
    let dismiss: () -> Void
    @AccessibilityFocusState private var announced: Bool

    var body: some View {
        let items = preview.impact.hosts.values.joined()
        let withdraw = items.filter { if case .withdraw = $0 { true } else { false } }.count
        let retain = items.filter { if case .retain = $0 { true } else { false } }.count
        let lost = preview.inventory.originals.filter { $0.identity == preview.identity && !$0.isAvailable }
        Text(preview.intent.action(preview.displayName)).font(DesignTokens.Fonts.heading)
            .accessibilityFocused($announced)
        Text(withdraw == 0
             ? "没有待撤回的入口，确认后只更新登记。原件和其他入口保持原样。"
             : "确认后撤回 \(withdraw) 个受管入口，保留 \(retain) 个其他入口。确认前不改动任何文件。")
        ForEach(lost, id: \.path) { original in
            Text("原件失联 · \(original.path)").foregroundStyle(DesignTokens.Status.warning)
        }
        ExitHandoffs(record: preview.record, ending: preview.impact.endHandoffs, stillRunning: [])
        ExitReaders(entries: preview.impact.scope.affected)
        ExitDetailToggle(title: "逐宿主差异与完整路径") {
            ExitPlanDetail(plan: preview.impact)
        }
        HStack {
            Spacer()
            Button("取消", action: dismiss).keyboardShortcut(.cancelAction)
            Button("重查") { Task { await model.recheckExit() } }.disabled(model.activeRun != nil)
            Button(preview.intent.confirmTitle) { Task { await model.confirmExit() } }
                .buttonStyle(.borderedProminent).disabled(model.activeRun != nil)
        }
        .onAppear { announced = true }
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
        let residue = outcomes.compactMap { outcome -> EntryImpact? in
            guard case .retained(let entry, _) = outcome,
                  entry.hostImpacts.contains(where: { selected.contains($0.host) }) else { return nil }
            return entry
        }
        let residueHosts = Set(residue.flatMap(\.hostImpacts).map(\.host)).intersection(selected).sorted()
        let lost = report.inventory.originals.filter { $0.identity == report.identity && !$0.isAvailable }
        Text(headline).font(DesignTokens.Fonts.heading)
        if let recovery = report.recovery {
            Text(recovery).foregroundStyle(DesignTokens.Status.warning).textSelection(.enabled)
        }
        if !residue.isEmpty {
            Text("\(residueHosts.map(\.displayName).joined(separator: "、")) 仍可经 \(residue.count) 个独立入口读取 \(report.displayName)，这些入口未改动。")
                .foregroundStyle(DesignTokens.Status.warning)
        }
        ForEach(lost, id: \.path) { original in
            Text("原件失联 · \(original.path) · \(original.recovery ?? "")").foregroundStyle(DesignTokens.Status.warning)
                .textSelection(.enabled)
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
                ExitHandoffs(record: report.preview?.record, ending: [], stillRunning: report.handoffsMayStillRun)
                ForEach(outcomes.indices, id: \.self) { index in ExitOutcomeLine(outcome: outcomes[index]) }
                if !finished, let plan = report.preview?.impact {
                    ExitPlanDetail(plan: plan)
                }
                ForEach(hints, id: \.asFoundPath) { hint in
                    ExitPathLine(path: hint.asFoundPath, note: "宿主级旧版线索 · 不归属单个技能 · \(hint.recovery ?? "分发方 Unknown")")
                }
                ExitObservations(model: model, report: report)
            }
        }
        HStack {
            Spacer()
            if !finished || report.registration == .unverified {
                Button("重查") { Task { await model.recheckExit() } }.disabled(model.activeRun != nil)
            }
            Button("关闭", action: dismiss).keyboardShortcut(.cancelAction)
        }
    }

    private var headline: String {
        switch report.registration {
        case .released: "已解除 \(report.displayName) 的管理。"
        case .disabled(let hosts):
            "已停用 \(report.displayName) 在 \(hosts.sorted().map(\.displayName).joined(separator: "、")) 上的入口。"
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

    private var hints: [EntryImpact] {
        let hosts = Set(report.preview?.impact.scope.selected ?? [])
        return report.inventory.entries.filter { entry in
            entry.kind == .legacyHint && entry.hostImpacts.contains { hosts.contains($0.host) }
        }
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
    let record: ManagedSkillRecord?
    let ending: Set<ManagedSkillRecord.ConfirmedSharedLink>
    let stillRunning: Set<ManagedSkillRecord.ConfirmedSharedLink>

    var body: some View {
        let kept = Set(record?.confirmedSharedLinks ?? []).subtracting(ending)
        ForEach(ending.map(\.path).sorted(), id: \.self) { path in
            ExitPathLine(path: path, note: "结束旧链接移除授权，链接本身保留")
        }
        ForEach((stillRunning.isEmpty ? kept : stillRunning).map(\.path).sorted(), id: \.self) { path in
            ExitPathLine(path: path, note: "旧链接移除授权仍可能生效，启动或重扫可能完成原交接", warning: true)
        }
    }
}

private struct ExitReaders: View {
    let entries: [EntryImpact]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text("关联入口 \(entries.count) 个 · 全部读者").font(DesignTokens.Fonts.disclosure)
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                let confirmed = Set(entry.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)).sorted()
                let candidates = entry.hostImpacts.compactMap { impact -> String? in
                    if case .candidate(let runtime, let version) = impact.reach {
                        return "\(impact.host.displayName) \(runtime) \(version)"
                    }
                    return nil
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.asFoundPath).font(DesignTokens.Fonts.evidence).truncationMode(.middle).lineLimit(1)
                        .help(entry.asFoundPath)
                    Text("读者 \(confirmed.isEmpty ? "无已确认" : confirmed.map(\.displayName).joined(separator: "、"))")
                    if !candidates.isEmpty {
                        Text("候选（不计安装）\(candidates.joined(separator: "、"))").foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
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

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(note).foregroundStyle(warning ? DesignTokens.Status.warning : .primary)
                Text(path).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            }
            Spacer()
            Button("复制") {
                let board = pasteboard ?? .general
                board.clearContents()
                board.setString(path, forType: .string)
            }
            .controlSize(.small)
            .accessibilityLabel("复制 \(path)")
        }
        .accessibilityElement(children: .contain)
    }
}
