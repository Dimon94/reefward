import Foundation
import UniformTypeIdentifiers

// L3 COORD: Reefward/AppModel/SkillReadModel.swift

/// Skill Read Model：AppModel 发布的只读投影，View 只消费不重建。
struct ProjectSkillItem: Identifiable, Sendable {
    let id: String
    let node: SkillDirectoryNode
    let canonicalPath: String
    let projectRoot: String
    let displayName: String
    let summary: String
    let hosts: Set<AgentHost>
    let levelsByHost: [AgentHost: ExposureLevel]

    func level(for host: AgentHost) -> ExposureLevel {
        levelsByHost[host] ?? .direct
    }

    var skillMarkdownPath: String {
        URL(fileURLWithPath: canonicalPath).appendingPathComponent("SKILL.md").path
    }
}

struct ProjectSkillGroup: Identifiable, Sendable {
    let id: String
    let title: String
    let rootPath: String
    let isAutomatic: Bool
    let skills: [ProjectSkillItem]

    init(
        id: String,
        title: String,
        rootPath: String? = nil,
        isAutomatic: Bool = false,
        skills: [ProjectSkillItem]
    ) {
        self.id = id
        self.title = title
        self.rootPath = rootPath ?? id
        self.isAutomatic = isAutomatic
        self.skills = skills
    }
}

extension SkillReadModel {
    private static func makeProjectSkillGroups(
        entryInventory: EntryInventory,
        skillEntriesByID: [SkillIdentity: SkillDirectoryEntry],
        unattributedInstallations: [UnattributedInstallationItem],
        verifiedNamesByPath: [String: String],
        descriptionsByPath: [String: String],
        projectVisibilityClaims: [ProjectVisibilityClaim],
        automaticProjectRoots: Set<String>
    ) -> [ProjectSkillGroup] {
        var unattributedByAsFound: [String: SkillDirectoryNode] = [:]
        for item in unattributedInstallations {
            let node = SkillDirectoryNode.unattributedInstallation(item.id)
            for installation in item.installations {
                if unattributedByAsFound[installation.asFoundPath] == nil {
                    unattributedByAsFound[installation.asFoundPath] = node
                }
            }
        }
        var claimsByPath: [String: [AgentHost: ExposureLevel]] = [:]
        for claim in projectVisibilityClaims {
            let canonical = Discovery.resolveCanonical(claim.canonicalSkillPath)
            claimsByPath[canonical, default: [:]][claim.host] = claim.exposureLevel
        }
        var byRoot: [String: [String: (node: SkillDirectoryNode, name: String, hosts: Set<AgentHost>)]] = [:]
        for entry in entryInventory.entries where entry.isInstallation && entry.scope == .project {
            guard let root = entry.projectRoot, let target = entry.canonicalTarget else { continue }
            let node: SkillDirectoryNode?
            let name: String
            if let identity = entry.identity, let skill = skillEntriesByID[identity] {
                node = .skill(identity)
                name = skill.displayName
            } else if let unattributed = unattributedByAsFound[entry.asFoundPath] {
                node = unattributed
                name = verifiedNamesByPath[target] ?? URL(fileURLWithPath: target).lastPathComponent
            } else {
                node = nil
                name = verifiedNamesByPath[target] ?? URL(fileURLWithPath: target).lastPathComponent
            }
            guard let resolvedNode = node else { continue }
            var bucket = byRoot[root, default: [:]]
            if var existing = bucket[target] {
                existing.hosts.formUnion(entry.involvedHosts)
                bucket[target] = existing
            } else {
                bucket[target] = (resolvedNode, name, entry.involvedHosts)
            }
            byRoot[root] = bucket
        }
        return byRoot.keys.sorted().compactMap { root in
            let items: [ProjectSkillItem] = byRoot[root, default: [:]].map { target, info in
                let canonicalTarget = Discovery.resolveCanonical(target)
                return ProjectSkillItem(
                    id: "\(root)::\(target)",
                    node: info.node,
                    canonicalPath: canonicalTarget,
                    projectRoot: root,
                    displayName: info.name,
                    summary: descriptionsByPath[target] ?? "",
                    hosts: info.hosts,
                    levelsByHost: claimsByPath[canonicalTarget] ?? [:]
                )
            }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            guard !items.isEmpty else { return nil }
            let canonicalRoot = Discovery.resolveCanonical(root)
            return ProjectSkillGroup(
                id: root,
                title: URL(fileURLWithPath: root).lastPathComponent,
                rootPath: root,
                isAutomatic: automaticProjectRoots.contains(canonicalRoot) || automaticProjectRoots.contains(root),
                skills: items
            )
        }
    }
}

