import Foundation

struct TakeoverReplacedInstallation: Equatable, Sendable {
    let asFoundPath: String
    let affectedHosts: Set<AgentHost>
    let confirmedSharedLink: ManagedSkillRecord.ConfirmedSharedLink?

    var isSharedAgentsRoot: Bool { confirmedSharedLink != nil }
}

struct TakeoverPreview: Equatable, Sendable {
    let skillIdentity: SkillIdentity
    let displayName: String
    let upstreamCheckoutCanonicalPath: String
    let directorySlug: String
    let targetLevelsByHost: [AgentHost: ExposureLevel]
    let targetProjectionPathsByHost: [AgentHost: String]
    let replacedPersonalInstallations: [TakeoverReplacedInstallation]

    var touchesSharedAgentsRoot: Bool {
        replacedPersonalInstallations.contains(where: \.isSharedAgentsRoot)
    }

    var confirmedSharedLinks: [ManagedSkillRecord.ConfirmedSharedLink] {
        replacedPersonalInstallations.compactMap(\.confirmedSharedLink)
    }
}

struct DesiredManagedSkill: Equatable, Sendable {
    let identity: SkillIdentity
    let upstreamCheckoutCanonicalPath: String
    let upstreamSkillCanonicalPath: String
    let directorySlug: String
    let levelsByHost: [AgentHost: ExposureLevel]
    let actualSourceKey: SkillSourceKey?
    let confirmedSharedLinks: [ManagedSkillRecord.ConfirmedSharedLink]
}

struct HostProjectionConflict: Hashable, Sendable {
    enum Reason: Hashable, Sendable {
        case unmanagedTargetExists
        case foreignManagedIdentity
        case projectionMissing
        case projectionModified
        case projectionLevelMismatch
        case projectionBodyModified
        case projectionBodyUnverified
        case projectionRetained
        case projectionCheckoutMismatch
        case upstreamMissing
        case upstreamSourceUnverified
        case upstreamSourceMismatch
        case invalidSlug
        case invalidIndexPath
        case indexUnavailable(SkillIndexIssue)
        case discoveryRuleConflict
        case discoveryRuleMissing
        case parentPathBlocked(String)
        case ioFailure(String)

        var blockedParent: String? {
            if case .parentPathBlocked(let path) = self { path } else { nil }
        }

        var blockedParentReview: String? {
            blockedParent.map { "父路径 \($0) 不是普通目录，其下路径未核实。请移走它或恢复为目录后重查。" }
        }
    }

    let skillIdentity: SkillIdentity
    let host: AgentHost
    let targetPath: String
    let reason: Reason

    var recoverySuggestion: String {
        switch reason {
        case .unmanagedTargetExists:
            return "目标路径已有安装。请处理该安装后重试同步。"
        case .foreignManagedIdentity:
            return "目标路径属于其他受管技能。请处理同名冲突后重试同步。"
        case .projectionMissing:
            return "受管投影缺件。请按接管记录核对目标路径与原件。"
        case .projectionModified:
            return "投影实物与生成内容不一致。请核对变动路径并保留当前文件。"
        case .projectionLevelMismatch:
            return "投影实物与当前档位不一致。请在「调用面」核对差异路径，再点「重查」。"
        case .projectionBodyModified:
            return "投影正文已修改。请保留修改，再移出该投影或恢复可核实的正文后重查。"
        case .projectionBodyUnverified:
            return "无法核实投影正文。请保留当前文件，再核对上次生成记录或原件后重查。"
        case .projectionRetained:
            return "停用后仍有入口。请核对残留路径和其他消费者。"
        case .projectionCheckoutMismatch:
            return "标记与接管记录的检出路径不同。请核对原件与接管记录。"
        case .upstreamMissing:
            return "上游目录未找到。请恢复该目录后重试同步。"
        case .upstreamSourceUnverified:
            return "上游来源尚未核实。请核对登记检出及其来源后重查。"
        case .upstreamSourceMismatch:
            return "上游来源与接管记录不一致或无法确认。请恢复原来源后重试同步。"
        case .invalidSlug:
            return "投影目录名无效。请使用有效目录名后重试同步。"
        case .invalidIndexPath:
            return "技能路径无法写入索引。请将此技能设为仅手动，或接管路径为单行且无制表符的技能。"
        case .indexUnavailable(let issue):
            return "\(issue.localizedDescription) \(issue.recoverySuggestion)"
        case .discoveryRuleConflict:
            return "个人规则包含改动、链接或归属不明的受管段。请检查该段或规则文件后重试同步。"
        case .discoveryRuleMissing:
            return "个人规则缺少受管段。请核对该规则文件和此宿主的按需项。"
        case .parentPathBlocked(let path):
            return "父路径 \(path) 不是普通目录，其下路径无法检查。请移走它或恢复为目录后重试同步。"
        case .ioFailure(let detail):
            return "同步失败。\(detail) 请检查目标路径与权限后重试。"
        }
    }

