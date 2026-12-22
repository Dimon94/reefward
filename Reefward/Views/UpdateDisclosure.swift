import SwiftUI

func updateConfirmationHeadToTargetText(currentHeadSHA: String, targetSHA: String) -> String {
    "\(currentHeadSHA) → \(targetSHA)"
}

struct PreparedUpdateSheet: View {
    @ObservedObject var model: AppModel
    let batch: PreparedUpdateBatch
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            Text("确认更新 \(batch.ready.count) 项")
                .font(DesignTokens.Fonts.panelTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            ActionFeedbackBannerStack(feedback: model.feedback, scope: .updateConfirmationSheet)
            Text("轮到每份检出时会重新获取上游。只有目标仍是已确认的提交，才会快进。")
                .foregroundStyle(.secondary)
            Text("未选的检出和独立安装保留原样。")
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    ForEach(batch.excluded) { item in
                        UpdateOutcomeRow(item: item, excluded: true)
                    }
                    ForEach(batch.ready) { entry in
                        review(entry)
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { Task { await model.cancelUpdate(batch.id) } }
                    .keyboardShortcut(.cancelAction)
                Button("确认更新 \(batch.ready.count) 项") { confirmBatch() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("update-batch-confirm")
            }
        }
        .padding(DesignTokens.Space.sheetPadding)
        .frame(width: 680, height: 510)
        .background(DesignTokens.Brand.themeBackground)
        .onAppear { titleFocused = true }
        .onDisappear { model.feedback.dismissAll(in: .updateConfirmationSheet) }
    }

    private func confirmBatch() {
        Task {
            do {
                try await model.confirmUpdate(batch.id)
                model.feedback.dismiss(dedupeKey: ActionFeedbackCoordinator.updateErrorKey, in: .updateConfirmationSheet)
            } catch {
                let retry: @MainActor () -> Void = if (error as? UpdateRunContractError) == .invalidRequest {
                    {
                        Task {
                            if model.canStartCheckRun {
                                await model.checkNow()
                            } else {
                                await model.rescan()
                            }
                        }
                    }
                } else {
                    { confirmBatch() }
                }
                model.feedback.presentUpdateError(
                    error,
                    action: .confirm,
                    scope: .updateConfirmationSheet,
                    retry: retry
                )
            }
        }
    }

    private func review(_ entry: PreparedCheckoutUpdate) -> some View {
        let plan = entry.plan
        let projection = entry.impact.projection
        let hosts = Set(projection.entries.keys.map(\.host) + projection.preserved.map(\.host))
            .union(entry.impact.linkedEntries.flatMap(\.hosts)).sorted()
        return VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            LabeledContent("\(plan.behindCount) 个新提交") {
                Text(plan.branchName).foregroundStyle(.secondary)
            }
            Text(entry.id).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            Text(plan.affectedSkills.map(\.displayName).joined(separator: "、"))
            Text(hosts.isEmpty ? "无关联宿主" : hosts.map(\.displayName).joined(separator: "、"))
                .foregroundStyle(.secondary)
            PreservedUpdateEntries(conflicts: projection.preserved, members: plan.affectedSkills, phase: .preview)
            UpdateChangeSummarySection(summary: plan.changeSummary, behindCount: plan.behindCount)
            DisclosureGroup("查看版本与入口详情") {
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(plan.upstreamRefName)
                    Text(updateConfirmationHeadToTargetText(currentHeadSHA: plan.currentHeadSHA, targetSHA: plan.targetSHA))
                    ForEach(projection.entries.keys.sorted { $0.entryPath < $1.entryPath }, id: \.self) { entry in
                        Text("\(entry.host.displayName) · \(entry.entryPath)/SKILL.md")
                    }
                    ForEach(entry.impact.linkedEntries.sorted { $0.path < $1.path }, id: \.self) { link in
                        Text("\(link.hosts.sorted().map(\.displayName).joined(separator: "、")) · \(link.path)")
                    }
                }
                .font(DesignTokens.Fonts.evidence)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }
}

struct UpdateResultsView: View {
    @ObservedObject var model: AppModel
    let report: UpdateBatchResult