struct SkillReadModel: Sendable {
    /// 来源仓库行（Variant F 呈现分组；身份与去重的 canonical 条目是其子 Skill）。
    let sources: [SkillSourceItem]
    /// 无仓库可归行（Unattributed Installation 以 Skill 本身为行；内容指纹一致的复制安装聚合）。
    let unattributedInstallations: [UnattributedInstallationItem]
    /// 当前可选的已发现 Skill；人工映射只能指向其中一项。
    let mappingTargets: [SkillDirectoryEntry]
    /// 当前完整/部分扫描下判定为失效的持久映射投影。
    let invalidMappings: [SourceMappingProjection]
    /// 扫描问题列表。
    let issues: [ScanIssue]
    /// 整体扫描状态。
    let scanOutcome: ScanOutcome
    let projectCheckouts: Set<String>
    /// Project Scan Root 主张的按序实时投影。
    let projectScanRoots: [ProjectScanRoot]
    var indexHealthByHost: [AgentHost: SkillIndexHealth]
    let managedSkills: [ManagedSkillReadModel]
    let entryInventory: EntryInventory
    let verifiedNamesByPath: [String: String]
    let projectSkillGroups: [ProjectSkillGroup]
    let projectRecordWarnings: [String]
    let projectVisibilityClaims: [ProjectVisibilityClaim]
    let personalSources: [(source: SkillSourceItem, skills: [SkillDirectoryEntry])]
    let lostManagedSkills: [ManagedSkillReadModel]
    let personalUnattributedInstallations: [UnattributedInstallationItem]
    private(set) var allUpdatePaths: Set<String>
    private struct VisibilityClaimIdentityKey: Hashable, Sendable {
        let skillSourceKey: String
        let repositoryRelativePath: String
    }

