import Darwin
import Foundation

private struct RegistrySchemaHeader: Decodable {
    let schemaVersion: Int
}

private struct LegacyRegistryDocument: Decodable {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, projectScanRoots, sourceMappings, checkoutObservations, visibilityClaims
    }

    let currentDocument: RegistryDocument

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        let projectScanRoots = try container.decode([ProjectScanRootRecord].self, forKey: .projectScanRoots)
        let sourceMappings = try container.decode([String: SourceMappingRecord].self, forKey: .sourceMappings)
        let checkoutObservations = try container.decode([String: CheckoutObservation].self, forKey: .checkoutObservations)
        let claims = version == 2
            ? try container.decode([LegacyVisibilityClaim].self, forKey: .visibilityClaims)
            : []

        try validateRegistryCollections(
            projectScanRoots: projectScanRoots,
            sourceMappings: sourceMappings,
            checkoutObservations: checkoutObservations
        )
        let claimKeys = claims.map(VisibilityClaimKey.init)
        guard Set(claimKeys).count == claimKeys.count, claims.allSatisfy(\.isValid) else {
            throw RegistryValidationError.invalidVisibilityClaim
        }

        currentDocument = RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: projectScanRoots,
            sourceMappings: sourceMappings,
            checkoutObservations: checkoutObservations,
            managedSkills: [],
            visibilityClaims: claims.map(\.currentClaim)
        )
    }
}

private struct LegacyVisibilityClaim: Decodable {
    private enum Level: String, Decodable {
        case fullyExposed
        case nameOnly
        case explicitOnly
        case fullyDisabled

        var currentLevel: ExposureLevel {
            switch self {
            case .fullyExposed: return .direct
            case .nameOnly: return .indexed
            case .explicitOnly: return .manualOnly
            case .fullyDisabled: return .disabled
            }
        }
    }

    let skillSourceKey: String
    let repositoryRelativePath: String
    let host: AgentHost
    private let exposureLevel: Level

    var isValid: Bool {
        (host == .claude || (host == .codex && exposureLevel != .nameOnly)) &&
            isNormalizedSkillSourceKey(skillSourceKey) &&
            isNormalizedRelativePath(repositoryRelativePath)
    }

    var currentClaim: VisibilityClaim {
        VisibilityClaim(
            skillSourceKey: skillSourceKey,
            repositoryRelativePath: repositoryRelativePath,
            host: host,
            exposureLevel: exposureLevel.currentLevel
        )
    }
}

private extension VisibilityClaimKey {
    init(_ claim: LegacyVisibilityClaim) {
        skillSourceKey = claim.skillSourceKey
        repositoryRelativePath = claim.repositoryRelativePath
        host = claim.host
    }
}

struct RegistryDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 3
    static let empty = RegistryDocument(
        schemaVersion: currentSchemaVersion,
        projectScanRoots: [],
        sourceMappings: [:],
        checkoutObservations: [:],
        visibilityClaims: []
    )

    let schemaVersion: Int
    var projectScanRoots: [ProjectScanRootRecord]
    var sourceMappings: [String: SourceMappingRecord]
    var checkoutObservations: [String: CheckoutObservation]
    var managedSkills: [ManagedSkillRecord]
    var visibilityClaims: [VisibilityClaim]
    var projectVisibilityClaims: [ProjectVisibilityClaim] = []

    var indexModes: [AgentHost: SkillIndexMode] = [:]

    init(
        schemaVersion: Int,
        projectScanRoots: [ProjectScanRootRecord],
        sourceMappings: [String: SourceMappingRecord],
        checkoutObservations: [String: CheckoutObservation],
        managedSkills: [ManagedSkillRecord] = [],
        visibilityClaims: [VisibilityClaim],
        projectVisibilityClaims: [ProjectVisibilityClaim] = []
    ) {
        self.schemaVersion = schemaVersion
        self.projectScanRoots = projectScanRoots
        self.sourceMappings = sourceMappings
        self.checkoutObservations = checkoutObservations
        self.managedSkills = managedSkills
        self.visibilityClaims = visibilityClaims
        self.projectVisibilityClaims = projectVisibilityClaims
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        projectScanRoots = try fields.decode([ProjectScanRootRecord].self, forKey: .projectScanRoots)
        sourceMappings = try fields.decode([String: SourceMappingRecord].self, forKey: .sourceMappings)
        checkoutObservations = try fields.decode([String: CheckoutObservation].self, forKey: .checkoutObservations)
        managedSkills = try fields.decode([ManagedSkillRecord].self, forKey: .managedSkills)
        visibilityClaims = try fields.decode([VisibilityClaim].self, forKey: .visibilityClaims)
        if fields.contains(.projectVisibilityClaims) {
            projectVisibilityClaims = try fields.decode([ProjectVisibilityClaim].self, forKey: .projectVisibilityClaims)
        }
        if fields.contains(.indexModes) {
            indexModes = try fields.decode([AgentHost: SkillIndexMode].self, forKey: .indexModes)
        }
    }

    fileprivate func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw RegistryValidationError.invalidSchemaVersion
        }
        try validateRegistryCollections(
            projectScanRoots: projectScanRoots,
            sourceMappings: sourceMappings,
            checkoutObservations: checkoutObservations
        )

        let skillsBySource = Dictionary(grouping: managedSkills, by: \.skillSourceKey)
        guard managedSkills.allSatisfy(\.isValid),
              skillsBySource.values.allSatisfy({
                  Set($0.map(\.repositoryRelativePath)).count == $0.count
              }) else {
            throw RegistryValidationError.invalidManagedSkill
        }

        guard indexModes.keys.allSatisfy({ host in
            HostProfiles.all.contains { $0.host == host && $0.verificationStatus.isWritable }
        }) else { throw RegistryValidationError.invalidIndexMode }

        let claimKeys = visibilityClaims.map(VisibilityClaimKey.init)
        guard Set(claimKeys).count == claimKeys.count,
              visibilityClaims.allSatisfy(\.isValid) else {
            throw RegistryValidationError.invalidVisibilityClaim
        }

        let projectClaimKeys = projectVisibilityClaims.map(ProjectVisibilityClaimKey.init)
        guard Set(projectClaimKeys).count == projectClaimKeys.count,
              projectVisibilityClaims.allSatisfy(\.isValid) else {
            throw RegistryValidationError.invalidVisibilityClaim
        }
    }
}

