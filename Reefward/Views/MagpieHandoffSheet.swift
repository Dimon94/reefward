import SwiftUI

struct MagpieHandoffRequest: Identifiable {
    let id = UUID()
    let skill: SkillIdentity?
}

struct MagpieHandoffSheet: View {
    @ObservedObject var model: AppModel
    var requested: SkillIdentity? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SkillIdentity?

    private var candidates: [SkillDirectoryEntry] {
        let links = model.readModel.entryInventory.discoveredLinks
        return model.readModel.sources.flatMap(\.skills).filter { skill in
            (requested == nil || requested == skill.id) && model.readModel.canRequestTakeover(for: skill.id) &&
                skill.installations.contains { links[$0.asFoundPath] != nil }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.section) {
            HStack {
                Text("交接 Magpie 原件").font(DesignTokens.Fonts.heading)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("技能原件不在 Magpie 库里、由 Magpie 链接到宿主时，从这里交接。先在 Magpie 停发，Reefward 复核后再接手。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let selected, model.readModel.managedSkill(for: selected)?.handoff != nil {
                Label("已交接 \(model.readModel.skillEntry(for: selected)?.displayName ?? "")", systemImage: "checkmark.circle")
            }
            if let error = model.projectionError {
                Text(error).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    if candidates.isEmpty, selected == nil {
                        Text("没有以链接安装、尚未由 Reefward 管理的技能。").foregroundStyle(.secondary)
                    }
                    ForEach(candidates) { skill in
                        HStack {
                            Text(skill.displayName)
                            Text(skill.canonicalPath).font(DesignTokens.Fonts.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("交接…") {
                                selected = skill.id
                                model.requestTakeover(for: skill.id)
                            }
                            .disabled(model.activeRun != nil)
                            .accessibilityLabel("交接 \(skill.displayName)")
                        }
                        if let preview = model.pendingTakeoverPreview, preview.skillIdentity == skill.id {
                            HandoffReview(model: model, preview: preview)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DesignTokens.Space.section)
        .frame(width: 680, height: 520)
        .overlay(alignment: .bottomTrailing) { ActionFeedbackToastView(feedback: model.feedback) }
        .onAppear {
            guard let requested else { return }
            selected = requested
            model.requestTakeover(for: requested)
        }
        .onDisappear { model.cancelTakeover() }
    }
}

private struct HandoffReview: View {
    @ObservedObject var model: AppModel
    let preview: TakeoverSelectionPreview
    @State private var choosingLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.row) {
            if preview.originalChoices.count > 1 {
                Picker("原件", selection: Binding(get: { preview.selectedOriginal }, set: { path in
                    model.requestTakeover(for: preview.skillIdentity, original: path,
                                          host: preview.host)
                })) {
                    Text("请选择实际原件").tag(String?.none)
                    ForEach(preview.originalChoices, id: \.self) { Text($0).tag(Optional($0)) }
                }
            } else if let path = preview.selectedOriginal {
                Text(path).textSelection(.enabled)
            }
            if preview.selectedOriginal != nil {
                Picker("交接到", selection: Binding(get: { preview.host }, set: { host in
                    model.requestTakeover(for: preview.skillIdentity, original: preview.selectedOriginal, host: host)
                })) {
                    Text("选择一个宿主").tag(AgentHost?.none)
                    ForEach(HostProfiles.all.filter { $0.verificationStatus.isWritable }, id: \.host) {
                        Text($0.host.displayName).tag(Optional($0.host))
                    }
                }
            }
            if let host = preview.host {
                Picker("档位", selection: Binding(get: { preview.level }, set: { level in
                    model.requestTakeover(for: preview.skillIdentity, original: preview.selectedOriginal,
                                          host: host, initialLevel: level)
                })) {
                    ForEach([ExposureLevel.direct, .indexed, .manualOnly], id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            if let impact = preview.installation {
                Text("\(impact.target.level.displayName) · \(impact.target.entryPath)").textSelection(.enabled)
            }
            if let issue = preview.issue {
                Text(issue).foregroundStyle(DesignTokens.Status.error).textSelection(.enabled)
            }
            ForEach(Array((model.magpieHandoff?.entries.isEmpty == false ? [] : preview.entries).enumerated()), id: \.offset) { _, entry in
                Text(entry.asFoundPath).textSelection(.enabled)
                ForEach(entry.hostImpacts) { impact in
                    Text("\(impact.host.displayName) · \(impact.reachDescription) · \(takeoverAuthority(impact.authority))")
                        .foregroundStyle(.secondary)
                }
            }
            if preview.host != nil {
                HStack {
                    Button("核对 Magpie 分发…") { choosingLibrary = true }
                        .fileImporter(isPresented: $choosingLibrary, allowedContentTypes: [.folder]) { result in
                            switch result {
                            case .success(let url):
                                model.feedback.dismiss(dedupeKey: ActionFeedbackImportContext.magpieHandoff.dedupeKey, in: .mainWindow)
                                Task { await model.reviewMagpieHandoff(at: url) }
                            case .failure(let error):
                                model.feedback.presentFileImportError(
                                    error,
                                    context: .magpieHandoff,
                                    scope: .mainWindow,
                                    retry: { choosingLibrary = true }
                                )
                            }
                        }
                        .fileDialogMessage("选择 Magpie 库目录。Reefward 只读取分发事实。")
                    if let handoff = model.magpieHandoff {
                        Button("复核停发") { Task { await model.recheckMagpieStop() } }
                            .disabled(!handoff.state.canRecheckStop)
                    }
                }.disabled(model.activeRun != nil)
                if let handoff = model.magpieHandoff {
                    ForEach(handoff.entries, id: \.self) { row in
                        Text("核对时 · " + row).textSelection(.enabled)
                    }
                    Text(handoff.state.message).textSelection(.enabled)
                    CompatibleReadersDisclosure(model: model, handoff: handoff)
                    Text("取消 Reefward 预览不会撤销你在 Magpie 内已执行的停发。如需恢复，请在 Magpie 内重新启用该宿主。")
                        .foregroundStyle(.secondary)
                }
            }
            if let impact = model.takeoverDiscoveryRuleImpact {
                DiscoveryRuleDisclosure(impact: impact)
            }
            HStack {
                Spacer()
                Button("取消") { model.cancelTakeover() }
                Button("确认交接") { Task { await model.confirmTakeover() } }
                    .buttonStyle(.borderedProminent).disabled(model.magpieHandoff == nil || !model.canConfirmTakeover)
            }
        }
        .font(DesignTokens.Fonts.caption)
        .padding(DesignTokens.Space.cardPadding)
        .reefwardNestedSurface(.inset, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inset))
    }
}

struct CompatibleReadersDisclosure: View {
    @ObservedObject var model: AppModel
    let handoff: MagpieHandoff

    var body: some View {
        if handoff.readers.needsApproval {
            VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
                group("会读取此入口的不支持宿主", handoff.readers.reading)
                group("无法确定是否读取此入口的宿主", handoff.readers.unconfirmed)
                Text("交接后，这些宿主若读取此入口，会看到 Reefward 写入的版本，所选档位也可能影响它们。")
                    .fixedSize(horizontal: false, vertical: true)
                if handoff.preview != nil {
                    Toggle("我已了解以上影响，同意本次交接", isOn: Binding(
                        get: { handoff.approval != nil && handoff.approval == handoff.verifiedStop },
                        set: { model.approveMagpieHandoff($0) }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(model.activeRun != nil || handoff.verifiedStop == nil)
                    if handoff.verifiedStop == nil {
                        Text("复核停发通过后才能确认。").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ hosts: [String]) -> some View {
        if !hosts.isEmpty {
            Text(title).foregroundStyle(DesignTokens.Status.warning)
            ForEach(hosts, id: \.self) { Text($0).textSelection(.enabled) }
        }
    }
}

private func takeoverAuthority(_ authority: Authority) -> String {
    switch authority {
    case .verified(.reefward): "Reefward 分发"
    case .verified(.user): "用户维护"
    case .verified(.external(let name)): name
    case .unknown(let reason), .conflict(let reason): "待核对 · \(reason)"
    }
}

struct DiscoveryRuleDisclosure: View {
    let impact: DiscoveryRuleImpact

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Space.inline) {
            Text("Antigravity 个人规则将添加一行指引")
            Text(impact.file.path).textSelection(.enabled)
            Text(impact.instruction).textSelection(.enabled)
            Text("最后一个技能退出按需搜索时，Reefward 会移除这段指引，保留已有正文。")
        }
        .font(DesignTokens.Fonts.caption)
        .fixedSize(horizontal: false, vertical: true)
    }
}