    private let sourcesByKey: [SkillSourceKey: SkillSourceItem]
    private let skillEntriesByID: [SkillIdentity: SkillDirectoryEntry]
    private let managedSkillsByID: [SkillIdentity: ManagedSkillReadModel]
    private let unattributedByID: [String: UnattributedInstallationItem]
    private let unattributedPathsByID: [String: Set<String>]
    private let visibilityClaimsByKey: [VisibilityClaimIdentityKey: [VisibilityClaim]]
    private(set) var skillNodes: [SkillDirectoryNode]
    let descriptionsByPath: [String: String]
    /// 按 Skill Source Key 保存逐检出卡片；卡片只投影实时事实与纯函数裁决。
    private var checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]]
    private let nameCollisionsByMemberID: [String: NameCollisionReadModel]
    /// 是否为空态（无任何 Skill 且无 Issue）。
    let isEmpty: Bool

    static func empty() -> SkillReadModel {
        SkillReadModel(
            sources: [],
            unattributedInstallations: [],
            mappingTargets: [],
            invalidMappings: [],
            issues: [],
            scanOutcome: .complete,
            projectScanRoots: [],
            checkoutCardsBySource: [:],
            entryInventory: EntryInventory(outcome: .partial, entries: [], issues: [])
        )
    }

    init(
        sources: [SkillSourceItem],
        unattributedInstallations: [UnattributedInstallationItem],
        mappingTargets: [SkillDirectoryEntry] = [],
        invalidMappings: [SourceMappingProjection] = [],
        issues: [ScanIssue],
        scanOutcome: ScanOutcome,
        projectCheckouts: Set<String> = [],
        projectScanRoots: [ProjectScanRoot] = [],
        checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]] = [:],
        managedSkills: [ManagedSkillReadModel] = [],
        visibilityClaims: [VisibilityClaim] = [],
        indexHealthByHost: [AgentHost: SkillIndexHealth] = [:],
        descriptionsByPath: [String: String] = [:],
        entryInventory: EntryInventory? = nil,
        verifiedNamesByPath: [String: String] = [:],
        projectRecordWarnings: [String] = [],
        projectVisibilityClaims: [ProjectVisibilityClaim] = [],
        automaticProjectRoots: Set<String> = []
    ) {
        self.indexHealthByHost = indexHealthByHost
        self.sources = sources
        self.unattributedInstallations = unattributedInstallations
        self.mappingTargets = mappingTargets
        self.invalidMappings = invalidMappings
        self.issues = issues
        self.scanOutcome = scanOutcome
        self.projectCheckouts = projectCheckouts
        self.projectScanRoots = projectScanRoots
        self.checkoutCardsBySource = checkoutCardsBySource
        self.managedSkills = managedSkills
        self.descriptionsByPath = descriptionsByPath
        self.entryInventory = entryInventory ?? EntryInventory(outcome: scanOutcome, entries: [], issues: issues)
        self.verifiedNamesByPath = verifiedNamesByPath
        self.projectRecordWarnings = projectRecordWarnings
        self.projectVisibilityClaims = projectVisibilityClaims
        let sourcesByKey = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.sourcesByKey = sourcesByKey
        let skillEntriesByID = Dictionary(
            sources.lazy.flatMap(\.skills).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.skillEntriesByID = skillEntriesByID
        let projectSkillGroups = Self.makeProjectSkillGroups(
            entryInventory: self.entryInventory,
            skillEntriesByID: skillEntriesByID,
            unattributedInstallations: unattributedInstallations,
            verifiedNamesByPath: verifiedNamesByPath,
            descriptionsByPath: descriptionsByPath,
            projectVisibilityClaims: projectVisibilityClaims,
            automaticProjectRoots: automaticProjectRoots
        )
        self.projectSkillGroups = projectSkillGroups
        let managedSkillsByID = Dictionary(
            managedSkills.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.managedSkillsByID = managedSkillsByID
        self.personalSources = sources.compactMap { source in
            let skills = source.skills.filter { skill in
                skill.installations.contains { $0.scope == .personal }
                    || managedSkillsByID[skill.id] != nil
                    || skill.installations.isEmpty
            }
            return skills.isEmpty ? nil : (source, skills)
        }
        self.lostManagedSkills = managedSkills.filter { skillEntriesByID[$0.id] == nil }
        let projectNodes = Set(projectSkillGroups.flatMap(\.skills).map(\.node))
        self.personalUnattributedInstallations = unattributedInstallations.filter { item in
            item.installations.contains(where: { $0.scope == .personal })
                || !projectNodes.contains(.unattributedInstallation(item.id))
        }
        self.allUpdatePaths = Self.makeAllUpdatePaths(sources: sources, checkoutCardsBySource: checkoutCardsBySource)
        let unattributedByID = Dictionary(
            unattributedInstallations.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.unattributedByID = unattributedByID
        self.unattributedPathsByID = unattributedByID.mapValues { item in
            Set([item.canonicalPath] + item.installations.map(\.canonicalPath))
        }
        self.visibilityClaimsByKey = Dictionary(grouping: visibilityClaims) {
            VisibilityClaimIdentityKey(
                skillSourceKey: $0.skillSourceKey,
                repositoryRelativePath: $0.repositoryRelativePath
            )
        }
        self.skillNodes = Self.makeSkillNodes(
            sources: sources,
            unattributedInstallations: unattributedInstallations,
            invalidMappings: invalidMappings,
            checkoutCardsBySource: checkoutCardsBySource,
            sourcesByKey: sourcesByKey,
            managedSkills: managedSkills
        )
        self.nameCollisionsByMemberID = Self.makeNameCollisionPresentations(
            sources: sources,
            unattributedInstallations: unattributedInstallations
        )
        self.isEmpty = sources.isEmpty && unattributedInstallations.isEmpty && invalidMappings.isEmpty &&
            issues.isEmpty && managedSkills.isEmpty
    }

    var totalSkillNodeCount: Int {
        skillNodes.count
    }

    // L4 IN: 当前 Skill Read Model 与瞬态收起集合。
    // OUT: 无分组标题的平铺目录；父来源行带其连续子 Skill 行。
    // INVARIANT: 静默顺序固定为需要处理、可更新、尚未检查、无需更新、仅本地；同档按最严重 Checkout Git State。
    //            卡片缺失来源与来源不明行无 Checkout 可比较，依次排在具体「需要处理」状态后、下一档前。
    // TEST: repo://ReefwardTests/AppModelTests.swift::testDirectoryNodesUseFiveQuietPrioritiesAndRefreshWithStates。
    func directoryNodes(collapsedSources: Set<SkillSourceKey>) -> [SkillDirectoryNode] {
        Self.makeDirectoryNodes(
            sources: sources,
            unattributedInstallations: unattributedInstallations,
            invalidMappings: invalidMappings,
            checkoutCardsBySource: checkoutCardsBySource,
            sourcesByKey: sourcesByKey,
            collapsedSources: collapsedSources
        )
    }

    private static func makeDirectoryNodes(
        sources: [SkillSourceItem],
        unattributedInstallations: [UnattributedInstallationItem],
        invalidMappings: [SourceMappingProjection],
        checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]],
        sourcesByKey: [SkillSourceKey: SkillSourceItem],
        collapsedSources: Set<SkillSourceKey>
    ) -> [SkillDirectoryNode] {
        var roots: [(node: SkillDirectoryNode, tier: Int, severity: Int, name: String, key: String)] = sources.map { source in
            let rank = sourceRank(for: source.id, checkoutCardsBySource: checkoutCardsBySource)
            return (.source(source.id), rank.tier, rank.severity, source.displayName, source.id.displayString)
        }
        roots.append(contentsOf: unattributedInstallations.map {
            (.unattributedInstallation($0.id), 0, CheckoutGitState.allCases.count + 1, $0.displayName, $0.id)
        })
        let visibleMappingPaths = Set(unattributedInstallations.flatMap(\.installations).map(\.canonicalPath))
        roots.append(contentsOf: invalidMappings.compactMap { mapping in
            guard !visibleMappingPaths.contains(mapping.installationCanonicalPath) else { return nil }
            return (
                .invalidMapping(mapping.installationCanonicalPath),
                0,
                CheckoutGitState.allCases.count + 1,
                mapping.installationCanonicalPath,
                mapping.installationCanonicalPath
            )
        })
        roots.sort {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.severity != $1.severity { return $0.severity < $1.severity }
            return $0.name != $1.name ? $0.name < $1.name : $0.key < $1.key
        }

        var nodes: [SkillDirectoryNode] = []
        for root in roots {
            nodes.append(root.node)
            guard case .source(let sourceKey) = root.node,
                  let source = sourcesByKey[sourceKey] else { continue }
            guard !collapsedSources.contains(source.id) else { continue }
            nodes.append(contentsOf: source.skills.map { .skill($0.id) })
        }
        return nodes
    }

    // L4 IN: 来源下当前逐检出卡片。
    // OUT: 按逐态计数并列的目录短语；单检出直接使用该状态短语。
    // INVARIANT: 每一部分都对应详情 Checkout 卡片；no-remote 只显示「仅本地」；不产生来源级聚合状态。
    // TEST: repo://ReefwardTests/AppModelTests.swift::testDirectoryStatusPhraseTable。
    func directoryStatusPhrase(for sourceKey: SkillSourceKey) -> String? {
        let states = checkoutCards(for: sourceKey).map(\.state)
        guard !states.isEmpty else { return nil }
        if states.count == 1 { return Self.statusPhrase(for: states[0]) }

        let counts = Dictionary(grouping: states, by: { $0 }).mapValues(\.count)
        return counts.keys.sorted(by: Self.stateComesBefore).map { state in
            "\(counts[state, default: 0]) 个\(Self.statusPhrase(for: state))"
        }.joined(separator: " · ")
    }

    // MARK: - 选择解析（View 按节点查投影的唯一入口）

    var librarySources: [(key: SkillSourceKey, title: String)] {
        var titles = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.displayName) })
        for key in managedSkills.map(\.id.sourceKey) where titles[key] == nil {
            titles[key] = (key.displayString as NSString).lastPathComponent
        }
        return titles.map { (key: $0.key, title: $0.value) }.sorted {
            $0.title == $1.title ? $0.key.displayString < $1.key.displayString : $0.title < $1.title
        }
    }

    func sourceItem(for key: SkillSourceKey) -> SkillSourceItem? {
        sourcesByKey[key]
    }

    func skillEntry(for identity: SkillIdentity) -> SkillDirectoryEntry? {
        skillEntriesByID[identity]
    }

    func managedSkill(for identity: SkillIdentity) -> ManagedSkillReadModel? {
        managedSkillsByID[identity]
    }

    func canRequestTakeover(for identity: SkillIdentity) -> Bool {
        guard let entry = skillEntry(for: identity), entry.managedRecord == nil else { return false }
        return entry.installations.isEmpty ||
            HostProfiles.all.contains { $0.verificationStatus.isWritable && entry.hosts.contains($0.host) }
    }

    func visibilityClaims(for identity: SkillIdentity) -> [VisibilityClaim] {
        visibilityClaimsByKey[
            VisibilityClaimIdentityKey(
                skillSourceKey: identity.sourceKey.registryValue,
                repositoryRelativePath: identity.repositoryRelativePath
            )
        ] ?? []
    }

    func restoredLevel(for identity: SkillIdentity, host: AgentHost) -> ExposureLevel {
        visibilityClaims(for: identity).first { $0.host == host }?.previousLevel ?? .defaultManaged
    }

    func description(for node: SkillDirectoryNode) -> String? {
        skillDirectory(for: node).flatMap { descriptionsByPath[$0] }
    }

    fileprivate func skillDirectory(for node: SkillDirectoryNode) -> String? {
        switch node {
        case .skill(let identity):
            if let managed = managedSkill(for: identity) {
                return managed.isUpstreamAvailable ? managed.upstreamSkillCanonicalPath : nil
            }
            return skillEntry(for: identity)?.canonicalPath
        case .unattributedInstallation(let id):
            return unattributedItem(for: id)?.canonicalPath
        case .source, .invalidMapping:
            return nil
        }
    }

    func unattributedItem(for id: String) -> UnattributedInstallationItem? {
        unattributedByID[id]
    }

    func unattributedPaths(for id: String) -> Set<String> {
        unattributedPathsByID[id] ?? []
    }

    func checkoutCards(for sourceKey: SkillSourceKey) -> [CheckoutCardReadModel] {
        checkoutCardsBySource[sourceKey] ?? []
    }

    private static func makeAllUpdatePaths(
        sources: [SkillSourceItem],
        checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]]
    ) -> Set<String> {
        var paths = Set<String>()
        for source in sources {
            for card in checkoutCardsBySource[source.id] ?? [] where card.state == .updateAvailable {
                paths.insert(card.id)
            }
        }
        return paths
    }

    mutating func updateCheckoutCards(
        _ transform: (SkillSourceKey, CheckoutCardReadModel) -> CheckoutCardReadModel
    ) {
        for (sourceKey, cards) in checkoutCardsBySource {
            checkoutCardsBySource[sourceKey] = cards.map { transform(sourceKey, $0) }
        }
        allUpdatePaths = Self.makeAllUpdatePaths(sources: sources, checkoutCardsBySource: checkoutCardsBySource)
        skillNodes = Self.makeSkillNodes(
            sources: sources,
            unattributedInstallations: unattributedInstallations,
            invalidMappings: invalidMappings,
            checkoutCardsBySource: checkoutCardsBySource,
            sourcesByKey: sourcesByKey,
            managedSkills: managedSkills
        )
    }

    private static func makeSkillNodes(
        sources: [SkillSourceItem],
        unattributedInstallations: [UnattributedInstallationItem],
        invalidMappings: [SourceMappingProjection],
        checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]],
        sourcesByKey: [SkillSourceKey: SkillSourceItem],
        managedSkills: [ManagedSkillReadModel]
    ) -> [SkillDirectoryNode] {
        var skillNodes = makeDirectoryNodes(
            sources: sources,
            unattributedInstallations: unattributedInstallations,
            invalidMappings: invalidMappings,
            checkoutCardsBySource: checkoutCardsBySource,
            sourcesByKey: sourcesByKey,
            collapsedSources: []
        ).filter {
            switch $0 {
            case .skill, .unattributedInstallation: true
            case .source, .invalidMapping: false
            }
        }
        let known = Set(skillNodes)
        skillNodes += managedSkills.map { SkillDirectoryNode.skill($0.id) }.filter { !known.contains($0) }
        return skillNodes
    }

    private static func sourceRank(
        for sourceKey: SkillSourceKey,
        checkoutCardsBySource: [SkillSourceKey: [CheckoutCardReadModel]]
    ) -> (tier: Int, severity: Int) {
        guard let state = (checkoutCardsBySource[sourceKey] ?? []).map(\.state).min(by: Self.stateComesBefore) else {
            return (0, CheckoutGitState.allCases.count)
        }
        return Self.stateRank(state)
    }

    private static func stateComesBefore(_ lhs: CheckoutGitState, _ rhs: CheckoutGitState) -> Bool {
        let lhsRank = stateRank(lhs)
        let rhsRank = stateRank(rhs)
        return lhsRank.tier != rhsRank.tier
            ? lhsRank.tier < rhsRank.tier
            : lhsRank.severity < rhsRank.severity
    }

    private static func stateRank(_ state: CheckoutGitState) -> (tier: Int, severity: Int) {
        let tier: Int
        switch state {
        case .inspectionFailed, .detached, .noUpstream, .upstreamMismatch,
             .siblingConflict, .dirty, .diverged:
            tier = 0
        case .updateAvailable:
            tier = 1
        case .checkUnknown:
            tier = 2
        case .aheadOnly, .upToDate:
            tier = 3
        case .noRemote:
            tier = 4
        }
        return (tier, CheckoutGitState.allCases.firstIndex(of: state)!)
    }

    private static func statusPhrase(for state: CheckoutGitState) -> String {
        state == .noRemote ? "仅本地" : state.displayName
    }

    func invalidMapping(for path: String) -> SourceMappingProjection? {
        invalidMappings.first { $0.installationCanonicalPath == path }
    }

    func nameCollision(for identity: SkillIdentity) -> NameCollisionReadModel? {
        nameCollision(for: .skill(identity))
    }

    func nameCollision(forUnattributedInstallationID id: String) -> NameCollisionReadModel? {
        nameCollision(for: .unattributedInstallation(id))
    }

    func nameCollisionBadge(for node: SkillDirectoryNode) -> String? {
        libraryNameCollision(for: node)?.badgeText
    }

    private func nameCollision(for node: SkillDirectoryNode) -> NameCollisionReadModel? {
        guard let group = libraryNameCollision(for: node) else { return nil }
        return NameCollisionReadModel(
            badgeText: group.badgeText,
            diagnosticTexts: claudeNameDiagnostics(for: node).map(\.message) + group.diagnosticTexts
        )
    }

    private func libraryNameCollision(for node: SkillDirectoryNode) -> NameCollisionReadModel? {
        switch node {
        case .skill(let id): nameCollisionsByMemberID[Self.skillCollisionMemberID(id)]
        case .unattributedInstallation(let id): nameCollisionsByMemberID[Self.unattributedCollisionMemberID(id)]
        case .source, .invalidMapping: nil
        }
    }

    private static func makeNameCollisionPresentations(
        sources: [SkillSourceItem],
        unattributedInstallations: [UnattributedInstallationItem]
    ) -> [String: NameCollisionReadModel] {
        let skillCandidates = sources.flatMap(\.skills).map { entry in
            NameCollisionCandidate(
                id: skillCollisionMemberID(entry.id),
                frontmatterName: entry.displayName,
                installationDirectoryName: (entry.canonicalPath as NSString).lastPathComponent,
                locations: collisionLocations(for: entry.installations)
            )
        }
        let unattributedCandidates = unattributedInstallations.map { item in
            NameCollisionCandidate(
                id: unattributedCollisionMemberID(item.id),
                frontmatterName: item.displayName,
                installationDirectoryName: (item.canonicalPath as NSString).lastPathComponent,
                locations: collisionLocations(for: item.installations)
            )
        }

        var presentations: [String: NameCollisionReadModel] = [:]
        for group in NameCollisionEngine.groups(from: skillCandidates + unattributedCandidates) {
            let presentation = NameCollisionReadModel(
                badgeText: "同名共存组 · \(group.memberIDs.count)",
                diagnosticTexts: group.diagnostics.map(\.message)
            )
            for memberID in group.memberIDs {
                presentations[memberID] = presentation
            }
        }
        return presentations
    }

    private static func collisionLocations(
        for installations: [SkillInstallation]
    ) -> Set<HostSkillLocation> {
        Set(installations.flatMap { installation in
            installation.hosts.filter { $0 != .claude }.map { host in
                HostSkillLocation(host: host, scope: installation.scope)
            }
        })
    }

    private static func skillCollisionMemberID(_ identity: SkillIdentity) -> String {
        "skill\0\(identity.sourceKey.registryValue)\0\(identity.repositoryRelativePath)"
    }

    private static func unattributedCollisionMemberID(_ id: String) -> String {
        "unattributed\0\(id)"
    }
}

