import SwiftUI

struct SkillSourceList: View {
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var openSources: Set<SkillSourceKey> = []
    @State private var openSkills: Set<SkillIdentity> = []
    @State private var pending: ExposureChanges = [:]
    @State private var issues: [SkillIdentity: [String]] = [:]
    @State private var asking: SharedEntryQuestion?
    @State private var approvedSources: Set<SkillSourceKey> = []
    @State private var toast: ExposureToast?
    @State private var showsGuide = false

    typealias ExposureChanges = [SkillIdentity: [AgentHost: ExposureLevel]]

    private struct SharedEntryQuestion {
        let source: SkillSourceKey
        let changes: ExposureChanges
        let message: String
    }

    private struct ExposureToast: Identifiable {
        let id = UUID()
        let message: String
        let source: SkillSourceKey
        let undo: ExposureChanges
    }

    private var hosts: [AgentHost] { AgentHost.allCases.filter { model.availability(for: $0) == .installed } }

    var body: some View {
        let hosts = hosts
        let sources = visibleSources
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.Space.block) {
                TextField("搜索技能", text: $query, prompt: Text("搜索 \(model.readModel.totalSkillNodeCount) 个技能"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                Spacer()
            }
            .padding(DesignTokens.Space.cardPadding)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.Space.block) {
                    if sources.isEmpty, !query.isEmpty {
                        Text("没有找到“\(query)”。").foregroundStyle(.secondary)
                    }
                    ForEach(sources, id: \.source.id) { card($0.source, skills: $0.skills, hosts: hosts) }
                }
                .padding(DesignTokens.Space.toastHorizontal)
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .sheet(isPresented: $showsGuide) { ExposureGuide() }
    }

    private var visibleSources: [(source: SkillSourceItem, skills: [SkillDirectoryEntry])] {
        model.readModel.sources.compactMap { source in
            let skills = source.skills.filter { skill in
                query.isEmpty || [source.displayName, skill.displayName, summary(of: skill)]
                    .contains { $0.localizedCaseInsensitiveContains(query) }
            }
            return skills.isEmpty ? nil : (source, skills)
        }
    }

    private func summary(of skill: SkillDirectoryEntry) -> String {
        model.readModel.descriptionsByPath[skill.canonicalPath] ?? ""
    }

    private func card(_ source: SkillSourceItem, skills: [SkillDirectoryEntry], hosts: [AgentHost]) -> some View {
        let single = source.skills.count == 1
        let isOpen = openSources.contains(source.id) || (!query.isEmpty && !single)
        return VStack(alignment: .leading, spacing: 0) {
            row(
                source.displayName, detail: single ? summary(of: source.skills[0]) : "\(source.skills.count) 个技能",
                source: source.id, skills: source.skills, hosts: hosts, isOpen: isOpen
            ) { openSources.formSymmetricDifference([source.id]) }
            if let asking, asking.source == source.id { question(asking) }
            if single { issueLines(source.skills[0]) }
            if isOpen {
                if single {
                    hostRows(source.skills[0], source: source.id, hosts: hosts)
                } else {
                    ForEach(skills) { skill in
                        Divider()
                        row(
                            skill.displayName, detail: summary(of: skill), source: source.id, skills: [skill],
                            hosts: hosts, isOpen: openSkills.contains(skill.id)
                        ) { openSkills.formSymmetricDifference([skill.id]) }
                            .padding(.leading, DesignTokens.Size.childIndent)
                        issueLines(skill)
                        if openSkills.contains(skill.id) { hostRows(skill, source: source.id, hosts: hosts) }
                    }
                }
            } else if !single {
                ForEach(source.skills.filter { issues[$0.id] != nil }) { issueLines($0, named: true) }
            }
        }
        .background(DesignTokens.Surface.card, in: .rect(cornerRadius: DesignTokens.Radius.card))
    }