struct ProjectScanRootRecord: Codable, Equatable, Sendable {
    let canonicalPath: String
    let asFoundPath: String
    var localSkillDirectory: DiskDirectoryIdentity? = nil
}

struct SourceMappingRecord: Codable, Equatable, Sendable {
    let skillSourceKey: String
    let repositoryRelativePath: String
}

struct ManagedSkillRecord: Codable, Equatable, Hashable, Sendable {
    struct ExternalHandoff: Codable, Hashable, Sendable {
        enum Distributor: String, Codable, Sendable { case magpie }
        let host: AgentHost
        let entryPath: String
        let distributor: Distributor
        let entryID: String
        let stoppedAt: Date
    }

    struct ConfirmedSharedLink: Codable, Equatable, Hashable, Sendable {
        let path: String
        let device: Int32
        let inode: UInt64
        let creationSeconds: Int
        let creationNanoseconds: Int
    }

    let skillSourceKey: String
    let repositoryRelativePath: String
    let upstreamCheckoutCanonicalPath: String
    let directorySlug: String
    var confirmedSharedLinks: [ConfirmedSharedLink]?
    var externalHandoff: ExternalHandoff?

    init(
        skillSourceKey: String, repositoryRelativePath: String, upstreamCheckoutCanonicalPath: String,
        directorySlug: String, confirmedSharedLinks: [ConfirmedSharedLink]? = nil
    ) {
        self.skillSourceKey = skillSourceKey
        self.repositoryRelativePath = repositoryRelativePath
        self.upstreamCheckoutCanonicalPath = upstreamCheckoutCanonicalPath
        self.directorySlug = directorySlug
        self.confirmedSharedLinks = confirmedSharedLinks
    }

    fileprivate var isValid: Bool {
        isNormalizedSkillSourceKey(skillSourceKey) &&
            isNormalizedRelativePath(repositoryRelativePath) &&
            isNormalizedAbsolutePath(upstreamCheckoutCanonicalPath) &&
            !directorySlug.isEmpty && directorySlug != "." && directorySlug != ".." &&
            !directorySlug.contains("/") && !directorySlug.contains("\0") &&
            (externalHandoff.map { isNormalizedAbsolutePath($0.entryPath) && !$0.entryID.isEmpty } ?? true) &&
            (confirmedSharedLinks?.allSatisfy { isNormalizedAbsolutePath($0.path) } ?? true)
    }
}

struct VisibilityClaim: Codable, Equatable, Hashable, Sendable {
    let skillSourceKey: String
    let repositoryRelativePath: String
    let host: AgentHost
    let exposureLevel: ExposureLevel
    var previousLevel: ExposureLevel? = nil

    func disabled() -> Self {
        Self(skillSourceKey: skillSourceKey, repositoryRelativePath: repositoryRelativePath, host: host,
             exposureLevel: .disabled, previousLevel: exposureLevel == .disabled ? previousLevel : exposureLevel)
    }

    var isSupportedByHost: Bool {
        HostProfiles.all.contains { $0.host == host && $0.verificationStatus.isWritable }
    }

    fileprivate var isValid: Bool {
        isSupportedByHost &&
            isNormalizedSkillSourceKey(skillSourceKey) &&
            isNormalizedRelativePath(repositoryRelativePath) &&
            (previousLevel == nil || (exposureLevel == .disabled && previousLevel != .disabled))
    }
}

struct VisibilityClaimKey: Hashable {
    let skillSourceKey: String
    let repositoryRelativePath: String
    let host: AgentHost

    init(_ claim: VisibilityClaim) {
        skillSourceKey = claim.skillSourceKey
        repositoryRelativePath = claim.repositoryRelativePath
        host = claim.host
    }
}

struct ProjectVisibilityClaim: Codable, Equatable, Hashable, Sendable {
    let canonicalSkillPath: String
    let host: AgentHost
    let exposureLevel: ExposureLevel

    var isSupportedByHost: Bool {
        HostProfiles.profile(for: host).supportsProjectExposure(exposureLevel)
    }

    fileprivate var isValid: Bool {
        isSupportedByHost && isNormalizedAbsolutePath(canonicalSkillPath)
    }
}

struct ProjectVisibilityClaimKey: Hashable, Sendable {
    let canonicalSkillPath: String
    let host: AgentHost

    init(canonicalSkillPath: String, host: AgentHost) {
        self.canonicalSkillPath = canonicalSkillPath
        self.host = host
    }

    init(_ claim: ProjectVisibilityClaim) {
        canonicalSkillPath = claim.canonicalSkillPath
        host = claim.host
    }
}

struct CheckoutObservation: Codable, Equatable, Sendable {
    enum Result: String, Codable, Equatable, Sendable {
        case success
        case failure
    }