    var body: some View {
        let failures = report.items.filter {
            if case .failed = $0.outcome { return true }
            return false
        }
        let completed = report.items.filter {
            if case .success = $0.outcome { return true }
            return false
        }
        let cancelled = report.items.filter {
            if case .cancelled = $0.outcome { return true }
            return false
        }
        let hostIssues = !report.projectionConflicts.isEmpty || report.projectionError != nil
        let needsAttention = !failures.isEmpty || hostIssues || report.scanFailure != nil
        let heading = needsAttention ? "更新结果 · 需要处理" : !cancelled.isEmpty ? "已取消更新" : "更新结果"
        VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
            HStack {
                Label(heading, systemImage: needsAttention ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(DesignTokens.Fonts.heading)
                Text("Git 成功 \(completed.count) / \(report.items.count) 项")
                    .foregroundStyle(.secondary)
                Spacer()
                if completed.count != report.items.count {
                    Button("重新检查") { Task { await model.checkNow() } }
                        .disabled(!model.canStartCheckRun)
                }
                Button("收起结果") { model.dismissUpdateResult() }
            }
            ForEach(failures) { UpdateOutcomeRow(item: $0) }
            if !completed.isEmpty {
                let indexIssues = report.projectionConflicts.filter(\.concernsIndex).count
                let projectionIssues = report.projectionConflicts.filter { !$0.concernsIndex }.count
                let projection = projectionIssues > 0 || report.projectionError != nil ? "投影有待处理项" :
                    report.projectionCount == 0 ? "无待刷新入口" : "投影已刷新"
                let index = indexIssues > 0 || report.projectionError != nil ? "索引有待处理项" :
                    report.projectionCount == 0 ? "索引未变更" : "索引核对已完成"
                Text("\(projection) · \(index)")
            }
            if let error = report.projectionError {
                Label(error, systemImage: "exclamationmark.triangle")
            }
            PreservedUpdateEntries(conflicts: report.projectionConflicts,
                                   members: completed.flatMap { $0.plan?.affectedSkills ?? [] }, phase: .finished)
            if let scan = report.scanFailure {
                Label("扫描\(scan.outcome == .partial ? "不完整" : "失败")（\(scan.issueCount) 个问题）。请处理扫描问题后重新扫描。",
                      systemImage: "exclamationmark.triangle")
            }
            if hostIssues || report.scanFailure != nil {
                Button("重新扫描") { Task { await model.rescan() } }
                    .disabled(model.activeRun != nil)
                    .accessibilityIdentifier("update-rescan")
            }
            DisclosureGroup("查看逐项结果") {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    ForEach(report.items.filter { item in !failures.contains(item) }) { UpdateOutcomeRow(item: $0) }
                    if report.scanFailure == nil { Text("完整扫描已完成。") }
                    Text("宿主实际调用 · Unknown").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .reefwardGlassSurface(.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
    }
}

private struct UpdateOutcomeRow: View {
    let item: UpdateCheckoutResult
    var excluded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
            Text(item.checkoutPath).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
            switch item.outcome {
            case .success(_, let sha):
                Label("Git 已更新", systemImage: "checkmark.circle")
                DisclosureGroup("查看更新后的版本") {
                    Text(sha).font(DesignTokens.Fonts.evidence).textSelection(.enabled)
                }
            case .upToDate:
                Label(excluded ? "本次不更新 · 已是最新" : "已是最新", systemImage: "checkmark.circle")
            case .cancelled:
                Label(UpdateResult.cancellationConsequence, systemImage: "minus.circle")
            case .failed(let failure):
                let reason = failure.changedImpact ? "入口影响已变化" : failure.blockingState?.displayName ?? failure.displayName
                Label(excluded ? "本次不更新 · \(reason)" : reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.Status.error)
                Text(failure.recoveryDirection).foregroundStyle(.secondary)
                if let plan = item.plan, let tip = failure.actualTipSHA {
                    DisclosureGroup("查看版本变化") {
                        VStack(alignment: .leading) {
                            Text("已确认 \(plan.targetSHA)")
                            Text("新目标 \(tip)")
                        }
                        .font(DesignTokens.Fonts.evidence).textSelection(.enabled)
                    }
                }
                if failure.reason == .verificationFailed {
                    DisclosureGroup("查看实际 HEAD") {
                        Text(failure.actualHeadSHA ?? "Unknown").font(DesignTokens.Fonts.evidence).textSelection(.enabled)
                    }
                }
                PreservedUpdateEntries(conflicts: failure.projectionConflicts,
                                       members: item.plan?.affectedSkills ?? [], phase: .stopped)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PreservedUpdateEntries: View {
    enum Phase { case preview, stopped, finished }
    let conflicts: [HostProjectionConflict]
    let members: [UpdateAffectedSkill]
    let phase: Phase

    var body: some View {
        let issues = Array(Set(conflicts))
        ForEach(Set(issues.map(\.host)).sorted(), id: \.self) { host in
            let paths = issues.filter { $0.host == host }.sorted { $0.targetPath < $1.targetPath }
            let files = paths.filter { $0.reason == .projectionBodyModified || $0.reason == .projectionBodyUnverified }
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                if !files.isEmpty {
                    Label("\(host.displayName) \(phase == .preview ? "将保留" : "已保留") \(files.count) 份现有文件",
                          systemImage: "shield.lefthalf.filled")
                        .font(DesignTokens.Fonts.heading)
                    Text(phase == .preview ? "原件照常更新。以下文件会保留。" :
                            phase == .stopped ? "确认后发现改动，本次已停止更新这份原件。" : "原件已更新。以下正文保留，可核实的旧索引行一并保留。")
                    ForEach(files, id: \.self) { file in
                        let name = members.first { $0.identity == file.skillIdentity }?.displayName
                            ?? file.skillIdentity.repositoryRelativePath
                        Text("\(name) · \(file.reason == .projectionBodyModified ? "正文已手改" : "缺少生成记录，无法核实是否改过")")
                    }
                }
                ForEach(paths.filter { !files.contains($0) }, id: \.self) { issue in
                    Label("\(host.displayName) · \(issue.recoverySuggestion)", systemImage: "exclamationmark.triangle")
                }
                DisclosureGroup("查看文件位置与恢复步骤") {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        ForEach(paths, id: \.self) { issue in
                            Text(issue.targetPath).font(DesignTokens.Fonts.evidence)
                        }
                        if !files.isEmpty {
                            Text("先保留需要的编辑，核对原件与接管关系。将整个旧投影目录移出宿主扫描范围，再点「重新扫描」从原件重建。旧目录留在原位时仍会受阻。")
                        }
                    }
                    .textSelection(.enabled)
                }
            }
            .font(DesignTokens.Fonts.caption)
            .padding(DesignTokens.Space.block)
            .frame(maxWidth: .infinity, alignment: .leading)
            .reefwardGlassSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card))
        }
    }
}

private struct UpdateChangeSummarySection: View {
    private static let maxDisplayedFiles = 12