    var inspectionReview: String {
        switch reason {
        case .unmanagedTargetExists:
            "目标路径已有安装。请保留该入口，核对实际目标和分发方。"
        case .foreignManagedIdentity:
            "目标路径属于其他受管技能。请核对标记和登记原件。"
        case .projectionModified:
            "\(recoverySuggestion) 请在「调用面」重查。"
        case .upstreamMissing:
            "上游目录未找到。请保留现有投影，核对登记原件后重查。"
        case .upstreamSourceMismatch:
            "上游来源与接管记录不一致或无法确认。请保留现有投影，核对登记来源后重查。"
        case .invalidSlug:
            "投影目录名无效。请核对接管记录后重查。"
        case .indexUnavailable(let issue) where issue.blockedParent != nil:
            "\(issue.localizedDescription) \(issue.recoverySuggestion)"
        case .indexUnavailable(let issue):
            "\(issue.localizedDescription) 请在「技能索引」核对该宿主，再返回重查。"
        case .discoveryRuleConflict:
            "个人规则段有改动、链接或归属待核实。请保留规则文件，核对该段后重查。"
        case .parentPathBlocked:
            reason.blockedParentReview ?? recoverySuggestion
        case .ioFailure(let detail):
            "无法核实目标。\(detail) 请检查目标路径与读取权限后重查。"
        default:
            recoverySuggestion
        }
    }
}

struct ReconciliationReport: Equatable, Sendable {
    let writeOperationsCount: Int
    let indexedCountByHost: [AgentHost: Int]
    let conflicts: [HostProjectionConflict]
}

struct ProjectionInspection: Sendable {
    enum IndexCoverage: Equatable, Sendable {
        case verified
        case notGenerated
        case unknown(SkillIndexIssue, path: String?)
    }

    let health: SkillIndexHealth
    let indexCoverage: IndexCoverage
    let entries: [EntryImpact]
    let conflicts: [HostProjectionConflict]
}

enum ExitIntent: Equatable, Sendable {
    case disable(AgentHost), disableAll, release
}

struct WithdrawalScope: Equatable, Sendable {
    let record: ManagedSkillRecord
    let intent: ExitIntent
    let claims: [VisibilityClaim]
    let selected: Set<AgentHost>
    let affected: [EntryImpact]
    let coverage: [AgentHost: ProjectionInspection.IndexCoverage]
}

struct WithdrawalPlan: Equatable, Sendable {
    let scope: WithdrawalScope
    let endHandoffs: Set<ManagedSkillRecord.ConfirmedSharedLink>
    let hosts: [AgentHost: [WithdrawalItem]]
    var diskBasis: ProjectionDisk.WithdrawalBasis? = nil
}

enum WithdrawalItem: Equatable, Sendable {
    case withdraw(EntryImpact), retain(EntryImpact, reason: String)
    case absent(String), blocked(path: String, recovery: String)
}

struct WithdrawalReport: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case withdrawn(EntryImpact), retained(EntryImpact, reason: String), absent(String)
        case failed(path: String, recovery: String), notExecuted(WithdrawalItem)
    }

    let hosts: [AgentHost: [Outcome]]
}

protocol ProjectionReconciling: Sendable {
    func previewTakeover(
        entry: SkillDirectoryEntry,
        existingClaims: [VisibilityClaim],
        homeDirectory: URL
    ) throws -> TakeoverPreview

    func executeTakeover(
        preview: TakeoverPreview,
        desiredSkills: [DesiredManagedSkill],
        indexModes: [AgentHost: SkillIndexMode],
        homeDirectory: URL
    ) throws -> ReconciliationReport

    func reconcile(
        desiredSkills: [DesiredManagedSkill],
        indexModes: [AgentHost: SkillIndexMode],
        homeDirectory: URL, limitingTo host: AgentHost?
    ) throws -> ReconciliationReport

    func inspectIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, homeDirectory: URL
    ) throws -> SkillIndexHealth

    func inspectEntries(
        for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, homeDirectory: URL
    ) throws -> ProjectionInspection

    func planWithdrawal(
        in scope: WithdrawalScope, desired: [DesiredManagedSkill], modes: [AgentHost: SkillIndexMode], homeDirectory: URL
    ) throws -> WithdrawalPlan

    func withdraw(_ plan: WithdrawalPlan, homeDirectory: URL) throws -> WithdrawalReport
}

extension ProjectionReconciling {
    func reconcile(
        desiredSkills: [DesiredManagedSkill],
        indexModes: [AgentHost: SkillIndexMode],
        homeDirectory: URL
    ) throws -> ReconciliationReport {
        try reconcile(desiredSkills: desiredSkills, indexModes: indexModes, homeDirectory: homeDirectory, limitingTo: nil)
    }
}

struct FileSystemProjectionReconciler: ProjectionReconciling {
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    func planWithdrawal(
        in scope: WithdrawalScope, desired: [DesiredManagedSkill], modes: [AgentHost: SkillIndexMode], homeDirectory: URL
    ) throws -> WithdrawalPlan {
        try ProjectionDisk(home: homeDirectory, checkoutPaths: desired.map(\.upstreamCheckoutCanonicalPath))
            .planWithdrawal(in: scope, desired: desired, modes: modes, bundle: bundle)
    }