struct ManagedSkillReadModel: Identifiable, Sendable {
    let id: SkillIdentity
    let upstreamSkillCanonicalPath: String
    let displayName: String
    let isUpstreamAvailable: Bool
    let levelsByHost: [AgentHost: ExposureLevel]
    let conflicts: [HostProjectionConflict]
    var handoff: ManagedSkillRecord.ExternalHandoff? = nil

    func verificationStatus(for host: AgentHost) -> HostVerificationStatus? {
        HostProfiles.all.first { $0.host == host }?.verificationStatus
    }
}

struct SkillFileReadModel: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let canonicalPath: String
}

extension DesiredManagedSkill {
    static func fromRegistry(
        records: [ManagedSkillRecord], claims: [VisibilityClaim], gitFactsByCheckoutPath: [String: CheckoutGitFacts],
        localDirectories: [String: DiskDirectoryIdentity] = [:]
    ) -> [Self] {
        let claimsBySource = Dictionary(grouping: claims, by: \.skillSourceKey)
        return records.compactMap { record in
            guard let sourceKey = SkillSourceKey(registryValue: record.skillSourceKey) else { return nil }
            let claims = claimsBySource[record.skillSourceKey, default: []]
                .filter { $0.repositoryRelativePath == record.repositoryRelativePath }
            let path = record.upstreamCheckoutCanonicalPath
            let facts = gitFactsByCheckoutPath[path]
            let directory = localDirectories[path]
            let actualSourceKey: SkillSourceKey? = if let directory {
                DiskDirectoryIdentity(path) == directory ? .localPath(path) : nil
            } else {
                facts.flatMap { $0.inspectionFailure == nil ? SkillSourceKey(checkoutPath: $0.checkoutPath, facts: $0) : nil }
            }
            return Self(
                identity: SkillIdentity(sourceKey: sourceKey, repositoryRelativePath: record.repositoryRelativePath),
                upstreamCheckoutCanonicalPath: record.upstreamCheckoutCanonicalPath,
                upstreamSkillCanonicalPath: (record.upstreamCheckoutCanonicalPath as NSString)
                    .appendingPathComponent(record.repositoryRelativePath),
                directorySlug: record.directorySlug,
                levelsByHost: Dictionary(uniqueKeysWithValues: claims.map { ($0.host, $0.exposureLevel) }),
                actualSourceKey: actualSourceKey,
                confirmedSharedLinks: record.confirmedSharedLinks ?? [], localDirectory: directory
            )
        }
    }
}