    let result: Result
    let completedAt: Date
    let remoteTipSHA: String?
    let identityDigest: CheckoutIdentityDigest

    fileprivate var isValid: Bool {
        let digestValues = [
            identityDigest.checkoutCanonicalPath,
            identityDigest.gitCommonDirIdentifier,
            identityDigest.normalizedRemoteURL,
            identityDigest.branchName,
            identityDigest.upstreamRefName,
        ]
        let hasRequiredTip = result == .success ? !(remoteTipSHA?.isEmpty ?? true) : remoteTipSHA == nil
        return hasRequiredTip && isNormalizedAbsolutePath(identityDigest.checkoutCanonicalPath) &&
            digestValues.allSatisfy { !$0.isEmpty }
    }
}

struct CheckoutIdentityDigest: Codable, Equatable, Sendable {
    let checkoutCanonicalPath: String
    let gitCommonDirIdentifier: String
    let normalizedRemoteURL: String
    let branchName: String
    let upstreamRefName: String
}

struct AuditDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let empty = AuditDocument(schemaVersion: currentSchemaVersion, records: [])

    let schemaVersion: Int
    let records: [AuditRecord]

    fileprivate func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion,
              Set(records.map(\.id)).count == records.count,
              records.allSatisfy(\.isValid) else {
            throw AuditValidationError.invalidDocument
        }
    }
}

struct AuditRecord: Codable, Equatable, Sendable {
    enum Action: String, Codable, Equatable, Sendable {
        case sourceMapping = "source-mapping"
        case checkRun = "check-run"
        case updateRun = "update-run"
        case oneClickTakeover = "one-click-takeover"
    }

    enum Outcome: String, Codable, Equatable, Sendable {
        case created
        case deleted
        case complete
        case partial
        case failed
        case success
        case cancelled
    }

    enum UpdateRunPhase: String, Codable, Equatable, Sendable {
        case started
        case terminal
    }

    enum UpdateFailureReasonCode: String, CaseIterable, Equatable, Sendable {
        case lockBusy = "lock-busy"
        case identityChanged = "identity-changed"
        case fetchFailure = "fetch-failure"
        case preconditionChanged = "precondition-changed"
        case tipChanged = "tip-changed"
        case fastForwardRejected = "ff-rejected"
        case commandFailure = "command-failure"
        case verificationFailed = "verification-failed"
        case interruptedUnknown = "interrupted-unknown"
    }

    struct TakeoverSummary: Codable, Equatable, Sendable {
        let toolName: String
        let succeededCount: Int
        let failedCount: Int
        let backupPath: String
        let isUndo: Bool

        fileprivate var isValid: Bool {
            !toolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                succeededCount >= 0 && failedCount >= 0 &&
                isNormalizedAbsolutePath(backupPath)
        }
    }

    struct CheckRunScope: Codable, Equatable, Sendable {
        let checkableCount: Int
        let succeededCount: Int
        let failedCount: Int
        let skippedCount: Int

        fileprivate var isValid: Bool {
            [checkableCount, succeededCount, failedCount, skippedCount].allSatisfy { $0 >= 0 } &&
                checkableCount == succeededCount + failedCount
        }
    }

    struct SkillIdentitySnapshot: Codable, Equatable, Sendable {
        let skillSourceKey: String
        let repositoryRelativePath: String

        fileprivate var isValid: Bool {
            isNormalizedSkillSourceKey(skillSourceKey) &&
                isNormalizedRelativePath(repositoryRelativePath)
        }
    }

    struct UpdateRunTarget: Codable, Equatable, Sendable {
        let skillIdentity: SkillIdentitySnapshot
        let checkoutCanonicalPath: String
        let branchName: String
        let upstreamRefName: String

        fileprivate var isValid: Bool {
            skillIdentity.isValid &&
                isNormalizedAbsolutePath(checkoutCanonicalPath) &&
                !branchName.isEmpty && !upstreamRefName.isEmpty
        }
    }

    struct UpdateRunPlan: Codable, Equatable, Sendable {
        let skillIdentity: SkillIdentitySnapshot
        let checkoutCanonicalPath: String
        let branchName: String
        let upstreamRefName: String
        let currentHeadSHA: String
        let targetSHA: String
        let behindCount: Int
        let affectedSkills: [SkillIdentitySnapshot]

        fileprivate var target: UpdateRunTarget {
            UpdateRunTarget(
                skillIdentity: skillIdentity,
                checkoutCanonicalPath: checkoutCanonicalPath,
                branchName: branchName,
                upstreamRefName: upstreamRefName
            )
        }

        fileprivate var isValid: Bool {
            skillIdentity.isValid &&
                isNormalizedAbsolutePath(checkoutCanonicalPath) &&
                !branchName.isEmpty && !upstreamRefName.isEmpty &&
                isFullGitSHA(currentHeadSHA) && isFullGitSHA(targetSHA) &&
                currentHeadSHA != targetSHA && behindCount > 0 &&
                !affectedSkills.isEmpty && affectedSkills.allSatisfy(\.isValid) &&
                affectedSkills.allSatisfy({ $0.skillSourceKey == skillIdentity.skillSourceKey }) &&
                Set(affectedSkills.map { "\($0.skillSourceKey)\u{0}\($0.repositoryRelativePath)" }).count == affectedSkills.count &&
                affectedSkills.contains(skillIdentity)
        }
    }