    func withdraw(_ plan: WithdrawalPlan, homeDirectory: URL) throws -> WithdrawalReport {
        var disk = ProjectionDisk(home: homeDirectory, checkoutPaths: [plan.scope.record.upstreamCheckoutCanonicalPath])
        return disk.withdraw(plan)
    }

    private enum TakeoverError: String, LocalizedError {
        case unresolvedSource = "无法确认技能的上游检出。请绑定有效来源或恢复上游后重试接管。"
        case invalidSlug = "投影目录名无效。请使用有效目录名后重试接管。"
        case changedConfirmation = "接管目标已变化。请重新查看接管预览并确认。"
        var errorDescription: String? { rawValue }
    }

    func previewTakeover(
        entry: SkillDirectoryEntry,
        existingClaims: [VisibilityClaim],
        homeDirectory: URL
    ) throws -> TakeoverPreview {
        let disk = ProjectionDisk(home: homeDirectory)
        guard let checkout = disk.upstreamCheckout(for: entry.id, skill: entry.canonicalPath) else {
            throw TakeoverError.unresolvedSource
        }
        let slug = (entry.canonicalPath as NSString).lastPathComponent
        guard ProjectionDisk.isValidSlug(slug) else { throw TakeoverError.invalidSlug }
        var levels = disk.roots.mapValues { _ in ExposureLevel.defaultManaged }
        for claim in existingClaims where levels[claim.host] != nil &&
            claim.skillSourceKey == entry.id.sourceKey.registryValue &&
            claim.repositoryRelativePath == entry.id.repositoryRelativePath {
            levels[claim.host] = claim.exposureLevel
        }
        let installations = try Set(entry.installations.filter {
            $0.scope == .personal && $0.projectionType == .symlink
        }.map(\.asFoundPath)).sorted().compactMap { path -> TakeoverReplacedInstallation? in
            guard let hosts = disk.personalHosts(for: path) else { return nil }
            if hosts.count > 1 {
                guard let link = try disk.sharedLink(at: path, pointingTo: entry.canonicalPath) else { return nil }
                return TakeoverReplacedInstallation(asFoundPath: path, affectedHosts: hosts, confirmedSharedLink: link)
            }
            guard try disk.pointsToUpstream(path, upstream: entry.canonicalPath) else { return nil }
            return TakeoverReplacedInstallation(asFoundPath: path, affectedHosts: hosts, confirmedSharedLink: nil)
        }
        return TakeoverPreview(
            skillIdentity: entry.id, displayName: entry.displayName,
            upstreamCheckoutCanonicalPath: checkout, directorySlug: slug, targetLevelsByHost: levels,
            targetProjectionPathsByHost: disk.roots.mapValues { $0.appendingPathComponent(slug).path },
            replacedPersonalInstallations: installations
        )
    }

    func executeTakeover(
        preview: TakeoverPreview,
        desiredSkills: [DesiredManagedSkill],
        indexModes: [AgentHost: SkillIndexMode],
        homeDirectory: URL
    ) throws -> ReconciliationReport {
        var disk = ProjectionDisk(home: homeDirectory, checkoutPaths: desiredSkills.map(\.upstreamCheckoutCanonicalPath))
        guard let skill = desiredSkills.first(where: { $0.identity == preview.skillIdentity }),
              skill.directorySlug == preview.directorySlug,
              skill.upstreamCheckoutCanonicalPath == preview.upstreamCheckoutCanonicalPath,
              disk.roots.mapValues({ $0.appendingPathComponent(skill.directorySlug).path }) == preview.targetProjectionPathsByHost,
              disk.roots.keys.allSatisfy({ skill.levelsByHost[$0] == preview.targetLevelsByHost[$0] }) else {
            throw TakeoverError.changedConfirmation
        }
        let replacements = Set(preview.replacedPersonalInstallations.filter { !$0.isSharedAgentsRoot }.map(\.asFoundPath))
        return try disk.reconcile(
            desiredSkills, indexModes: indexModes, bundle: bundle,
            takeover: skill, replacing: replacements, sharedLinks: preview.confirmedSharedLinks
        )
    }

    func reconcile(
        desiredSkills: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode],
        homeDirectory: URL, limitingTo host: AgentHost?
    ) throws -> ReconciliationReport {
        var disk = ProjectionDisk(home: homeDirectory, checkoutPaths: desiredSkills.map(\.upstreamCheckoutCanonicalPath))
        return try disk.reconcile(desiredSkills, indexModes: indexModes, bundle: bundle, limitingTo: host)
    }

    func inspectIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, homeDirectory: URL
    ) throws -> SkillIndexHealth {
        try ProjectionDisk(home: homeDirectory).inspectIndex(
            for: host, requested: requested, expectsIndex: expectsIndex, bundle: bundle
        )
    }

    func inspectEntries(
        for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, homeDirectory: URL
    ) throws -> ProjectionInspection {
        ProjectionDisk(home: homeDirectory).inspectEntries(
            for: host, desired: desired, requested: requested, bundle: bundle
        )
    }
}