extension ScanResult {
    func includingManagedUpstreams(_ desired: [DesiredManagedSkill]) -> Self {
        let discoveredPaths = Set(skills.map(\.canonicalPath))
        let upstreams = desired.compactMap { skill -> DiscoveredSkill? in
            let path = skill.upstreamSkillCanonicalPath
            let markdown = (path as NSString).appendingPathComponent("SKILL.md")
            guard skill.localDirectory == nil,
                  !discoveredPaths.contains(path), FileManager.default.fileExists(atPath: markdown),
                  let found = Discovery.scanProjectRoot(path).skills.first,
                  found.canonicalPath == path,
                  found.repositoryRootPath == skill.upstreamCheckoutCanonicalPath else { return nil }
            return DiscoveredSkill(
                asFoundPath: path, canonicalPath: path, name: found.name, description: found.description,
                origin: .managedUpstream, repositoryRootPath: found.repositoryRootPath, verifiedName: found.verifiedName
            )
        }
        return Self(
            outcome: outcome, skills: skills + upstreams, issues: issues,
            candidateSourceRoots: candidateSourceRoots.union(upstreams.compactMap(\.repositoryRootPath)),
            projectCheckouts: projectCheckouts,
            entryPaths: entryPaths, entryPathIssues: entryPathIssues
        )
    }
}

