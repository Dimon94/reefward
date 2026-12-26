import Combine
import Foundation

// L3 COORD: Reefward/AppModel/AppModel.swift
// OUTPUT: AppModel UI intent/只读投影，以及只供 composition root 注入的 RegistryResetting reset seam。

enum AppRun: Equatable, Sendable {
    case check
    case updatePreparing
    case updateAwaitingConfirmation
    case updateExecuting
    case updateCancelling
    case projectionSync
    case invocationInspection
    case sourceInstall

    var disabledReason: String {
        switch self {
        case .check:
            return "全量检查正在运行。请等待完成后再发起检查或更新。"
        case .updatePreparing:
            return "更新正在重查。请等待重查完成。"
        case .updateAwaitingConfirmation:
            return "更新等待确认。请先确认或取消当前更新。"
        case .updateExecuting:
            return "更新正在执行。请等待执行完成。"
        case .updateCancelling:
            return "正在取消更新。请等待当前操作完成。"
        case .projectionSync:
            return "正在调和受管技能。请等待同步完成。"
        case .invocationInspection:
            return "正在检查调用面。请等待检查完成。"
        case .sourceInstall:
            return "正在保存来源选择。请等待安装读回。"
        }
    }
}

struct SelectedSkill: Equatable, Hashable, Identifiable, Sendable {
    let id: SkillIdentity
    let checkoutPath: String
    let revision: String
    let name: String
    let description: String
    var localDirectory: DiskDirectoryIdentity? = nil

    var originalPath: String { (checkoutPath as NSString).appendingPathComponent(id.repositoryRelativePath) }
}

enum TargetChoice: Hashable, Sendable {
    case unselected, disabled, enabled(ExposureLevel)
}

enum ExposureChangeOutcome: Equatable, Sendable {
    case needsSharedEntryApproval
    case finished(issues: [SkillIdentity: [String]], distributedByMagpie: Set<SkillIdentity> = [])
}

struct ReleasedSkill: Sendable {
    let identity: SkillIdentity
    fileprivate let record: ManagedSkillRecord
    fileprivate let claims: [VisibilityClaim]
}

struct Selection: Equatable, Sendable {
    let skills: [SelectedSkill]
    let targets: [AgentHost: TargetChoice]

    init(skills: [SelectedSkill], targets: [AgentHost: TargetChoice]) {
        self.skills = skills
        self.targets = targets
    }

    init(skill: SelectedSkill, targets: [AgentHost: TargetChoice]) {
        self.skills = [skill]
        self.targets = targets
    }

    var skill: SelectedSkill { skills[0] }
}

struct InstallPreview: Equatable, Sendable {
    struct Item: Equatable, Identifiable, Sendable {
        var id: String { "\(skill.id.sourceKey.registryValue)|\(skill.id.repositoryRelativePath)|\(host.rawValue)" }
        let skill: SelectedSkill
        let host: AgentHost
        let level: ExposureLevel
        let impact: InstallationImpact?
        let blockedPaths: [String]
        var issue: String?
    }

    let id: UUID
    let selection: Selection
    let destination: String
    let items: [Item]
    let blockedPaths: [String]
    let issues: [String]
    let magpieReview: InstallMagpieReview?
    fileprivate let records: [SkillIdentity: ManagedSkillRecord]
    fileprivate let bases: [SkillIdentity: CheckoutBasis]
    fileprivate let destinationsBySkill: [SkillIdentity: String]

    var impacts: [InstallationImpact] { items.compactMap(\.impact) }
    var impact: InstallationImpact? { items.count == 1 ? items[0].impact : nil }
    var canConfirm: Bool { blockedPaths.isEmpty && issues.isEmpty }

    var disclosedEntries: [EntryImpact] {
        if case .checked(_, let entries) = magpieReview { return entries }
        if items.count == 1 { return items[0].impact?.preservedEntries ?? [] }
        var seen = Set<String>()
        var result: [EntryImpact] = []
        for entry in impacts.flatMap(\.preservedEntries) {
            if seen.insert(entry.asFoundPath).inserted {
                result.append(entry)
            }
        }
        return result
    }

    struct CheckoutBasis: Equatable, Sendable {
        let directory: DiskDirectoryIdentity
        let contents: String
    }
}

struct InstallReadback: Equatable, Sendable {
    let selection: Selection
    let impact: InstallationImpact
    let projectionVerified: Bool
    let indexVerified: Bool
    let ruleVerified: Bool
    let issues: [String]
}

struct BatchInstallReadback: Equatable, Sendable {
    let selection: Selection
    let items: [InstallReadback]

    var allVerified: Bool { items.allSatisfy { $0.issues.isEmpty } }
    var issues: [String] { Array(Set(items.flatMap(\.issues))).sorted() }
}

enum InstallResult: Equatable, Sendable {
    case stored(SelectedSkill)
    case storedBatch([SelectedSkill])
    case installed(InstallReadback)
    case incomplete(InstallReadback)
    case batchInstalled(BatchInstallReadback)
    case batchIncomplete(BatchInstallReadback)
}

enum SourceInstallationError: LocalizedError {
    case busy, expired, noSkills, noLocalSkills, scanIncomplete(String), sourceChanged(String), dirty(String)
    case hostUnavailable(AgentHost), invalidSelection, differentRegistration(String), sharedEntry(String), installationChanged(String)
    case conflict(String)
    case saveFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .busy: "另一个操作正在运行。请等待完成后再添加来源。"
        case .expired: "本次确认已失效。请重新预览当前选择。"
        case .noSkills: "仓库里没有可用的 Skill。请核对仓库地址。"
        case .noLocalSkills: "此文件夹没有可用的本地 Skill。请选择包含 SKILL.md 的目录。"
        case .scanIncomplete(let path): "扫描不完整。请核对不可读或超出所选范围的路径：\(path)"
        case .sourceChanged(let path): "原件或来源已变化。请恢复原件后重新预览：\(path)"
        case .dirty(let path): "检出有本地修改。请核对并处理改动后重新预览：\(path)"
        case .hostUnavailable(let host): "\(host.displayName) 尚未检测到可用安装。请安装后重新预览，或仅加入我的 Skill。"
        case .invalidSelection: "请至少选择一条 Skill，并选择一个或多个宿主，或仅加入我的 Skill。"
        case .differentRegistration(let path): "此技能已锚定另一份检出。请从已登记条目安装：\(path)"
        case .sharedEntry(let path): "旧入口与所选宿主的安装冲突。请核对旧入口和分发归属，再重新预览：\(path)"
        case .installationChanged(let path): "目标入口或索引影响已变化。请核对路径后重新预览：\(path)"
        case .conflict(let reason): reason
        case .saveFailed(let path, let reason): "检出已保留：\(path)。无法保存选择。\(reason) 请修复后从当前检出重新选择。"
        }
    }
}

enum UpdateResult: Equatable, Sendable {
    static let cancellationConsequence = "已取消更新。该检出已回到“尚未检查”；重新检查后可恢复更新判断。"

    case success(checkoutPath: String, targetSHA: String)
    case upToDate
    case cancelled(checkoutPath: String)
    case failed(UpdateRunFailure)
}

struct UpdateRefreshFailure: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case partial
        case failed
    }

    let outcome: Outcome
    let issueCount: Int
}

struct UpdateLinkedEntry: Hashable, Sendable {
    let path: String
    let original: String
    let hosts: Set<AgentHost>
}

struct UpdateCheckoutImpact: Equatable, Sendable {
    let members: [UpdateAffectedSkill]
    let linkedEntries: Set<UpdateLinkedEntry>
    let projection: ProjectionRefreshImpact
}

struct PreparedCheckoutUpdate: Identifiable, Equatable, Sendable {
    var id: String { plan.checkoutCanonicalPath }
    let plan: UpdatePlan
    let impact: UpdateCheckoutImpact
}

struct UpdateCheckoutResult: Identifiable, Equatable, Sendable {
    var id: String { checkoutPath }
    let checkoutPath: String
    let outcome: UpdateResult
    var plan: UpdatePlan? = nil
}

struct PreparedUpdateBatch: Identifiable, Sendable {
    let id = UUID()
    let ready: [PreparedCheckoutUpdate]
    let excluded: [UpdateCheckoutResult]
    fileprivate let recheckedFacts: [CheckoutGitFacts]
}

struct UpdateBatchResult: Sendable {
    let items: [UpdateCheckoutResult]
    var projectionCount: Int = 0
    var projectionConflicts: [HostProjectionConflict] = []
    var projectionError: String? = nil
    var scanFailure: UpdateRefreshFailure? = nil
}

/// AppModel 的 Registry reset seam。生产使用 AppRegistry；测试注入失败只验证 intent 投影。
protocol RegistryResetting: Sendable {
    func reset(confirmed: Bool) async throws -> URL?
}

extension AppRegistry: RegistryResetting {}

struct ExposureChangePreview {
    let identity: SkillIdentity
    let levels: [AgentHost: ExposureLevel]
    let discoveryRule: DiscoveryRuleImpact
}

struct ExitPreview: Sendable {
    let identity: SkillIdentity
    let displayName: String
    let record: ManagedSkillRecord
    let intent: ExitIntent
    let claims: [VisibilityClaim]
    let inventory: EntryInventory
    let impact: WithdrawalPlan
}

struct ExitReport: Sendable {
    enum Registration: Equatable, Sendable {
        case unchanged, disabled(Set<AgentHost>), released, unverified
    }

    let identity: SkillIdentity
    let displayName: String
    let intent: ExitIntent
    let withdrawal: WithdrawalReport?
    let registration: Registration
    let recovery: String?
    let preview: ExitPreview?
    let inventory: EntryInventory

    var levelsByHost: [AgentHost: ExposureLevel] {
        guard registration != .released, let preview else { return [:] }
        return Dictionary(uniqueKeysWithValues: preview.claims.map { claim in
            if case .disabled(let hosts) = registration, hosts.contains(claim.host) {
                return (claim.host, .disabled)
            }
            return (claim.host, claim.exposureLevel)
        })
    }

    var handoffsMayStillRun: Set<ManagedSkillRecord.ConfirmedSharedLink> {
        let original = Set(preview?.record.confirmedSharedLinks ?? [])
        switch registration {
        case .unchanged, .unverified: return original
        case .disabled: return original.subtracting(preview?.impact.endHandoffs ?? [])
        case .released: return []
        }
    }

    var handoffRecovery: String? {
        handoffsMayStillRun.isEmpty ? nil : "旧链接移除授权仍可能生效。启动或重新扫描可能完成原交接。"
    }
}

enum ExitPhase: Sendable {
    case review(ExitPreview), applying, attention(ExitReport), finished(ExitReport)
}

@MainActor
final class AppModel: ObservableObject {

    // MARK: - 公开只读投影

    @Published private(set) var readModel: SkillReadModel = .empty()
    let feedback: ActionFeedbackCoordinator
    @Published private(set) var registryRecovery: RegistryRecovery?
    @Published private(set) var registryReady = false
    @Published private(set) var projectScanRootError: ProjectScanRootError?
    @Published private(set) var checkRunProgress: CheckRunProgress?
    @Published private(set) var checkRunSummary: CheckRunSummary?
    @Published private(set) var sourceMappingError: SourceMappingError?
    @Published private(set) var selectedUpdatePaths: Set<String> = []
    @Published private(set) var pendingUpdateBatch: PreparedUpdateBatch?
    @Published private(set) var activeRun: AppRun?
    @Published private(set) var updateBatchResult: UpdateBatchResult?
    @Published var searchQuery = ""
    @Published private(set) var loadReport: LoadReport?
    @Published private(set) var magpieHandoff: MagpieHandoff?
    private var handoffAccess: MagpieLibraryAccess?
    @Published private(set) var pendingTakeoverPreview: TakeoverSelectionPreview?
    @Published private(set) var pendingBatchExposure: BatchExposurePreview?
    @Published private(set) var pendingExposureChange: ExposureChangePreview?
    private var exposureQueue: Task<Void, Never>?
    @Published private(set) var exitPhase: ExitPhase?
    @Published private(set) var projectionConflicts: [HostProjectionConflict] = []
    @Published private(set) var projectionError: String?
    @Published private(set) var legacyResidueReport = LegacyResidueReport(
        verifiedPiArtifacts: [], unrecognizedPiExtensionPath: nil, sharedConfigHints: [], sharedConfigIssues: []
    )
    @Published private(set) var legacyResidueError: String?
    @Published private(set) var indexActionErrors: [AgentHost: String] = [:]
    private(set) var reconciliationWriteOperationsCount: Int?
    /// 审计历史投影。只服务「最近活动」呈现；永不参与裁决、freshness 或执行许可。
    @Published private(set) var auditHistory = AuditHistoryProjection(isUnavailable: false, items: [])
    /// Registry 重置成功后的 quarantine 备份路径（一次性呈现）。
    @Published private(set) var registryResetBackupPath: String?

    /// 收起的来源仓库行集合（默认全部展开）。瞬态 UI 状态，不持久化。
    @Published private(set) var collapsedSources: Set<SkillSourceKey> = []
    @Published private(set) var magpieMigration: MigrationState = .library
    @Published private(set) var exportedMagpieOriginal: MagpieExportReceipt?
    private var pendingMagpieExport: MagpieExport?
    @Published private(set) var magpieTakeoverInventory = MagpieDetectedInventory(
        libraryRoot: URL(fileURLWithPath: "/"), skills: []
    )
    @Published private(set) var magpieTakeoverJournal: TakeoverBatchJournal?
    @Published private(set) var isMagpieTakeoverRunning = false
    @Published private(set) var magpieTakeoverBannerDismissed = false
    @Published private(set) var magpieTakeoverToast: String?
    @Published private(set) var magpieTakeoverError: String?
    @Published private var sourceSession: SourceSession?
    var sourceChoices: [SelectedSkill] { sourceSession?.choices ?? [] }
    var sourcePreferredSubpath: String? { sourceSession?.preferredSubpath }
    var preselectedSourceChoices: [SelectedSkill] {
        guard let subpath = sourceSession?.preferredSubpath, !subpath.isEmpty else { return [] }
        let prefix = subpath + "/"
        return sourceChoices.filter {
            let relative = $0.id.repositoryRelativePath
            return relative == subpath || relative.hasPrefix(prefix)
        }
    }
    var pendingInstallPreview: InstallPreview? { sourceSession?.preview }
    var rememberedInstallHosts: Set<AgentHost> {
        loadRememberedInstallHosts().filter { availability(for: $0) == .installed }
    }

    var unscannedAntigravityPersonalRoutes: HostProfile.RouteProbe? {
        HostProfiles.antigravity.unscannedLegacyPersonalRoutes(home: homeDirectory, personalRoots: personalRoots)
    }

    // MARK: - 内部依赖（构造注入）

