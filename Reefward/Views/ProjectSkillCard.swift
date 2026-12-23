import SwiftUI

struct ProjectSkillCard<FocusTarget: Hashable>: View {
    let group: ProjectSkillGroup
    let hosts: [AgentHost]
    let isExpanded: Bool
    let expandedSkills: Set<String>
    let pendingPaths: Set<String>
    let issueBySkillID: [String: String]
    let focusTarget: (String) -> FocusTarget
    let focusedRow: FocusState<FocusTarget?>.Binding
    let toggleGroup: () -> Void
    let toggleSkill: (String) -> Void
    let openSkill: (SkillDirectoryNode, String) -> Void
    let openSurface: (SkillDirectoryNode, String, String) -> Void
    let openGuide: () -> Void
    let setSkillExposure: (ProjectSkillItem, [AgentHost], ExposureLevel) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            groupHeader
            if isExpanded {
                ForEach(group.skills) { item in
                    skillRows(item)
                }
                PrototypeHairline()
                HStack(spacing: 8) {
                    Text("\(group.rootPath) · 文件留在项目里，用法只在你的电脑上生效")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .prototypeCardSurface()
        .padding(.bottom, DesignTokens.Space.block)
    }

    private var groupHeader: some View {
        HStack(spacing: 10) {
            Button(action: toggleGroup) {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                        Text(group.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(group.skills.count) 个技能")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("项目 \(group.title)，\(group.skills.count) 个技能")

            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
                .onTapGesture(perform: toggleGroup)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
    }

    @ViewBuilder
    private func skillRows(_ item: ProjectSkillItem) -> some View {
        let skillOpen = expandedSkills.contains(item.id)
        let isWaiting = pendingPaths.contains(item.canonicalPath)
        let controllableHosts = hosts.filter { host in
            item.hosts.contains(host) && HostProfiles.profile(for: host).projectExposureSupport.isAnySupported
        }
        let aggregatedLevel = aggregatedLevel(for: item, hosts: controllableHosts)
        let menuDisabledReasons = aggregatedDisabledReasons(for: controllableHosts)

        PrototypeHairline()
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: DesignTokens.Space.tight) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { openSkill(item.node, item.displayName) }

                RowMoreMenu(
                    name: item.displayName,
                    focusTarget: focusTarget(item.id),
                    focusedRow: focusedRow,
                    canRemove: false,
                    removeDisabled: true,
                    openContent: { openSkill(item.node, item.displayName) },
                    openSurface: { openSurface(item.node, item.displayName, item.id) },
                    remove: {}
                )

                if !controllableHosts.isEmpty {
                    ExposureLevelMenu(
                        subject: "\(group.title) · \(item.displayName)",
                        level: aggregatedLevel,
                        isWaiting: isWaiting,
                        disabledReasons: menuDisabledReasons,
                        choose: { chosen in
                            let targets = controllableHosts.filter {
                                HostProfiles.profile(for: $0).supportsProjectExposure(chosen)
                            }
                            setSkillExposure(item, targets, chosen)
                        },
                        openGuide: openGuide
                    )
                }

                HStack(spacing: DesignTokens.Space.inline) {
                    ForEach(hosts, id: \.self) { host in
                        hostChip(host, item: item, isWaiting: isWaiting)
                    }
                }

                Button {
                    toggleSkill(item.id)
                } label: {
                    Image(systemName: skillOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(skillOpen ? "收起" : "查看") \(item.displayName) 的各 AI 设置")
            }
            .padding(.leading, 48)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 46)

            if let issue = issueBySkillID[item.id] {
                Text(issue)
                    .font(DesignTokens.Fonts.caption)
                    .foregroundStyle(DesignTokens.Status.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 48)
                    .padding(.trailing, 14)
                    .padding(.bottom, 6)
            }

            if skillOpen {
                hostDetailRows(item, isWaiting: isWaiting)
            }
        }
    }

    private func hostChip(_ host: AgentHost, item: ProjectSkillItem, isWaiting: Bool) -> some View {
        let support = HostProfiles.profile(for: host).projectExposureSupport
        let present = item.hosts.contains(host)
        let level = item.level(for: host)
        let enabled = present && level != .disabled
        let canToggle = present && support.supports(.disabled) && support.supports(.direct) && !isWaiting
        let helpText: String = {
            if !present { return "\(host.displayName) 不读取该项目的此技能目录。" }
            if let reason = support.hostUnsupportedReason { return reason }
            return "\(host.displayName)：\(level.displayName)（点击切换停用/常驻自动）"
        }()

        return Button {
            guard canToggle else { return }
            let next: ExposureLevel = level == .disabled ? .direct : .disabled
            setSkillExposure(item, [host], next)
        } label: {
            HostLogo(host: host)
                .grayscale(enabled ? 0 : 1)
                .opacity(present ? (support.isAnySupported ? (enabled ? 1 : 0.35) : 0.45) : 0.2)
                .frame(width: 30, height: 30)
                .background(enabled ? DesignTokens.Surface.pop : .clear, in: .rect(cornerRadius: DesignTokens.Radius.host))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.host)
                        .strokeBorder(enabled ? DesignTokens.Surface.hostBorder : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .help(helpText)
        .accessibilityLabel("\(group.title) · \(item.displayName)，\(host.displayName)")
        .accessibilityValue(present ? (support.isAnySupported ? level.displayName : "不支持控制") : "未关联")
    }

    @ViewBuilder
    private func hostDetailRows(_ item: ProjectSkillItem, isWaiting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(hosts, id: \.self) { host in
                let support = HostProfiles.profile(for: host).projectExposureSupport
                let present = item.hosts.contains(host)
                HStack(alignment: .center, spacing: 10) {
                    HostLogo(host: host)
                        .grayscale(present ? 0 : 1)
                        .opacity(present ? 1 : 0.35)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(host.displayName)
                            .font(.system(size: 12, weight: .semibold))
                        if !present {
                            Text("该宿主不读取此项目技能目录。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let reason = support.hostUnsupportedReason {
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !support.unsupportedLevelReasons.isEmpty {
                            Text("仅支持常驻自动与停用；不支持按需搜索或仅手动。")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    if present && support.isAnySupported {
                        ExposureLevelMenu(
                            subject: "\(group.title) · \(item.displayName) · \(host.displayName)",
                            level: item.level(for: host),
                            isWaiting: isWaiting,
                            disabledReasons: support.unsupportedLevelReasons,
                            choose: { chosen in
                                setSkillExposure(item, [host], chosen)
                            },
                            openGuide: openGuide
                        )
                    } else if present {
                        Text("不可操作")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(DesignTokens.Surface.inset, in: .rect(cornerRadius: DesignTokens.Radius.inset))
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.leading, 48)
        .padding(.trailing, 14)
        .padding(.bottom, 10)
    }

    private func aggregatedLevel(for item: ProjectSkillItem, hosts: [AgentHost]) -> ExposureLevel? {
        let levels = Set(hosts.map { item.level(for: $0) })
        return levels.count == 1 ? levels.first : nil
    }

    private func aggregatedDisabledReasons(for hosts: [AgentHost]) -> [ExposureLevel: String] {
        var result: [ExposureLevel: String] = [:]
        for level in ExposureLevel.allCases {
            let supportsAny = hosts.contains { HostProfiles.profile(for: $0).supportsProjectExposure(level) }
            if !supportsAny, let firstReason = hosts.compactMap({ HostProfiles.profile(for: $0).projectExposureSupport.unsupportedReason(for: level) }).first {
                result[level] = firstReason
            }
        }
        return result
    }
}