extension AppModel {
    func skillFiles(for node: SkillDirectoryNode) -> [SkillFileReadModel] {
        guard let path = readModel.skillDirectory(for: node),
              Discovery.resolveCanonical(path) == path else { return [] }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )) ?? []
        return files.filter { file in
            Self.isRegularSkillFile(file) && (
                file.lastPathComponent == "SKILL.md" ||
                    UTType(filenameExtension: file.pathExtension)?.conforms(to: .text) == true ||
                    Self.readUTF8SkillText(file) != nil
            )
        }.map {
            SkillFileReadModel(
                name: $0.lastPathComponent,
                canonicalPath: (path as NSString).appendingPathComponent($0.lastPathComponent)
            )
        }.sorted {
            if $0.name == "SKILL.md" { return $1.name != "SKILL.md" }
            if $1.name == "SKILL.md" { return false }
            return $0.name < $1.name
        }
    }

    func readSkillFile(named name: String, for node: SkillDirectoryNode) -> String? {
        guard let path = readModel.skillDirectory(for: node), !name.isEmpty,
              name == (name as NSString).lastPathComponent, !name.hasPrefix("."),
              Discovery.resolveCanonical(path) == path else { return nil }
        let file = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name)
        guard Self.isRegularSkillFile(file) else { return nil }
        return Self.readUTF8SkillText(file)
    }

    private static func isRegularSkillFile(_ file: URL) -> Bool {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink == false
    }

    private static func readUTF8SkillText(_ file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              !text.utf8.contains(0) else { return nil }
        return text
    }
}