    let id: String
    let recordedAt: Date
    let action: Action
    let outcome: Outcome?
    let installationCanonicalPath: String?
    let target: SourceMappingRecord?
    let checkRunScope: CheckRunScope?
    let updateRunID: String?
    let updateRunPhase: UpdateRunPhase?
    let updateRunTarget: UpdateRunTarget?
    let updateRunPlan: UpdateRunPlan?
    let updateFailureReason: String?
    let takeoverSummary: TakeoverSummary?

    init(
        id: String,
        recordedAt: Date,
        outcome: Outcome,
        installationCanonicalPath: String,
        target: SourceMappingRecord
    ) {
        self.id = id
        self.recordedAt = recordedAt
        self.action = .sourceMapping
        self.outcome = outcome
        self.installationCanonicalPath = installationCanonicalPath
        self.target = target
        self.checkRunScope = nil
        self.updateRunID = nil
        self.updateRunPhase = nil
        self.updateRunTarget = nil
        self.updateRunPlan = nil
        self.updateFailureReason = nil
        self.takeoverSummary = nil
    }

    init(
        id: String,
        recordedAt: Date,
        outcome: Outcome,
        checkRunScope: CheckRunScope
    ) {
        self.id = id
        self.recordedAt = recordedAt
        self.action = .checkRun
        self.outcome = outcome
        self.installationCanonicalPath = nil
        self.target = nil
        self.checkRunScope = checkRunScope
        self.updateRunID = nil
        self.updateRunPhase = nil
        self.updateRunTarget = nil
        self.updateRunPlan = nil
        self.updateFailureReason = nil
        self.takeoverSummary = nil
    }

    init(
        id: String,
        recordedAt: Date,
        updateRunID: String,
        phase: UpdateRunPhase,
        target: UpdateRunTarget? = nil,
        plan: UpdateRunPlan? = nil,
        outcome: Outcome? = nil,
        failureReason: String? = nil
    ) {
        self.id = id
        self.recordedAt = recordedAt
        self.action = .updateRun
        self.outcome = outcome
        self.installationCanonicalPath = nil
        self.target = nil
        self.checkRunScope = nil
        self.updateRunID = updateRunID
        self.updateRunPhase = phase
        self.updateRunTarget = target
        self.updateRunPlan = plan
        self.updateFailureReason = failureReason
        self.takeoverSummary = nil
    }

    init(
        id: String,
        recordedAt: Date,
        outcome: Outcome,
        takeoverSummary: TakeoverSummary
    ) {
        self.id = id
        self.recordedAt = recordedAt
        self.action = .oneClickTakeover
        self.outcome = outcome
        self.installationCanonicalPath = nil
        self.target = nil
        self.checkRunScope = nil
        self.updateRunID = nil
        self.updateRunPhase = nil
        self.updateRunTarget = nil
        self.updateRunPlan = nil
        self.updateFailureReason = nil
        self.takeoverSummary = takeoverSummary
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case recordedAt
        case action
        case outcome
        case installationCanonicalPath
        case target
        case checkRunScope
        case updateRunID
        case updateRunPhase
        case updateRunTarget
        case updateRunPlan
        case updateFailureReason
        case takeoverSummary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        recordedAt = try container.decode(Date.self, forKey: .recordedAt)
        outcome = try container.decodeIfPresent(Outcome.self, forKey: .outcome)
        installationCanonicalPath = try container.decodeIfPresent(
            String.self,
            forKey: .installationCanonicalPath
        )
        target = try container.decodeIfPresent(SourceMappingRecord.self, forKey: .target)
        checkRunScope = try container.decodeIfPresent(CheckRunScope.self, forKey: .checkRunScope)
        updateRunID = try container.decodeIfPresent(String.self, forKey: .updateRunID)
        updateRunPhase = try container.decodeIfPresent(UpdateRunPhase.self, forKey: .updateRunPhase)
        updateRunTarget = try container.decodeIfPresent(UpdateRunTarget.self, forKey: .updateRunTarget)
        updateRunPlan = try container.decodeIfPresent(UpdateRunPlan.self, forKey: .updateRunPlan)
        updateFailureReason = try container.decodeIfPresent(String.self, forKey: .updateFailureReason)
        takeoverSummary = try container.decodeIfPresent(TakeoverSummary.self, forKey: .takeoverSummary)
        action = try container.decodeIfPresent(Action.self, forKey: .action) ?? .sourceMapping
    }