    let summary: UpdateChangeSummary?
    let behindCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            if let summary {
                HStack(spacing: DesignTokens.Space.block) {
                    Text("变更摘要")
                        .font(DesignTokens.Fonts.caption)
                        .fontWeight(.semibold)
                    if !summary.changedFiles.isEmpty {
                        Text("\(summary.changedFiles.count) 个文件（+\(summary.totalInsertions) / -\(summary.totalDeletions)）")
                            .font(DesignTokens.Fonts.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    if summary.hasSkillDocumentChanges {
                        Text("含 SKILL.md 变更")
                            .font(DesignTokens.Fonts.captionSmall)
                            .foregroundStyle(DesignTokens.Status.warning)
                            .padding(.horizontal, DesignTokens.Space.row)
                            .padding(.vertical, DesignTokens.Space.tight)
                            .reefwardTintedSurface(DesignTokens.Status.warning, in: Capsule())
                    }
                    Spacer()
                    if let compareURL = summary.compareURL {
                        Link("在 GitHub 查看对比", destination: compareURL)
                            .font(DesignTokens.Fonts.caption)
                            .help(compareURL.absoluteString)
                    }
                }
                if summary.commits.isEmpty {
                    Text("未读取到提交主题。")
                        .font(DesignTokens.Fonts.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                        ForEach(Array(summary.commits.enumerated()), id: \.offset) { _, commit in
                            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.row) {
                                Text(commit.shortHash)
                                    .font(DesignTokens.Fonts.evidence)
                                    .foregroundStyle(.secondary)
                                Text(commit.subject)
                                    .font(DesignTokens.Fonts.caption)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: DesignTokens.Space.inline)
                                Text(shortDate(commit.authorDate))
                                    .font(DesignTokens.Fonts.captionSmall)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                if summary.isTruncated {
                    Text("仅展示最近 \(summary.commits.count) 条提交，共 \(behindCount) 条新提交。")
                        .font(DesignTokens.Fonts.captionSmall)
                        .foregroundStyle(.secondary)
                }
                if !summary.changedFiles.isEmpty {
                    let orderedFiles = summary.changedFiles.sorted { lhs, rhs in
                        if lhs.isSkillDocument != rhs.isSkillDocument {
                            return lhs.isSkillDocument
                        }
                        return lhs.path < rhs.path
                    }
                    let displayedFiles = Array(orderedFiles.prefix(Self.maxDisplayedFiles))
                    Divider()
                    VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        ForEach(Array(displayedFiles.enumerated()), id: \.offset) { _, file in
                            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Space.row) {
                                Text(file.status)
                                    .font(DesignTokens.Fonts.evidence)
                                    .foregroundStyle(file.isSkillDocument ? DesignTokens.Status.warning : .secondary)
                                Text(file.path)
                                    .font(DesignTokens.Fonts.evidence)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if file.isSkillDocument {
                                    Text("SKILL.md")
                                        .font(DesignTokens.Fonts.captionSmall)
                                        .foregroundStyle(DesignTokens.Status.warning)
                                }
                                Spacer(minLength: DesignTokens.Space.inline)
                                Text(fileStatText(file))
                                    .font(DesignTokens.Fonts.captionSmall)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        if orderedFiles.count > displayedFiles.count {
                            Text("另有 \(orderedFiles.count - displayedFiles.count) 个变更文件。")
                                .font(DesignTokens.Fonts.captionSmall)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Label("提交详情暂不可用，可展开下方查看版本与入口详情。", systemImage: "info.circle")
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(DesignTokens.Space.block)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reefwardGlassSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
    }

    private func shortDate(_ isoDate: String) -> String {
        if let tIndex = isoDate.firstIndex(of: "T") {
            return String(isoDate[..<tIndex])
        }
        return isoDate
    }

    private func fileStatText(_ file: UpdateChangedFileSummary) -> String {
        guard let insertions = file.insertions, let deletions = file.deletions else {
            return "二进制"
        }
        return "+\(insertions) / -\(deletions)"
    }
}
