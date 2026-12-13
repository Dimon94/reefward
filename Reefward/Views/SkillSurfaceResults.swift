import SwiftUI

func distinctPathLabel(_ path: String, among paths: Set<String>, minimumComponents: Int = 3) -> String {
    let parts = (path as NSString).pathComponents
    let otherParts = paths.subtracting([path]).map { ($0 as NSString).pathComponents }
    var count = minimumComponents
    while count < parts.count - 1 && otherParts.contains(where: { $0.suffix(count).elementsEqual(parts.suffix(count)) }) {
        count += 1
    }
    return count < parts.count - 1 ? "…/" + parts.suffix(count).joined(separator: "/") : path
}

extension SkillSurfaceSheet {
    private struct Problem: Identifiable {
        enum ID: Hashable {
            case message(title: String, recovery: String)
            case indexRow(indexPath: String, target: String)
            case entry(EntryImpact.LocationID, recovery: String)
            case authority(host: AgentHost, location: EntryImpact.LocationID)
            case nameConflict(SurfaceReport.NameConflict.ID)
        }

        let id: ID
        let title: String
        let recovery: String
        let path: String?

        init(title: String, recovery: String, path: String? = nil, id: ID? = nil) {
            self.id = id ?? .message(title: title, recovery: recovery)
            self.title = title
            self.recovery = recovery
            self.path = path
        }
    }

    private func problems(_ report: SurfaceReport) -> [Problem] {
        var list: [Problem] = []
        for issue in data.entryInventory.sharedConfigIssues where issue.host == host {
            list.append(Problem(title: "旧配置检查失败 · \(host.displayName) · \(issue.reason.message)",
                                recovery: issue.reason.recovery, path: issue.path))
        }
        if let issue = data.entryInventory.entryIssuesByHost[host] {
            list.append(Problem(title: "\(host.displayName) 入口盘点不完整 · \(issue.reason)", recovery: "核对 \(short(issue.path)) 的访问权限后重查。"))
        }
        if case .unknown(let reason, let recovery, let path?) = report.indexMembership {
            list.append(Problem(title: "\(host.displayName) 技能索引不可读 · \(reason)", recovery: recovery, path: path))
        }
        if report.indexMembership.isManualResidue(for: report.claim) {
            list.append(Problem(title: "\(host.displayName) 技能索引仍收录仅手动技能",
                                recovery: "此路径仍可能通过技能索引被发现。请在「技能索引」核对 \(host.displayName) 的实际索引后重查。"))
        }
        for original in report.originals {
            if let recovery = original.recovery {
                list.append(Problem(title: "原件不可读 · \(short(original.path))", recovery: recovery))
            }
        }
        let indexTargetCounts = Dictionary(report.impacts.compactMap { entry -> (String, Int)? in
            guard entry.recovery != nil, case .indexRow(let target) = entry.kind else { return nil }
            return (target, 1)
        }, uniquingKeysWith: +)
        let indexTargets = Set(indexTargetCounts.keys)
        let entryPaths = Set((report.impacts + report.expectedPaths + report.selectedGaps).map(\.asFoundPath))
        for entry in report.impacts {
            if let recovery = entry.recovery {
                if case .indexRow(let target) = entry.kind {
                    let hosts = indexTargetCounts[target, default: 0] > 1
                        ? entry.hostImpacts.map(\.host).sorted().map { "\($0.displayName) · " }.joined() : ""
                    list.append(Problem(title: "\(kindName(entry.kind)) · \(hosts)\(distinctPathLabel(target, among: indexTargets))",
                                        recovery: recovery, id: .indexRow(indexPath: entry.asFoundPath, target: target)))
                } else {
                    list.append(Problem(title: "\(kindName(entry.kind)) · \(distinctPathLabel(entry.asFoundPath, among: entryPaths))", recovery: recovery,
                                        id: .entry(entry.locationID, recovery: recovery)))
                }
            }
            for impact in entry.hostImpacts.sorted(by: { $0.host < $1.host }) {
                if case .conflict(let reason) = impact.authority {
                    list.append(Problem(title: "\(impact.host.displayName) 分发方冲突 · \(distinctPathLabel(entry.asFoundPath, among: entryPaths))", recovery: reason,
                                        id: .authority(host: impact.host, location: entry.locationID)))
                }
            }
        }
        for group in blockedGroups(report) {
            list.append(Problem(title: "\(group.hosts) 检查受阻 · \(group.parent) 不是目录 · 其下 \(group.children.count) 项未核实",
                                recovery: group.review, path: group.parent))
        }
        let missing = report.expectedPaths.filter { data.entryInventory.blockedParent(of: $0.asFoundPath) == nil }
        for (title, entry) in missing.map({ (expectedPathIssue($0), $0) }) + report.selectedGaps.map({ ("无身份缺口", $0) }) {
            if let recovery = entry.recovery {
                list.append(Problem(title: "\(title) · \(distinctPathLabel(entry.asFoundPath, among: entryPaths))", recovery: recovery,
                                    id: .entry(entry.locationID, recovery: recovery)))
            }
        }
        for dimension in SurfaceObservation.Dimension.allCases where report.deviations.contains(dimension) {
            list.append(Problem(title: "\(dimensionName(dimension)) 与主张不符", recovery: "核对可见性主张与该宿主实际入口后重查。"))
        }
        let diagnosedConflicts = report.nameConflicts.compactMap { conflict in
            conflict.diagnostic.map { (conflict, $0) }
        }
        for (conflict, diagnostic) in diagnosedConflicts {
            let title = diagnosedConflicts.count > 1 ? "\(conflict.name) · \(diagnostic.message)" : diagnostic.message
            list.append(Problem(title: title, recovery: "在下方「同名入口」核对 \(host.displayName) 实际读取的路径。",
                                id: .nameConflict(conflict.id)))
        }
        return list
    }