    fileprivate var isValid: Bool {
        guard !id.isEmpty else { return false }
        switch action {
        case .sourceMapping:
            guard outcome == .created || outcome == .deleted,
                  let installationCanonicalPath,
                  let target,
                  checkRunScope == nil,
                  updateRunID == nil, updateRunPhase == nil, updateRunTarget == nil,
                  updateRunPlan == nil, updateFailureReason == nil,
                  takeoverSummary == nil else { return false }
            return isNormalizedAbsolutePath(installationCanonicalPath) &&
                isNormalizedSkillSourceKey(target.skillSourceKey) &&
                isNormalizedRelativePath(target.repositoryRelativePath)
        case .checkRun:
            guard let outcome, [.complete, .partial, .failed].contains(outcome),
                  installationCanonicalPath == nil,
                  target == nil,
                  let checkRunScope,
                  checkRunScope.isValid,
                  updateRunID == nil, updateRunPhase == nil, updateRunTarget == nil,
                  updateRunPlan == nil, updateFailureReason == nil,
                  takeoverSummary == nil else { return false }
            switch outcome {
            case .complete:
                return checkRunScope.failedCount == 0
            case .partial:
                return checkRunScope.succeededCount > 0 && checkRunScope.failedCount > 0
            case .failed:
                return checkRunScope.succeededCount == 0 && checkRunScope.failedCount > 0
            case .created, .deleted, .success, .cancelled:
                return false
            }
        case .oneClickTakeover:
            guard let outcome, [.complete, .partial, .failed, .success].contains(outcome),
                  installationCanonicalPath == nil,
                  target == nil,
                  checkRunScope == nil,
                  updateRunID == nil, updateRunPhase == nil, updateRunTarget == nil,
                  updateRunPlan == nil, updateFailureReason == nil,
                  let takeoverSummary,
                  takeoverSummary.isValid else { return false }
            return true
        case .updateRun:
            guard installationCanonicalPath == nil, target == nil, checkRunScope == nil,
                  takeoverSummary == nil,
                  let updateRunID, !updateRunID.isEmpty,
                  let updateRunPhase,
                  updateRunTarget?.isValid ?? true,
                  updateRunPlan?.isValid ?? true,
                  updateRunTarget == nil || updateRunPlan == nil || updateRunTarget == updateRunPlan?.target,
                  updateRunTarget != nil || updateRunPlan != nil else { return false }
            switch updateRunPhase {
            case .started:
                return outcome == nil && updateRunPlan != nil && updateFailureReason == nil
            case .terminal:
                switch outcome {
                case .success, .cancelled:
                    return updateRunPlan != nil && updateFailureReason == nil
                case .failed:
                    return updateFailureReason.map {
                        UpdateFailureReasonCode(rawValue: $0) != nil
                    } ?? false
                case .none, .created, .deleted, .complete, .partial:
                    return false
                }
            }
        }
    }
}

struct RegistryRecovery: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case corrupt
        case unknownFutureVersion
        case migrationRequired
        case externallyModified
        case writeFailed
    }

    let kind: Kind
    let evidenceURL: URL
}

enum RegistryLoadResult: Equatable, Sendable {
    case ready(RegistryDocument)
    case restricted(RegistryRecovery)
}

enum PersistenceError: Error, Equatable, Sendable {
    case notLoaded
    case invalidDocument
    case recoveryRequired(RegistryRecovery)
    case externallyModified(RegistryRecovery)
    case writeFailed(RegistryRecovery)
    case resetConfirmationRequired
}

private enum RegistryValidationError: Error {
    case invalidSchemaVersion
    case invalidProjectScanRoot
    case invalidSourceMapping
    case invalidCheckoutObservation
    case invalidManagedSkill
    case invalidIndexMode
    case invalidVisibilityClaim
}

private enum AuditValidationError: Error {
    case invalidDocument
}

private func validateRegistryCollections(
    projectScanRoots: [ProjectScanRootRecord],
    sourceMappings: [String: SourceMappingRecord],
    checkoutObservations: [String: CheckoutObservation]
) throws {
    let rootPaths = projectScanRoots.map(\.canonicalPath)
    guard Set(rootPaths).count == rootPaths.count,
          projectScanRoots.allSatisfy({
              isNormalizedAbsolutePath($0.canonicalPath) && isNormalizedAbsolutePath($0.asFoundPath)
          }) else {
        throw RegistryValidationError.invalidProjectScanRoot
    }

    guard sourceMappings.allSatisfy({ key, value in
        isNormalizedAbsolutePath(key) && isNormalizedSkillSourceKey(value.skillSourceKey) &&
            isNormalizedRelativePath(value.repositoryRelativePath)
    }) else {
        throw RegistryValidationError.invalidSourceMapping
    }

    guard checkoutObservations.allSatisfy({ key, observation in
        isNormalizedAbsolutePath(key) &&
            key == observation.identityDigest.checkoutCanonicalPath && observation.isValid
    }) else {
        throw RegistryValidationError.invalidCheckoutObservation
    }
}

private func isNormalizedAbsolutePath(_ path: String) -> Bool {
    path.hasPrefix("/") && (path as NSString).standardizingPath == path
}

private func isNormalizedRelativePath(_ path: String) -> Bool {
    path.isEmpty || (!path.hasPrefix("/") && path != "." &&
        !(path as NSString).pathComponents.contains("..") &&
        (path as NSString).standardizingPath == path)
}

private func isFullGitSHA(_ value: String) -> Bool {
    [40, 64].contains(value.count) && value.allSatisfy(\.isHexDigit)
}

private func isNormalizedSkillSourceKey(_ value: String) -> Bool {
    if value.hasPrefix("/") { return isNormalizedAbsolutePath(value) }
    guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.contains(where: \.isWhitespace),
          !value.contains("://"), !value.contains("@"),
          !value.hasPrefix("/"), !value.hasSuffix("/"),
          !value.lowercased().hasSuffix(".git") else {
        return false
    }
    let parts = value.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
          parts[0] == parts[0].lowercased(), !parts.dropFirst().contains(where: { $0.contains(":") }) else { return false }
    if parts[0].contains(":") {
        guard let authority = URLComponents(string: "https://" + parts[0]), authority.host?.isEmpty == false,
              authority.path.isEmpty, authority.query == nil, authority.fragment == nil else { return false }
        return authority.port.map { (1...65535).contains($0) } ?? (authority.host?.hasPrefix("[") == true)
    }
    return true
}