/// 详情页消费的同名共存组只读投影。
struct NameCollisionReadModel: Equatable, Sendable {
    let badgeText: String
    let diagnosticTexts: [String]
}

/// Skill Read Model 中的一张逐检出卡片。主状态不覆盖正交事实。
struct CheckoutCardReadModel: Identifiable, Sendable {
    let facts: CheckoutGitFacts
    let state: CheckoutGitState
    let observation: CheckoutObservation?
    let checkOutcome: CheckRunItemOutcome?
    let isChecking: Bool

    init(
        facts: CheckoutGitFacts,
        state: CheckoutGitState,
        observation: CheckoutObservation? = nil,
        checkOutcome: CheckRunItemOutcome? = nil,
        isChecking: Bool = false
    ) {
        self.facts = facts
        self.state = state
        self.observation = observation
        self.checkOutcome = checkOutcome
        self.isChecking = isChecking
    }

    var id: String { facts.checkoutPath }
}

/// 目录中的可选中行（主从选择模型）。
enum SkillDirectoryNode: Hashable, Sendable {
    /// 来源仓库行。
    case source(SkillSourceKey)
    /// 仓库下的子 Skill 行（canonical 条目）。
    case skill(SkillIdentity)
    /// 无仓库可归行（值为条目稳定标识：内容指纹组或安装 Canonical Path）。
    case unattributedInstallation(String)
    /// 当前扫描中已无对应复制 Installation 的失效映射主张。
    case invalidMapping(String)
}