    private func row(
        _ title: String, detail: String, source: SkillSourceKey, skills: [SkillDirectoryEntry],
        hosts: [AgentHost], isOpen: Bool, toggleOpen: @escaping () -> Void
    ) -> some View {
        let waiting = skills.contains { pending[$0.id] != nil }
        return HStack(spacing: DesignTokens.Space.block) {
            VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                Text(title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty {
                    Text(detail).font(DesignTokens.Fonts.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture(perform: toggleOpen)
            ExposureLevelMenu(
                subject: title, level: level(of: skills, hosts: hosts), isWaiting: waiting,
                choose: { set($0, title: title, source: source, skills: skills, hosts: hosts) },
                openGuide: { showsGuide = true }
            )
            .disabled(hosts.isEmpty)
            HStack(spacing: DesignTokens.Space.inline) {
                ForEach(hosts, id: \.self) { host in
                    HostToggle(subject: title, host: host, isOn: isOn(skills, host: host), isWaiting: waiting) {
                        toggle(host, title: title, source: source, skills: skills)
                    }
                }
            }
            Button(action: toggleOpen) {
                Image(systemName: "chevron.right").rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 22, height: 28).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(isOpen ? "收起" : "展开") \(title)")
        }
        .padding(.horizontal, DesignTokens.Space.cardPadding)
        .padding(.vertical, DesignTokens.Space.row)
        .frame(minHeight: 46)
    }

    private func hostRows(_ skill: SkillDirectoryEntry, source: SkillSourceKey, hosts: [AgentHost]) -> some View {
        VStack(spacing: DesignTokens.Space.row) {
            ForEach(hosts, id: \.self) { host in
                HStack(spacing: DesignTokens.Space.block) {
                    HostLogo(host: host)
                    Text(host.displayName)
                    Spacer()
                    ExposureLevelMenu(
                        subject: "\(skill.displayName) · \(host.displayName)", level: level(skill, host: host),
                        isWaiting: pending[skill.id]?[host] != nil,
                        choose: {
                            request([skill.id: [host: $0]], source: source,
                                    message: "\(skill.displayName) · \(host.displayName) 已设为\($0.displayName)")
                        },
                        openGuide: { showsGuide = true }
                    )
                }
            }
        }
        .padding(DesignTokens.Space.cardPadding)
        .padding(.leading, DesignTokens.Size.childIndent)
    }

    private func question(_ question: SharedEntryQuestion) -> some View {
        HStack(spacing: DesignTokens.Space.block) {
            Text("其他工具也在用这份文件。Reefward 会保留它，只改你选的 AI。")
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("取消") { asking = nil }
            Button("继续") {
                approvedSources.insert(question.source)
                asking = nil
                request(question.changes, source: question.source, message: question.message)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(DesignTokens.Space.cardPadding)
    }

    private func issueLines(_ skill: SkillDirectoryEntry, named: Bool = false) -> some View {
        ForEach(issues[skill.id] ?? [], id: \.self) { issue in
            Text(named ? "\(skill.displayName)：\(issue)" : issue)
                .font(DesignTokens.Fonts.caption).foregroundStyle(DesignTokens.Status.warning)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, DesignTokens.Space.cardPadding)
                .padding(.bottom, DesignTokens.Space.row)
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: DesignTokens.Space.section) {
                Text(toast.message)
                Button("撤销") {
                    self.toast = nil
                    request(toast.undo, source: toast.source, message: nil)
                }
            }
            .padding(.horizontal, DesignTokens.Space.toastHorizontal)
            .padding(.vertical, DesignTokens.Space.toastVertical)
            .background(DesignTokens.Surface.toastBackground, in: .rect(cornerRadius: DesignTokens.Radius.card))
            .overlay { RoundedRectangle(cornerRadius: DesignTokens.Radius.card).strokeBorder(DesignTokens.Surface.toastStroke) }
            .padding(DesignTokens.Space.toastMargin)
            .task(id: toast.id) {
                guard (try? await Task.sleep(for: .seconds(6))) != nil else { return }
                self.toast = nil
            }
        }
    }

    private func level(_ skill: SkillDirectoryEntry, host: AgentHost) -> ExposureLevel {
        if let managed = model.readModel.managedSkill(for: skill.id) { return managed.levelsByHost[host] ?? .disabled }
        return skill.hosts.contains(host) ? .direct : .disabled
    }

    private func level(of skills: [SkillDirectoryEntry], hosts: [AgentHost]) -> ExposureLevel? {
        let enabled = Set(skills.flatMap { skill in hosts.map { level(skill, host: $0) } }).subtracting([.disabled])
        return enabled.isEmpty ? .disabled : enabled.count == 1 ? enabled.first : nil
    }

    private func isOn(_ skills: [SkillDirectoryEntry], host: AgentHost) -> Bool? {
        let states = Set(skills.map { level($0, host: host) != .disabled })
        return states.count == 1 ? states.first : nil
    }

    private func set(
        _ target: ExposureLevel, title: String, source: SkillSourceKey,
        skills: [SkillDirectoryEntry], hosts: [AgentHost]
    ) {
        var changes: ExposureChanges = [:]
        for skill in skills {
            let allOff = hosts.allSatisfy { level(skill, host: $0) == .disabled }
            for host in hosts where allOff || level(skill, host: host) != .disabled {
                changes[skill.id, default: [:]][host] = target
            }
        }
        request(changes, source: source, message: "\(title) 已设为\(target.displayName)")
    }

    private func toggle(_ host: AgentHost, title: String, source: SkillSourceKey, skills: [SkillDirectoryEntry]) {
        let enabling = isOn(skills, host: host) != true
        var changes: ExposureChanges = [:]
        for skill in skills where (level(skill, host: host) == .disabled) == enabling {
            changes[skill.id] = [host: enabling ? model.readModel.restoredLevel(for: skill.id, host: host) : .disabled]
        }
        request(changes, source: source, message: "\(title) · \(host.displayName) 已\(enabling ? "启用" : "停用")")
    }

    private func request(_ requested: ExposureChanges, source: SkillSourceKey, message: String?) {
        var changes: ExposureChanges = [:]
        var previous: ExposureChanges = [:]
        for (identity, targets) in requested {
            guard let skill = model.readModel.skillEntry(for: identity) else { continue }
            for (host, target) in targets where level(skill, host: host) != target {
                changes[identity, default: [:]][host] = target
                previous[identity, default: [:]][host] = level(skill, host: host)
            }
        }
        guard !changes.isEmpty else { return }
        asking = nil
        toast = nil
        for identity in changes.keys { issues[identity] = nil }
        pending.merge(changes) { $1 }
        Task {
            let outcome = await model.changeExposure(changes, sharedEntryApproved: approvedSources.contains(source))
            for identity in changes.keys { pending[identity] = nil }
            switch outcome {
            case .needsSharedEntryApproval:
                asking = SharedEntryQuestion(source: source, changes: changes, message: message ?? "已撤销")
            case .finished(let found):
                issues.merge(found) { $1 }
                let undo = previous.filter { found[$0.key] == nil }
                if let message, !undo.isEmpty { toast = ExposureToast(message: message, source: source, undo: undo) }
            }
        }
    }
}