    private let personalRoots: [String]
    private let homeDirectory: URL
    private let persistence: Persistence
    private let autoDiscoverHostProjects: Bool
    private let projectionReconciler: any ProjectionReconciling
    private let projectExposureReconciler: any ProjectExposureReconciling
    private let ioCoordinator: DiscoveryIOCoordinator
    private let registry: AppRegistry
    private let registryResetter: any RegistryResetting
    private let audit: AuditEvidence
    private let gitInspector: any GitInspecting
    private let gitExecutor: any GitExecuting
    private let sourceStorage: URL
    private let now: () -> Date
    private let hasDeveloperTools: @Sendable () async -> Bool
    @Published private(set) var needsDeveloperTools = false
    private let avatarStore: SourceAvatarStore
    private let fetchAvatar: @Sendable (String) async -> Data?
    private let publicGitHubSourceOverride: (@Sendable (SkillSourceKey) -> Bool)?
    @Published private(set) var sourceAvatars: [String: Data] = [:]
    private var inFlightAvatars: Set<String> = []
    private let hostSearchPaths: [URL]
    private let hostApplications: [URL]
    private(set) var cachedInstalledHosts: [AgentHost] = []
    private let terminateApplication: () -> Void
    private let magpieReader: any MagpieReading
    private let magpieCLI: any MagpieCLIExecuting
    private let takeoverFaultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)?
    private let previewMagpieScope: (@MainActor () async -> MagpieImport.Scope)?
    private let originalVerdict: @Sendable (MagpieImport.OriginalEvidence) -> Original
    private var magpieRequest: (root: URL, scope: MagpieImport.Scope)?
    private var checkScope: [CheckRunTarget] = []
    private var checkRunTargetsByPath: [String: CheckRunTarget] = [:]
    private var checkItemOutcomes: [String: CheckRunItemOutcome] = [:]
    /// 用户取消确认或 Update Run 失败后，旧观察不能再次解锁可更新；新的成功检查才移除此瞬态约束。
    private var checkoutPathsRequiringNewCheck: Set<String> = []
    private var isTerminating = false
    private var discoveryRefreshToken: UInt64 = 0
    private var indexHealthRefreshToken: UInt64 = 0
    private var exitInspectionID: UUID?
    private var unverifiedExit: ExitReport?
    private var feedbackCancellable: AnyCancellable?
    private var activeTakeoverBatch: TakeoverBatchState?
    private var activeUndoBatch: TakeoverUndoBatchState?

    private struct TakeoverBatchState {
        var desiredByIdentity: [SkillIdentity: DesiredManagedSkill]
        let indexModes: [AgentHost: SkillIndexMode]
        var gitOriginCache: [String: String?] = [:]
        var touchedHosts: Set<AgentHost> = []
    }

    private struct TakeoverUndoBatchState {
        var managedByKey: [String: ManagedSkillRecord]
        var claimsByKey: [String: [VisibilityClaim]]
        var desiredByIdentity: [SkillIdentity: DesiredManagedSkill]
        let indexModes: [AgentHost: SkillIndexMode]
        var didWithdraw = false
    }

    init(
        personalRoots: [String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        persistence: Persistence = .live,
        gitInspector: any GitInspecting = GitClient(),
        gitExecutor: any GitExecuting = GitClient(),
        registryResetter: (any RegistryResetting)? = nil,
        projectionReconciler: any ProjectionReconciling = FileSystemProjectionReconciler(),
        projectExposureReconciler: any ProjectExposureReconciling = FileSystemProjectExposureReconciler(),
        legacyResidue: any LegacyResidueHandling = FileSystemLegacyResidueHandler(),
        terminateApplication: @escaping () -> Void = {},
        magpieReader: any MagpieReading = MagpieImportReader(),
        magpieCLI: (any MagpieCLIExecuting)? = nil,
        takeoverFaultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil,
        previewMagpieScope: (@MainActor () async -> MagpieImport.Scope)? = nil,
        originalVerdict: @escaping @Sendable (MagpieImport.OriginalEvidence) -> Original = SkillDirectory.original(for:),
        hostSearchPaths: [URL]? = nil,
        hostApplications: [URL]? = nil,
        feedback: ActionFeedbackCoordinator? = nil,
        now: @escaping () -> Date = Date.init,
        hasDeveloperTools: @escaping @Sendable () async -> Bool = DeveloperTools.isInstalled,
        fetchAvatar: @escaping @Sendable (String) async -> Data? = SourceAvatarStore.fetchAnonymousGitHubAvatar,
        isPublicGitHubSource: (@Sendable (SkillSourceKey) -> Bool)? = nil,
        contentFingerprint: @escaping @Sendable (String, String?) -> String? = {
            Discovery.contentFingerprint(ofSkillAtCanonicalPath: $0, checkoutBoundary: $1)
        }
    ) {
        self.now = now
        self.hasDeveloperTools = hasDeveloperTools
        self.avatarStore = SourceAvatarStore(
            directory: persistence.directoryURL.appendingPathComponent("avatar-cache", isDirectory: true)
        )
        self.fetchAvatar = fetchAvatar
        self.publicGitHubSourceOverride = isPublicGitHubSource
        let liveHome = homeDirectory == FileManager.default.homeDirectoryForCurrentUser
        self.autoDiscoverHostProjects = (personalRoots == nil) || !liveHome
        let resolvedPersonalRoots = personalRoots ?? HostProfiles.personalSkillRoots(homeDirectory: homeDirectory)
        let registry = AppRegistry(persistence: persistence, homeDirectory: homeDirectory, personalRoots: resolvedPersonalRoots)
        self.personalRoots = resolvedPersonalRoots
        self.homeDirectory = homeDirectory
        self.persistence = persistence
        self.projectionReconciler = projectionReconciler
        self.projectExposureReconciler = projectExposureReconciler
        self.ioCoordinator = DiscoveryIOCoordinator(
            projectionReconciler: projectionReconciler,
            legacyResidue: legacyResidue,
            personalRoots: resolvedPersonalRoots,
            homeDirectory: homeDirectory,
            contentFingerprint: contentFingerprint
        )
        self.registry = registry
        self.registryResetter = registryResetter ?? registry
        self.audit = AuditEvidence(persistence: persistence)
        self.gitInspector = gitInspector
        self.gitExecutor = gitExecutor
        sourceStorage = URL(fileURLWithPath: Discovery.resolveCanonical(persistence.directoryURL.path))
        let shellPaths = liveHome ? (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: String($0)) } : []
        self.hostSearchPaths = hostSearchPaths ?? ([homeDirectory.appendingPathComponent(".local/bin")] + shellPaths +
            (liveHome ? ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) } : []))
        self.hostApplications = hostApplications ?? ([homeDirectory.appendingPathComponent("Applications")] +
            (liveHome ? [URL(fileURLWithPath: "/Applications")] : []))
        self.terminateApplication = terminateApplication
        self.magpieReader = magpieReader
        self.magpieCLI = magpieCLI ?? LiveMagpieCLIExecutor(extraSearchPaths: self.hostSearchPaths)
        self.takeoverFaultInjector = takeoverFaultInjector
        self.previewMagpieScope = previewMagpieScope
        self.originalVerdict = originalVerdict
        let coordinator = feedback ?? ActionFeedbackCoordinator()
        self.feedback = coordinator
        self.feedbackCancellable = coordinator.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        self.cachedInstalledHosts = Self.computeInstalledHosts(
            searchPaths: self.hostSearchPaths,
            applications: self.hostApplications
        )
    }

    private static func computeInstalledHosts(
        searchPaths: [URL], applications: [URL]
    ) -> [AgentHost] {
        AgentHost.allCases.filter {
            HostProfiles.availability(for: $0, searchPaths: searchPaths, applications: applications) == .installed
        }
    }

    private func refreshHostAvailability() {
        cachedInstalledHosts = Self.computeInstalledHosts(
            searchPaths: hostSearchPaths,
            applications: hostApplications
        )
    }

    // MARK: - 启动流水线（ADR-0009 §13）

    /// 先载 Registry 与 Audit。Registry 受限恢复时阻断全部业务；Audit 损坏 fail-open。
    func start() async {
        guard activeRun == nil else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        refreshHostAvailability()
        let residue = await ioCoordinator.inspectLegacyResidue()
        guard !isTerminating else { return }
        legacyResidueReport = residue
        switch await registry.load() {
        case .ready:
            registryRecovery = nil
            await publishDiscovery(projectionRefresh: .reconcile)
            registryReady = true
        case .restricted(let recovery):
            registryRecovery = recovery
            registryReady = false
            readModel = .empty()
            checkScope = []
            cancelTakeover()
            pendingExposureChange = nil
            pendingUpdateBatch = nil
            selectedUpdatePaths = []
        }
        auditHistory = await audit.history()
        await refreshMagpieTakeoverState()
        await refreshLoadReport()
    }

    enum ProjectionRefresh: Sendable {
        case reconcile
        case update(Set<ProjectionTarget>)
        case index(AgentHost)
        case installation(InstallationImpact)
        case batch([InstallationImpact])
        case syncIndexes(Set<AgentHost>)
    }

    private static let maxConcurrentDiscoveryInspections = 6
    private var discoveryInspectionTasks: [UInt64: Task<[String: CheckoutGitFacts]?, Never>] = [:]

    private struct CheckoutInspectionRequest: Sendable {
        let path: String
        let scope: GitInspectionScope
    }

    private func nextDiscoveryRefreshToken() -> UInt64 {
        discoveryRefreshToken &+= 1
        for (token, task) in discoveryInspectionTasks where token != discoveryRefreshToken {
            task.cancel()
        }
        return discoveryRefreshToken
    }

    private func inspectCheckouts(
        _ paths: [String],
        scope: (String) -> GitInspectionScope,
        refreshToken: UInt64,
        respectsTaskCancellation: Bool
    ) async -> [String: CheckoutGitFacts]? {
        let isCancelled: @MainActor () -> Bool = {
            self.isTerminating ||
                self.discoveryRefreshToken != refreshToken ||
                (respectsTaskCancellation && Task.isCancelled)
        }
        guard !paths.isEmpty else { return isCancelled() ? nil : [:] }
        if isCancelled() { return nil }
        let items = paths.map { CheckoutInspectionRequest(path: $0, scope: scope($0)) }
        let limit = min(Self.maxConcurrentDiscoveryInspections, items.count)
        let inspector = gitInspector
        let inspectionTask = Task<[String: CheckoutGitFacts]?, Never> {
            await withTaskGroup(of: (String, CheckoutGitFacts).self) { group in
                var nextIndex = 0
                var results: [String: CheckoutGitFacts] = [:]
                results.reserveCapacity(items.count)

                while nextIndex < limit {
                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return nil
                    }
                    let item = items[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let facts = await inspector.inspectCheckout(at: item.path, scope: item.scope)
                        return (item.path, facts)
                    }
                }

                for await (path, facts) in group {
                    if Task.isCancelled || isCancelled() {
                        group.cancelAll()
                        return nil
                    }
                    results[path] = facts
                    if nextIndex < items.count {
                        let item = items[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let facts = await inspector.inspectCheckout(at: item.path, scope: item.scope)
                            return (item.path, facts)
                        }
                    }
                }

                if Task.isCancelled || isCancelled() {
                    return nil
                }
                return results
            }
        }
        discoveryInspectionTasks[refreshToken] = inspectionTask
        defer {
            if discoveryInspectionTasks[refreshToken] == inspectionTask {
                discoveryInspectionTasks[refreshToken] = nil
            }
        }
        return await withTaskCancellationHandler {
            await inspectionTask.value
        } onCancel: {
            if respectsTaskCancellation {
                inspectionTask.cancel()
            }
        }
    }

    func runDiscoveryRefreshForTesting() async -> Bool {
        await publishDiscovery() != nil
    }

    private func nextIndexHealthRefreshToken() -> UInt64 {
        indexHealthRefreshToken &+= 1
        return indexHealthRefreshToken
    }

    private struct DiscoveryRound {
        let records: [ManagedSkillRecord]
        let claims: [VisibilityClaim]
        let desired: [DesiredManagedSkill]
        let modes: [AgentHost: SkillIndexMode]
        let inventory: EntryInventory
        let reconciliation: ReconciliationReport?
    }

    @discardableResult
    private func publishDiscovery(
        updateRunFacts: [CheckoutGitFacts] = [],
        projectionRefresh: ProjectionRefresh? = nil,
        finishingExit: Bool = false
    ) async -> DiscoveryRound? {
        let refreshToken = nextDiscoveryRefreshToken()
        let isInvocationInspection = activeRun == .invocationInspection
        var cancelled: Bool {
            isTerminating ||
                discoveryRefreshToken != refreshToken ||
                (!finishingExit && Task.isCancelled &&
                    (isInvocationInspection || activeRun == .updateExecuting))
        }
        let managedRecords = await registry.managedSkills()
        let claims = await registry.visibilityClaims()
        let projectScanRoots = await registry.projectScanRoots()
        let localDirectories = Dictionary(uniqueKeysWithValues: projectScanRoots.compactMap { root in
            root.localSkillDirectory.map { (root.canonicalPath, $0) }
        })
        let availableLocalPaths = Set(projectScanRoots.filter {
            $0.localSkillDirectory != nil && $0.isAvailable
        }.map(\.canonicalPath))
        let observations = await registry.checkoutObservations().filter { checkoutPath, _ in
            !checkoutPathsRequiringNewCheck.contains(checkoutPath)
        }
        let updateRunFactsByPath = Dictionary(
            updateRunFacts.map { ($0.checkoutPath, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        func inspectionScope(for path: String) -> GitInspectionScope {
            observations[path]?.result == .success && updateRunFactsByPath[path] == nil
                ? .afterSuccessfulCheck
                : .localOnly
        }
        let respectsTaskCancellation = !finishingExit && (isInvocationInspection || activeRun == .updateExecuting)
        let managedPaths = Set(managedRecords.map(\.upstreamCheckoutCanonicalPath))
            .filter { localDirectories[$0] == nil }
            .sorted()
        guard var factsByCheckoutPath = await inspectCheckouts(
            managedPaths,
            scope: inspectionScope(for:),
            refreshToken: refreshToken,
            respectsTaskCancellation: respectsTaskCancellation
        ) else { return nil }
        if cancelled { return nil }
        let desired = DesiredManagedSkill.fromRegistry(
            records: managedRecords, claims: claims, gitFactsByCheckoutPath: factsByCheckoutPath,
            localDirectories: localDirectories
        )
        let modes = await registry.indexModes()
        if cancelled { return nil }
        let reconciliation: ReconciliationReport?
        if case .update(let targets) = projectionRefresh {
            let verified = Dictionary(updateRunFacts.map { ($0.checkoutPath, $0) }, uniquingKeysWith: { _, latest in latest })
            let liveTargets = targets.filter { target in
                guard let current = factsByCheckoutPath[target.physicalRoot], let previous = verified[target.physicalRoot] else { return false }
                return matchesUpdateFacts(current, previous, sourceKey: target.identity.sourceKey)
            }
            let changed = targets.subtracting(liveTargets).map {
                HostProjectionConflict(skillIdentity: $0.identity, host: $0.host, targetPath: $0.entryPath,
                                       reason: .installationScopeChanged)
            }
            let report = await synchronizeProjections(
                desired, indexModes: modes, refresh: .update(liveTargets), refreshToken: refreshToken
            )
            if cancelled { return nil }
            projectionConflicts += changed
            reconciliation = ReconciliationReport(writeOperationsCount: report?.writeOperationsCount ?? 0,
                                                   indexedCountByHost: report?.indexedCountByHost ?? [:],
                                                   conflicts: (report?.conflicts ?? []) + changed)
        } else if let projectionRefresh {
            reconciliation = await synchronizeProjections(
                desired, indexModes: modes, refresh: projectionRefresh, refreshToken: refreshToken
            )
            if cancelled { return nil }
        } else {
            reconciliation = nil
        }
        let manualProjectRoots = projectScanRoots.filter {
            $0.passesGuardrails && $0.localSkillDirectory == nil
        }.map(\.canonicalPath)
        let localOnlyPaths = projectScanRoots.filter {
            $0.passesGuardrails && $0.localSkillDirectory != nil && $0.isAvailable
        }.map(\.canonicalPath)
        let recordScan = autoDiscoverHostProjects
            ? HostProjectRecordReader.read(homeDirectory: homeDirectory, personalRoots: personalRoots)
            : .empty
        let inspector = gitInspector
        let deduplicatedAutoProjects = await HostProjectRecordReader.deduplicateWorktrees(
            recordScan.projectPaths,
            commonGitDir: { await inspector.commonGitDir(at: $0) }
        )
        var projectPaths: [String] = []
        var seenProjectPaths = Set<String>()
        for manual in manualProjectRoots where seenProjectPaths.insert(manual).inserted {
            projectPaths.append(manual)
        }
        for autoProject in deduplicatedAutoProjects {
            for skillRoot in HostProjectRecordReader.existingSkillRoots(in: autoProject) {
                if seenProjectPaths.insert(skillRoot).inserted { projectPaths.append(skillRoot) }
            }
        }
        for localPath in localOnlyPaths where seenProjectPaths.insert(localPath).inserted {
            projectPaths.append(localPath)
        }
        let selectedSkillRoots = Dictionary(uniqueKeysWithValues: projectPaths.compactMap { path in
            availableLocalPaths.contains(path) ? (path, path) : retainedCheckout(containing: path).map { (path, $0) }
        })
        let scanResult = await ioCoordinator.scanAll(
            projectRoots: projectPaths,
            discoverMarkerCheckouts: !isInvocationInspection,
            selectedSkillRoots: selectedSkillRoots,
            desired: desired
        )
        if cancelled { return nil }
        let checkoutPaths = scanResult.candidateSourceRoots
            .union(scanResult.skills.compactMap(\.repositoryRootPath))
            .filter { factsByCheckoutPath[$0] == nil && localDirectories[$0] == nil }
            .sorted()
        guard let discoveredFacts = await inspectCheckouts(
            checkoutPaths,
            scope: inspectionScope(for:),
            refreshToken: refreshToken,
            respectsTaskCancellation: respectsTaskCancellation
        ) else { return nil }
        for (path, facts) in discoveredFacts {
            factsByCheckoutPath[path] = facts
        }
        let mappings = await registry.sourceMappings()
        let contents = SkillDirectory.contents(
            from: scanResult, homeDirectory: homeDirectory,
            gitFactsByCheckoutPath: factsByCheckoutPath,
            mappings: mappings,
            managedRecords: managedRecords, localSkillPaths: availableLocalPaths
        )
        var verifiedUpdatePaths: Set<String> = []
        for checked in updateRunFacts {
            guard let source = contents.sources.first(where: { source in
                source.checkouts.contains { $0.canonicalPath == checked.checkoutPath }
            }), let local = factsByCheckoutPath[checked.checkoutPath],
                matchesUpdateFacts(local, checked, sourceKey: source.id) else { continue }
            // Update Run 的重查或 post-verify 是本次刷新一次性事实；不写 Observation，也不跨刷新保留。
            factsByCheckoutPath[checked.checkoutPath] = checked
            verifiedUpdatePaths.insert(checked.checkoutPath)
        }
        for source in contents.sources {
            for checkout in source.checkouts {
                guard !verifiedUpdatePaths.contains(checkout.canonicalPath),
                      let facts = factsByCheckoutPath[checkout.canonicalPath],
                      facts.relativePosition != .unknown else { continue }
                let isFresh = observations[checkout.canonicalPath].map { observation in
                    CheckoutEligibility.observationIsFresh(
                        observation,
                        facts: facts,
                        sourceKey: source.id
                    )
                } ?? false
                if !isFresh {
                    factsByCheckoutPath[checkout.canonicalPath] = facts.withRelativePosition(.unknown)
                }
            }
        }
        let checkoutCardsBySource = Dictionary(uniqueKeysWithValues: contents.sources.map { source in
            let cards = source.checkouts.compactMap { checkout -> CheckoutCardReadModel? in
                guard let facts = factsByCheckoutPath[checkout.canonicalPath] else { return nil }
                let currentTarget = CheckRunTarget(sourceKey: source.id, facts: facts)
                let belongsToDisplayedRun = checkRunTargetsByPath[checkout.canonicalPath]?
                    .matches(currentTarget) ?? false
                let checkOutcome = belongsToDisplayedRun
                    ? checkItemOutcomes[checkout.canonicalPath]
                    : nil
                let displayedObservation = displayedObservation(
                    observations[checkout.canonicalPath],
                    facts: facts,
                    sourceKey: source.id
                )
                return CheckoutCardReadModel(
                    facts: facts,
                    state: CheckoutEligibility.evaluate(facts: facts, sourceKey: source.id),
                    observation: displayedObservation,
                    checkOutcome: checkOutcome,
                    isChecking: checkRunProgress != nil &&
                        belongsToDisplayedRun && checkOutcome == nil &&
                        CheckRunner.notApplicableState(for: currentTarget) == nil
                )
            }
            return (source.id, cards)
        })
        if cancelled { return nil }
        let legacy = isInvocationInspection ? await ioCoordinator.inspectLegacyResidue() : legacyResidueReport
        if cancelled { return nil }
        let inspection = await inspectProjectionEntries(modes, desired: desired)
        if cancelled { return nil }
        let inventory = EntryInventory.assemble(
            scan: scanResult, contents: contents, homeDirectory: homeDirectory, desired: desired,
            projections: inspection.byHost, legacy: legacy, entryIssuesByHost: inspection.issues,
            rejectedProjects: projectScanRoots.filter {
                !$0.passesGuardrails || ($0.localSkillDirectory != nil && !$0.isAvailable)
            }.compactMap { root in
                root.unavailableReason.map { ScanIssue(path: root.asFoundPath, reason: $0) }
            }
        )
        if cancelled { return nil }
        if isInvocationInspection { legacyResidueReport = legacy }
        let sourcesByID = Dictionary(contents.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let handoffByIdentity: [SkillIdentity: ManagedSkillRecord.ExternalHandoff] = Dictionary(
            managedRecords.compactMap { record in
                guard let handoff = record.externalHandoff,
                      let key = SkillSourceKey(registryValue: record.skillSourceKey) else { return nil }
                return (SkillIdentity(sourceKey: key, repositoryRelativePath: record.repositoryRelativePath), handoff)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let conflictsByIdentity = Dictionary(
            grouping: isInvocationInspection ? inventory.conflicts : projectionConflicts,
            by: \.skillIdentity
        )
        readModel = SkillReadModel(
            sources: contents.sources,
            unattributedInstallations: contents.unattributedInstallations,
            mappingTargets: contents.mappingTargets,
            invalidMappings: contents.invalidMappings,
            issues: inventory.issues,
            scanOutcome: scanResult.outcome,
            projectCheckouts: scanResult.projectCheckouts,
            projectScanRoots: projectScanRoots,
            checkoutCardsBySource: checkoutCardsBySource,
            managedSkills: desired.map { skill in
                let source = sourcesByID[skill.identity.sourceKey]
                let entry = source?.skills(atCheckoutCanonicalPath: skill.upstreamCheckoutCanonicalPath)
                    .first { $0.id == skill.identity }
                let handoff = handoffByIdentity[skill.identity]
                var conflicts = conflictsByIdentity[skill.identity] ?? []
                if let handoff {
                    conflicts = conflicts.map { conflict in
                        guard conflict.host == handoff.host,
                              Discovery.contains(conflict.targetPath, inCheckout: handoff.entryPath),
                              conflict.reason == .unmanagedTargetExists ||
                            conflict.reason == .foreignManagedIdentity else { return conflict }
                        return HostProjectionConflict(skillIdentity: skill.identity, host: handoff.host,
                            targetPath: handoff.entryPath, reason: .externalEntryReturned)
                    }
                }
                return ManagedSkillReadModel(
                    id: skill.identity,
                    upstreamSkillCanonicalPath: skill.upstreamSkillCanonicalPath,
                    displayName: entry?.displayName ?? skill.directorySlug,
                    isUpstreamAvailable: entry != nil && skill.actualSourceKey == skill.identity.sourceKey,
                    levelsByHost: skill.levelsByHost,
                    conflicts: conflicts, handoff: handoff
                )
            },
            visibilityClaims: claims,
            indexHealthByHost: inspection.byHost.mapValues(\.health),
            descriptionsByPath: Dictionary(
                scanResult.skills.map { ($0.canonicalPath, $0.description) },
                uniquingKeysWith: { first, _ in first }
            ),
            entryInventory: inventory,
            verifiedNamesByPath: Dictionary(scanResult.skills.compactMap { skill in
                skill.verifiedName.map { (skill.canonicalPath, $0) }
            }, uniquingKeysWith: { first, _ in first }),
            projectRecordWarnings: recordScan.warnings,
            projectVisibilityClaims: await registry.projectVisibilityClaims(),
            automaticProjectRoots: Set(recordScan.projectPaths)
        )
        checkScope = contents.sources.flatMap { source in
            source.checkouts.compactMap { checkout in
                factsByCheckoutPath[checkout.canonicalPath].map {
                    CheckRunTarget(sourceKey: source.id, facts: $0)
                }
            }
        }
        selectedUpdatePaths.formIntersection(eligibleUpdateCheckoutPaths)
        return DiscoveryRound(records: managedRecords, claims: claims, desired: desired, modes: modes,
                              inventory: inventory, reconciliation: reconciliation)
    }

    private func matchesUpdateFacts(_ current: CheckoutGitFacts, _ checked: CheckoutGitFacts, sourceKey: SkillSourceKey) -> Bool {
        guard let identity = CheckoutEligibility.identityDigest(facts: checked, sourceKey: sourceKey) else { return false }
        return current.inspectionFailure == nil && current.head == checked.head &&
            current.upstream == checked.upstream && current.dirty == checked.dirty &&
            current.siblingBranchConflict == checked.siblingBranchConflict &&
            SkillSourceKey(checkoutPath: current.checkoutPath, facts: current) == sourceKey &&
            CheckoutEligibility.identityDigest(facts: current, sourceKey: sourceKey) == identity
    }

    // MARK: - UI Intents

    /// 用户请求重新扫描。
    func rescan() async {
        guard registryReady, activeRun == nil else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        refreshHostAvailability()
        let residue = await ioCoordinator.inspectLegacyResidue()
        guard !isTerminating else { return }
        legacyResidueReport = residue
        await publishDiscovery(projectionRefresh: .reconcile)
    }

    func refreshIndexHealth() async {
        let discoveryToken = discoveryRefreshToken
        let indexToken = nextIndexHealthRefreshToken()
        let modes = await registry.indexModes()
        let desired = await DesiredManagedSkill.fromRegistry(
            records: registry.managedSkills(), claims: registry.visibilityClaims(), gitFactsByCheckoutPath: [:]
        )
        let health = await inspectIndexes(modes, desired: desired)
        guard !isTerminating, !Task.isCancelled,
              discoveryRefreshToken == discoveryToken,
              indexHealthRefreshToken == indexToken else { return }
        readModel.indexHealthByHost = health
    }

    private func inspectIndexes(
        _ modes: [AgentHost: SkillIndexMode], desired: [DesiredManagedSkill]
    ) async -> [AgentHost: SkillIndexHealth] {
        await ioCoordinator.inspectIndexes(modes, desired: desired)
    }

    private func inspectProjectionEntries(
        _ modes: [AgentHost: SkillIndexMode], desired: [DesiredManagedSkill]
    ) async -> ProjectionEntriesInspection {
        await ioCoordinator.inspectProjectionEntries(modes, desired: desired)
    }

    func setIndexMode(_ mode: SkillIndexMode, for host: AgentHost) async {
        await synchronizeIndex(for: host, selecting: mode)
    }

    func repairIndex(for host: AgentHost) async {
        await synchronizeIndex(for: host, selecting: nil)
    }

    private func synchronizeIndex(for host: AgentHost, selecting mode: SkillIndexMode?) async {
        guard registryReady, activeRun == nil,
              HostProfiles.all.contains(where: { $0.host == host && $0.verificationStatus.isWritable })
        else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        indexActionErrors[host] = nil
        if let mode {
            do {
                try await registry.setIndexMode(mode, for: host)
            } catch {
                publishProjectionRegistryError(error)
                indexActionErrors[host] = projectionError
                return
            }
        }
        await publishDiscovery(projectionRefresh: .index(host))
        if let projectionError {
            indexActionErrors[host] = projectionError
        } else if let health = readModel.indexHealthByHost[host],
                  health.state == .notGenerated || health.state == .unavailable(.modeMismatch) ||
                      health.state == .unavailable(.missingDirectory),
                  let conflict = projectionConflicts.first(where: { $0.host == host }) {
            indexActionErrors[host] = conflict.recoverySuggestion
        }
    }

    func requestTakeover(
        for identity: SkillIdentity, original: String? = nil, host: AgentHost? = nil,
        initialLevel: ExposureLevel? = nil
    ) {
        guard registryReady, activeRun == nil, retainedSourcePath(for: identity) == nil || isLocalSource(identity) else { return }
        let needsReview = magpieHandoff != nil && pendingTakeoverPreview?.skillIdentity == identity
        cancelTakeover()
        pendingExposureChange = nil
        projectionError = nil
        if needsReview { magpieHandoff = .blocked(.unknown("接管选择已变化。")) }
        if readModel.canRequestTakeover(for: identity) {
            pendingTakeoverPreview = takeoverPreview(for: identity, original: original, host: host, level: initialLevel)
        }
    }

    private func takeoverPreview(
        for identity: SkillIdentity, original: String?, host: AgentHost?, level: ExposureLevel?
    ) -> TakeoverSelectionPreview? {
        LibrarySelection.takeover(
            for: identity, original: original, host: host, level: level, readModel: readModel,
            homeDirectory: homeDirectory, projectionReconciler: projectionReconciler
        )
    }

    func cancelTakeover() {
        handoffAccess = nil
        magpieHandoff = nil
        pendingTakeoverPreview = nil
    }

    var takeoverDiscoveryRuleImpact: DiscoveryRuleImpact? {
        pendingTakeoverPreview?.installation?.rule
    }

    var canConfirmTakeover: Bool {
        guard activeRun == nil, pendingTakeoverPreview?.installation != nil else { return false }
        return magpieHandoff?.canConfirm ?? true
    }

    func approveMagpieHandoff(_ approved: Bool) {
        guard activeRun == nil, let handoff = magpieHandoff else { return }
        magpieHandoff?.approval = approved ? handoff.verifiedStop : nil
    }

    func reviewMagpieHandoff(at library: URL) async {
        guard registryReady, activeRun == nil, let selection = pendingTakeoverPreview else { return }
        activeRun = .invocationInspection
        defer { activeRun = nil }
        let access = MagpieLibraryAccess(library)
        handoffAccess = access
        guard await publishDiscovery() != nil, handoffAccess === access else { return }
        let result = await magpieFacts(at: library, scope: magpieScope())
        guard handoffAccess === access else { return }
        guard let current = takeoverPreview(for: selection.skillIdentity, original: selection.selectedOriginal,
                                            host: selection.host, level: selection.level) else {
            magpieHandoff = .blocked(.unknown("无法核实原件。"))
            return
        }
        pendingTakeoverPreview = current
        switch result {
        case .failure(let error): magpieHandoff = .blocked(.unknown(error.localizedDescription))
        case .success(let facts):
            magpieHandoff = .review(current, library: library, facts: facts, links: readModel.entryInventory.discoveredLinks,
                                    original: originalVerdict)
        }
    }

    func recheckMagpieStop() async {
        guard registryReady, activeRun == nil, magpieHandoff?.state.canRecheckStop == true else { return }
        activeRun = .invocationInspection
        defer { activeRun = nil }
        _ = await refreshHandoff(approvedStop: nil)
    }

    private func refreshHandoff(approvedStop: EntryReadback?) async -> DiscoveryRound? {
        guard let access = handoffAccess, let approved = magpieHandoff?.preview,
              let selection = pendingTakeoverPreview, let path = selection.selectedOriginal,
              let round = await publishDiscovery(), handoffAccess === access else { return nil }
        let result = await magpieFacts(at: access.root, scope: magpieScope())
        guard handoffAccess === access, !Task.isCancelled else { return nil }
        guard case .success(let facts) = result else {
            if case .failure(let error) = result { magpieHandoff = .blocked(.unknown(error.localizedDescription)) }
            return nil
        }
        guard readModel.canRequestTakeover(for: selection.skillIdentity),
              let current = takeoverPreview(for: selection.skillIdentity, original: path,
                                            host: approved.host, level: approved.level),
              current.originalDirectory == selection.originalDirectory,
              current.upstreamCheckoutCanonicalPath == approved.target.physicalRoot,
              Discovery.contentFingerprint(ofSkillAtCanonicalPath: path, checkoutBoundary: approved.target.physicalRoot)
                == approved.fingerprint else {
            magpieHandoff?.state = .blocked(.unknown("原件已变化。"))
            return nil
        }
        let disk = ProjectionDisk(home: homeDirectory)
        let retry = magpieHandoff?.registrationRetry
        if let retry {
            let entry = URL(fileURLWithPath: approved.target.entryPath)
            guard (try? disk.itemType(entry)) == .typeDirectory, retry.matches(entry.path),
                  current.desired == selection.desired, let impact = selection.installation,
                  (round.modes[approved.host] ?? .catalog) == impact.indexMode else {
                magpieHandoff?.state = .failed("已写入的投影或预期索引已变化，无法补登记。")
                return nil
            }
        }
        let state = approved.stopState(facts, originalVerdict: originalVerdict, disk: disk,
                                       approved: approvedStop, hasVerifiedProjection: retry != nil)
        if let record = facts.records.first(where: { $0.id == approved.recordID }) {
            magpieHandoff?.readers = record.unsupportedReaders(at: approved.target.entryPath)
        }
        guard case .stopped(let readback) = state else {
            magpieHandoff?.state = state
            return nil
        }
        if retry != nil {
            magpieHandoff?.registrationRetry?.stop = readback
            magpieHandoff?.state = state
            return round
        }
        guard let impact = current.installation, impact.target == approved.target,
              impact.replacedLink == nil, !impact.maintainsProjection, approvedStop == nil || current == selection else {
            magpieHandoff?.state = .blocked(.unknown(current.issue ?? "入口或安装影响已变化。"))
            return nil
        }
        pendingTakeoverPreview = current
        magpieHandoff?.state = state
        return round
    }

    private func confirmMagpieHandoff() async {
        let retry = magpieHandoff?.registrationRetry
        guard let readback = magpieHandoff?.verifiedStop, let approved = magpieHandoff?.preview else { return }
        guard let round = await refreshHandoff(approvedStop: readback) else {
            magpieHandoff?.approval = nil
            return
        }
        guard let choice = pendingTakeoverPreview, let skill = choice.desired, let impact = choice.installation else { return }
        let target = impact.target
        let desired = round.desired + [skill]
        let report: ReconciliationReport?
        if retry == nil {
            report = await synchronizeProjections(desired, indexModes: round.modes, refresh: .installation(impact))
        } else {
            report = nil
        }
        var artifacts: [String] = []
        do {
            let observed = try await ioCoordinator.inspectEntries(
                for: target.host, desired: desired, requested: impact.indexMode
            )
            let projection = observed.entries.contains {
                $0.isInstallation && $0.asFoundPath == target.entryPath && $0.identity == target.identity &&
                    $0.hostImpacts.contains { $0.authority == .verified(.reefward) }
            }
            let rows = observed.entries.filter { $0.kind == .indexRow(target.entryPath + "/SKILL.md") }
            if projection { artifacts.append(target.entryPath) }
            if !rows.isEmpty { artifacts.append(impact.indexPath) }
            let indexOK = target.level == .indexed
                ? rows.count == 1 && observed.indexCoverage == .verified && observed.health.actualMode == impact.indexMode
                : rows.isEmpty && (observed.indexCoverage == .verified || observed.indexCoverage == .notGenerated)
            let conflict = ((report?.conflicts ?? []) + observed.conflicts).first { $0.skillIdentity == target.identity }
            guard report != nil || retry != nil, conflict == nil, projection, indexOK else {
                let reason = conflict?.localizedDescription ?? projectionError ?? "投影或索引读回不符。"
                magpieHandoff?.state = .failed(MagpieHandoff.failure(target, reason, artifacts))
                return
            }
            var record = ManagedSkillRecord(skillSourceKey: target.identity.sourceKey.registryValue,
                repositoryRelativePath: target.identity.repositoryRelativePath,
                upstreamCheckoutCanonicalPath: target.physicalRoot, directorySlug: skill.directorySlug)
            record.externalHandoff = .init(host: target.host, entryPath: target.entryPath, distributor: .magpie,
                                           entryID: approved.recordID.rawValue, stoppedAt: readback.stoppedAt)
            if retry != nil {
                try await registry.checkRegistryBytes()
            } else if approved.relocatedOriginal != nil {
                magpieHandoff?.registrationRetry = .init(stop: readback, path: target.entryPath)
            }
            try await registry.upsertManagedSkill(record, initialClaims: makeClaims([target.host: target.level], for: target.identity))
            do {
                try await registry.checkRegistryBytes()
            } catch {
                magpieHandoff?.state = .failed("Registry 登记结果待核实 · " + target.entryPath + " · " + error.localizedDescription)
                return
            }
            cancelTakeover()
            await publishDiscovery()
        } catch {
            let reason = (error as? PersistenceError).map { ProjectScanRootError.persistence($0).reason }
                ?? error.localizedDescription
            magpieHandoff?.state = .failed(MagpieHandoff.failure(target, reason, artifacts))
        }
    }

    func confirmTakeover() async {
        guard registryReady, canConfirmTakeover, let preview = pendingTakeoverPreview,
              let installation = preview.installation else { return }
        activeRun = .invocationInspection
        defer { activeRun = nil }
        if magpieHandoff != nil {
            await confirmMagpieHandoff()
            return
        }
        cancelTakeover()
        let identity = preview.skillIdentity
        let target = installation.target
        guard await publishDiscovery() != nil, readModel.canRequestTakeover(for: identity),
              takeoverPreview(for: identity, original: preview.selectedOriginal, host: target.host, level: target.level) == preview
        else {
            projectionError = "原件或旧入口已变化。请重新查看接管影响。"
            return
        }
        let record = ManagedSkillRecord(
            skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: identity.repositoryRelativePath,
            upstreamCheckoutCanonicalPath: preview.upstreamCheckoutCanonicalPath, directorySlug: preview.directorySlug
        )
        do {
            try await registry.upsertManagedSkill(record, initialClaims: makeClaims([target.host: target.level], for: identity))
            await publishDiscovery(projectionRefresh: .installation(installation))
        } catch {
            publishProjectionRegistryError(error)
        }
    }

    func changeExposure(
        _ changes: [SkillIdentity: [AgentHost: ExposureLevel]], sharedEntryApproved: Bool
    ) async -> ExposureChangeOutcome {
        let outcome = await enqueue { await self.applyExposure(changes, sharedEntryApproved: sharedEntryApproved) }
        await refreshLoadReport()
        return outcome
    }

    func startupTokens(for identity: SkillIdentity) -> Int? {
        guard let skill = readModel.managedSkills.first(where: { $0.id == identity }) else { return nil }
        let description = readModel.descriptionsByPath[skill.upstreamSkillCanonicalPath] ?? ""
        return TokenEstimate.tokens(characters: skill.displayName.count + 1 + description.count)
    }

    func refreshLoadReport() async {
        let historyURL = persistence.directoryURL.appendingPathComponent("load-history.json")
        let existing: [LoadSnapshot]
        do {
            existing = try LoadHistory.load(from: historyURL)
        } catch {
            loadReport = nil
            return
        }
        let existingHosts = Set(existing.map(\.host))
        var snapshots: [LoadSnapshot] = []
        for host in AgentHost.allCases {
            let skills = readModel.managedSkills
                .filter { $0.levelsByHost[host] != nil }
                .compactMap { skill -> LoadSnapshot.Skill? in
                    guard let tokens = startupTokens(for: skill.id) else { return nil }
                    return LoadSnapshot.Skill(
                        name: skill.displayName, level: skill.levelsByHost[host] ?? .direct, tokens: tokens
                    )
                }
                .sorted { $0.name < $1.name }
            if skills.isEmpty {
                guard registryRecovery == nil, existingHosts.contains(host) else { continue }
                snapshots.append(LoadSnapshot(at: now(), host: host, indexTokens: 0, skills: []))
                continue
            }
            snapshots.append(LoadSnapshot(
                at: now(),
                host: host,
                indexTokens: readModel.indexHealthByHost[host]?.l1EstimatedTokens ?? 0,
                skills: skills
            ))
        }
        do {
            try LoadHistory.append(snapshots, to: historyURL)
        } catch {
            loadReport = nil
            return
        }
        let home = homeDirectory
        let referenceDate = now()
        let task = Task.detached { () -> LoadReport? in
            do {
                let history = try LoadHistory.load(from: historyURL)
                let calendar = Calendar.current
                let since = LoadReport.firstDay(endingAt: referenceDate, calendar: calendar)
                let startups = StartupScanner.startups(home: home, since: since)
                return LoadReport.make(startups: startups, history: history, now: referenceDate, calendar: calendar)
            } catch {
                return nil
            }
        }
        loadReport = await task.value
    }

    private func enqueue<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) async -> Value {
        let previous = exposureQueue
        let change = Task {
            await previous?.value
            await waitUntilIdle()
            if unverifiedExit != nil {
                await recheckExit()
                cancelExit()
            }
            return await work()
        }
        exposureQueue = Task { _ = await change.value }
        return await change.value
    }

    func release(_ identities: [SkillIdentity]) async -> (released: [ReleasedSkill], issues: [SkillIdentity: [String]]) {
        await enqueue {
            var released: [ReleasedSkill] = []
            var issues: [SkillIdentity: [String]] = [:]
            for identity in identities {
                await self.previewExit(.release, for: identity)
                if case .review = self.exitPhase { await self.confirmExit() }
                if case .finished(let report) = self.exitPhase, let preview = report.preview {
                    released.append(ReleasedSkill(identity: identity, record: preview.record, claims: preview.claims))
                } else if case .attention(let report) = self.exitPhase {
                    issues[identity] = ["没有移除。\(report.recovery ?? "请重新扫描后再试。")"]
                } else {
                    issues[identity] = ["没有移除。请重新扫描后再试。"]
                }
                self.cancelExit()
            }
            return (released, issues)
        }
    }

    func restore(_ skills: [ReleasedSkill]) async -> [SkillIdentity: [String]] {
        await enqueue {
            var issues: [SkillIdentity: [String]] = [:]
            self.activeRun = .projectionSync
            defer { self.activeRun = nil }
            for skill in skills where self.readModel.managedSkill(for: skill.identity) == nil {
                do {
                    try await self.registry.upsertManagedSkill(skill.record, initialClaims: skill.claims)
                } catch {
                    issues[skill.identity] = ["没有恢复。\(error.localizedDescription)"]
                }
            }
            await self.publishDiscovery(projectionRefresh: .reconcile)
            return issues
        }
    }

    private func waitUntilIdle() async {
        while activeRun != nil {
            for await run in $activeRun.values where run == nil { break }
        }
    }

    private func applyExposure(
        _ changes: [SkillIdentity: [AgentHost: ExposureLevel]], sharedEntryApproved: Bool
    ) async -> ExposureChangeOutcome {
        guard registryReady, unverifiedExit == nil else {
            return .finished(issues: changes.mapValues { _ in ["现在无法改档。请重新扫描后再试。"] })
        }
        var managed = changes.filter { readModel.managedSkill(for: $0.key) != nil }
        var issues: [SkillIdentity: [String]] = [:]
        let first = changes.filter { managed[$0.key] == nil }
        var distributed: Set<SkillIdentity> = []
        if !first.isEmpty {
            guard let taken = await takeOver(first, sharedEntryApproved: sharedEntryApproved) else {
                return .needsSharedEntryApproval
            }
            issues = taken.issues
            distributed = taken.distributed
            managed.merge(taken.disabling) { $1 }
        }
        guard !managed.isEmpty else { return .finished(issues: issues, distributedByMagpie: distributed) }
        await previewBatchExposure(managed.mapValues { levels in
            levels.mapValues { $0 == .disabled ? .disabled : .enabled($0) }
        })
        guard let preview = pendingBatchExposure else {
            for identity in managed.keys { issues[identity, default: []].append("现在无法改档。请重新扫描后再试。") }
            return .finished(issues: issues, distributedByMagpie: distributed)
        }
        for row in preview.rows {
            if let issue = row.issue { issues[row.identity, default: []].append(issue) }
        }
        guard !preview.eligible.isEmpty else {
            pendingBatchExposure = nil
            return .finished(issues: issues, distributedByMagpie: distributed)
        }
        for issue in await applyBatchExposure(preview) {
            for identity in issue.identity.map({ [$0] }) ?? Array(managed.keys) {
                issues[identity, default: []].append(issue.text)
            }
        }
        for row in preview.eligible {
            for case .retain(let entry, _) in row.withdrawal?.hosts[row.host] ?? []
            where entry.involvedHosts.contains(row.host) {
                issues[row.identity, default: []].append(Self.sharedEntryNotice(row.host, path: entry.asFoundPath))
            }
        }
        return .finished(issues: issues, distributedByMagpie: distributed)
    }

    private func isDistributedByMagpie(_ entry: SkillDirectoryEntry) -> Bool {
        let library = InstallMagpieReview.path(homeDirectory.appendingPathComponent(".config/magpie/library/skills").path) + "/"
        return entry.installations.contains { installation in
            guard let link = readModel.entryInventory.discoveredLinks[installation.asFoundPath] else { return false }
            let parent = URL(fileURLWithPath: installation.asFoundPath).deletingLastPathComponent()
            let target = URL(fileURLWithPath: link, relativeTo: parent).standardizedFileURL.path
            return InstallMagpieReview.path(target).hasPrefix(library)
        }
    }

    private static func sharedEntryNotice(_ host: AgentHost, path: String) -> String {
        "\(host.displayName) 仍会从共用位置读到它。要完全停用，请移走 \(path)。"
    }

    private func takeOver(
        _ changes: [SkillIdentity: [AgentHost: ExposureLevel]], sharedEntryApproved: Bool
    ) async -> (
        issues: [SkillIdentity: [String]], disabling: [SkillIdentity: [AgentHost: ExposureLevel]],
        distributed: Set<SkillIdentity>
    )? {
        activeRun = .invocationInspection
        defer { activeRun = nil }
        projectionError = nil
        guard await publishDiscovery() != nil else {
            return (changes.mapValues { _ in ["扫描已中断。请重新扫描后再试。"] }, [:], [])
        }
        var issues: [SkillIdentity: [String]] = [:]
        var distributed: Set<SkillIdentity> = []
        var ready: [SkillIdentity: [TakeoverSelectionPreview]] = [:]
        var disabling: [SkillIdentity: [AgentHost: ExposureLevel]] = [:]
        for (identity, levels) in changes {
            guard readModel.canRequestTakeover(for: identity), let entry = readModel.skillEntry(for: identity) else {
                issues[identity] = ["技能位置已变化。请重新扫描后再试。"]
                continue
            }
            if isDistributedByMagpie(entry) {
                distributed.insert(identity)
                continue
            }
            for (host, level) in levels.sorted(by: { $0.key < $1.key }) {
                if level == .disabled, !entry.hosts.contains(host) { continue }
                guard let preview = takeoverPreview(
                    for: identity, original: nil, host: host, level: level == .disabled ? .direct : level
                ) else { continue }
                let shared = preview.entries.first { $0.involvedHosts.count > 1 && $0.involvedHosts.contains(host) }
                if level == .disabled, let shared {
                    issues[identity, default: []].append(Self.sharedEntryNotice(host, path: shared.asFoundPath))
                    continue
                }
                if !sharedEntryApproved, preview.entries.contains(where: { $0.involvedHosts.count > 1 }) { return nil }
                guard preview.installation != nil else {
                    issues[identity, default: []].append(preview.issue ?? (preview.originalChoices.count > 1
                        ? "找到多份原件，无法确定改哪一份。请只保留一份后重试。" : "无法改这个技能的档位。"))
                    continue
                }
                ready[identity, default: []].append(preview)
                if level == .disabled { disabling[identity, default: [:]][host] = .disabled }
            }
        }
        let duplicated = Dictionary(grouping: ready.values.joined().compactMap(\.targetPath)) { $0 }
            .filter { $0.value.count > 1 }
        for (identity, previews) in ready where previews.contains(where: { duplicated[$0.targetPath ?? ""] != nil }) {
            issues[identity, default: []].append("另一个技能使用同一个目录名，不能同时启用。请只改其中一个。")
            ready[identity] = nil
            disabling[identity] = nil
        }
        var installs: [InstallationImpact] = []
        for (identity, previews) in ready {
            let impacts = previews.compactMap(\.installation)
            let record = ManagedSkillRecord(
                skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: identity.repositoryRelativePath,
                upstreamCheckoutCanonicalPath: previews[0].upstreamCheckoutCanonicalPath,
                directorySlug: previews[0].directorySlug
            )
            let claims = Dictionary(uniqueKeysWithValues: impacts.map { ($0.target.host, $0.target.level) })
            do {
                try await registry.upsertManagedSkill(record, initialClaims: makeClaims(claims, for: identity))
                installs += impacts
            } catch {
                issues[identity, default: []].append(error.localizedDescription)
                disabling[identity] = nil
            }
        }
        guard !installs.isEmpty else { return (issues, disabling, distributed) }
        await publishDiscovery(projectionRefresh: .batch(installs))
        for issue in batchIssues(for: installs) {
            for identity in issue.identity.map({ [$0] }) ?? Array(Set(installs.map(\.target.identity))) {
                issues[identity, default: []].append(issue.text)
            }
        }
        return (issues, disabling, distributed)
    }

    func previewBatchExposure(_ choices: [SkillIdentity: [AgentHost: TargetChoice]]) async {
        guard registryReady, activeRun == nil, unverifiedExit == nil else { return }
        pendingBatchExposure = nil
        activeRun = .invocationInspection
        defer { activeRun = nil }
        guard let round = await publishDiscovery(), !Task.isCancelled else { return }
        pendingBatchExposure = batchExposure(choices, round: round)
    }

    func cancelBatchExposure() {
        pendingBatchExposure = nil
    }

    private func batchExposure(
        _ choices: [SkillIdentity: [AgentHost: TargetChoice]], round: DiscoveryRound
    ) -> BatchExposurePreview {
        LibrarySelection.batch(
            choices, desired: round.desired, modes: round.modes, readModel: readModel, homeDirectory: homeDirectory,
            projectionReconciler: projectionReconciler,
            planExit: { try makeExitPreview(.disable($1), for: $0, round: round).impact },
            exitBlocker: exitBlocker(in:)
        )
    }

    func confirmBatchExposure(_ preview: BatchExposurePreview) async -> [String] {
        await applyBatchExposure(preview).map(\.text)
    }

    private typealias BatchIssue = (identity: SkillIdentity?, text: String)

    private func batchIssues(for installs: [InstallationImpact]) -> [BatchIssue] {
        (projectionError.map { [(nil, $0)] } ?? []) + projectionConflicts.filter { conflict in
            installs.contains { $0.target.identity == conflict.skillIdentity && $0.target.host == conflict.host }
        }.map { ($0.skillIdentity, $0.localizedDescription) }
    }

    private func applyBatchExposure(_ preview: BatchExposurePreview) async -> [BatchIssue] {
        guard registryReady, activeRun == nil, pendingBatchExposure == preview,
              unverifiedExit == nil, !preview.eligible.isEmpty else { return [(nil, "预览已失效。请重新核对批量选择。")] }
        pendingBatchExposure = nil
        activeRun = .invocationInspection
        defer { activeRun = nil }
        guard let initial = await publishDiscovery(), !Task.isCancelled else { return [(nil, "预览已取消。")] }
        let current = batchExposure(preview.choices, round: initial)
        guard current.rows == preview.rows, current.retainedRowsByHost == preview.retainedRowsByHost else {
            return [(nil, "原件、档位或宿主入口已变化。请重新核对当前差异。")]
        }
        var issues: [BatchIssue] = []
        for row in preview.eligible where row.withdrawal != nil {
            do {
                guard let round = await publishDiscovery(), let approved = row.withdrawal else { break }
                let current = try makeExitPreview(.disable(row.host), for: row.identity, round: round)
                guard current.impact.hosts == approved.hosts, current.impact.endHandoffs == approved.endHandoffs,
                      current.impact.scope.record == approved.scope.record else {
                    issues.append((row.identity, "\(row.name) · \(row.host.displayName) 的撤回影响已变化。请重新预览。"))
                    continue
                }
                try await registry.checkRegistryBytes()
                await applyConfirmedExit(current)
                switch exitPhase {
                case .finished: exitPhase = nil
                case .attention(let report):
                    issues.append((row.identity, "\(row.name) · \(report.recovery ?? "请重查撤回结果。")"))
                    if unverifiedExit != nil { return issues }
                    exitPhase = nil
                default: break
                }
            } catch {
                issues.append((row.identity, "\(row.name) · \(exitReason(error))"))
            }
        }
        let installs = preview.eligible.compactMap(\.installation)
        if !installs.isEmpty {
            do {
                try await registry.setVisibilityClaims(installs.flatMap {
                    makeClaims([$0.target.host: $0.target.level], for: $0.target.identity)
                })
                await publishDiscovery(projectionRefresh: .batch(installs))
                issues += batchIssues(for: installs)
            } catch {
                return issues + [(nil, error.localizedDescription)]
            }
        }
        return issues
    }

    func setExposureLevel(_ level: ExposureLevel, for skillIdentity: SkillIdentity, host: AgentHost) async -> Bool {
        guard HostProfiles.all.contains(where: { $0.host == host && $0.verificationStatus.isWritable })
        else { return false }
        return await setExposureLevels([host: level], for: skillIdentity)
    }

    func setExposureLevelForAllVerifiedHosts(_ level: ExposureLevel, for skillIdentity: SkillIdentity) async -> Bool {
        let levels = Dictionary(uniqueKeysWithValues: HostProfiles.all.compactMap {
            $0.verificationStatus.isWritable ? ($0.host, level) : nil
        })
        return await setExposureLevels(levels, for: skillIdentity)
    }

    func toggleVerifiedHost(_ host: AgentHost, for skillIdentity: SkillIdentity) async -> Bool {
        let current = readModel.managedSkill(for: skillIdentity)?.levelsByHost[host]
        let level: ExposureLevel = current == nil || current == .disabled ? .defaultManaged : .disabled
        return await setExposureLevel(level, for: skillIdentity, host: host)
    }

    func cancelExposureChange() {
        pendingExposureChange = nil
    }

    @discardableResult
    func confirmExposureChange() async -> Bool {
        guard activeRun == nil, let preview = pendingExposureChange else { return false }
        pendingExposureChange = nil
        return await applyExposureLevels(preview.levels, for: preview.identity)
    }

    private func setExposureLevels(_ levels: [AgentHost: ExposureLevel], for identity: SkillIdentity) async -> Bool {
        guard registryReady, activeRun == nil, readModel.managedSkill(for: identity)?.isUpstreamAvailable == true
        else { return false }
        cancelTakeover()
        pendingExposureChange = nil
        if let impact = firstDiscoveryRule(for: levels) {
            pendingExposureChange = ExposureChangePreview(identity: identity, levels: levels, discoveryRule: impact)
            return false
        }
        return await applyExposureLevels(levels, for: identity)
    }

    private func firstDiscoveryRule(for levels: [AgentHost: ExposureLevel]) -> DiscoveryRuleImpact? {
        guard let profile = HostProfiles.all.first(where: {
            $0.discoveryRuleRelativePath != nil && levels[$0.host] == .indexed
        }), !readModel.managedSkills.contains(where: { $0.levelsByHost[profile.host] == .indexed })
        else { return nil }
        return DiscoveryRuleImpact(profile: profile, home: homeDirectory)
    }

    var canInspectInvocationSurface: Bool { registryReady && activeRun == nil }

    func inspectInvocationSurface() async {
        guard canInspectInvocationSurface, !Task.isCancelled else { return }
        activeRun = .invocationInspection
        defer { activeRun = nil }
        await publishDiscovery()
    }

    func previewExit(_ intent: ExitIntent, for id: SkillIdentity) async {
        guard registryReady else { return }
        guard activeRun == nil else {
            if case .review(let current) = exitPhase, current.identity != id || current.intent != intent {
                cancelExit()
            }
            return
        }
        if let unverifiedExit {
            exitPhase = .attention(unverifiedExit)
            return
        }
        activeRun = .invocationInspection
        defer { activeRun = nil }
        await inspectExitChoice(intent, for: id)
    }

    func cancelExit() {
        if case .applying = exitPhase { return }
        exitInspectionID = nil
        exitPhase = nil
    }

    func confirmExit() async {
        guard registryReady, activeRun == nil, case .review(let approved) = exitPhase else { return }
        activeRun = .invocationInspection
        defer {
            if case .review = exitPhase { exitPhase = nil }
            activeRun = nil
        }
        let id = approved.identity
        var current = approved
        do {
            guard let round = await publishDiscovery(), case .review = exitPhase else { return }
            current = try makeExitPreview(approved.intent, for: id, round: round)
            guard current.impact == approved.impact,
                  current.inventory.originals.filter({ $0.identity == id }) ==
                    approved.inventory.originals.filter({ $0.identity == id }) else {
                exitPhase = .attention(exitReport(
                    approved.intent, for: id, preview: current,
                    recovery: exitBlocker(in: current.impact) ?? "退出影响已变化。请重新查看并确认当前差异。"
                ))
                return
            }
            try await registry.checkRegistryBytes()
            guard !Task.isCancelled, case .review = exitPhase else { return }
        } catch {
            if case .review = exitPhase {
                exitPhase = .attention(exitReport(
                    approved.intent, for: id, preview: current, recovery: exitReason(error, readingRegistry: true)
                ))
            }
            return
        }

        await applyConfirmedExit(current)
    }

    private func applyConfirmedExit(_ current: ExitPreview) async {
        let id = current.identity
        exitPhase = .applying
        let withdrawal: WithdrawalReport
        do {
            withdrawal = try projectionReconciler.withdraw(current.impact, homeDirectory: homeDirectory)
        } catch {
            _ = await publishDiscovery(finishingExit: true)
            exitPhase = .attention(exitReport(
                current.intent, for: id, preview: current,
                recovery: "撤回中断。\(error.localizedDescription) 请重查实物后继续。旧主张可能在启动时重建入口。"
            ))
            return
        }
        let incomplete = withdrawal.hosts.values.joined().contains { outcome in
            switch outcome {
            case .failed, .notExecuted: true
            default: false
            }
        }
        if incomplete {
            _ = await publishDiscovery(finishingExit: true)
            exitPhase = .attention(exitReport(
                current.intent, for: id, preview: current, withdrawal: withdrawal,
                recovery: "撤回未完成。请处理下列位置后重查。旧主张可能在启动时重建入口。"
            ))
            return
        }

        let change: ManagementChange = current.intent == .release ? .release :
            .disable(current.impact.scope.selected, ending: current.impact.endHandoffs)
        var saveFailure: String?
        do {
            try await registry.commitExit(for: current.record, claims: current.claims, change: change)
        } catch {
            saveFailure = exitReason(error)
        }
        await readExitResult(current, id: id, withdrawal: withdrawal, saveFailure: saveFailure)
    }

    func recheckExit() async {
        guard registryReady, activeRun == nil else { return }
        activeRun = .invocationInspection
        defer { activeRun = nil }

        if let pending = unverifiedExit, let preview = pending.preview, let withdrawal = pending.withdrawal {
            await readExitResult(preview, id: pending.identity, withdrawal: withdrawal)
            if case .attention(let report) = exitPhase, report.registration == .unchanged {
                await inspectExitChoice(report.intent, for: report.identity)
            }
            return
        }
        switch exitPhase {
        case .attention(let report):
            await inspectExitChoice(report.intent, for: report.identity)
        case .review(let preview):
            await inspectExitChoice(preview.intent, for: preview.identity)
        default:
            break
        }
    }

    private func inspectExitChoice(_ intent: ExitIntent, for id: SkillIdentity) async {
        let inspection = UUID()
        exitInspectionID = inspection
        exitPhase = nil
        guard let round = await publishDiscovery(), exitInspectionID == inspection else { return }
        exitInspectionID = nil
        do {
            let preview = try makeExitPreview(intent, for: id, round: round)
            if let blocker = exitBlocker(in: preview.impact) {
                exitPhase = .attention(exitReport(intent, for: id, preview: preview, recovery: blocker))
            } else {
                exitPhase = .review(preview)
            }
        } catch {
            exitPhase = .attention(exitReport(intent, for: id, recovery: exitReason(error)))
        }
    }

    private func readExitResult(
        _ preview: ExitPreview, id: SkillIdentity, withdrawal: WithdrawalReport, saveFailure: String? = nil
    ) async {
        do {
            let committed = try await registry.verifyExitCommit()
            unverifiedExit = nil
            _ = await publishDiscovery(finishingExit: true)
            if committed {
                let registration: ExitReport.Registration = preview.intent == .release ? .released : .disabled(preview.impact.scope.selected)
                exitPhase = .finished(exitReport(
                    preview.intent, for: id, preview: preview, withdrawal: withdrawal, registration: registration
                ))
            } else {
                let reason = saveFailure ?? "登记仍保留上一次的接管关系和档位。"
                exitPhase = .attention(exitReport(
                    preview.intent, for: id, preview: preview, withdrawal: withdrawal,
                    recovery: "\(reason) 请重查剩余差异。旧主张可能在启动时重建入口。"
                ))
            }
        } catch {
            let report = exitReport(
                preview.intent, for: id, preview: preview, withdrawal: withdrawal, registration: .unverified,
                recovery: "登记结果待核实。\(exitReason(error, readingRegistry: true))"
            )
            unverifiedExit = report
            exitPhase = .attention(report)
        }
    }

    private func exitReport(
        _ intent: ExitIntent, for id: SkillIdentity, preview: ExitPreview? = nil, withdrawal: WithdrawalReport? = nil,
        registration: ExitReport.Registration = .unchanged, recovery: String? = nil
    ) -> ExitReport {
        ExitReport(
            identity: id, displayName: preview?.displayName ?? readModel.managedSkill(for: id)?.displayName ??
                (id.repositoryRelativePath as NSString).lastPathComponent,
            intent: intent, withdrawal: withdrawal, registration: registration, recovery: recovery,
            preview: preview, inventory: readModel.entryInventory
        )
    }

    private func exitReason(_ error: Error, readingRegistry: Bool = false) -> String {
        guard let error = error as? PersistenceError else { return error.localizedDescription }
        if readingRegistry, case .writeFailed(let recovery) = error {
            return "\(recovery.evidenceURL.path) 暂不可读。请恢复读取权限后重查。"
        }
        return ProjectScanRootError.persistence(error).reason
    }

    private func exitBlocker(in plan: WithdrawalPlan) -> String? {
        for host in plan.hosts.keys.sorted() {
            for item in plan.hosts[host, default: []] {
                if case .blocked(let path, let recovery) = item { return "\(path) · \(recovery)" }
            }
        }
        return nil
    }

    private struct ExitAssessmentError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func makeExitPreview(_ intent: ExitIntent, for id: SkillIdentity, round: DiscoveryRound) throws -> ExitPreview {
        guard let record = round.records.first(where: {
            $0.skillSourceKey == id.sourceKey.registryValue && $0.repositoryRelativePath == id.repositoryRelativePath
        }) else {
            throw ExitAssessmentError(message: "接管关系已变化。请返回列表重新选择技能。")
        }
        let claims = round.claims.filter {
            $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath
        }
        let scope = try assessExit(for: record, intent: intent, claims: claims, inventory: round.inventory)
        let modes = round.modes.merging(round.inventory.indexes.compactMapValues(\.actualMode)) { _, actual in actual }
        let impact = try projectionReconciler.planWithdrawal(
            in: scope, desired: round.desired, modes: modes, homeDirectory: homeDirectory
        )
        return ExitPreview(
            identity: id, displayName: readModel.managedSkill(for: id)?.displayName ?? record.directorySlug,
            record: record, intent: intent, claims: claims, inventory: round.inventory, impact: impact
        )
    }

    private func assessExit(
        for record: ManagedSkillRecord, intent: ExitIntent, claims: [VisibilityClaim], inventory: EntryInventory
    ) throws -> WithdrawalScope {
        let enabled = Set(claims.filter { $0.exposureLevel != .disabled }.map(\.host))
        let claimed = Set(claims.map(\.host))
        let selected: Set<AgentHost>
        switch intent {
        case .disable(let host):
            guard enabled.contains(host) else {
                throw ExitAssessmentError(message: "\(host.displayName) 没有已启用档位。请选择已启用的宿主。")
            }
            selected = [host]
        case .disableAll:
            guard !enabled.isEmpty else {
                throw ExitAssessmentError(message: "没有已启用档位。可保留接管，或查看解除管理的影响。")
            }
            selected = enabled
        case .release:
            selected = claimed
        }

        let source = (record.upstreamCheckoutCanonicalPath as NSString).appendingPathComponent(record.repositoryRelativePath)
        let checkout = record.upstreamCheckoutCanonicalPath
        let originals = inventory.originals.filter {
            $0.identity.sourceKey.registryValue == record.skillSourceKey && $0.identity.repositoryRelativePath == record.repositoryRelativePath
        }
        guard let anchor = originals.first(where: { $0.path == source && $0.checkout == checkout && $0.isRegistered }),
              !inventory.originals.contains(where: {
                  $0.path == source && $0.identity != anchor.identity && ($0.isAvailable || !anchor.isAvailable)
              }) else {
            throw ExitAssessmentError(message: "\(source) · 无法唯一核实接管原件。请恢复登记原件后重查。")
        }
        if !anchor.isAvailable {
            guard intent == .release, !claims.isEmpty, enabled.isEmpty,
                  originals.count == 1, record.confirmedSharedLinks?.isEmpty != false else {
                throw ExitAssessmentError(message: "\(source) · 原件失联。请恢复同一原件或处理待交接和档位后重查。")
            }
        }

        let roots = Dictionary(uniqueKeysWithValues: HostProfiles.all.compactMap { profile in
            profile.verificationStatus.managedTargetRootRelativePath.map { (profile.host, homeDirectory.appendingPathComponent($0)) }
        })
        let checkedHosts = switch intent {
        case .disable: selected
        case .disableAll: claimed
        case .release: Set(roots.keys)
        }
        let targets = roots.mapValues { $0.appendingPathComponent(record.directorySlug).path }
        let checkedTargets = Set(checkedHosts.compactMap { targets[$0] })
        let recordAnchor = EntryImpact.Registration(identity: anchor.identity, checkout: checkout)
        let handoffs = Set((record.confirmedSharedLinks ?? []).map(\.path))
        let relevantPaths = Set([source]).union(targets.values).union(handoffs)
        func contains(_ path: String, in roots: Set<String>) -> Bool {
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        let affected = inventory.entries.filter { entry in
            if entry.kind == .legacyHint { return false }
            if entry.identity == anchor.identity || entry.registrations.contains(recordAnchor) ||
                contains(entry.asFoundPath, in: relevantPaths) ||
                entry.canonicalTarget.map({ contains($0, in: relevantPaths) }) == true {
                return true
            }
            if case .indexRow(let target) = entry.kind { return contains(target, in: relevantPaths) }
            if entry.kind == .ruleSegment {
                return entry.pathEvidence.contains { contains($0.location, in: checkedTargets) }
            }
            if entry.isInstallation && (entry.asFoundPath as NSString).lastPathComponent == record.directorySlug {
                return true
            }
            return inventory.discoveredLinks[entry.asFoundPath] != nil && entry.canonicalTarget == nil
        }
        guard inventory.outcome != .failed else {
            throw ExitAssessmentError(message: "本轮入口扫描失败。请恢复扫描范围后重查。")
        }

        for host in checkedHosts.sorted() {
            let root = roots[host] ?? homeDirectory
            if let issue = inventory.entryIssuesByHost[host] {
                throw ExitAssessmentError(message: "\(issue.path) · \(issue.reason)")
            }
            guard let index = inventory.indexes[host] else {
                throw ExitAssessmentError(message: "\(root.path) · 本轮未检查宿主索引。请重查。")
            }
            switch index.coverage {
            case .verified where index.actualMode != nil, .notGenerated, .unknown(.missingDirectory, path: _):
                break
            case .unknown(let issue, let path):
                throw ExitAssessmentError(message: "\(path ?? root.path) · \(issue.localizedDescription) 请核实索引后重查。")
            default:
                throw ExitAssessmentError(message: "\(root.path) · 索引读取不完整。请核实实际模式和完整索引后重查。")
            }
        }
        if let conflict = inventory.conflicts.first(where: { conflict in
            guard conflict.skillIdentity == anchor.identity, checkedHosts.contains(conflict.host) else { return false }
            switch conflict.reason {
            case .foreignManagedIdentity, .projectionCheckoutMismatch, .upstreamSourceMismatch, .upstreamSourceUnverified, .ioFailure:
                return true
            default:
                return false
            }
        }) {
            throw ExitAssessmentError(message: "\(conflict.targetPath) · \(conflict.recoverySuggestion)")
        }
        if let entry = affected.first(where: {
            checkedTargets.contains($0.asFoundPath) && $0.registrations.contains { $0 != recordAnchor }
        }) {
            throw ExitAssessmentError(message: "\(entry.asFoundPath) · 同一路径关联多份登记。请分离后重查。")
        }
        if intent == .release, let marker = inventory.discoveredMarkers.sorted(by: { $0.key < $1.key }).first(where: {
            $0.value.kind == .skillProjection && $0.value.skillSourceKey == record.skillSourceKey &&
                $0.value.repositoryRelativePath == record.repositoryRelativePath && !targets.values.contains($0.key)
        }) {
            throw ExitAssessmentError(message: "\(marker.key) · 专属目标外有同身份标记。请核实归属后重查。")
        }
        for issue in inventory.issues {
            let related = contains(issue.path, in: Set([source]).union(checkedTargets)) ||
                relevantPaths.contains { $0.hasPrefix(issue.path + "/") }
            let link = inventory.discoveredLinks[issue.path] != nil
            let affectedEntry = affected.contains { contains(issue.path, in: [$0.asFoundPath]) }
            if link && !checkedTargets.contains(issue.path) { continue }
            if !related && !affectedEntry, inventory.outcome == .complete { continue }
            throw ExitAssessmentError(message: "\(issue.path) · \(issue.reason) 请恢复可核实的入口后重查。")
        }
        return WithdrawalScope(
            record: record, intent: intent, claims: claims, selected: selected, affected: affected,
            coverage: inventory.indexes.filter { checkedHosts.contains($0.key) }.mapValues(\.coverage)
        )
    }

    func inspectAntigravityRequest(at capture: URL) async -> AntigravityRequestObservation? {
        try? await inspectAntigravityRequestResult(at: capture).get()
    }

    func inspectAntigravityRequestResult(at capture: URL) async -> Result<AntigravityRequestObservation, AntigravityRequestFailure> {
        guard let impact = DiscoveryRuleImpact(profile: HostProfiles.antigravity, home: homeDirectory) else {
            return .failure(.unsupportedDatabase)
        }
        return await Task.detached(priority: .userInitiated) {
            AntigravityRequestObservation.read(from: capture, rule: impact.instruction)
        }.value
    }

    private func applyExposureLevels(_ levels: [AgentHost: ExposureLevel], for identity: SkillIdentity) async -> Bool {
        guard registryReady, activeRun == nil,
              let skill = readModel.managedSkill(for: identity), skill.isUpstreamAvailable else { return false }
        if isLocalSource(identity) {
            let choices = levels.mapValues { $0 == .disabled ? TargetChoice.disabled : .enabled($0) }
            await previewBatchExposure([identity: choices])
            guard let preview = pendingBatchExposure else { return false }
            if let issue = preview.rows.first(where: { $0.issue != nil })?.issue {
                pendingBatchExposure = nil
                projectionError = issue
                return false
            }
            guard !preview.eligible.isEmpty else {
                pendingBatchExposure = nil
                return true
            }
            let issues = await confirmBatchExposure(preview)
            if let issue = issues.first { projectionError = issue }
            return issues.isEmpty
        }
        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            let changedLevels = levels.filter { skill.levelsByHost[$0.key] != $0.value }
            if !changedLevels.isEmpty {
                try await registry.setVisibilityClaims(makeClaims(changedLevels, for: identity))
            }
            await publishDiscovery(projectionRefresh: .reconcile)
            return projectionError == nil && !projectionConflicts.contains {
                $0.skillIdentity == identity && levels[$0.host] != nil
            }
        } catch {
            publishProjectionRegistryError(error)
            return false
        }
    }

    func uninstallLegacyPiExtension() async -> Bool {
        guard registryReady, activeRun == nil, legacyResidueReport.hasRemovablePiArtifacts else { return false }
        do {
            let report = try await ioCoordinator.uninstallLegacyPiArtifacts()
            guard !isTerminating else { return false }
            legacyResidueReport = report
            legacyResidueError = nil
            return true
        } catch {
            let report = await ioCoordinator.inspectLegacyResidue()
            guard !isTerminating else { return false }
            legacyResidueReport = report
            legacyResidueError = error.localizedDescription
            return false
        }
    }

    private func makeClaims(_ levels: [AgentHost: ExposureLevel], for identity: SkillIdentity) -> [VisibilityClaim] {
        levels.sorted { $0.key < $1.key }.map { host, level in
            VisibilityClaim(
                skillSourceKey: identity.sourceKey.registryValue,
                repositoryRelativePath: identity.repositoryRelativePath,
                host: host, exposureLevel: level
            )
        }
    }

    private func synchronizeProjections(
        _ desired: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode],
        refresh: ProjectionRefresh, refreshToken: UInt64? = nil
    ) async -> ReconciliationReport? {
        projectionError = nil
        if case .index(let host) = refresh {
            projectionConflicts.removeAll { $0.host == host }
        } else if case .installation(let impact) = refresh {
            projectionConflicts.removeAll { $0.host == impact.target.host && $0.skillIdentity == impact.target.identity }
        } else if case .update(let targets) = refresh {
            projectionConflicts.removeAll { conflict in
                targets.contains { $0.host == conflict.host && $0.identity == conflict.skillIdentity }
            }
        } else if case .batch(let impacts) = refresh {
            projectionConflicts.removeAll { conflict in
                impacts.contains { $0.target.host == conflict.host && $0.target.identity == conflict.skillIdentity }
            }
        } else {
            projectionConflicts = []
        }
        reconciliationWriteOperationsCount = 0
        guard !desired.isEmpty else { return nil }
        do {
            let report = try await ioCoordinator.reconcile(
                desiredSkills: desired, indexModes: indexModes, refresh: refresh
            )
            guard !isTerminating, refreshToken == nil || discoveryRefreshToken == refreshToken else { return nil }
            projectionConflicts += report.conflicts
            reconciliationWriteOperationsCount = report.writeOperationsCount
            return report
        } catch {
            guard !isTerminating, refreshToken == nil || discoveryRefreshToken == refreshToken else { return nil }
            reconciliationWriteOperationsCount = nil
            projectionError = "无法完成调和同步。\(error.localizedDescription) 请处理问题后重新扫描。"
            return nil
        }
    }

    private func publishProjectionRegistryError(_ error: Error) {
        guard let error = error as? PersistenceError else {
            projectionError = error.localizedDescription
            return
        }
        projectionError = ProjectScanRootError.persistence(error).reason
        switch error {
        case .externallyModified(let recovery), .recoveryRequired(let recovery):
            registryRecovery = recovery
            registryReady = false
            readModel = .empty()
        default:
            break
        }
    }

    var canStartCheckRun: Bool {
        guard !needsDeveloperTools, registryReady, registryRecovery == nil, activeRun == nil else { return false }
        if case .complete = readModel.scanOutcome { return true }
        return false
    }

    var canStartUpdateRun: Bool {
        guard !needsDeveloperTools, registryReady, registryRecovery == nil, activeRun == nil else { return false }
        if case .complete = readModel.scanOutcome { return true }
        return false
    }

    var checkRunDisabledReason: String {
        if needsDeveloperTools { return DeveloperTools.requirement }
        if let activeRun { return activeRun.disabledReason }
        guard registryReady, registryRecovery == nil else {
            return "Registry 处于受限恢复模式。请先完成恢复。"
        }
        if case .complete = readModel.scanOutcome { return "" }
        return "Discovery Scan 不完整。请重新扫描或处理 Scan Issue 后再检查。"
    }

    var updateRunDisabledReason: String {
        if needsDeveloperTools { return DeveloperTools.requirement }
        if let activeRun { return activeRun.disabledReason }
        guard registryReady, registryRecovery == nil else {
            return "Registry 处于受限恢复模式。请先完成恢复。"
        }
        if case .complete = readModel.scanOutcome { return "" }
        return "Discovery Scan 不完整。请重新扫描或处理 Scan Issue 后再更新。"
    }

    func refreshDeveloperTools() async {
        needsDeveloperTools = await !hasDeveloperTools()
    }

    func avatarData(for source: SkillSourceKey) -> Data? {
        guard let owner = source.githubOwner?.lowercased(), isConfirmedPublicGitHubSource(source) else { return nil }
        return sourceAvatars[owner]
    }

    func loadAvatarIfNeeded(for source: SkillSourceKey) async {
        guard let owner = source.githubOwner?.lowercased(), isConfirmedPublicGitHubSource(source) else { return }
        if sourceAvatars[owner] != nil { return }
        let current = now()
        if let cached = avatarStore.cachedData(for: owner, now: current) {
            sourceAvatars[owner] = cached
            return
        }
        guard inFlightAvatars.insert(owner).inserted else { return }
        defer { inFlightAvatars.remove(owner) }
        if let fetched = await fetchAvatar(owner) {
            avatarStore.store(fetched, for: owner, now: now())
            sourceAvatars[owner] = fetched
        }
    }

    private func isConfirmedPublicGitHubSource(_ source: SkillSourceKey) -> Bool {
        guard source.githubOwner != nil else { return false }
        if let override = publicGitHubSourceOverride { return override(source) }
        let storageRoot = sourceStorage.resolvingSymlinksInPath().path
        let prefix = storageRoot.hasSuffix("/") ? storageRoot : storageRoot + "/"
        let checkouts = Set(readModel.checkoutCards(for: source).map(\.id))
        return checkouts.contains { path in
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return resolved == storageRoot || resolved.hasPrefix(prefix)
        }
    }

    func checkIfDue() async {
        guard checkScope.contains(where: { CheckRunner.notApplicableState(for: $0) == nil }) else { return }
        let last = await registry.checkoutObservations().values.map(\.completedAt).max()
        guard last.map({ now().timeIntervalSince($0) > 24 * 60 * 60 }) ?? true else { return }
        await checkNow()
    }

    func checkNow() async {
        guard canStartCheckRun else { return }
        activeRun = .check
        selectedUpdatePaths = []
        updateBatchResult = nil
        defer {
            checkRunProgress = nil
            activeRun = nil
        }
        let frozenScope = checkScope
        checkRunSummary = nil
        checkItemOutcomes = [:]
        checkRunTargetsByPath = frozenScope.reduce(into: [:]) { result, target in
            result[target.facts.checkoutPath] = target
        }
        checkRunProgress = CheckRunProgress(
            completed: 0,
            total: frozenScope.count { CheckRunner.notApplicableState(for: $0) == nil }
        )
        let runner = CheckRunner(
            gitInspector: gitInspector,
            gitExecutor: gitExecutor,
            registry: registry,
            audit: audit
        )
        for await event in runner.startCheck(scope: frozenScope) {
            switch event {
            case .started(let progress):
                checkRunProgress = progress
                applyCheckRunStarted()
            case .item(let item, let progress):
                checkItemOutcomes[item.checkoutPath] = item.outcome
                if item.outcome == .success {
                    checkoutPathsRequiringNewCheck.remove(item.checkoutPath)
                }
                checkRunProgress = progress
                applyCheckRunItem(item)
            case .finished(let summary):
                checkRunSummary = summary
                checkRunProgress = nil
                readModel.updateCheckoutCards { _, card in
                    guard card.isChecking else { return card }
                    return CheckoutCardReadModel(
                        facts: card.facts,
                        state: card.state,
                        observation: card.observation,
                        checkOutcome: card.checkOutcome,
                        isChecking: false
                    )
                }
                auditHistory = await audit.history()
            }
        }
    }

    private func displayedObservation(
        _ storedObservation: CheckoutObservation?,
        facts: CheckoutGitFacts,
        sourceKey: SkillSourceKey
    ) -> CheckoutObservation? {
        storedObservation.flatMap { observation -> CheckoutObservation? in
            guard CheckoutEligibility.observationMatchesIdentity(
                observation,
                facts: facts,
                sourceKey: sourceKey
            ) else { return nil }
            return observation.result == .failure || CheckoutEligibility.observationIsFresh(
                observation,
                facts: facts,
                sourceKey: sourceKey
            ) ? observation : nil
        }
    }

    private func applyCheckRunStarted() {
        readModel.updateCheckoutCards { sourceKey, card in
            let currentTarget = CheckRunTarget(sourceKey: sourceKey, facts: card.facts)
            let belongsToDisplayedRun = checkRunTargetsByPath[card.id]?.matches(currentTarget) ?? false
            let checkOutcome = belongsToDisplayedRun ? checkItemOutcomes[card.id] : nil
            return CheckoutCardReadModel(
                facts: card.facts,
                state: card.state,
                observation: card.observation,
                checkOutcome: checkOutcome,
                isChecking: checkRunProgress != nil &&
                    belongsToDisplayedRun && checkOutcome == nil &&
                    CheckRunner.notApplicableState(for: currentTarget) == nil
            )
        }
    }

    private func applyCheckRunItem(_ item: CheckRunItemResult) {
        readModel.updateCheckoutCards { sourceKey, card in
            guard card.id == item.checkoutPath else { return card }
            let updatedFacts = item.facts ?? card.facts
            let currentTarget = CheckRunTarget(sourceKey: sourceKey, facts: updatedFacts)
            let belongsToDisplayedRun = checkRunTargetsByPath[card.id]?.matches(currentTarget) ?? false
            let checkOutcome = belongsToDisplayedRun ? checkItemOutcomes[card.id] : nil
            let candidateObservation: CheckoutObservation?
            if let observation = item.observation {
                candidateObservation = observation
            } else if checkoutPathsRequiringNewCheck.contains(card.id) {
                candidateObservation = nil
            } else {
                candidateObservation = card.observation
            }
            return CheckoutCardReadModel(
                facts: updatedFacts,
                state: CheckoutEligibility.evaluate(facts: updatedFacts, sourceKey: sourceKey),
                observation: displayedObservation(candidateObservation, facts: updatedFacts, sourceKey: sourceKey),
                checkOutcome: checkOutcome,
                isChecking: checkRunProgress != nil &&
                    belongsToDisplayedRun && checkOutcome == nil &&
                    CheckRunner.notApplicableState(for: currentTarget) == nil
            )
        }
        if let updatedFacts = item.facts {
            checkScope = checkScope.map { target in
                guard target.facts.checkoutPath == item.checkoutPath else { return target }
                return CheckRunTarget(sourceKey: target.sourceKey, facts: updatedFacts)
            }
        }
    }

    func dismissCheckRunSummary() {
        checkRunSummary = nil
    }

    /// 同一 Skill Source 下当前 Eligible 检出候选。每次从 Read Model 计算，不持久化选择。
    func eligibleUpdateCheckoutPaths(for skillIdentity: SkillIdentity) -> [String] {
        guard case .complete = readModel.scanOutcome,
              let source = readModel.sourceItem(for: skillIdentity.sourceKey),
              source.skills.contains(where: { $0.id == skillIdentity }) else { return [] }
        return readModel.checkoutCards(for: source.id)
            .filter { $0.state == .updateAvailable }
            .map(\.id)
            .sorted()
    }

    var eligibleUpdateCheckoutPaths: Set<String> {
        guard canStartUpdateRun else { return [] }
        return Set(checkScope.compactMap { target in
            CheckoutEligibility.evaluate(facts: target.facts, sourceKey: target.sourceKey) == .updateAvailable
                ? target.facts.checkoutPath
                : nil
        })
    }

    func setUpdateSelected(_ selected: Bool, checkoutPath: String) {
        guard canStartUpdateRun,
              let target = checkScope.first(where: { $0.facts.checkoutPath == checkoutPath }),
              CheckoutEligibility.evaluate(facts: target.facts, sourceKey: target.sourceKey) == .updateAvailable else { return }
        if selected {
            selectedUpdatePaths.insert(checkoutPath)
        } else {
            selectedUpdatePaths.remove(checkoutPath)
        }
    }

    func selectAllEligibleUpdates() {
        guard canStartUpdateRun else { return }
        selectedUpdatePaths = eligibleUpdateCheckoutPaths
    }

    func clearUpdateSelection() {
        guard activeRun == nil else { return }
        selectedUpdatePaths = []
    }

    func presentUpdateError(
        _ error: Error,
        action: ActionFeedbackUpdateAction,
        scope: ActionFeedbackScope = .mainWindow,
        retry: (@MainActor () -> Void)? = nil
    ) {
        feedback.presentUpdateError(
            error,
            action: action,
            scope: scope,
            retry: retry,
            recheck: { [weak self] in
                guard let self else { return }
                Task {
                    if self.canStartCheckRun {
                        await self.checkNow()
                    } else {
                        await self.rescan()
                    }
                }
            }
        )
    }

    func prepareSelectedUpdates() async throws {
        guard !selectedUpdatePaths.isEmpty else { return }
        try await prepareUpdates(paths: selectedUpdatePaths)
    }

    func prepareAllEligibleUpdates() async throws {
        guard activeRun == nil else { throw UpdateRunContractError.runInProgress }
        guard canStartUpdateRun else { throw UpdateRunContractError.invalidRequest }
        let paths = eligibleUpdateCheckoutPaths
        guard !paths.isEmpty else { return }
        try await prepareUpdates(paths: paths)
    }

    func validatePrepareUpdate(skillIdentity: SkillIdentity, checkoutPath: String) throws {
        guard activeRun == nil else { throw UpdateRunContractError.runInProgress }
        guard canStartUpdateRun else { throw UpdateRunContractError.invalidRequest }
        guard let source = readModel.sourceItem(for: skillIdentity.sourceKey),
              source.skills(atCheckoutCanonicalPath: checkoutPath).contains(where: { $0.id == skillIdentity }) else {
            throw UpdateRunContractError.invalidRequest
        }
    }

    func prepareUpdate(skillIdentity: SkillIdentity, checkoutPath: String) async throws {
        guard activeRun == nil else { throw UpdateRunContractError.runInProgress }
        guard let source = readModel.sourceItem(for: skillIdentity.sourceKey),
              source.skills(atCheckoutCanonicalPath: checkoutPath).contains(where: { $0.id == skillIdentity }) else {
            throw UpdateRunContractError.invalidRequest
        }
        try await prepareUpdates(paths: [checkoutPath], primary: skillIdentity)
    }

    func updateDisclosed(_ paths: Set<String>) async throws {
        let disclosed = Dictionary(
            checkScope.filter { paths.contains($0.facts.checkoutPath) }
                .compactMap { target in target.facts.upstream?.sha.map { (target.facts.checkoutPath, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        try await enqueue { () async -> Result<Void, any Error> in
            do {
                try await self.prepareUpdates(paths: paths, disclosed: disclosed)
                if let batch = self.pendingUpdateBatch { try await self.confirmUpdate(batch.id) }
                return .success(())
            } catch {
                return .failure(error)
            }
        }.get()
    }

    private var updateRunner: UpdateRunner {
        UpdateRunner(gitInspector: gitInspector, gitExecutor: gitExecutor, audit: audit)
    }

    private func prepareUpdates(
        paths: Set<String>, primary: SkillIdentity? = nil, disclosed: [String: String]? = nil
    ) async throws {
        guard activeRun == nil else { throw UpdateRunContractError.runInProgress }
        guard canStartUpdateRun else { throw UpdateRunContractError.invalidRequest }
        let targets = Dictionary(checkScope.map { ($0.facts.checkoutPath, $0) }, uniquingKeysWith: { first, _ in first })
        activeRun = .updatePreparing
        selectedUpdatePaths = []
        updateBatchResult = nil
        defer { if activeRun == .updatePreparing { activeRun = nil } }
        let runner = updateRunner
        var ready: [PreparedCheckoutUpdate] = []
        var excluded: [UpdateCheckoutResult] = []
        var recheckedFacts: [CheckoutGitFacts] = []
        for path in paths.sorted() {
            try checkUpdateContinuing()
            guard let target = targets[path],
                  CheckoutEligibility.evaluate(facts: target.facts, sourceKey: target.sourceKey) == .updateAvailable else {
                let state = targets[path].map { CheckoutEligibility.evaluate(facts: $0.facts, sourceKey: $0.sourceKey) }
                excluded.append(.init(checkoutPath: path, outcome: .failed(.init(reason: .preconditionChanged, blockingState: state))))
                continue
            }
            do {
                let members = readModel.sourceItem(for: target.sourceKey)?.skills(atCheckoutCanonicalPath: path)
                    .map { UpdateAffectedSkill(identity: $0.id, displayName: $0.displayName) } ?? []
                guard let identity = primary ?? members.first?.identity else {
                    throw UpdateRunFailure(reason: .preconditionChanged)
                }
                let preparation = try await runner.prepareUpdate(request: UpdateRunRequest(
                    skillIdentity: identity, target: target, affectedSkills: members
                )) {
                    try await self.checkUpdateContinuing()
                }
                try checkUpdateContinuing()
                switch preparation {
                case .ready(var plan):
                    if let disclosed, disclosed[path] != plan.targetSHA {
                        var failure = UpdateRunFailure(reason: .preconditionChanged)
                        failure.actualTipSHA = plan.targetSHA
                        throw failure
                    }
                    let impact = try await updateImpact(for: target)
                    guard impact.members.contains(where: { $0.identity == identity }) else {
                        var failure = UpdateRunFailure(reason: .preconditionChanged)
                        failure.changedImpact = true
                        throw failure
                    }
                    plan.affectedSkills = impact.members
                    ready.append(.init(plan: plan, impact: impact))
                case .upToDate:
                    recheckedFacts.append(await gitInspector.inspectCheckout(at: path, scope: .afterSuccessfulCheck))
                    excluded.append(.init(checkoutPath: path, outcome: .upToDate))
                case .blocked(let state):
                    recheckedFacts.append(await gitInspector.inspectCheckout(at: path, scope: .afterSuccessfulCheck))
                    checkoutPathsRequiringNewCheck.insert(path)
                    excluded.append(.init(checkoutPath: path, outcome: .failed(.init(reason: .preconditionChanged, blockingState: state))))
                }
            } catch let failure as UpdateRunFailure {
                try checkUpdateContinuing()
                checkoutPathsRequiringNewCheck.insert(path)
                excluded.append(.init(checkoutPath: path, outcome: .failed(failure)))
            }
        }
        try checkUpdateContinuing()
        if ready.isEmpty {
            await publishDiscovery(updateRunFacts: recheckedFacts)
            auditHistory = await audit.history()
            updateBatchResult = UpdateBatchResult(items: excluded, scanFailure: updateScanFailure)
        } else {
            pendingUpdateBatch = PreparedUpdateBatch(ready: ready, excluded: excluded, recheckedFacts: recheckedFacts)
            activeRun = .updateAwaitingConfirmation
        }
    }

    func confirmUpdate(_ confirmation: UUID) async throws {
        guard activeRun == .updateAwaitingConfirmation else {
            throw activeRun == nil ? UpdateRunContractError.invalidRequest : .runInProgress
        }
        guard let batch = pendingUpdateBatch, batch.id == confirmation else {
            throw UpdateRunContractError.invalidRequest
        }
        activeRun = .updateExecuting
        pendingUpdateBatch = nil
        defer { activeRun = nil }
        let runner = updateRunner
        var results = batch.excluded
        var facts = batch.recheckedFacts
        var writeTargets: Set<ProjectionTarget> = []
        var preserved: [HostProjectionConflict] = []
        var succeeded = false
        for entry in batch.ready {
            let plan = entry.plan
            do {
                let success = try await runner.executeConfirmed(plan) {
                    try await self.checkUpdateContinuing()
                } recheckImpact: { refreshed in
                    let target = CheckRunTarget(sourceKey: plan.skillIdentity.sourceKey, facts: refreshed)
                    let current = try await self.updateImpact(for: target)
                    guard current == entry.impact else {
                        var failure = UpdateRunFailure(reason: .preconditionChanged)
                        failure.changedImpact = true
                        failure.projectionConflicts = current.projection.preserved.filter {
                            !entry.impact.projection.preserved.contains($0)
                        }
                        throw failure
                    }
                }
                succeeded = true
                facts.append(success.postVerificationFacts)
                writeTargets.formUnion(entry.impact.projection.entries.keys)
                preserved += entry.impact.projection.preserved
                results.append(.init(checkoutPath: entry.id, outcome: .success(checkoutPath: entry.id, targetSHA: plan.targetSHA), plan: plan))
            } catch let failure as UpdateRunFailure {
                checkoutPathsRequiringNewCheck.insert(entry.id)
                results.append(.init(checkoutPath: entry.id, outcome: .failed(failure), plan: plan))
            }
        }
        try checkUpdateContinuing()
        let round = await publishDiscovery(updateRunFacts: facts, projectionRefresh: succeeded ? .update(writeTargets) : nil)
        try checkUpdateContinuing()
        auditHistory = await audit.history()
        updateBatchResult = UpdateBatchResult(
            items: results.sorted { $0.checkoutPath < $1.checkoutPath },
            projectionCount: writeTargets.count,
            projectionConflicts: preserved + (round?.reconciliation?.conflicts ?? []),
            projectionError: succeeded ? projectionError : nil,
            scanFailure: updateScanFailure
        )
    }

    func cancelUpdate(_ confirmation: UUID) async {
        guard activeRun == .updateAwaitingConfirmation,
              let batch = pendingUpdateBatch, batch.id == confirmation else { return }
        activeRun = .updateCancelling
        pendingUpdateBatch = nil
        defer { activeRun = nil }
        let runner = updateRunner
        var results = batch.excluded
        for entry in batch.ready {
            checkoutPathsRequiringNewCheck.insert(entry.id)
            await runner.cancelPrepared(entry.plan)
            results.append(.init(checkoutPath: entry.id, outcome: .cancelled(checkoutPath: entry.id), plan: entry.plan))
        }
        auditHistory = await audit.history()
        await publishDiscovery(updateRunFacts: batch.recheckedFacts)
        updateBatchResult = UpdateBatchResult(items: results.sorted { $0.checkoutPath < $1.checkoutPath },
                                              scanFailure: updateScanFailure)
    }

    private var updateScanFailure: UpdateRefreshFailure? {
        switch readModel.scanOutcome {
        case .complete: nil
        case .partial: .init(outcome: .partial, issueCount: readModel.issues.count)
        case .failed: .init(outcome: .failed, issueCount: readModel.issues.count)
        }
    }

    func dismissUpdateResult() {
        guard activeRun == nil else { return }
        updateBatchResult = nil
    }

    private func checkUpdateContinuing() throws {
        if isTerminating { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func updateImpact(for target: CheckRunTarget) async throws -> UpdateCheckoutImpact {
        let path = target.facts.checkoutPath
        let checkout = Discovery.scanPublicCheckout(path)
        let personal = Discovery.scanPersonalRoots(personalRoots, discoverMarkerCheckouts: false)
        let projects = readModel.projectScanRoots.filter(\.passesGuardrails)
            .map { Discovery.scanProjectRoot($0.canonicalPath) }
        guard checkout.outcome == .complete, personal.outcome == .complete,
              projects.allSatisfy({ $0.outcome == .complete }) else {
            var failure = UpdateRunFailure(reason: .preconditionChanged)
            failure.changedImpact = true
            throw failure
        }
        let scopedSkills = (checkout.skills + personal.skills + projects.flatMap(\.skills))
            .filter { $0.repositoryRootPath == path }
        let contents = SkillDirectory.contents(
            from: ScanResult(outcome: .complete, skills: scopedSkills, issues: []),
            homeDirectory: homeDirectory, gitFactsByCheckoutPath: [path: target.facts]
        )
        let entries = contents.sources.first { $0.id == target.sourceKey }?.skills(atCheckoutCanonicalPath: path) ?? []
        let linked = Set(entries.flatMap(\.installations).filter { !$0.hosts.isEmpty }.map {
            UpdateLinkedEntry(path: $0.asFoundPath, original: $0.canonicalPath, hosts: $0.hosts)
        })
        let records = await registry.managedSkills().filter { $0.upstreamCheckoutCanonicalPath == path }
        let desired = await DesiredManagedSkill.fromRegistry(
            records: records, claims: registry.visibilityClaims(), gitFactsByCheckoutPath: [path: target.facts]
        )
        return UpdateCheckoutImpact(
            members: entries.map { UpdateAffectedSkill(identity: $0.id, displayName: $0.displayName) },
            linkedEntries: linked,
            projection: projectionReconciler.inspectRefresh(desired, homeDirectory: homeDirectory)
        )
    }

    func dismissRegistryResetBackupPath() {
        registryResetBackupPath = nil
    }

    /// App 退出时只尽力终止当前 Git 子进程；run 不持久、不补写 terminal。
    /// 已写 start 而未写 terminal 的 Update 审计在重启后按 interrupted-unknown 呈现。
    func terminateInFlightGitProcesses() {
        isTerminating = true
        for task in discoveryInspectionTasks.values {
            task.cancel()
        }
        gitExecutor.terminateInFlight()
    }

    // L4 IN: 受限恢复「退出自行修复」经此发出应用退出 intent。
    // OUT: 请求应用退出；不重置 Registry、不发布工作流。生产入口由 ReefwardApp 注入 NSApplication.terminate。
    // INVARIANT: View 不直接 terminate；退出仍走 applicationWillTerminate → terminateInFlightGitProcesses。
    // TEST: repo://ReefwardTests/AppModelTests.swift::testRequestQuitTerminatesApplicationWithoutEnteringWorkflow
    //       repo://ReefwardTests/ReefwardTests.swift::testContentViewRecoveryQuitDoesNotCallNSApplicationTerminate
    func requestQuit() {
        terminateApplication()
    }


    func prepareMagpieExport(_ id: MagpieImport.RecordID, in folder: URL) async throws -> MagpieExport {
        guard registryReady, activeRun == nil, let request = magpieRequest,
              case .preview(let migration) = magpieMigration,
              let row = migration.rows[id], row.original == .legacyOnly,
              let source = row.record.originalEvidence.legacyDirectory else { throw MagpieExport.Failure.originalChanged }
        pendingMagpieExport = nil
        activeRun = .invocationInspection
        defer { activeRun = nil }
        let roots = personalRoots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let prepared = try await Task.detached(priority: .userInitiated) {
            try MagpieExport(recordID: id, library: request.root, source: source, folder: folder, protectedRoots: roots)
        }.value
        guard !Task.isCancelled, magpieRequest?.root == request.root else { throw SourceInstallationError.expired }
        pendingMagpieExport = prepared
        return prepared
    }

    func cancelMagpieExport() {
        guard activeRun != .sourceInstall else { return }
        pendingMagpieExport = nil
        if let saved = exportedMagpieOriginal, handoffAccess?.root == saved.export.library,
           pendingTakeoverPreview == nil || pendingTakeoverPreview?.skillIdentity == saved.identity {
            cancelTakeover()
        }
    }

    func confirmMagpieExport(_ approved: MagpieExport) async throws {
        guard registryReady, activeRun == nil, pendingMagpieExport == approved,
              let request = magpieRequest, request.root == approved.library else { throw SourceInstallationError.expired }
        pendingMagpieExport = nil
        activeRun = .sourceInstall
        defer { activeRun = nil }
        let result = await magpieFacts(at: request.root, scope: request.scope)
        guard !Task.isCancelled, case .success(let facts) = result,
              let record = facts.records.first(where: { $0.id == approved.recordID }) else {
            throw MagpieExport.Failure.originalChanged
        }
        let directory = try await Task.detached(priority: .userInitiated) {
            guard approved.sourceMatches(record.originalEvidence) else { throw MagpieExport.Failure.originalChanged }
            return try approved.publish()
        }.value
        await registerMagpieExport(MagpieExportReceipt(export: approved, directory: directory))
    }

    func retryMagpieExportRegistration() async {
        guard registryReady, activeRun == nil, let receipt = exportedMagpieOriginal, !receipt.registered else { return }
        activeRun = .sourceInstall
        defer { activeRun = nil }
        await registerMagpieExport(receipt)
    }

    private func registerMagpieExport(_ saved: MagpieExportReceipt) async {
        var receipt = saved
        do {
            guard receipt.export.destinationMatches(receipt.directory) else {
                throw SourceInstallationError.sourceChanged(receipt.export.destination.path)
            }
            try await registry.register(skillRoot: receipt.export.destination, as: .libraryOnly,
                                        localDirectory: receipt.directory)
            try await registry.checkRegistryBytes()
            receipt.registered = true
            receipt.registrationProblem = nil
            await publishDiscovery()
        } catch {
            receipt.registrationProblem = error.localizedDescription
        }
        exportedMagpieOriginal = receipt
    }

    func reviewExportedMagpieHandoff(for host: AgentHost) async {
        guard registryReady, activeRun == nil, let receipt = exportedMagpieOriginal, receipt.registered,
              let request = magpieRequest, request.root == receipt.export.library,
              magpieHandoff?.registrationRetry == nil else { return }
        cancelTakeover()
        activeRun = .invocationInspection
        defer { activeRun = nil }
        let access = MagpieLibraryAccess(request.root)
        handoffAccess = access
        guard await publishDiscovery() != nil, handoffAccess === access else { return }
        let result = await magpieFacts(at: request.root, scope: request.scope)
        guard handoffAccess === access, !Task.isCancelled else { return }
        guard case .success(let facts) = result,
              let record = facts.records.first(where: { $0.id == receipt.export.recordID }),
              receipt.export.sourceMatches(record.originalEvidence),
              receipt.export.destinationMatches(receipt.directory) else {
            magpieHandoff = .blocked(.unknown("旧库或独立原件已变化。"))
            return
        }
        let path = receipt.export.destination.path
        let limited = record.rules.contains {
            ($0.host == nil || $0.host == host) &&
                ($0.effect == .explicitManualOnly || $0.effect == .implicitDisabled)
        }
        let level: ExposureLevel = limited ? .manualOnly : .defaultManaged
        guard let current = takeoverPreview(for: receipt.identity, original: path, host: host, level: level),
              let desired = current.desired,
              let root = ProjectionDisk(home: homeDirectory).roots[host] else {
            magpieHandoff = .blocked(.unknown("无法核实新原件或目标宿主。"))
            return
        }
        pendingTakeoverPreview = current
        let target = ProjectionDisk.target(for: desired, host: host, root: root)
        magpieHandoff = .reviewRelocated(receipt, record: record, facts: facts, target: target)
    }

    func previewMagpie(_ intent: PreviewIntent) async {
        guard activeRun != .sourceInstall else { return }
        switch intent {
        case .open(let root):
            clearMagpieExport()
            let token = UUID()
            magpieRequest = nil
            magpieMigration = .reading(token)
            let readScope = previewMagpieScope ?? magpieScope
            let scope = await readScope()
            guard case .reading(token) = magpieMigration else { return }
            magpieRequest = (root, scope)
            await readMagpie(root: root, scope: scope, token: token)
        case .recheck:
            guard case .preview = magpieMigration, let request = magpieRequest else { return }
            let token = UUID()
            magpieMigration = .reading(token)
            await readMagpie(root: request.root, scope: request.scope, token: token)
        case .cancel:
            clearMagpieExport()
            magpieRequest = nil
            magpieMigration = .library
        default:
            guard case .preview(var preview) = magpieMigration else { return }
            preview.apply(intent)
            magpieMigration = .preview(preview)
        }
    }

    private func clearMagpieExport() {
        cancelMagpieExport()
        exportedMagpieOriginal = nil
    }

    private func magpieFacts(at root: URL, scope: MagpieImport.Scope) async -> Result<MagpieImport.Facts, MagpieImport.ReadProblem> {
        do {
            return .success(try await magpieReader.read(root: root, scope: scope))
        } catch let problem as MagpieImport.ReadProblem {
            return .failure(problem)
        } catch {
            return .failure(.unreadableManifest)
        }
    }

    private func readMagpie(root: URL, scope: MagpieImport.Scope, token: UUID) async {
        let outcome = await magpieFacts(at: root, scope: scope)
        guard case .reading(token) = magpieMigration else { return }
        switch outcome {
        case .success(let facts):
            let readModel = readModel
            magpieMigration = .preview(MigrationPreview(
                root: root, facts: facts, detectedHosts: detectedHosts(),
                original: originalVerdict,
                claims: { verdict in
                    guard case .verified(.git(let key, let checkout, let path)) = verdict else { return nil }
                    let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: path)
                    let originalPath = ((checkout.path as NSString).appendingPathComponent(path) as NSString).standardizingPath
                    guard let managed = readModel.managedSkill(for: identity),
                          managed.upstreamSkillCanonicalPath == originalPath else { return nil }
                    return managed.levelsByHost
                }
            ))
        case .failure(let problem):
            magpieMigration = .failed(problem)
        }
    }

    private func magpieScope() async -> MagpieImport.Scope {
        let managed = await registry.managedSkills()
        let mappings = await registry.sourceMappings()
        let projectRoots = await registry.projectScanRoots().filter(\.passesGuardrails)
        let discoveredCheckouts: Set<String>?
        if case .complete = readModel.scanOutcome,
           projectRoots == readModel.projectScanRoots.filter(\.passesGuardrails) {
            discoveredCheckouts = readModel.projectCheckouts
        } else {
            discoveredCheckouts = nil
        }
        return MagpieImport.Scope(
            homeDirectory: homeDirectory,
            personalRoots: personalRoots.map { URL(fileURLWithPath: $0, isDirectory: true) },
            projectRoots: projectRoots.map { URL(fileURLWithPath: $0.canonicalPath, isDirectory: true) },
            discoveredCheckouts: discoveredCheckouts,
            sourceMappings: mappings,
            managedRecords: managed
        )
    }

    private func detectedHosts() -> Set<AgentHost> {
        let shared = Set(HostProfiles.all.flatMap(\.personalRootRelativePaths).filter { path in
            HostProfiles.all.filter { $0.personalRootRelativePaths.contains(path) }.count > 1
        })
        return Set(HostProfiles.all.filter { profile in
            profile.personalRootRelativePaths.filter { !shared.contains($0) }.contains { path in
                guard let top = path.split(separator: "/").first else { return false }
                return FileManager.default.fileExists(atPath: homeDirectory.appendingPathComponent(String(top)).path)
            }
        }.map(\.host))
    }

    private struct SourceSession {
        let id = UUID()
        var staged: StagedCheckout?
        var choices: [SelectedSkill] = []
        var preferredSubpath: String?
        var previewRequest: UUID?
        var preview: InstallPreview?
        var magpieAccess: MagpieLibraryAccess?
    }

    private var rememberedHostsURL: URL {
        sourceStorage.appendingPathComponent("remembered-source-hosts.json")
    }

    private func loadRememberedInstallHosts() -> Set<AgentHost> {
        guard let data = try? Data(contentsOf: rememberedHostsURL),
              let hosts = try? JSONDecoder().decode([AgentHost].self, from: data) else {
            return []
        }
        return Set(hosts)
    }

    private func saveRememberedInstallHosts(_ hosts: Set<AgentHost>) {
        guard !hosts.isEmpty else { return }
        let ordered = hosts.sorted()
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        try? FileManager.default.createDirectory(at: sourceStorage, withIntermediateDirectories: true)
        try? data.write(to: rememberedHostsURL, options: .atomic)
    }

    func availability(for host: AgentHost) -> HostProfiles.Availability {
        HostProfiles.availability(for: host, searchPaths: hostSearchPaths, applications: hostApplications)
    }

    private func retainedCheckout(containing path: String) -> String? {
        let prefix = sourceStorage.appendingPathComponent("Sources").path + "/"
        guard path.hasPrefix(prefix), let name = path.dropFirst(prefix.count).split(separator: "/").first,
              UUID(uuidString: String(name)) != nil else { return nil }
        return prefix + name
    }

    func retainedSourcePath(for identity: SkillIdentity) -> String? {
        if let root = localSourceRoot(for: identity), root.isAvailable { return root.canonicalPath }
        let paths = readModel.projectScanRoots.filter(\.passesGuardrails).map(\.canonicalPath)
            .filter { retainedCheckout(containing: $0) != nil }
        guard let source = readModel.sourceItem(for: identity.sourceKey) else { return nil }
        return source.checkouts.lazy.flatMap { source.skills(atCheckoutCanonicalPath: $0.canonicalPath) }
            .first { $0.id == identity && paths.contains($0.canonicalPath) }?.canonicalPath
    }

    func isLocalSource(_ identity: SkillIdentity) -> Bool {
        localSourceRoot(for: identity) != nil
    }

    private func localSourceRoot(for identity: SkillIdentity) -> ProjectScanRoot? {
        guard case .localPath(let path) = identity.sourceKey, identity.repositoryRelativePath.isEmpty else { return nil }
        return readModel.projectScanRoots.first { $0.canonicalPath == path && $0.localSkillDirectory != nil }
    }

    func previewLocalFolder(_ folder: URL) async throws -> [SelectedSkill] {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        cancelPreview()
        let session = SourceSession()
        sourceSession = session
        try await registry.validateLocalFolder(folder)
        guard sourceSession?.id == session.id else { throw SourceInstallationError.expired }
        let root = Discovery.resolveCanonical(folder.path)
        let scan = Discovery.scanLocalFolder(root)
        guard case .complete = scan.outcome else {
            throw SourceInstallationError.scanIncomplete(scan.issues.last?.path ?? root)
        }
        let choices = scan.skills.compactMap { skill -> SelectedSkill? in
            guard skill.repositoryRootPath == nil, skill.managedMarker == nil, skill.asFoundPath == skill.canonicalPath,
                  let directory = DiskDirectoryIdentity(skill.canonicalPath) else { return nil }
            return SelectedSkill(
                id: SkillIdentity(sourceKey: .localPath(skill.canonicalPath), repositoryRelativePath: ""),
                checkoutPath: skill.canonicalPath, revision: "", name: skill.name, description: skill.description,
                localDirectory: directory
            )
        }.sorted { $0.originalPath < $1.originalPath }
        guard !choices.isEmpty else { throw SourceInstallationError.noLocalSkills }
        sourceSession?.choices = choices
        return choices
    }

    func previewSource(_ address: String) async throws -> [SelectedSkill] {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        cancelPreview()
        let address = try PublicGitAddress(address)
        let session = SourceSession()
        sourceSession = session
        let staged = try await gitExecutor.stagePublicRepository(address, at: sourceStorage)
        defer {
            if sourceSession?.staged != staged { staged.discard() }
        }
        guard sourceSession?.id == session.id else { throw SourceInstallationError.expired }
        let root = Discovery.resolveCanonical(staged.temporary.path)
        let facts = await gitInspector.inspectCheckout(at: root, scope: .localOnly)
        guard sourceSession?.id == session.id else { throw SourceInstallationError.expired }
        guard staged.stillOwnsTemporary, facts.checkoutPath == root, facts.inspectionFailure == nil, let head = facts.head,
              facts.originRemoteURL.flatMap(SkillSourceKey.normalize(remoteURL:)) == address.sourceKey else {
            throw SourceInstallationError.sourceChanged(root)
        }
        let scan = Discovery.scanPublicCheckout(root)
        guard case .complete = scan.outcome else {
            throw SourceInstallationError.scanIncomplete(scan.issues.last?.path ?? root)
        }
        let choices = scan.skills.filter {
            $0.repositoryRootPath == root && $0.canonicalPath == $0.asFoundPath && $0.managedMarker == nil
        }.map { skill in
            let relative = skill.canonicalPath == root ? "" : String(skill.canonicalPath.dropFirst(root.count + 1))
            return SelectedSkill(id: SkillIdentity(sourceKey: address.sourceKey, repositoryRelativePath: relative),
                                 checkoutPath: root, revision: head.sha, name: skill.name, description: skill.description)
        }.sorted { $0.originalPath < $1.originalPath }
        guard !choices.isEmpty else { throw SourceInstallationError.noSkills }
        sourceSession?.staged = staged
        sourceSession?.choices = choices
        sourceSession?.preferredSubpath = address.subpath
        return choices
    }

    func previewRetainedSource(_ identity: SkillIdentity) async throws -> SelectedSkill {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        cancelPreview()
        if let local = localSourceRoot(for: identity), let directory = local.localSkillDirectory {
            let path = local.canonicalPath
            guard local.isAvailable, let entry = readModel.skillEntry(for: identity) else {
                throw SourceInstallationError.sourceChanged(path)
            }
            let skill = SelectedSkill(id: identity, checkoutPath: path, revision: "", name: entry.displayName,
                                      description: readModel.descriptionsByPath[path] ?? "", localDirectory: directory)
            sourceSession = SourceSession(choices: [skill])
            return skill
        }
        guard let path = retainedSourcePath(for: identity), let root = retainedCheckout(containing: path) else {
            throw SourceInstallationError.invalidSelection
        }
        let session = SourceSession()
        sourceSession = session
        let facts = await gitInspector.inspectCheckout(at: root, scope: .localOnly)
        guard sourceSession?.id == session.id else { throw SourceInstallationError.expired }
        guard facts.checkoutPath == root, facts.inspectionFailure == nil, let head = facts.head,
              facts.originRemoteURL.flatMap(SkillSourceKey.normalize(remoteURL:)) == identity.sourceKey,
              let entry = readModel.skillEntry(for: identity) else {
            throw SourceInstallationError.sourceChanged(path)
        }
        let skill = SelectedSkill(id: identity, checkoutPath: root, revision: head.sha, name: entry.displayName,
                                  description: readModel.descriptionsByPath[path] ?? "")
        sourceSession?.choices = [skill]
        return skill
    }

    func cancelPreview() {
        guard activeRun != .sourceInstall else { return }
        let staged = sourceSession?.staged
        sourceSession = nil
        staged?.discard()
    }

    func clearInstallSelection() {
        sourceSession?.preview = nil
        sourceSession?.previewRequest = nil
    }

    func checkMagpieDistribution(at root: URL, for preview: InstallPreview) async throws -> InstallPreview {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        guard !Task.isCancelled, sourceSession?.preview == preview, !preview.disclosedEntries.isEmpty else {
            throw SourceInstallationError.expired
        }
        sourceSession?.magpieAccess = MagpieLibraryAccess(root)
        return try await self.preview(preview.selection)
    }

    func preview(_ choice: Selection) async throws -> InstallPreview {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        guard !choice.skills.isEmpty, Set(choice.skills.map(\.id)).count == choice.skills.count else {
            throw SourceInstallationError.invalidSelection
        }
        guard !Task.isCancelled, let session = sourceSession,
              choice.skills.allSatisfy(session.choices.contains) else {
            throw SourceInstallationError.expired
        }
        let request = UUID()
        sourceSession?.preview = nil
        sourceSession?.previewRequest = request
        let result = try await makeInstallPreview(choice, staged: session.staged, id: request, magpieAccess: session.magpieAccess)
        guard !Task.isCancelled, sourceSession?.id == session.id, sourceSession?.previewRequest == request, activeRun == nil else {
            throw SourceInstallationError.expired
        }
        sourceSession?.preview = result
        return result
    }

    func confirm(_ preview: InstallPreview) async throws -> InstallResult {
        guard registryReady, activeRun == nil else { throw SourceInstallationError.busy }
        guard sourceSession?.preview == preview else { throw SourceInstallationError.expired }
        let staged = sourceSession?.staged
        activeRun = .sourceInstall
        sourceSession?.preview = nil
        defer { activeRun = nil }

        let current: InstallPreview
        do {
            let access = sourceSession?.magpieAccess
            sourceSession?.magpieAccess = nil
            current = try await makeInstallPreview(preview.selection, staged: staged, id: preview.id, magpieAccess: access)
        }
        guard current.bases == preview.bases, current.destination == preview.destination,
              current.destinationsBySkill == preview.destinationsBySkill else {
            throw SourceInstallationError.sourceChanged(preview.selection.skill.originalPath)
        }
        guard current == preview else {
            throw SourceInstallationError.installationChanged(preview.impacts.first?.target.entryPath ?? preview.destination)
        }
        if let blocked = preview.blockedPaths.first { throw SourceInstallationError.sharedEntry(blocked) }
        if let issue = preview.issues.first { throw SourceInstallationError.conflict(issue) }

        let retainedSkills = preview.selection.skills.map { source in
            let dest = preview.destinationsBySkill[source.id] ?? preview.destination
            return SelectedSkill(id: source.id, checkoutPath: dest, revision: source.revision,
                                 name: source.name, description: source.description, localDirectory: source.localDirectory)
        }
        if let staged {
            try staged.retain()
            sourceSession?.staged = nil
            sourceSession?.choices = (sourceSession?.choices ?? []).map { candidate in
                SelectedSkill(id: candidate.id, checkoutPath: preview.destination, revision: candidate.revision,
                              name: candidate.name, description: candidate.description, localDirectory: candidate.localDirectory)
            }
        } else {
            sourceSession?.choices = retainedSkills
        }

        let registrationItems: [AppRegistry.RegistrationItem] = retainedSkills.map { retained in
            let skillImpacts = preview.impacts.filter { $0.target.identity == retained.id }
            let registration: AppRegistry.Registration
            if !skillImpacts.isEmpty, let record = preview.records[retained.id] {
                let claims = skillImpacts.map {
                    VisibilityClaim(skillSourceKey: record.skillSourceKey, repositoryRelativePath: record.repositoryRelativePath,
                                    host: $0.target.host, exposureLevel: $0.target.level)
                }
                registration = .managed(record, claims)
            } else {
                registration = .libraryOnly
            }
            return AppRegistry.RegistrationItem(
                skillRoot: URL(fileURLWithPath: retained.originalPath),
                as: registration,
                localDirectory: retained.localDirectory
            )
        }
        do {
            try await registry.register(registrationItems)
        } catch {
            throw SourceInstallationError.saveFailed(preview.destination, error.localizedDescription)
        }

        let impacts = preview.impacts
        if !impacts.isEmpty {
            saveRememberedInstallHosts(Set(impacts.map(\.target.host)))
        }

        if impacts.isEmpty {
            await publishDiscovery(projectionRefresh: nil)
            return retainedSkills.count == 1 ? .stored(retainedSkills[0]) : .storedBatch(retainedSkills)
        }
        if impacts.count == 1, retainedSkills.count == 1 {
            await publishDiscovery(projectionRefresh: .installation(impacts[0]))
            let confirmedChoice = Selection(skill: retainedSkills[0], targets: preview.selection.targets)
            let result = readInstallResult(confirmedChoice, impact: impacts[0], inventory: readModel.entryInventory)
            return result.issues.isEmpty ? .installed(result) : .incomplete(result)
        }

        await publishDiscovery(projectionRefresh: .batch(impacts))
        let retainedByID = Dictionary(uniqueKeysWithValues: retainedSkills.map { ($0.id, $0) })
        let readbacks = impacts.compactMap { impact -> InstallReadback? in
            guard let retained = retainedByID[impact.target.identity] else { return nil }
            let itemChoice = Selection(skill: retained, targets: [impact.target.host: .enabled(impact.target.level)])
            return readInstallResult(itemChoice, impact: impact, inventory: readModel.entryInventory)
        }
        let batch = BatchInstallReadback(
            selection: Selection(skills: retainedSkills, targets: preview.selection.targets),
            items: readbacks
        )
        return batch.allVerified ? .batchInstalled(batch) : .batchIncomplete(batch)
    }

    private func makeInstallPreview(
        _ choice: Selection, staged: StagedCheckout?, id: UUID, magpieAccess: MagpieLibraryAccess?
    ) async throws -> InstallPreview {
        let skills = choice.skills
        guard !skills.isEmpty, Set(skills.map(\.id)).count == skills.count else {
            throw SourceInstallationError.invalidSelection
        }
        let targets = choice.targets.filter { $0.value != .unselected }.sorted { $0.key < $1.key }
        var hostLevels: [(host: AgentHost, level: ExposureLevel)] = []
        for (host, targetChoice) in targets {
            guard case .enabled(let level) = targetChoice, level != .disabled else {
                throw SourceInstallationError.invalidSelection
            }
            hostLevels.append((host, level))
        }

        let bases = try await inspectCheckoutBases(for: skills, stagedIdentity: staged?.identity)
        let destinationsBySkill = Dictionary(
            uniqueKeysWithValues: skills.map { ($0.id, staged?.destination.path ?? $0.checkoutPath) }
        )
        let destination = staged?.destination.path ?? skills[0].checkoutPath
        guard !hostLevels.isEmpty else {
            return InstallPreview(
                id: id, selection: choice, destination: destination, items: [],
                blockedPaths: [], issues: [], magpieReview: nil,
                records: [:], bases: bases, destinationsBySkill: destinationsBySkill
            )
        }
        for (host, _) in hostLevels {
            guard availability(for: host) == .installed else { throw SourceInstallationError.hostUnavailable(host) }
        }

        let round = await publishDiscovery()
        let isBatch = skills.count > 1 || hostLevels.count > 1
        let inventory = readModel.entryInventory
        var records: [SkillIdentity: ManagedSkillRecord] = [:]
        var items: [InstallPreview.Item] = []
        var oldEntriesBySkill: [(skill: SelectedSkill, entries: [EntryImpact])] = []

        for skill in skills {
            let skillDestination = destinationsBySkill[skill.id] ?? destination
            let existing = round?.records.first {
                $0.skillSourceKey == skill.id.sourceKey.registryValue && $0.repositoryRelativePath == skill.id.repositoryRelativePath
            }
            if let existing, existing.upstreamCheckoutCanonicalPath != skillDestination {
                if !isBatch {
                    throw SourceInstallationError.differentRegistration(existing.upstreamCheckoutCanonicalPath)
                }
                let reason = SourceInstallationError.differentRegistration(existing.upstreamCheckoutCanonicalPath).localizedDescription
                for (host, level) in hostLevels {
                    items.append(InstallPreview.Item(
                        skill: skill, host: host, level: level, impact: nil, blockedPaths: [], issue: reason
                    ))
                }
                continue
            }
            let relative = skill.id.repositoryRelativePath
            let slug = existing?.directorySlug ?? (relative.isEmpty ? (skill.id.sourceKey.displayString as NSString).lastPathComponent :
                (relative as NSString).lastPathComponent)
            let record = existing ?? ManagedSkillRecord(skillSourceKey: skill.id.sourceKey.registryValue, repositoryRelativePath: relative,
                                                        upstreamCheckoutCanonicalPath: skillDestination, directorySlug: slug)
            records[skill.id] = record
            let oldEntries = inventory.entries.filter { entry in
                guard entry.isInstallation, !entry.isExpectedPath else { return false }
                if entry.identity == skill.id { return true }
                let name = entry.canonicalTarget.flatMap { readModel.verifiedNamesByPath[$0] }
                    ?? (entry.asFoundPath as NSString).lastPathComponent
                return name.caseInsensitiveCompare(skill.name) == .orderedSame
            }
            if !oldEntries.isEmpty {
                oldEntriesBySkill.append((skill, oldEntries))
            }
            for (host, level) in hostLevels {
                let desired = DesiredManagedSkill(
                    identity: skill.id, upstreamCheckoutCanonicalPath: skillDestination,
                    upstreamSkillCanonicalPath: (skillDestination as NSString).appendingPathComponent(relative),
                    directorySlug: slug, levelsByHost: [host: level], actualSourceKey: skill.id.sourceKey,
                    confirmedSharedLinks: record.confirmedSharedLinks ?? [], localDirectory: skill.localDirectory
                )
                let mode = round?.modes[host] ?? .catalog
                let olderLevel = round?.claims.first { claim in
                    claim.host == host && claim.skillSourceKey == record.skillSourceKey && claim.repositoryRelativePath == relative
                }?.exposureLevel
                do {
                    let impact = try projectionReconciler.previewInstallation(
                        desired, host: host, mode: mode, preserves: oldEntries,
                        maintainsRule: level == .indexed || olderLevel == .indexed, homeDirectory: homeDirectory
                    )
                    let blocked = oldEntries.filter { entry in
                        entry.scope == .personal && entry.asFoundPath != impact.target.entryPath &&
                            entry.hostImpacts.contains { $0.host == host && $0.reach == .confirmed }
                    }.map(\.asFoundPath)
                    items.append(InstallPreview.Item(
                        skill: skill, host: host, level: level, impact: impact, blockedPaths: blocked, issue: nil
                    ))
                } catch {
                    if !isBatch { throw error }
                    items.append(InstallPreview.Item(
                        skill: skill, host: host, level: level, impact: nil, blockedPaths: [], issue: error.localizedDescription
                    ))
                }
            }
        }

        if isBatch {
            let validation = LibrarySelection.validateBatchHostImpacts(
                items.filter { $0.issue == nil }.compactMap(\.impact),
                desired: round?.desired ?? [],
                homeDirectory: homeDirectory,
                checkoutPaths: Array(Set(destinationsBySkill.values))
            )
            for index in items.indices {
                if let entryPath = items[index].impact?.target.entryPath,
                   validation.duplicateEntryPaths.contains(entryPath) {
                    items[index].issue = "多个选择指向同一个宿主路径（\(entryPath)）。请只选择其中一个技能。"
                } else if let error = validation.indexErrorsByHost[items[index].host],
                          items[index].impact != nil, items[index].issue == nil {
                    items[index].issue = error
                }
            }
        }

        var seenBlocked = Set<String>()
        let blockedPaths = items.flatMap(\.blockedPaths).filter { seenBlocked.insert($0).inserted }
        var seenIssues = Set<String>()
        let issues = items.compactMap(\.issue).filter { seenIssues.insert($0).inserted }

        let review: InstallMagpieReview?
        if let magpieAccess, !oldEntriesBySkill.isEmpty {
            let root = magpieAccess.root
            defer { withExtendedLifetime(magpieAccess) {} }
            switch await magpieFacts(at: root, scope: magpieScope()) {
            case .success(let facts):
                if oldEntriesBySkill.count == 1 {
                    let single = oldEntriesBySkill[0]
                    review = .checked(root, InstallMagpieReview.disclose(
                        single.entries, for: single.skill, using: facts, links: inventory.discoveredLinks, original: originalVerdict
                    ))
                } else {
                    var seen = Set<String>()
                    var combined: [EntryImpact] = []
                    for group in oldEntriesBySkill {
                        for entry in InstallMagpieReview.disclose(
                            group.entries, for: group.skill, using: facts, links: inventory.discoveredLinks, original: originalVerdict
                        ) where seen.insert(entry.asFoundPath).inserted {
                            combined.append(entry)
                        }
                    }
                    review = .checked(root, combined)
                }
            case .failure(let problem):
                review = .failed(root, problem)
            }
        } else {
            review = nil
        }
        return InstallPreview(
            id: id, selection: choice, destination: destination, items: items,
            blockedPaths: blockedPaths, issues: issues, magpieReview: review,
            records: records, bases: bases, destinationsBySkill: destinationsBySkill
        )
    }

    func inspectCheckoutBases(
        for skills: [SelectedSkill],
        stagedIdentity: DiskDirectoryIdentity? = nil
    ) async throws -> [SkillIdentity: InstallPreview.CheckoutBasis] {
        var seenCheckoutPaths: Set<String> = []
        var uniqueCheckoutPaths: [String] = []
        for skill in skills where skill.localDirectory == nil {
            if seenCheckoutPaths.insert(skill.checkoutPath).inserted {
                uniqueCheckoutPaths.append(skill.checkoutPath)
            }
        }

        var checkoutFactsByPath: [String: CheckoutGitFacts] = [:]
        checkoutFactsByPath.reserveCapacity(uniqueCheckoutPaths.count)
        for checkoutPath in uniqueCheckoutPaths {
            guard !Task.isCancelled else { throw SourceInstallationError.expired }
            checkoutFactsByPath[checkoutPath] = await gitInspector.inspectCheckout(at: checkoutPath, scope: .localOnly)
        }
        guard !Task.isCancelled else { throw SourceInstallationError.expired }

        let requests = skills.map { skill in
            CheckoutBasisRequest(
                skill: skill,
                registeredLocalDirectory: skill.localDirectory != nil ? localSourceRoot(for: skill.id)?.localSkillDirectory : nil
            )
        }
        do {
            return try await ioCoordinator.inspectCheckoutBases(
                requests: requests,
                checkoutFactsByPath: checkoutFactsByPath,
                stagedIdentity: stagedIdentity
            )
        } catch is CancellationError {
            throw SourceInstallationError.expired
        }
    }

    private func readInstallResult(_ choice: Selection, impact: InstallationImpact, inventory: EntryInventory) -> InstallReadback {
        let target = impact.target
        let conflicts = (projectionConflicts + inventory.conflicts).filter {
            $0.skillIdentity == target.identity && $0.host == target.host
        }
        let entries = inventory.entries.filter { $0.involvedHosts.contains(target.host) }
        let projectionVerified = entries.contains {
            $0.isInstallation && $0.asFoundPath == target.entryPath && $0.checkout == target.physicalRoot &&
                $0.hostImpacts.contains { $0.host == target.host && $0.authority == .verified(.reefward) }
        } && !conflicts.contains { Discovery.contains($0.targetPath, inCheckout: target.entryPath) }
        let rows = entries.filter { $0.kind == .indexRow(target.entryPath + "/SKILL.md") }
        let index = inventory.indexes[target.host]
        let indexVerified = if target.level == .indexed {
            index?.coverage == .verified && index?.actualMode == impact.indexMode && rows.count == 1 &&
                rows.first?.hostImpacts.contains { $0.host == target.host && $0.authority == .verified(.reefward) } == true
        } else {
            rows.isEmpty && (index?.coverage == .verified || index?.coverage == .notGenerated)
        }
        let ruleVerified = impact.rule.map { rule in
            !conflicts.contains { $0.targetPath == rule.file.path }
        } ?? true
        var issues = conflicts.map { "\($0.targetPath) · \($0.recoverySuggestion)" }
        if let projectionError { issues.append(projectionError) }
        if !projectionVerified { issues.append("无法核实投影正文或资源：\(target.entryPath)") }
        if !indexVerified { issues.append("索引读回与所选档位不符：\(impact.indexPath)") }
        return InstallReadback(selection: choice, impact: impact, projectionVerified: projectionVerified,
                               indexVerified: indexVerified && !conflicts.contains { Discovery.contains($0.targetPath, inCheckout: impact.indexPath) },
                               ruleVerified: ruleVerified, issues: Array(Set(issues)).sorted())
    }

    func addProjectScanRoot(_ url: URL) async {
        guard activeRun == nil else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            try await registry.addProjectScanRoot(url)
            projectScanRootError = nil
            await publishDiscovery()
        } catch let error as ProjectScanRootError {
            handleProjectScanRootError(error)
        } catch {
            projectScanRootError = .notLoaded
        }
    }

    func removeProjectScanRoot(canonicalPath: String) async {
        guard activeRun == nil else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            try await registry.removeProjectScanRoot(canonicalPath: canonicalPath)
            projectScanRootError = nil
            await publishDiscovery()
        } catch let error as ProjectScanRootError {
            handleProjectScanRootError(error)
        } catch {
            projectScanRootError = .notLoaded
        }
    }

    func clearProjectScanRootError() {
        projectScanRootError = nil
    }

    /// 写前按当前 Installation 事实与目标 Skill 重查；呈现组和内容指纹都不能成为映射键。
    func createSourceMapping(
        installationCanonicalPath: String,
        targetIdentity: SkillIdentity
    ) async -> Bool {
        guard activeRun == nil else { return false }
        let installation = readModel.unattributedInstallations
            .flatMap(\.installations)
            .first {
                $0.canonicalPath == installationCanonicalPath && $0.projectionType == .copy
            }
        guard let installation, installation.sourceMapping == nil else {
            sourceMappingError = .installationUnavailable
            return false
        }
        guard readModel.mappingTargets.contains(where: { $0.id == targetIdentity }) else {
            sourceMappingError = .targetUnavailable
            return false
        }

        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            let changed = try await registry.createSourceMapping(
                installationCanonicalPath: installationCanonicalPath,
                target: SourceMappingRecord(
                    skillSourceKey: targetIdentity.sourceKey.registryValue,
                    repositoryRelativePath: targetIdentity.repositoryRelativePath
                )
            )
            sourceMappingError = nil
            if changed { await publishDiscovery() }
            if changed { auditHistory = await audit.history() }
            return changed
        } catch let error as SourceMappingError {
            handleSourceMappingError(error)
            return false
        } catch {
            sourceMappingError = .notLoaded
            return false
        }
    }

    func deleteSourceMapping(installationCanonicalPath: String) async -> Bool {
        guard activeRun == nil else { return false }
        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            let changed = try await registry.deleteSourceMapping(
                installationCanonicalPath: installationCanonicalPath
            )
            sourceMappingError = nil
            if changed { await publishDiscovery() }
            if changed { auditHistory = await audit.history() }
            return changed
        } catch let error as SourceMappingError {
            handleSourceMappingError(error)
            return false
        } catch {
            sourceMappingError = .notLoaded
            return false
        }
    }

    func clearSourceMappingError() {
        sourceMappingError = nil
    }

    /// 显式确认后清空审计集合：只删历史，不动 Registry 与用户仓库，不留墓碑。写失败 fail-open。
    func clearAuditHistory(confirmed: Bool) async {
        guard confirmed else { return }
        await audit.clearHistory()
        auditHistory = await audit.history()
        await refreshMagpieTakeoverState()
    }

    /// 「最近活动」失败详情只提供导航：按身份快照解析当前已发现 Skill。
    func skillIdentity(
        matchingSnapshotSourceKey sourceKey: String,
        repositoryRelativePath: String
    ) -> SkillIdentity? {
        readModel.sources
            .first { $0.id.registryValue == sourceKey }
            .flatMap { source in
                source.skills.first { $0.id.repositoryRelativePath == repositoryRelativePath }?.id
            }
    }

    // L4 IN: confirmed 只接受显式确认结果。
    // OUT: 成功后呈现 quarantine 备份路径并恢复完整扫描。
    // FAIL: 未确认与任务取消不改变现有受限恢复态；其余错误必须投影稳定反馈。
    // TEST: repo://ReefwardTests/AppModelTests.swift（未确认、取消、未分类错误与写失败）。
    func resetRegistry(confirmed: Bool) async {
        guard activeRun == nil else { return }
        activeRun = .projectionSync
        defer { activeRun = nil }
        do {
            let backupURL = try await registryResetter.reset(confirmed: confirmed)
            registryRecovery = nil
            registryReady = true
            projectScanRootError = nil
            sourceMappingError = nil
            registryResetBackupPath = backupURL?.path
            await publishDiscovery()
        } catch let error as ProjectScanRootError
            where error == .persistence(.resetConfirmationRequired) {
            // 未确认是调用合同内的预期结果。保持现有受限恢复态。
        } catch let error as ProjectScanRootError {
            if case .persistence(.writeFailed(let recovery)) = error {
                projectScanRootError = error
                registryRecovery = recovery
                registryReady = false
                readModel = .empty()
                return
            }
            handleProjectScanRootError(error)
        } catch is CancellationError {
            // 任务取消不冒充 Registry 写失败。保持调用前状态。
        } catch {
            projectScanRootError = .notLoaded
        }
    }

    /// 收起/展开来源仓库行的子 Skill 列表（chevron 独立热区触发的纯 UI intent）。
    func toggleSourceCollapsed(_ key: SkillSourceKey) {
        if collapsedSources.contains(key) {
            collapsedSources.remove(key)
        } else {
            collapsedSources.insert(key)
        }
    }

    /// 读取所选条目的 SKILL.md 原文（只读、可选中展示）；读取失败返回 nil。
    func skillMarkdown(canonicalPath: String) -> String? {
        Discovery.skillMarkdown(atCanonicalPath: canonicalPath)
    }

    private func handleProjectScanRootError(_ error: ProjectScanRootError) {
        projectScanRootError = error
        switch error {
        case .persistence(.externallyModified(let recovery)),
             .persistence(.recoveryRequired(let recovery)):
            registryRecovery = recovery
            registryReady = false
            readModel = .empty()
        case .fileSystemRoot, .homeDirectory, .personalSkillRoot,
             .personalSkillRootAncestor, .unavailable, .duplicate, .notLoaded,
             .persistence(.writeFailed), .persistence(.invalidDocument),
             .persistence(.notLoaded), .persistence(.resetConfirmationRequired):
            break
        }
    }

    private func handleSourceMappingError(_ error: SourceMappingError) {
        sourceMappingError = error
        switch error {
        case .persistence(.externallyModified(let recovery)),
             .persistence(.recoveryRequired(let recovery)):
            registryRecovery = recovery
            registryReady = false
            readModel = .empty()
        case .notLoaded, .alreadyMapped, .installationUnavailable, .targetUnavailable,
             .persistence(.writeFailed), .persistence(.invalidDocument),
             .persistence(.notLoaded), .persistence(.resetConfirmationRequired):
            break
        }
    }

    private var takeoverEngine: MagpieOneClickTakeoverEngine {
        MagpieOneClickTakeoverEngine(
            cli: magpieCLI,
            homeDirectory: homeDirectory,
            appSupportDirectory: sourceStorage,
            faultInjector: takeoverFaultInjector
        )
    }

    var magpieTakeoverCompletedCount: Int {
        magpieTakeoverJournal?.completedCount ?? 0
    }

    var magpieTakeoverTotalCount: Int {
        magpieTakeoverJournal?.skills.count ?? magpieTakeoverInventory.actionableCount
    }

    var showsMagpieTakeoverBanner: Bool {
        if isMagpieTakeoverRunning { return true }
        if magpieTakeoverJournal?.status == .interrupted { return true }
        return !magpieTakeoverBannerDismissed && !magpieTakeoverInventory.isEmpty
    }

    func refreshMagpieTakeoverState() async {
        let hosts = cachedInstalledHosts
        let engine = takeoverEngine
        let snapshot = await ioCoordinator.detectMagpieTakeoverState(
            installedHosts: hosts,
            engine: engine
        )
        guard !isTerminating else { return }
        magpieTakeoverInventory = snapshot.inventory
        magpieTakeoverJournal = snapshot.journal
    }

    func dismissMagpieTakeoverBanner() {
        magpieTakeoverBannerDismissed = true
        magpieTakeoverToast = "需要时可在设置里接管"
    }

    func clearMagpieTakeoverToast() {
        magpieTakeoverToast = nil
    }

    private func beginTakeoverBatch() async -> TakeoverBatchState {
        let existingDesired = await currentDesiredSkillsForTakeover()
        let desiredByIdentity = Dictionary(
            existingDesired.map { ($0.identity, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let modes = await registry.indexModes()
        return TakeoverBatchState(desiredByIdentity: desiredByIdentity, indexModes: modes)
    }

    private func beginTakeoverUndoBatch() async -> TakeoverUndoBatchState {
        let managedRecords = await registry.managedSkills()
        let allClaims = await registry.visibilityClaims()
        let scanRoots = await registry.projectScanRoots()
        let modes = await registry.indexModes()
        let managedByKey = Dictionary(
            managedRecords.map { ("\($0.skillSourceKey)|\($0.repositoryRelativePath)", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let claimsByKey = Dictionary(grouping: allClaims) {
            "\($0.skillSourceKey)|\($0.repositoryRelativePath)"
        }
        let desired = Self.desiredSkillsForTakeover(
            records: managedRecords,
            claimsBySkill: claimsByKey,
            roots: scanRoots
        )
        let desiredByIdentity = Dictionary(
            desired.map { ($0.identity, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        return TakeoverUndoBatchState(
            managedByKey: managedByKey,
            claimsByKey: claimsByKey,
            desiredByIdentity: desiredByIdentity,
            indexModes: modes
        )
    }

    private func syncTouchedTakeoverIndexes() async {
        guard let batch = activeTakeoverBatch, !batch.touchedHosts.isEmpty else { return }
        _ = try? await ioCoordinator.reconcile(
            desiredSkills: Array(batch.desiredByIdentity.values),
            indexModes: batch.indexModes,
            refresh: .syncIndexes(batch.touchedHosts)
        )
    }

    private func reconcileAfterTakeoverUndo() async {
        guard let batch = activeUndoBatch, batch.didWithdraw else { return }
        _ = try? await ioCoordinator.reconcile(
            desiredSkills: Array(batch.desiredByIdentity.values),
            indexModes: batch.indexModes,
            refresh: .reconcile
        )
    }

    @discardableResult
    func startMagpieOneClickTakeover() async -> TakeoverBatchJournal? {
        guard registryReady, !isMagpieTakeoverRunning else { return nil }
        await refreshMagpieTakeoverState()
        guard !magpieTakeoverInventory.isEmpty else { return nil }
        isMagpieTakeoverRunning = true
        magpieTakeoverError = nil
        magpieTakeoverToast = nil
        activeTakeoverBatch = await beginTakeoverBatch()
        defer {
            activeTakeoverBatch = nil
            isMagpieTakeoverRunning = false
        }
        do {
            let result = try await takeoverEngine.execute(
                inventory: magpieTakeoverInventory,
                installProjection: { [weak self] record in
                    guard let self else { throw MagpieTakeoverError.originalMissing(record.skillName) }
                    return try await self.installTakeoverProjection(for: record)
                },
                saveRegistration: { [weak self] record, sourceKey, relativePath, resolved in
                    guard let self else { throw MagpieTakeoverError.originalMissing(record.skillName) }
                    try await self.saveTakeoverRegistration(
                        for: record,
                        sourceKey: sourceKey,
                        relativePath: relativePath,
                        resolved: resolved
                    )
                },
                onProgress: { [weak self] journal in
                    await MainActor.run { self?.magpieTakeoverJournal = journal }
                }
            )
            await syncTouchedTakeoverIndexes()
            await finishTakeoverBatch(result, isUndo: false)
            return result
        } catch {
            await syncTouchedTakeoverIndexes()
            magpieTakeoverJournal = await ioCoordinator.loadMagpieTakeoverJournal(engine: takeoverEngine)
            magpieTakeoverError = error.localizedDescription
            return magpieTakeoverJournal
        }
    }

    @discardableResult
    func resumeMagpieOneClickTakeover() async -> TakeoverBatchJournal? {
        guard registryReady, !isMagpieTakeoverRunning else { return nil }
        let loadedJournal: TakeoverBatchJournal? = if let magpieTakeoverJournal {
            magpieTakeoverJournal
        } else {
            await ioCoordinator.loadMagpieTakeoverJournal(engine: takeoverEngine)
        }
        guard let existing = loadedJournal, existing.status == .interrupted else { return nil }
        isMagpieTakeoverRunning = true
        magpieTakeoverError = nil
        magpieTakeoverToast = nil
        activeTakeoverBatch = await beginTakeoverBatch()
        defer {
            activeTakeoverBatch = nil
            isMagpieTakeoverRunning = false
        }
        do {
            let result = try await takeoverEngine.resume(
                journal: existing,
                installProjection: { [weak self] record in
                    guard let self else { throw MagpieTakeoverError.originalMissing(record.skillName) }
                    return try await self.installTakeoverProjection(for: record)
                },
                saveRegistration: { [weak self] record, sourceKey, relativePath, resolved in
                    guard let self else { throw MagpieTakeoverError.originalMissing(record.skillName) }
                    try await self.saveTakeoverRegistration(
                        for: record,
                        sourceKey: sourceKey,
                        relativePath: relativePath,
                        resolved: resolved
                    )
                },
                onProgress: { [weak self] journal in
                    await MainActor.run { self?.magpieTakeoverJournal = journal }
                }
            )
            await syncTouchedTakeoverIndexes()
            await finishTakeoverBatch(result, isUndo: false)
            return result
        } catch {
            await syncTouchedTakeoverIndexes()
            magpieTakeoverJournal = await ioCoordinator.loadMagpieTakeoverJournal(engine: takeoverEngine)
            magpieTakeoverError = error.localizedDescription
            return magpieTakeoverJournal
        }
    }

    @discardableResult
    func undoMagpieOneClickTakeover() async -> TakeoverBatchJournal? {
        guard registryReady, !isMagpieTakeoverRunning else { return nil }
        let loadedJournal: TakeoverBatchJournal? = if let magpieTakeoverJournal {
            magpieTakeoverJournal
        } else {
            await ioCoordinator.loadMagpieTakeoverJournal(engine: takeoverEngine)
        }
        guard let existing = loadedJournal, existing.canUndo else { return nil }
        isMagpieTakeoverRunning = true
        magpieTakeoverError = nil
        magpieTakeoverToast = nil
        activeUndoBatch = await beginTakeoverUndoBatch()
        defer {
            activeUndoBatch = nil
            isMagpieTakeoverRunning = false
        }
        do {
            let result = try await takeoverEngine.undo(
                journal: existing,
                withdrawSkill: { [weak self] record in
                    guard let self else { return }
                    try await self.withdrawTakeoverSkill(record)
                },
                onProgress: { [weak self] journal in
                    await MainActor.run { self?.magpieTakeoverJournal = journal }
                }
            )
            await reconcileAfterTakeoverUndo()
            await finishTakeoverBatch(result, isUndo: true)
            return result
        } catch {
            await reconcileAfterTakeoverUndo()
            magpieTakeoverJournal = await ioCoordinator.loadMagpieTakeoverJournal(engine: takeoverEngine)
            magpieTakeoverError = error.localizedDescription
            return magpieTakeoverJournal
        }
    }

    private func finishTakeoverBatch(_ result: TakeoverBatchJournal, isUndo: Bool) async {
        magpieTakeoverJournal = result
        let succeeded = isUndo ? result.skills.filter { $0.phase == .undone }.count : result.completedCount
        let failed = result.failedSkills.count
        let outcome: AuditRecord.Outcome
        if isUndo {
            outcome = .success
        } else if failed == 0 {
            outcome = .complete
        } else if succeeded > 0 {
            outcome = .partial
        } else {
            outcome = .failed
        }
        await audit.recordOneClickTakeover(
            toolName: result.toolName,
            succeededCount: succeeded,
            failedCount: failed,
            backupPath: result.backupDirectory,
            isUndo: isUndo,
            outcome: outcome
        )
        auditHistory = await audit.history()
        await publishDiscovery(projectionRefresh: nil)
        await refreshMagpieTakeoverState()
        if isUndo {
            magpieTakeoverToast = "已撤销接管，恢复 \(succeeded) 个技能"
        } else if failed == 0 {
            magpieTakeoverToast = "已接管 \(succeeded) 个技能"
        } else {
            let missingCount = result.failedSkills.filter { $0.failureReason == "找不到原文件" }.count
            if missingCount == failed {
                magpieTakeoverToast = "已接管 \(succeeded) 个技能，\(failed) 个找不到原文件"
            } else {
                magpieTakeoverToast = "已接管 \(succeeded) 个技能，\(failed) 个未完成"
            }
        }
    }

    private func resolveTakeoverIdentity(for record: TakeoverSkillRecord) async throws -> (
        sourceKey: SkillSourceKey, checkoutPath: String, relativePath: String, localDirectory: DiskDirectoryIdentity?
    ) {
        guard let effectivePath = record.effectiveSourcePath else {
            throw MagpieTakeoverError.originalMissing(record.skillName)
        }
        let probe = await ioCoordinator.probeTakeoverPath(effectivePath)
        let canonical = probe.canonicalPath
        if let canonicalRoot = probe.canonicalRepoRoot {
            let remoteURL: String?
            if let cached = activeTakeoverBatch?.gitOriginCache[canonicalRoot] {
                remoteURL = cached
            } else {
                let facts = await gitInspector.inspectCheckout(at: canonicalRoot, scope: .localOnly)
                activeTakeoverBatch?.gitOriginCache[canonicalRoot] = facts.originRemoteURL
                remoteURL = facts.originRemoteURL
            }
            if let remoteURL,
               let sourceKey = SkillSourceKey.normalize(remoteURL: remoteURL) {
                let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
                let relative = canonical == canonicalRoot ? "" : String(canonical.dropFirst(prefix.count))
                return (sourceKey, canonicalRoot, relative, nil)
            }
        }
        guard let dirID = probe.localDirectory else {
            throw MagpieTakeoverError.originalMissing(record.skillName)
        }
        return (.localPath(canonical), canonical, "", dirID)
    }

    private func installTakeoverProjection(for record: TakeoverSkillRecord) async throws -> TakeoverResolvedIdentity {
        let resolved = try await resolveTakeoverIdentity(for: record)
        let identity = SkillIdentity(sourceKey: resolved.sourceKey, repositoryRelativePath: resolved.relativePath)
        let upstreamSkillPath = resolved.relativePath.isEmpty
            ? resolved.checkoutPath
            : (resolved.checkoutPath as NSString).appendingPathComponent(resolved.relativePath)
        let levels = Dictionary(uniqueKeysWithValues: record.revokedHosts.map { ($0, record.defaultLevel) })
        let newDesired = DesiredManagedSkill(
            identity: identity,
            upstreamCheckoutCanonicalPath: resolved.checkoutPath,
            upstreamSkillCanonicalPath: upstreamSkillPath,
            directorySlug: record.skillName,
            levelsByHost: levels,
            actualSourceKey: resolved.sourceKey,
            confirmedSharedLinks: [],
            localDirectory: resolved.localDirectory
        )
        let modes: [AgentHost: SkillIndexMode] = if let batchModes = activeTakeoverBatch?.indexModes {
            batchModes
        } else {
            await registry.indexModes()
        }
        try await ioCoordinator.stageTakeoverProjection(
            newDesired,
            hosts: record.revokedHosts,
            indexModes: modes
        )
        return TakeoverResolvedIdentity(
            sourceKey: resolved.sourceKey.registryValue,
            checkoutPath: resolved.checkoutPath,
            relativePath: resolved.relativePath,
            localDirectory: resolved.localDirectory
        )
    }

    private func saveTakeoverRegistration(
        for record: TakeoverSkillRecord,
        sourceKey: String,
        relativePath: String,
        resolved: TakeoverResolvedIdentity?
    ) async throws {
        let checkoutPath: String
        let localDirectory: DiskDirectoryIdentity?
        if let resolved {
            checkoutPath = resolved.checkoutPath
            localDirectory = resolved.localDirectory
        } else {
            let fallback = try await resolveTakeoverIdentity(for: record)
            checkoutPath = fallback.checkoutPath
            localDirectory = fallback.localDirectory
        }
        let managed = ManagedSkillRecord(
            skillSourceKey: sourceKey,
            repositoryRelativePath: relativePath,
            upstreamCheckoutCanonicalPath: checkoutPath,
            directorySlug: record.skillName,
            confirmedSharedLinks: []
        )
        let claims = record.revokedHosts.map { host in
            VisibilityClaim(
                skillSourceKey: sourceKey,
                repositoryRelativePath: relativePath,
                host: host,
                exposureLevel: record.defaultLevel
            )
        }
        if let localDir = localDirectory {
            try await registry.register(
                skillRoot: URL(fileURLWithPath: checkoutPath, isDirectory: true),
                as: .managed(managed, claims),
                localDirectory: localDir
            )
        } else {
            try await registry.upsertManagedSkill(managed, initialClaims: claims)
        }
        if let parsedKey = SkillSourceKey(registryValue: sourceKey) {
            let identity = SkillIdentity(sourceKey: parsedKey, repositoryRelativePath: relativePath)
            let upstreamSkillPath = relativePath.isEmpty
                ? checkoutPath
                : (checkoutPath as NSString).appendingPathComponent(relativePath)
            let levels = Dictionary(uniqueKeysWithValues: record.revokedHosts.map { ($0, record.defaultLevel) })
            activeTakeoverBatch?.desiredByIdentity[identity] = DesiredManagedSkill(
                identity: identity,
                upstreamCheckoutCanonicalPath: checkoutPath,
                upstreamSkillCanonicalPath: upstreamSkillPath,
                directorySlug: record.skillName,
                levelsByHost: levels,
                actualSourceKey: parsedKey,
                confirmedSharedLinks: [],
                localDirectory: localDirectory
            )
            activeTakeoverBatch?.touchedHosts.formUnion(record.revokedHosts)
        }
    }

    private func withdrawTakeoverSkill(_ record: TakeoverSkillRecord) async throws {
        if let sourceKey = record.managedSourceKey,
           let relativePath = record.managedRelativePath {
            let lookupKey = "\(sourceKey)|\(relativePath)"
            let managed: ManagedSkillRecord?
            let skillClaims: [VisibilityClaim]
            if let batch = activeUndoBatch {
                managed = batch.managedByKey[lookupKey]
                skillClaims = batch.claimsByKey[lookupKey] ?? []
            } else {
                let managedRecords = await registry.managedSkills()
                let allClaims = await registry.visibilityClaims()
                managed = managedRecords.first(where: {
                    $0.skillSourceKey == sourceKey && $0.repositoryRelativePath == relativePath
                })
                skillClaims = allClaims.filter {
                    $0.skillSourceKey == sourceKey && $0.repositoryRelativePath == relativePath
                }
            }
            if let managed {
                try await registry.commitExit(for: managed, claims: skillClaims, change: .release)
                if managed.skillSourceKey.hasPrefix("local:") {
                    try? await registry.removeProjectScanRoot(canonicalPath: managed.upstreamCheckoutCanonicalPath)
                }
                activeUndoBatch?.managedByKey.removeValue(forKey: lookupKey)
                activeUndoBatch?.claimsByKey.removeValue(forKey: lookupKey)
                if let parsedKey = SkillSourceKey(registryValue: sourceKey) {
                    let identity = SkillIdentity(sourceKey: parsedKey, repositoryRelativePath: relativePath)
                    activeUndoBatch?.desiredByIdentity.removeValue(forKey: identity)
                }
            }
        }
        await ioCoordinator.removeTakeoverProjectionDirectories(
            skillName: record.skillName,
            hosts: record.revokedHosts
        )
        activeUndoBatch?.didWithdraw = true
    }

    private func currentDesiredSkillsForTakeover() async -> [DesiredManagedSkill] {
        let records = await registry.managedSkills()
        let claims = await registry.visibilityClaims()
        let roots = await registry.projectScanRoots()
        let claimsBySkill = Dictionary(grouping: claims) { "\($0.skillSourceKey)|\($0.repositoryRelativePath)" }
        return Self.desiredSkillsForTakeover(records: records, claimsBySkill: claimsBySkill, roots: roots)
    }

    private static func desiredSkillsForTakeover(
        records: [ManagedSkillRecord],
        claimsBySkill: [String: [VisibilityClaim]],
        roots: [ProjectScanRoot]
    ) -> [DesiredManagedSkill] {
        let localDirs = Dictionary(uniqueKeysWithValues: roots.compactMap { root -> (String, DiskDirectoryIdentity)? in
            guard let dir = root.localSkillDirectory else { return nil }
            return (root.canonicalPath, dir)
        })
        return records.compactMap { record in
            guard let key = SkillSourceKey(registryValue: record.skillSourceKey) else { return nil }
            let skillClaims = claimsBySkill["\(record.skillSourceKey)|\(record.repositoryRelativePath)"] ?? []
            let levels = Dictionary(uniqueKeysWithValues: skillClaims.map { ($0.host, $0.exposureLevel) })
            let upstreamSkillPath = record.repositoryRelativePath.isEmpty
                ? record.upstreamCheckoutCanonicalPath
                : (record.upstreamCheckoutCanonicalPath as NSString).appendingPathComponent(record.repositoryRelativePath)
            return DesiredManagedSkill(
                identity: SkillIdentity(sourceKey: key, repositoryRelativePath: record.repositoryRelativePath),
                upstreamCheckoutCanonicalPath: record.upstreamCheckoutCanonicalPath,
                upstreamSkillCanonicalPath: upstreamSkillPath,
                directorySlug: record.directorySlug,
                levelsByHost: levels,
                actualSourceKey: key,
                confirmedSharedLinks: record.confirmedSharedLinks ?? [],
                localDirectory: localDirs[record.upstreamCheckoutCanonicalPath]
            )
        }
    }

    @discardableResult
    func setProjectExposure(
        skillCanonicalPaths: [String],
        hosts: [AgentHost],
        level: ExposureLevel
    ) async -> String? {
        guard registryReady else { return "App Registry 尚未载入，请稍后重试。" }
        let canonicalPaths = Set(skillCanonicalPaths.map(Discovery.resolveCanonical))
        let uniqueHosts = Array(Set(hosts)).sorted()
        guard !uniqueHosts.isEmpty else { return "没有可操作的宿主。" }

        for host in uniqueHosts {
            let support = HostProfiles.profile(for: host).projectExposureSupport
            if !support.supports(level) {
                return support.unsupportedReason(for: level) ?? "\(host.displayName) 不支持该项目技能档位。"
            }
        }

        let allProjectSkills: [ProjectSkillTarget] = readModel.projectSkillGroups.flatMap { group in
            group.skills.map { item in
                ProjectSkillTarget(
                    projectRoot: item.projectRoot,
                    canonicalSkillPath: item.canonicalPath,
                    skillMarkdownPath: item.skillMarkdownPath,
                    name: item.displayName,
                    description: item.summary,
                    hosts: item.hosts
                )
            }
        }

        let existingClaims = await registry.projectVisibilityClaims()
        let keysToReplace = Set(allProjectSkills.flatMap { target -> [ProjectVisibilityClaimKey] in
            let canonical = Discovery.resolveCanonical(target.canonicalSkillPath)
            guard canonicalPaths.contains(canonical) else { return [] }
            return uniqueHosts.filter(target.hosts.contains).map {
                ProjectVisibilityClaimKey(canonicalSkillPath: canonical, host: $0)
            }
        })
        guard !keysToReplace.isEmpty else { return "没有可操作的宿主。" }
        let requested = keysToReplace.map {
            ProjectVisibilityClaim(canonicalSkillPath: $0.canonicalSkillPath, host: $0.host, exposureLevel: level)
        }
        let newUpdates = level == .direct ? [] : requested
        let affectedHosts = Set(keysToReplace.map(\.host))
        let nextClaims = existingClaims.filter {
            affectedHosts.contains($0.host) && !keysToReplace.contains(ProjectVisibilityClaimKey($0))
        } + requested

        do {
            _ = try await projectExposureReconciler.reconcile(
                claims: nextClaims,
                projectSkills: allProjectSkills,
                homeDirectory: homeDirectory,
                supportDirectory: sourceStorage
            )
            _ = try await registry.setProjectVisibilityClaims(newUpdates, removing: keysToReplace)
            await rescan()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