    func expectedPathIssue(_ entry: EntryImpact) -> String {
        let reason: HostProjectionConflict.Reason = entry.kind == .ruleSegment ? .discoveryRuleMissing : .projectionMissing
        guard data.entryInventory.conflicts.contains(where: { $0.targetPath == entry.asFoundPath && $0.reason == reason }) else {
            return "登记路径未核实"
        }
        return entry.kind == .ruleSegment ? "缺受管规则段" : "登记路径缺失"
    }

    private struct BlockedGroup {
        let parent: String
        let hosts: String
        let review: String
        let children: [EntryImpact]
    }

    private func blockedGroups(_ report: SurfaceReport) -> [BlockedGroup] {
        let blocked = report.expectedPaths.compactMap { entry in
            data.entryInventory.blockedParent(of: entry.asFoundPath).map { ($0, entry) }
        }
        return Dictionary(grouping: blocked, by: \.0).sorted { $0.key < $1.key }.map { parent, pairs in
            let children = pairs.map(\.1)
            let hosts = Set(children.flatMap(\.expectedHosts)).sorted().map(\.displayName).joined(separator: "、")
            let review = HostProjectionConflict.Reason.parentPathBlocked(parent).blockedParentReview ?? ""
            return BlockedGroup(parent: parent, hosts: hosts, review: review, children: children)
        }
    }

