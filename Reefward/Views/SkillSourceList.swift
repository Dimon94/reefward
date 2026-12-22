import SwiftUI


struct SkillSourceList: View {
    @ObservedObject var model: AppModel
    @State private var pending: [SkillIdentity: ExposureLevel] = [:]
    @State private var issues: [SkillIdentity: [String]] = [:]
    @State private var asking: (identity: SkillIdentity, level: ExposureLevel)?
    @State private var approvedSources: Set<SkillSourceKey> = []

    var body: some View {
        let installed = Set(AgentHost.allCases.filter { model.availability(for: $0) == .installed })
        ScrollView {
            LazyVStack(alignment: .leading, spacing: DesignTokens.Space.section) {
                ForEach(model.readModel.sources) { source in
                    VStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                        Text(source.displayName).font(DesignTokens.Fonts.heading)
                        ForEach(source.skills) { row($0, installed: installed) }
                    }
                    .padding(DesignTokens.Space.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.Surface.card, in: .rect(cornerRadius: DesignTokens.Radius.card))
                }
            }
            .padding(DesignTokens.Space.sheetPadding)
        }
    }

    @ViewBuilder
    private func row(_ skill: SkillDirectoryEntry, installed: Set<AgentHost>) -> some View {
        let levels = levels(of: skill, installed: installed)
        HStack(spacing: DesignTokens.Space.row) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                Text(skill.displayName).font(DesignTokens.Fonts.rowTitle)
                if let description = model.readModel.descriptionsByPath[skill.canonicalPath] {
                    Text(description).font(DesignTokens.Fonts.caption)
                        .foregroundStyle(DesignTokens.Status.neutral).lineLimit(1)
                }
            }
            Spacer()
            Picker("\(skill.displayName) 的用法", selection: Binding<ExposureLevel?>(
                get: { pending[skill.id] ?? summary(of: levels) },
                set: { if let level = $0 { change(skill.id, to: level, levels: levels) } }
            )) {
                if summary(of: levels) == nil { Text("不一致").tag(ExposureLevel?.none) }
                ForEach(ExposureLevel.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(installed.isEmpty || pending[skill.id] != nil)
        }
        if let asking, asking.identity == skill.id {
            HStack(spacing: DesignTokens.Space.row) {
                Text("其他工具也在用这份文件。Reefward 会保留它，只改你选的 AI。")
                Spacer()
                Button("取消") { self.asking = nil }
                Button("继续") {
                    approvedSources.insert(skill.id.sourceKey)
                    self.asking = nil
                    change(skill.id, to: asking.level, levels: levels)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(DesignTokens.Fonts.caption)
        }
        ForEach(issues[skill.id] ?? [], id: \.self) {
            Text($0).font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
        }
    }

    private func levels(of skill: SkillDirectoryEntry, installed: Set<AgentHost>) -> [AgentHost: ExposureLevel] {
        let managed = model.readModel.managedSkill(for: skill.id)?.levelsByHost
        return Dictionary(uniqueKeysWithValues: installed.map { host in
            (host, managed.map { $0[host] ?? .disabled } ?? (skill.hosts.contains(host) ? .direct : .disabled))
        })
    }

    private func summary(of levels: [AgentHost: ExposureLevel]) -> ExposureLevel? {
        let enabled = Set(levels.values).subtracting([.disabled])
        return enabled.isEmpty ? .disabled : enabled.count == 1 ? enabled.first : nil
    }

    private func change(_ identity: SkillIdentity, to level: ExposureLevel, levels: [AgentHost: ExposureLevel]) {
        let enabled = levels.filter { $0.value != .disabled }
        let targets = (enabled.isEmpty ? levels : enabled).mapValues { _ in level }
        issues[identity] = nil
        asking = nil
        pending[identity] = level
        Task {
            let outcome = await model.changeExposure(
                [identity: targets], sharedEntryApproved: approvedSources.contains(identity.sourceKey)
            )
            pending[identity] = nil
            switch outcome {
            case .needsSharedEntryApproval: asking = (identity, level)
            case .finished(let found): issues[identity] = found[identity]
            }
        }
    }
}
