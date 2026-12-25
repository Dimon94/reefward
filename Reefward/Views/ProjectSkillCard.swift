import SwiftUI

struct ProjectSkillCard<FocusTarget: Hashable>: View {
    let group: ProjectSkillGroup
    let hosts: [AgentHost]
    let isExpanded: Bool
    let expandedSkills: Set<String>
    let pendingPaths: Set<String>
    let issues: [String: String]
    let focusTarget: (String) -> FocusTarget
    let focusedRow: FocusState<FocusTarget?>.Binding
    let toggleGroup: () -> Void
    let toggleSkill: (String) -> Void
    let openSkill: (SkillDirectoryNode, String) -> Void
    let openSurface: (SkillDirectoryNode, String, String) -> Void
    let openGuide: () -> Void
    let setExposure: (String, [ProjectSkillItem], [AgentHost], ExposureLevel) -> Void
    @State private var hoveredSkillID: String?

    private var single: ProjectSkillItem? { group.skills.count == 1 ? group.skills.first : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            groupHeader
            issueLine(group.id, indent: 48)
            if isExpanded {
                if let single {
                    hostDetailRows(single, issueID: group.id, isWaiting: pendingPaths.contains(single.canonicalPath))
                } else {
                    ForEach(group.skills) { item in
                        skillRows(item)
                    }
                }
                PrototypeHairline()
                HStack(spacing: 8) {
                    Text("\((group.rootPath as NSString).abbreviatingWithTildeInPath) · 文件留在项目里，用法只在你的电脑上生效")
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
                        Text(single.map(\.summary) ?? "\(group.skills.count) 个技能")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("项目 \(group.title)，\(group.skills.count) 个技能")

            if let single { moreMenu(single, isRowHovered: hoveredSkillID == single.id) }
            exposureControls(subject: group.title, issueID: group.id, items: group.skills)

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
        .contentShape(.rect)
        .onHover { hovering in
            guard let single else { return }
            hoveredSkillID = hovering ? single.id : (hoveredSkillID == single.id ? nil : hoveredSkillID)
        }
    }

    @ViewBuilder
    private func skillRows(_ item: ProjectSkillItem) -> some View {
        let skillOpen = expandedSkills.contains(item.id)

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

                moreMenu(item, isRowHovered: hoveredSkillID == item.id)
                exposureControls(subject: "\(group.title) · \(item.displayName)", issueID: item.id, items: [item])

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
            .contentShape(.rect)
            .onHover { hovering in
                hoveredSkillID = hovering ? item.id : (hoveredSkillID == item.id ? nil : hoveredSkillID)
            }

            issueLine(item.id, indent: 48)

            if skillOpen {
                hostDetailRows(item, issueID: item.id, isWaiting: pendingPaths.contains(item.canonicalPath))
            }
        }
    }

    private func moreMenu(_ item: ProjectSkillItem, isRowHovered: Bool) -> some View {
        RowMoreMenu(
            name: item.displayName,
            focusTarget: focusTarget(item.id),
            focusedRow: focusedRow,
            isRowHovered: isRowHovered,
            canRemove: false,
            removeDisabled: true,
            openContent: { openSkill(item.node, item.displayName) },
            openSurface: { openSurface(item.node, item.displayName, item.id) },
            remove: {}
        )
    }

    @ViewBuilder
    private func issueLine(_ id: String, indent: CGFloat) -> some View {
        if let issue = issues[id] {
            Text(issue)
                .font(DesignTokens.Fonts.caption)
                .foregroundStyle(DesignTokens.Status.warning)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, indent)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private func exposureControls(subject: String, issueID: String, items: [ProjectSkillItem]) -> some View {
        let isWaiting = items.contains { pendingPaths.contains($0.canonicalPath) }
        let controllable = hosts.filter { host in
            items.contains { $0.hosts.contains(host) } && HostProfiles.profile(for: host).projectExposureSupport.isAnySupported
        }
        if !controllable.isEmpty {
            ExposureLevelMenu(
                subject: subject,
                level: aggregatedLevel(for: items, hosts: controllable),
                isWaiting: isWaiting,
                disabledReasons: aggregatedDisabledReasons(for: controllable),
                choose: { chosen in
                    let targets = controllable.filter { HostProfiles.profile(for: $0).supportsProjectExposure(chosen) }
                    setExposure(issueID, items, targets, chosen)
                },
                openGuide: openGuide
            )
        }
        HStack(spacing: DesignTokens.Space.inline) {
            ForEach(hosts, id: \.self) { host in
                hostChip(host, subject: subject, issueID: issueID, items: items, isWaiting: isWaiting)
            }
        }
    }

    private func hostChip(
        _ host: AgentHost, subject: String, issueID: String, items: [ProjectSkillItem], isWaiting: Bool
    ) -> some View {
        let support = HostProfiles.profile(for: host).projectExposureSupport
        let readable = items.filter { $0.hosts.contains(host) }
        let disabledItems = readable.filter { $0.level(for: host) == .disabled }
        let present = !readable.isEmpty
        let enabled = readable.count > disabledItems.count
        let isPartial = enabled && !disabledItems.isEmpty
        let canToggle = present && support.supports(.disabled) && support.supports(.direct) && !isWaiting
        let stateText: String = {
            if !present { return "未关联" }
            if !support.isAnySupported { return "不支持控制" }
            if isPartial { return "部分启用" }
            return aggregatedLevel(for: readable, hosts: [host])?.displayName ?? "各不相同"
        }()
        let helpText: String = {
            if !present { return "\(host.displayName) 不读取该项目的此技能目录。" }
            if let reason = support.hostUnsupportedReason { return reason }
            return "\(host.displayName)：\(stateText)（点击切换停用/常驻自动）"
        }()

        return Button {
            guard canToggle else { return }
            if disabledItems.isEmpty {
                setExposure(issueID, readable, [host], .disabled)
            } else {
                setExposure(issueID, disabledItems, [host], .direct)
            }
        } label: {
            HostLogo(host: host)
                .grayscale(enabled ? 0 : 1)
                .opacity(present ? (support.isAnySupported ? (enabled ? 1 : 0.35) : 0.45) : 0.2)
                .frame(width: 30, height: 30)
                .background(enabled ? DesignTokens.Surface.pop : .clear, in: .rect(cornerRadius: DesignTokens.Radius.host))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.host)
                        .strokeBorder(
                            isPartial ? Color.secondary : enabled ? DesignTokens.Surface.hostBorder : .clear,
                            style: StrokeStyle(lineWidth: 1, dash: isPartial ? [3, 2] : [])
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .help(helpText)
        .accessibilityLabel("\(subject)，\(host.displayName)")
        .accessibilityValue(stateText)
    }

    @ViewBuilder
    private func hostDetailRows(_ item: ProjectSkillItem, issueID: String, isWaiting: Bool) -> some View {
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
                                setExposure(issueID, [item], [host], chosen)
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

    private func aggregatedLevel(for items: [ProjectSkillItem], hosts: [AgentHost]) -> ExposureLevel? {
        let levels = Set(items.flatMap { item in hosts.filter(item.hosts.contains).map(item.level(for:)) })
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