actor Persistence {
    typealias AtomicWriteHook = @Sendable () throws -> Void

    static let live: Persistence = {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return Persistence(
            directoryURL: applicationSupport.appendingPathComponent("com.dimon.reefward", isDirectory: true)
        )
    }()

    static let resetImpact = "将清空全部 Project Scan Root、来源映射、逐检出上次观察、接管记录与可见性主张。Project Scan Root、来源映射、接管记录与可见性主张需人工重建；观察可通过重新检查重建。不会删除 Skill Source、Skill Installation 或 Git 工作树。"

    nonisolated let directoryURL: URL
    private let registryURL: URL
    private let auditURL: URL
    private let beforeAtomicReplace: AtomicWriteHook
    private var loadResult: RegistryLoadResult?
    private var knownRegistryBytes: Data?

    init(
        directoryURL: URL,
        beforeAtomicReplace: @escaping AtomicWriteHook = {}
    ) {
        self.directoryURL = directoryURL
        self.registryURL = directoryURL.appendingPathComponent("registry.json")
        self.auditURL = directoryURL.appendingPathComponent("audit-history.json")
        self.beforeAtomicReplace = beforeAtomicReplace
    }

    func loadRegistry() -> RegistryLoadResult {
        if let loadResult {
            return loadResult
        }

        guard FileManager.default.fileExists(atPath: registryURL.path) else {
            return remember(.ready(.empty), bytes: nil)
        }

        let bytes: Data
        do {
            bytes = try Data(contentsOf: registryURL)
        } catch {
            return remember(
                .restricted(RegistryRecovery(kind: .corrupt, evidenceURL: registryURL)),
                bytes: nil
            )
        }

        do {
            let schemaVersion = try decodeSchemaVersion(from: bytes)
            if schemaVersion > RegistryDocument.currentSchemaVersion {
                return remember(
                    .restricted(
                        RegistryRecovery(kind: .unknownFutureVersion, evidenceURL: registryURL)
                    ),
                    bytes: bytes
                )
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            switch schemaVersion {
            case 1, 2:
                let document = try decoder.decode(LegacyRegistryDocument.self, from: bytes).currentDocument
                return migrateRegistry(document, fromVersion: schemaVersion, originalBytes: bytes)
            case RegistryDocument.currentSchemaVersion:
                let document = try decoder.decode(RegistryDocument.self, from: bytes)
                try document.validate()
                return remember(.ready(document), bytes: bytes)
            default:
                throw RegistryValidationError.invalidSchemaVersion
            }
        } catch {
            let evidenceURL = quarantineCorruptRegistry()
            return remember(
                .restricted(RegistryRecovery(kind: .corrupt, evidenceURL: evidenceURL)),
                bytes: nil
            )
        }
    }

    func checkRegistryBytes() throws {
        guard let knownRegistryBytes else { throw PersistenceError.notLoaded }
        guard try readRegistryBytes() == knownRegistryBytes else {
            throw PersistenceError.externallyModified(.init(kind: .externallyModified, evidenceURL: registryURL))
        }
    }

    func verifyExitSave(_ expected: RegistryDocument) throws -> Bool {
        let bytes = try readRegistryBytes()
        if bytes == (try encodeRegistry(expected)) {
            _ = remember(.ready(expected), bytes: bytes)
            return true
        }
        guard bytes == knownRegistryBytes else {
            throw PersistenceError.externallyModified(.init(kind: .externallyModified, evidenceURL: registryURL))
        }
        return false
    }

    private func readRegistryBytes() throws -> Data {
        do {
            return try Data(contentsOf: registryURL)
        } catch CocoaError.fileReadNoSuchFile {
            throw PersistenceError.externallyModified(.init(kind: .externallyModified, evidenceURL: registryURL))
        } catch {
            throw PersistenceError.writeFailed(.init(kind: .writeFailed, evidenceURL: registryURL))
        }
    }

    /// OUT: 双 fsync 与 rename 全部成功后才更新 last-good 内存投影。
    func saveRegistry(_ document: RegistryDocument, committingExit: Bool = false) throws {
        guard let loadResult else {
            throw PersistenceError.notLoaded
        }
        guard case .ready = loadResult else {
            if case .restricted(let recovery) = loadResult {
                throw PersistenceError.recoveryRequired(recovery)
            }
            throw PersistenceError.notLoaded
        }

        do {
            try document.validate()
        } catch {
            throw PersistenceError.invalidDocument
        }

        let diskBytes: Data?
        do {
            diskBytes = FileManager.default.fileExists(atPath: registryURL.path)
                ? try Data(contentsOf: registryURL)
                : nil
        } catch {
            let recovery = RegistryRecovery(kind: .writeFailed, evidenceURL: registryURL)
            throw PersistenceError.writeFailed(recovery)
        }

        guard diskBytes == knownRegistryBytes else {
            let recovery = RegistryRecovery(kind: .externallyModified, evidenceURL: registryURL)
            self.loadResult = .restricted(recovery)
            throw PersistenceError.externallyModified(recovery)
        }

        let bytes: Data
        do {
            bytes = try encodeRegistry(document)
            try ensureDirectory()
            try writeDurably(bytes, to: registryURL, expectedDestinationBytes: committingExit ? diskBytes : nil)
        } catch is DestinationChangedSinceRead {
            let recovery = RegistryRecovery(kind: .externallyModified, evidenceURL: registryURL)
            self.loadResult = .restricted(recovery)
            throw PersistenceError.externallyModified(recovery)
        } catch {
            let recovery = RegistryRecovery(kind: .writeFailed, evidenceURL: registryURL)
            throw PersistenceError.writeFailed(recovery)
        }

        knownRegistryBytes = bytes
        self.loadResult = .ready(document)
    }

    private func encodeRegistry(_ document: RegistryDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    /// L4 IN: confirmed 必须由显式确认对话框传入。
    /// FAIL: 未确认零副作用；quarantine 或写入失败时不提交空内存投影。
    func resetRegistry(confirmed: Bool) throws -> URL? {
        guard confirmed else {
            throw PersistenceError.resetConfirmationRequired
        }
        guard let loadResult else {
            throw PersistenceError.notLoaded
        }

        var evidenceURL: URL?
        if FileManager.default.fileExists(atPath: registryURL.path) {
            do {
                try ensureDirectory()
                evidenceURL = try quarantineRegistry(prefix: "registry.reset")
            } catch {
                let recovery = RegistryRecovery(kind: .writeFailed, evidenceURL: registryURL)
                throw PersistenceError.writeFailed(recovery)
            }
        } else if case .restricted(let recovery) = loadResult,
                  recovery.evidenceURL != registryURL,
                  FileManager.default.fileExists(atPath: recovery.evidenceURL.path) {
            evidenceURL = recovery.evidenceURL
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes: Data
        do {
            bytes = try encoder.encode(RegistryDocument.empty)
            try ensureDirectory()
            try writeDurably(bytes, to: registryURL)
        } catch {
            let recovery = RegistryRecovery(
                kind: .writeFailed,
                evidenceURL: evidenceURL ?? registryURL
            )
            throw PersistenceError.writeFailed(recovery)
        }

        knownRegistryBytes = bytes
        self.loadResult = .ready(.empty)
        return evidenceURL
    }

    /// L4 OUT: 缺文件返回正常空历史；已有文件读取、解码或校验失败时返回 nil。
    /// L6 CHAIN: 已有文件失败先 quarantine，再由调用方呈现「历史不可用」；不阻断 Registry 动作。
    func loadAuditDocument() -> AuditDocument? {
        guard FileManager.default.fileExists(atPath: auditURL.path) else {
            return .empty
        }

        let bytes: Data
        do {
            bytes = try Data(contentsOf: auditURL)
        } catch {
            _ = try? quarantineAudit()
            return nil
        }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(AuditDocument.self, from: bytes)
            try document.validate()
            return document
        } catch {
            _ = try? quarantineAudit()
            return nil
        }
    }

    /// 审计损坏时 fail-open：保留损坏文件并返回空历史，不阻断 Registry 动作。
    func loadAuditEvidence() -> AuditDocument {
        loadAuditDocument() ?? .empty
    }

    /// L4 IN: 必须由显式确认触发；只针对 audit-history.json。
    /// OUT: 清空审计集合（含损坏 quarantine 前的残留），不动 Registry 与用户仓库，不留墓碑。
    func clearAuditEvidence() throws {
        do {
            let encoder = JSONEncoder()
            try ensureDirectory()
            try writeDurably(
                encoder.encode(AuditDocument.empty),
                to: auditURL
            )
        } catch {
            throw AuditValidationError.invalidDocument
        }
    }

    /// L4 IN: record 必须满足 action/outcome/payload 配对；不得包含原始命令输出。
    /// OUT: append-only，超过 200 条时淘汰最旧记录；复用 Registry 的 durable write。
    /// FAIL: 读取损坏或写入失败均留在审计故障域，不改变调用方主动作。
    func appendAuditEvidence(_ record: AuditRecord) throws {
        guard record.isValid else { throw AuditValidationError.invalidDocument }
        let current = loadAuditEvidence()
        let records = Array((current.records + [record]).suffix(200))
        let document = AuditDocument(schemaVersion: AuditDocument.currentSchemaVersion, records: records)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try ensureDirectory()
            try writeDurably(encoder.encode(document), to: auditURL)
        } catch {
            throw AuditValidationError.invalidDocument
        }
    }

    private func migrateRegistry(
        _ document: RegistryDocument,
        fromVersion: Int,
        originalBytes: Data
    ) -> RegistryLoadResult {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let migratedBytes: Data
        do {
            migratedBytes = try encoder.encode(document)
            try ensureDirectory()
            let backupURL = preMigrationBackupURL(fromVersion: fromVersion)
            try writeDurably(originalBytes, to: backupURL)
            try writeDurably(
                migratedBytes,
                to: registryURL,
                expectedDestinationBytes: originalBytes
            )
            return remember(.ready(document), bytes: migratedBytes)
        } catch is DestinationChangedSinceRead {
            return remember(
                .restricted(RegistryRecovery(kind: .externallyModified, evidenceURL: registryURL)),
                bytes: nil
            )
        } catch {
            return remember(
                .restricted(RegistryRecovery(kind: .writeFailed, evidenceURL: registryURL)),
                bytes: originalBytes
            )
        }
    }

    private func preMigrationBackupURL(fromVersion: Int) -> URL {
        let suffix = "\(Int(Date().timeIntervalSince1970 * 1_000))-\(UUID().uuidString)"
        return directoryURL.appendingPathComponent(
            "registry.v\(fromVersion).pre-migration-\(suffix).json"
        )
    }

    private func remember(_ result: RegistryLoadResult, bytes: Data?) -> RegistryLoadResult {
        loadResult = result
        knownRegistryBytes = bytes
        return result
    }

    private func decodeSchemaVersion(from data: Data) throws -> Int {
        let header = try JSONDecoder().decode(RegistrySchemaHeader.self, from: data)
        guard schemaVersionUsesIntegerToken(in: data) else {
            throw RegistryValidationError.invalidSchemaVersion
        }
        return header.schemaVersion
    }

    private func schemaVersionUsesIntegerToken(in data: Data) -> Bool {
        let bytes = [UInt8](data)
        var index = 0
        var depth = 0

        while index < bytes.count {
            switch bytes[index] {
            case 0x22:
                let stringStart = index
                guard let stringEnd = jsonStringEnd(startingAt: index, in: bytes) else {
                    return false
                }
                index = stringEnd + 1
                guard depth == 1 else { continue }

                var delimiterIndex = index
                skipJSONWhitespace(in: bytes, from: &delimiterIndex)
                guard delimiterIndex < bytes.count, bytes[delimiterIndex] == 0x3A else {
                    continue
                }
                guard let key = try? JSONDecoder().decode(
                    String.self,
                    from: Data(bytes[stringStart...stringEnd])
                ), key == "schemaVersion" else {
                    continue
                }

                var valueIndex = delimiterIndex + 1
                skipJSONWhitespace(in: bytes, from: &valueIndex)
                return isJSONIntegerToken(in: bytes, startingAt: valueIndex)
            case 0x7B, 0x5B:
                depth += 1
                index += 1
            case 0x7D, 0x5D:
                depth -= 1
                index += 1
            default:
                index += 1
            }
        }
        return false
    }

    private func jsonStringEnd(startingAt start: Int, in bytes: [UInt8]) -> Int? {
        var index = start + 1
        var isEscaped = false
        while index < bytes.count {
            if isEscaped {
                isEscaped = false
            } else if bytes[index] == 0x5C {
                isEscaped = true
            } else if bytes[index] == 0x22 {
                return index
            }
            index += 1
        }
        return nil
    }

    private func skipJSONWhitespace(in bytes: [UInt8], from index: inout Int) {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
            index += 1
        }
    }

    private func isJSONIntegerToken(in bytes: [UInt8], startingAt start: Int) -> Bool {
        guard start < bytes.count else { return false }
        var index = start
        if bytes[index] == 0x2D {
            index += 1
            guard index < bytes.count else { return false }
        }

        if bytes[index] == 0x30 {
            index += 1
        } else {
            guard (0x31...0x39).contains(bytes[index]) else { return false }
            repeat { index += 1 } while index < bytes.count && (0x30...0x39).contains(bytes[index])
        }

        guard index < bytes.count else { return true }
        return [0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x7D].contains(bytes[index])
    }

    private func quarantineCorruptRegistry() -> URL {
        (try? quarantineRegistry(prefix: "registry.corrupt")) ?? registryURL
    }

    private func quarantineRegistry(prefix: String) throws -> URL {
        let suffix = "\(Int(Date().timeIntervalSince1970 * 1_000))-\(UUID().uuidString)"
        let quarantineURL = directoryURL.appendingPathComponent("\(prefix)-\(suffix).json")
        guard rename(registryURL.path, quarantineURL.path) == 0 else {
            throw POSIXFailure(code: errno)
        }
        return quarantineURL
    }

    private func quarantineAudit() throws -> URL {
        let suffix = "\(Int(Date().timeIntervalSince1970 * 1_000))-\(UUID().uuidString)"
        let quarantineURL = directoryURL.appendingPathComponent("audit-history.corrupt-\(suffix).json")
        guard rename(auditURL.path, quarantineURL.path) == 0 else {
            throw POSIXFailure(code: errno)
        }
        return quarantineURL
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard chmod(directoryURL.path, 0o700) == 0 else {
            throw POSIXFailure(code: errno)
        }
    }

    /// L6 CHAIN: 同目录临时文件 → 完整写入 → fsync 文件 → 可选 commit-time 目标字节比对 → rename → fsync 目录。
    /// Registry 与 Audit 必须复用本函数，不得另建写路径；迁移替换通过 expectedDestinationBytes 拒绝外部漂移。
    private func writeDurably(
        _ data: Data,
        to destinationURL: URL,
        expectedDestinationBytes: Data? = nil
    ) throws {
        let temporaryURL = directoryURL.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp"
        )
        var descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw POSIXFailure(code: errno)
        }
        defer {
            if descriptor >= 0 {
                close(descriptor)
            }
            unlink(temporaryURL.path)
        }
        guard fchmod(descriptor, 0o600) == 0 else {
            throw POSIXFailure(code: errno)
        }

        try data.withUnsafeBytes { rawBuffer in
            guard var address = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, address, remaining)
                if written < 0 && errno == EINTR {
                    continue
                }
                guard written > 0 else {
                    throw POSIXFailure(code: errno)
                }
                remaining -= written
                address = address.advanced(by: written)
            }
        }

        guard fsync(descriptor) == 0 else {
            throw POSIXFailure(code: errno)
        }
        guard close(descriptor) == 0 else {
            throw POSIXFailure(code: errno)
        }
        descriptor = -1

        try beforeAtomicReplace()
        if let expectedDestinationBytes {
            let currentDestinationBytes = FileManager.default.fileExists(atPath: destinationURL.path)
                ? try Data(contentsOf: destinationURL)
                : nil
            guard currentDestinationBytes == Optional(expectedDestinationBytes) else {
                throw DestinationChangedSinceRead()
            }
        }
        guard rename(temporaryURL.path, destinationURL.path) == 0 else {
            throw POSIXFailure(code: errno)
        }

        let directoryDescriptor = open(directoryURL.path, O_RDONLY)
        guard directoryDescriptor >= 0 else {
            throw POSIXFailure(code: errno)
        }
        defer { close(directoryDescriptor) }
        guard fsync(directoryDescriptor) == 0 else {
            throw POSIXFailure(code: errno)
        }
    }
}

private struct DestinationChangedSinceRead: Error {}

private struct POSIXFailure: Error {
    let code: Int32
}