    @ViewBuilder
    func blockedPaths(_ report: SurfaceReport) -> some View {
        let groups = blockedGroups(report)
        if !groups.isEmpty {
            section("检查受阻 · 其下路径未核实") {
                ForEach(groups, id: \.parent) { group in
                    Text("\(group.hosts) · \(group.parent) 不是目录 · 其下 \(group.children.count) 项 Unknown，不计入口、未确认可达")
                        .foregroundStyle(DesignTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
                    ForEach(group.children, id: \.locationID) { entry in
                        Text("未核实 · \(kindName(entry.kind)) · \(entry.asFoundPath)").foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    func summary(_ report: SurfaceReport) -> some View {
        let found = problems(report)
        let hasCandidate = report.impacts.flatMap(\.hostImpacts).contains { impact in
            guard impact.host == host, case .candidate = impact.reach else { return false }
            return true
        }
        let (headline, icon, tint): (String, String, Color) = switch report.installation {
        case .present: ("\(host.displayName) 在\(scopeName)有已确认入口 · 生效待复核", "checkmark.circle", DesignTokens.Status.ok)
        case .notFound:
            ("\(host.displayName) 在\(scopeName)未发现安装\(hasCandidate ? " · 版本候选待核实" : "")",
             "minus.circle", DesignTokens.Status.neutral)
        case .unknown: ("\(host.displayName) 入口未知 · 盘点不完整", "questionmark.circle", DesignTokens.Status.warning)
        }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            Label(headline, systemImage: icon).font(DesignTokens.Fonts.heading).foregroundStyle(tint)
            if host == .antigravity, let gap = model.unscannedAntigravityPersonalRoutes {
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text("\(gap.runtime) \(gap.version) · 个人旧路径未检查 · 影响 Unknown")
                    ForEach(gap.roots, id: \.self) { root in
                        Text("~/\(root)").font(DesignTokens.Fonts.evidence)
                    }
                    Text("请在原工具 \(gap.runtime) 核对这些路径的配置和实际目标。")
                }
                .foregroundStyle(.secondary)
            }
            ForEach(found) { problem in
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Label(problem.title, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.Status.warning)
                    Text("恢复 · \(problem.recovery)").padding(.leading, DesignTokens.Size.childIndent)
                    if let path = problem.path { pathRow(path).padding(.leading, DesignTokens.Size.childIndent) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: problem.path == nil ? .combine : .contain)
            }
            if nameVerified(report) {
                HStack(spacing: DesignTokens.Space.row) {
                    Text(found.isEmpty ? "下一步 · 在 \(host.displayName) 新开会话输入" : "处理后点「重查」；核实点名可输入")
                        .foregroundStyle(.secondary)
                    Text(report.nativeCommand).font(DesignTokens.Fonts.evidence)
                    copyButton("复制命令", report.nativeCommand)
                    Spacer(minLength: 0)
                }
                .help("Reefward 不执行命令，结果不计入观测。")
            } else {
                Text("命令格式 \(report.nativeCommand) · 实际名称未核实，先核对真实技能名，再按格式输入")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.Surface.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("结论")
    }

    private func nameVerified(_ report: SurfaceReport) -> Bool {
        report.nativeCommand != HostProfiles.all.first { $0.host == host }?.nativeCommand(name: "")
    }

    private var scopeName: String {
        workspace.isEmpty ? "个人范围" : "项目 \((workspace as NSString).lastPathComponent) "
    }

    func facts(_ report: SurfaceReport) -> some View {
        let available = report.originals.filter(\.isAvailable).count
        let discovered = report.originals.isEmpty ? "来源不明 · 无登记原件" : "\(available)/\(report.originals.count) 个可读"
        let installed = switch report.installation {
        case .present: "已安装（\(host.displayName) 已确认入口）"
        case .notFound: "范围内未发现安装"
        case .unknown: "未知 · 入口盘点不完整"
        }
        let claim = switch report.claim {
        case nil: "未设档"
        case .disabled: "已停用"
        case .some(let level): level.displayName
        }
        let reasons = Array(Set([report.firstRequest, report.indexDiscovery, report.nativeCall].compactMap {
            if case .unknown(let reason) = $0 { reason } else { nil }
        })).sorted()
        return section("状态") {
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                fact("宿主程序", "Unknown · 未核实 \(host.displayName) 是否安装及版本")
                fact("已安装", installed)
                fact("可见性主张", claim)
                fact("磁盘收录", membershipTitle(report.indexMembership))
                if let membership = report.originalPathIndexMembership {
                    fact("原路径收录", membershipTitle(membership))
                }
                fact("原件", discovered)
            }
            Divider()
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                observationRow("宿主观测", "期望", Text("实际"), Text("复核方式"))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                observation("首请求注入", report.firstRequest, expected: report.expected?.contains(.firstRequest),
                            deviates: report.deviations.contains(.firstRequest), conflicts: report.conflictingEvidence[.firstRequest, default: []],
                            short: "新会话看首请求",
                            recovery: "新开会话，查看首次请求在工具调用前是否已注入技能。")
                observation("索引发现", report.indexDiscovery, expected: report.expected?.contains(.indexDiscovery),
                            deviates: report.deviations.contains(.indexDiscovery), conflicts: report.conflictingEvidence[.indexDiscovery, default: []],
                            short: "不点名的业务任务",
                            recovery: "另开会话，用不含技能名和路径的业务任务，核对索引命中和独有资源读取。")
                observation("原生点名", report.nativeCall, expected: report.expected?.contains(.nativeCall),
                            deviates: report.deviations.contains(.nativeCall), conflicts: report.conflictingEvidence[.nativeCall, default: []],
                            short: nameVerified(report) ? "只输入点名命令" : "先核实技能名",
                            recovery: nameVerified(report)
                                ? "另开会话，仅输入结论区的点名命令，核对实际路径和独有资源读取。"
                                : "先核对真实技能名，另开会话按命令格式只输入点名，核对实际路径和独有资源读取。")
            }
            ForEach(reasons, id: \.self) { reason in
                Text("Unknown 原因 · \(reason) 三项各自复核，未观测不计生效。").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func membershipTitle(_ membership: SurfaceReport.IndexMembership) -> String {
        switch membership {
        case .included(let mode, _): "已收录 \(modeName(mode))"
        case .notIncluded(let mode): "未收录 \(modeName(mode))"
        case .notGenerated: "未生成 · 此宿主没有按需搜索项"
        case .unknown(let reason, _, _): "未知 · \(reason)"
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.section) {
            Text(title).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }

    private func observation(_ title: String, _ value: Observation, expected: Bool?, deviates: Bool,
                             conflicts: [SurfaceObservation.QualifiedEvidence],
                             short: String, recovery: String) -> some View {
        let expectation = expected.map { $0 ? "期望 是" : "期望 否" } ?? "期望未设档"
        let (actual, detail): (String, String) = switch value {
        case .yes(let ref): ("是", "\(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")")
        case .no(let ref): ("否", "\(ref.sessionAlias) · \(ref.basis) · 实际目标 \(ref.matchedTarget ?? "Unknown")")
        case .unknown(let reason): ("Unknown", reason)
        }
        return VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            observationRow(
                title, expected.map { $0 ? "是" : "否" } ?? "未设档",
                Label(actual, systemImage: deviates ? "exclamationmark.triangle" : actual == "Unknown" ? "questionmark.circle" : "checkmark.circle")
                    .foregroundStyle(deviates ? DesignTokens.Status.warning : actual == "Unknown" ? .secondary : .primary)
                    .help(detail),
                Text(short).foregroundStyle(.secondary).help(recovery)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title) · \(expectation) · \(actual) · \(detail) \(recovery)\(deviates ? " · 与主张不符" : "")")
            ForEach(conflicts, id: \.reference.sessionAlias) { evidence in
                Text(conflictDetail(evidence))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func conflictDetail(_ evidence: SurfaceObservation.QualifiedEvidence) -> String {
        let reference = evidence.reference
        let target: String = switch evidence.target {
        case .path(let path): path
        case .node: "当前条目"
        }
        let matched = reference.matchedTarget == target ? "" : " · 实际目标 \(reference.matchedTarget ?? "Unknown")"
        return """
        已核实 \(evidence.positive ? "是" : "否") · \(reference.sessionAlias) · \(reference.observedAt.formatted())
        核实目标 \(target)\(matched)
        \(reference.basis) · \(reference.location)
        """
    }

    private func observationRow(_ title: String, _ expected: String, _ actual: some View, _ check: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.section) {
            Text(title).frame(width: 72, alignment: .leading)
            Text(expected).frame(width: 48, alignment: .leading)
            actual.frame(width: 96, alignment: .leading)
            check
        }
    }

    private func dimensionName(_ dimension: SurfaceObservation.Dimension) -> String {
        switch dimension {
        case .firstRequest: "首请求注入"
        case .indexDiscovery: "索引发现"
        case .nativeCall: "原生点名"
        }
    }

    private func modeName(_ mode: SkillIndexMode) -> String {
        mode == .catalog ? "静态 catalog.tsv" : "CLI Top-5"
    }
}
