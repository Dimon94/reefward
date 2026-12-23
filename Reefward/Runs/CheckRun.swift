import Foundation

// L3 COORD: Reefward/Runs/CheckRun.swift
// POS: Runs 模块（ADR-0009 §5）。owns 全量 Check Run，以及 Update Run 的 fetch 重查、
//      精确 SHA 计划、确认取消、漂移比对、ff-only、post-verify、九类失败与 terminal 审计调用。
// TEST: repo://ReefwardTests/CheckRunTests.swift（Check Run + 零网络 scratch Update Run 成功/失败路径）。

struct CheckRunTarget: Sendable {
    let sourceKey: SkillSourceKey
    let facts: CheckoutGitFacts

    func matches(_ other: CheckRunTarget) -> Bool {
        guard sourceKey == other.sourceKey, facts.checkoutPath == other.facts.checkoutPath else {
            return false
        }
        let identity = CheckoutEligibility.identityDigest(facts: facts, sourceKey: sourceKey)
        let otherIdentity = CheckoutEligibility.identityDigest(facts: other.facts, sourceKey: other.sourceKey)
        if identity != nil || otherIdentity != nil { return identity == otherIdentity }
        return facts.gitCommonDirectory == other.facts.gitCommonDirectory &&
            facts.head?.branchName == other.facts.head?.branchName &&
            facts.upstream?.ref == other.facts.upstream?.ref
    }
}

struct CheckRunProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
}

enum CheckRunFailure: String, Equatable, Sendable {
    case fetchFailed = "fetch-failed"
    case observationWriteFailed = "observation-write-failed"

    var message: String {
        switch self {
        case .fetchFailed: return "检查失败。请检查网络与远端权限后重新检查。"
        case .observationWriteFailed: return "观察保存失败。请检查磁盘空间与目录权限后重新检查。"
        }
    }
}

enum CheckRunItemOutcome: Equatable, Sendable {
    case success
    case notApplicable(CheckoutGitState)
    case failed(CheckRunFailure)
    case discarded
}

struct CheckRunItemResult: Equatable, Sendable {
    let checkoutPath: String
    let outcome: CheckRunItemOutcome
    let facts: CheckoutGitFacts?
    let observation: CheckoutObservation?

    init(
        checkoutPath: String,
        outcome: CheckRunItemOutcome,
        facts: CheckoutGitFacts? = nil,
        observation: CheckoutObservation? = nil
    ) {
        self.checkoutPath = checkoutPath
        self.outcome = outcome
        self.facts = facts
        self.observation = observation
    }
}

enum CheckRunOutcome: String, Equatable, Sendable {
    case complete
    case partial
    case failed

    var displayName: String {
        switch self {
        case .complete: return "全部完成"
        case .partial: return "部分完成"
        case .failed: return "失败"
        }
    }
}

struct CheckRunSummary: Equatable, Sendable {
    let outcome: CheckRunOutcome
    let succeeded: Int
    let failed: Int
    let skipped: Int
}

enum CheckRunEvent: Equatable, Sendable {
    case started(CheckRunProgress)
    case item(CheckRunItemResult, CheckRunProgress)
    case finished(CheckRunSummary)
}

final class CheckRunner: Sendable {
    static let defaultMaxConcurrentFetches = 4

    private let gitInspector: any GitInspecting
    private let gitExecutor: any GitExecuting
    private let registry: AppRegistry
    private let audit: AuditEvidence
    private let maxConcurrentFetches: Int

    init(
        gitInspector: any GitInspecting,
        gitExecutor: any GitExecuting,
        registry: AppRegistry,
        audit: AuditEvidence,
        maxConcurrentFetches: Int = CheckRunner.defaultMaxConcurrentFetches
    ) {
        self.gitInspector = gitInspector
        self.gitExecutor = gitExecutor
        self.registry = registry
        self.audit = audit
        self.maxConcurrentFetches = max(1, maxConcurrentFetches)
    }

    static func notApplicableState(for target: CheckRunTarget) -> CheckoutGitState? {
        let state = CheckoutEligibility.evaluate(facts: target.facts, sourceKey: target.sourceKey)
        return skipStates.contains(state) ? state : nil
    }

    // L6 CHAIN: 冻结 scope → 先发布不适用项 → 顺序 fetch → 重读身份 → durable 落槽 → 逐项发布
    //           → 汇总 → best-effort terminal 审计 → finished。审计失败不改变 summary。
    func startCheck(scope: [CheckRunTarget]) -> AsyncStream<CheckRunEvent> {
        AsyncStream { continuation in
            Task {
                let skipped = scope.compactMap { target -> (CheckRunTarget, CheckoutGitState)? in
                    Self.notApplicableState(for: target).map { (target, $0) }
                }
                let targets = scope.filter { target in
                    Self.notApplicableState(for: target) == nil
                }
                var progress = CheckRunProgress(completed: 0, total: targets.count)
                continuation.yield(.started(progress))
                for (target, state) in skipped {
                    continuation.yield(.item(
                        CheckRunItemResult(checkoutPath: target.facts.checkoutPath, outcome: .notApplicable(state)),
                        progress
                    ))
                }

                let buckets = Self.partitionByRepository(targets)
                let concurrencyLimit = min(maxConcurrentFetches, buckets.count)
                var succeeded = 0
                var failed = 0
                await withTaskGroup(of: (Int, Int, CheckRunItemResult).self) { group in
                    var nextBucketIndex = 0
                    while nextBucketIndex < concurrencyLimit {
                        let bucketIndex = nextBucketIndex
                        nextBucketIndex += 1
                        let target = buckets[bucketIndex][0]
                        group.addTask {
                            let result = await self.check(target)
                            return (bucketIndex, 0, result)
                        }
                    }

                    for await (bucketIndex, itemIndex, result) in group {
                        if result.outcome == .success { succeeded += 1 } else { failed += 1 }
                        progress = CheckRunProgress(completed: progress.completed + 1, total: progress.total)
                        continuation.yield(.item(result, progress))

                        let nextItemIndex = itemIndex + 1
                        if nextItemIndex < buckets[bucketIndex].count {
                            let nextTarget = buckets[bucketIndex][nextItemIndex]
                            group.addTask {
                                let nextResult = await self.check(nextTarget)
                                return (bucketIndex, nextItemIndex, nextResult)
                            }
                        } else if nextBucketIndex < buckets.count {
                            let nextBucket = nextBucketIndex
                            nextBucketIndex += 1
                            let nextTarget = buckets[nextBucket][0]
                            group.addTask {
                                let nextResult = await self.check(nextTarget)
                                return (nextBucket, 0, nextResult)
                            }
                        }
                    }
                }

                let outcome: CheckRunOutcome = failed == 0 ? .complete : (succeeded == 0 ? .failed : .partial)
                let summary = CheckRunSummary(
                    outcome: outcome,
                    succeeded: succeeded,
                    failed: failed,
                    skipped: skipped.count
                )
                await audit.recordCheckRun(
                    outcome: outcome.auditOutcome,
                    checkableCount: targets.count,
                    succeededCount: succeeded,
                    failedCount: failed,
                    skippedCount: skipped.count
                )
                continuation.yield(.finished(summary))
                continuation.finish()
            }
        }
    }

    private static func partitionByRepository(_ targets: [CheckRunTarget]) -> [[CheckRunTarget]] {
        var bucketIndices: [String: Int] = [:]
        var buckets: [[CheckRunTarget]] = []
        for target in targets {
            let key = target.facts.gitCommonDirectory ?? target.facts.checkoutPath
            if let index = bucketIndices[key] {
                buckets[index].append(target)
            } else {
                bucketIndices[key] = buckets.count
                buckets.append([target])
            }
        }
        return buckets
    }

    private func check(_ target: CheckRunTarget) async -> CheckRunItemResult {
        let checkoutPath = target.facts.checkoutPath
        guard let identity = CheckoutEligibility.identityDigest(
            facts: target.facts,
            sourceKey: target.sourceKey
        ), let upstream = target.facts.upstream else {
            return CheckRunItemResult(checkoutPath: checkoutPath, outcome: .discarded)
        }
        do {
            try await gitExecutor.fetch(
                remote: upstream.remoteName,
                upstreamRef: upstream.ref,
                at: checkoutPath
            )
        } catch {
            let currentFacts = await gitInspector.inspectCheckout(
                at: checkoutPath,
                scope: .localOnly
            )
            guard CheckoutEligibility.identityDigest(
                facts: currentFacts,
                sourceKey: target.sourceKey
            ) == identity else {
                return CheckRunItemResult(
                    checkoutPath: checkoutPath,
                    outcome: .discarded,
                    facts: currentFacts
                )
            }
            let observation = CheckoutObservation(
                result: .failure,
                completedAt: Date(),
                remoteTipSHA: nil,
                identityDigest: identity
            )
            do {
                try await registry.recordCheckoutObservation(observation)
            } catch {
                return CheckRunItemResult(
                    checkoutPath: checkoutPath,
                    outcome: .failed(.observationWriteFailed),
                    facts: currentFacts
                )
            }
            return CheckRunItemResult(
                checkoutPath: checkoutPath,
                outcome: .failed(.fetchFailed),
                facts: currentFacts,
                observation: observation
            )
        }

        let facts = await gitInspector.inspectCheckout(
            at: checkoutPath,
            scope: .afterSuccessfulCheck
        )
        guard CheckoutEligibility.identityDigest(facts: facts, sourceKey: target.sourceKey) == identity,
              let remoteTipSHA = facts.upstream?.sha else {
            return CheckRunItemResult(
                checkoutPath: checkoutPath,
                outcome: .discarded,
                facts: facts.withRelativePosition(.unknown)
            )
        }
        let observation = CheckoutObservation(
            result: .success,
            completedAt: Date(),
            remoteTipSHA: remoteTipSHA,
            identityDigest: identity
        )
        do {
            try await registry.recordCheckoutObservation(observation)
            return CheckRunItemResult(
                checkoutPath: checkoutPath,
                outcome: .success,
                facts: facts,
                observation: observation
            )
        } catch {
            return CheckRunItemResult(
                checkoutPath: checkoutPath,
                outcome: .failed(.observationWriteFailed),
                facts: facts.withRelativePosition(.unknown)
            )
        }
    }

    private static let skipStates: Set<CheckoutGitState> = [
        .noRemote, .detached, .noUpstream, .upstreamMismatch, .siblingConflict,
    ]
}

struct UpdateAffectedSkill: Equatable, Sendable {
    let identity: SkillIdentity
    let displayName: String
}

struct UpdateRunRequest: Sendable {
    let skillIdentity: SkillIdentity
    let target: CheckRunTarget
    let affectedSkills: [UpdateAffectedSkill]
}

struct UpdateCommitSummary: Equatable, Hashable, Sendable, Identifiable {
    let shortHash: String
    let subject: String
    let authorDate: String

    var id: String { "\(shortHash)-\(authorDate)-\(subject)" }
}

struct UpdateChangedFileSummary: Equatable, Hashable, Sendable, Identifiable {
    let path: String
    let insertions: Int?
    let deletions: Int?
    let status: String

    var id: String { path }

    var isSkillDocument: Bool {
        (path as NSString).lastPathComponent == "SKILL.md"
    }
}

struct UpdateChangeSummary: Equatable, Sendable {
    static let maxCommits = 20

    let commits: [UpdateCommitSummary]
    let isTruncated: Bool
    let changedFiles: [UpdateChangedFileSummary]
    let compareURL: URL?

    var hasSkillDocumentChanges: Bool {
        changedFiles.contains(where: \.isSkillDocument)
    }

    var totalInsertions: Int {
        changedFiles.compactMap(\.insertions).reduce(0, +)
    }

    var totalDeletions: Int {
        changedFiles.compactMap(\.deletions).reduce(0, +)
    }

    static func gitHubCompareURL(remoteURL: String?, currentHeadSHA: String, targetSHA: String) -> URL? {
        guard let remoteURL,
              GitClient.isValidFullSHA(currentHeadSHA),
              GitClient.isValidFullSHA(targetSHA) else {
            return nil
        }
        let trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URLComponents(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              parsed.host?.lowercased() == "github.com",
              parsed.port == nil,
              parsed.user == nil,
              parsed.password == nil,
              parsed.query == nil,
              parsed.fragment == nil else {
            return nil
        }
        let segments = parsed.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count == 2 else { return nil }
        let owner = segments[0]
        var repo = segments[1]
        if repo.lowercased().hasSuffix(".git") {
            repo.removeLast(4)
        }
        guard !owner.isEmpty, !repo.isEmpty,
              owner != ".", owner != "..",
              repo != ".", repo != ".." else {
            return nil
        }
        var compare = URLComponents()
        compare.scheme = "https"
        compare.host = "github.com"
        compare.path = "/\(owner)/\(repo)/compare/\(currentHeadSHA)...\(targetSHA)"
        return compare.url
    }
}

struct UpdatePlan: Equatable, Sendable {
    let runID: String
    let skillIdentity: SkillIdentity
    let checkoutCanonicalPath: String
    let branchName: String
    let upstreamRefName: String
    let currentHeadSHA: String
    let targetSHA: String
    let behindCount: Int
    var affectedSkills: [UpdateAffectedSkill]
    let changeSummary: UpdateChangeSummary?
    fileprivate let sourceKey: SkillSourceKey
    fileprivate let identityDigest: CheckoutIdentityDigest
    fileprivate let upstreamRemote: String

    fileprivate var auditTarget: UpdateAuditTarget {
        UpdateAuditTarget(
            skillIdentity: updateAuditIdentity(skillIdentity),
            checkoutCanonicalPath: checkoutCanonicalPath,
            branchName: branchName,
            upstreamRefName: upstreamRefName
        )
    }

    fileprivate var auditPlan: UpdateAuditPlan {
        UpdateAuditPlan(
            skillIdentity: updateAuditIdentity(skillIdentity),
            checkoutCanonicalPath: checkoutCanonicalPath,
            branchName: branchName,
            upstreamRefName: upstreamRefName,
            currentHeadSHA: currentHeadSHA,
            targetSHA: targetSHA,
            behindCount: behindCount,
            affectedSkills: affectedSkills.map { updateAuditIdentity($0.identity) }
        )
    }
}

private func updateAuditIdentity(_ identity: SkillIdentity) -> UpdateAuditPlan.SkillIdentityValue {
    UpdateAuditPlan.SkillIdentityValue(
        skillSourceKey: identity.sourceKey.registryValue,
        repositoryRelativePath: identity.repositoryRelativePath
    )
}

enum UpdatePreparation: Equatable, Sendable {
    case ready(UpdatePlan)
    case upToDate
    case blocked(CheckoutGitState)
}

// L4 OUT: Update Run 的稳定失败分类。UI 与 Audit 只消费 raw reason code，
//         中文名和恢复方向始终从当前 Runs 合同派生，不持久化文案或原始 Git 输出。
// TEST: repo://ReefwardTests/CheckRunTests.swift::testEveryUpdateFailureHasStableCodeChineseNameAndRecoveryDirection。
enum UpdateRunFailureReason: String, CaseIterable, Equatable, Sendable {
    case lockBusy = "lock-busy"
    case identityChanged = "identity-changed"
    case fetchFailure = "fetch-failure"
    case preconditionChanged = "precondition-changed"
    case tipChanged = "tip-changed"
    case fastForwardRejected = "ff-rejected"
    case commandFailure = "command-failure"
    case verificationFailed = "verification-failed"
    case interruptedUnknown = "interrupted-unknown"

    var displayName: String {
        switch self {
        case .lockBusy: return "Git 锁被占用"
        case .identityChanged: return "检出身份已变化"
        case .fetchFailure: return "远端获取失败"
        case .preconditionChanged: return "更新前置条件已变化"
        case .tipChanged: return "远端目标已变化"
        case .fastForwardRejected: return "快速前进被拒绝"
        case .commandFailure: return "Git 命令失败"
        case .verificationFailed: return "更新验证失败"
        case .interruptedUnknown: return "更新结果未知"
        }
    }

    var recoveryDirection: String {
        switch self {
        case .lockBusy:
            return "确认无其他 Git 进程后重新发起更新。"
        case .identityChanged:
            return "重新扫描后重新检查。"
        case .fetchFailure:
            return "在终端验证网络、凭证与远端分支后重新发起更新。"
        case .preconditionChanged:
            return "按当前检出状态的恢复方向处理后重新检查。"
        case .tipChanged:
            return "重新发起更新；Reefward 会重新重查并确认计划。"
        case .fastForwardRejected:
            return "在终端处理分叉后重新检查。"
        case .commandFailure:
            return "在终端核对 Git 失败原因与仓库状态后重新发起更新。"
        case .verificationFailed:
            return "在终端核对该工作树状态后重新扫描。"
        case .interruptedUnknown:
            return "重新扫描，并按当前 Git 事实处理。"
        }
    }
}

struct UpdateRunFailure: Error, Equatable, Sendable {
    let reason: UpdateRunFailureReason
    let blockingState: CheckoutGitState?
    var actualHeadSHA: String? = nil
    var actualTipSHA: String? = nil
    var changedImpact: Bool = false
    var projectionConflicts: [HostProjectionConflict] = []

    init(reason: UpdateRunFailureReason, blockingState: CheckoutGitState? = nil) {
        self.reason = reason
        self.blockingState = blockingState
    }

    var displayName: String { reason.displayName }

    var recoveryDirection: String {
        if changedImpact { return "请保留当前文件，重新扫描并检查更新，核对新的入口影响。" }
        if reason == .preconditionChanged, let blockingState {
            return blockingState.recoveryDirection
        }
        return reason.recoveryDirection
    }
}

struct UpdateExecutionSuccess: Equatable, Sendable {
    let plan: UpdatePlan
    let postVerificationFacts: CheckoutGitFacts
}

enum UpdateRunContractError: Error, Equatable, Sendable {
    case invalidRequest
    case runInProgress

    var recoveryDirection: String {
        switch self {
        case .invalidRequest:
            return "重新扫描并从当前 Skill 状态重新发起更新。"
        case .runInProgress:
            return "等待当前运行完成，或先取消待确认的更新。"
        }
    }
}

final class UpdateRunner: Sendable {
    private let gitInspector: any GitInspecting
    private let gitExecutor: any GitExecuting
    private let audit: AuditEvidence

    init(
        gitInspector: any GitInspecting,
        gitExecutor: any GitExecuting,
        audit: AuditEvidence
    ) {
        self.gitInspector = gitInspector
        self.gitExecutor = gitExecutor
        self.audit = audit
    }

    // L4 IN: request 必须来自当前完整 Scan Result 的 update-available 卡片，且影响 Skill 属于目标检出。
    // OUT: fetch 后按实时事实返回 ready 精确计划、upToDate noop 或一个既有阻断态。
    // FAIL: 输入无效抛合同错误；运行失败归一到九类 UpdateRunFailure 并写 terminal-only failed。
    // TEST: repo://ReefwardTests/CheckRunTests.swift（noop、阻断、scratch ready）。
    // L6 CHAIN: 入口事实校验 → 单 upstream fetch → 全事实重查 → 同一 12 态裁决 →
    //           update-available 冻结精确 SHA 计划；up-to-date/阻断态不产生计划。
    func prepareUpdate(
        request: UpdateRunRequest,
        checkContinuing: @Sendable () async throws -> Void = { try Task.checkCancellation() }
    ) async throws -> UpdatePreparation {
        guard request.skillIdentity.sourceKey == request.target.sourceKey,
              !request.affectedSkills.isEmpty,
              request.affectedSkills.contains(where: { $0.identity == request.skillIdentity }),
              request.affectedSkills.allSatisfy({ $0.identity.sourceKey == request.target.sourceKey }),
              CheckoutEligibility.evaluate(
                  facts: request.target.facts,
                  sourceKey: request.target.sourceKey
              ) == .updateAvailable,
              let entranceIdentity = CheckoutEligibility.identityDigest(
                  facts: request.target.facts,
                  sourceKey: request.target.sourceKey
              ),
              let entranceHead = request.target.facts.head,
              let branchName = entranceHead.branchName,
              let upstream = request.target.facts.upstream else {
            throw UpdateRunContractError.invalidRequest
        }
        let runID = UUID().uuidString
        let auditTarget = UpdateAuditTarget(
            skillIdentity: updateAuditIdentity(request.skillIdentity),
            checkoutCanonicalPath: request.target.facts.checkoutPath,
            branchName: branchName,
            upstreamRefName: upstream.ref
        )

        do {
            try await gitExecutor.fetch(
                remote: upstream.remoteName,
                upstreamRef: upstream.ref,
                at: request.target.facts.checkoutPath
            )
        } catch is CancellationError {
            let failure = UpdateRunFailure(reason: .interruptedUnknown)
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw failure
        } catch let error as GitCommandError {
            let failure = UpdateRunFailure(
                reason: error.indicatesLockBusy ? .lockBusy : .fetchFailure
            )
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw failure
        } catch {
            let failure = UpdateRunFailure(reason: .fetchFailure)
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw failure
        }
        try await checkContinuing()
        let facts = await gitInspector.inspectCheckout(
            at: request.target.facts.checkoutPath,
            scope: .afterSuccessfulCheck
        )
        do {
            try await checkContinuing()
        } catch {
            let failure = UpdateRunFailure(reason: .interruptedUnknown)
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw error
        }
        guard CheckoutEligibility.identityDigest(
            facts: facts,
            sourceKey: request.target.sourceKey
        ) == entranceIdentity, facts.upstream?.remoteName == upstream.remoteName,
              SkillSourceKey(checkoutPath: facts.checkoutPath, facts: facts) == request.target.sourceKey else {
            let failure = UpdateRunFailure(reason: identityMismatchReason(facts))
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw failure
        }

        let state = CheckoutEligibility.evaluate(facts: facts, sourceKey: request.target.sourceKey)
        if state == .upToDate { return .upToDate }
        guard state == .updateAvailable else {
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: UpdateRunFailureReason.preconditionChanged.rawValue
            )
            return .blocked(state)
        }
        guard let head = facts.head,
              let branchName = head.branchName,
              let currentUpstream = facts.upstream,
              let targetSHA = currentUpstream.sha,
              case .behindOnly(let behindCount) = facts.relativePosition else {
            let failure = UpdateRunFailure(reason: .commandFailure)
            await audit.recordUpdateFailed(
                runID: runID,
                target: auditTarget,
                reasonCode: failure.reason.rawValue
            )
            throw failure
        }

        let changeSummary: UpdateChangeSummary?
        do {
            let inspected = try await gitInspector.inspectChanges(
                at: facts.checkoutPath,
                currentHeadSHA: head.sha,
                targetSHA: targetSHA,
                maxCommits: UpdateChangeSummary.maxCommits
            )
            let commits = inspected.commits.prefix(UpdateChangeSummary.maxCommits).map {
                UpdateCommitSummary(shortHash: $0.shortHash, subject: $0.subject, authorDate: $0.authorDate)
            }
            let changedFiles = inspected.changedFiles.map {
                UpdateChangedFileSummary(
                    path: $0.path,
                    insertions: $0.insertions,
                    deletions: $0.deletions,
                    status: $0.status
                )
            }
            changeSummary = UpdateChangeSummary(
                commits: commits,
                isTruncated: behindCount > UpdateChangeSummary.maxCommits,
                changedFiles: changedFiles,
                compareURL: UpdateChangeSummary.gitHubCompareURL(
                    remoteURL: currentUpstream.remoteURL,
                    currentHeadSHA: head.sha,
                    targetSHA: targetSHA
                )
            )
        } catch {
            changeSummary = nil
        }

        return .ready(UpdatePlan(
            runID: runID,
            skillIdentity: request.skillIdentity,
            checkoutCanonicalPath: facts.checkoutPath,
            branchName: branchName,
            upstreamRefName: currentUpstream.ref,
            currentHeadSHA: head.sha,
            targetSHA: targetSHA,
            behindCount: behindCount,
            affectedSkills: request.affectedSkills,
            changeSummary: changeSummary,
            sourceKey: request.target.sourceKey,
            identityDigest: entranceIdentity,
            upstreamRemote: currentUpstream.remoteName
        ))
    }

    // L4 IN: plan 是 prepareUpdate 返回、但用户在确认页显式取消的冻结值。
    // OUT: 只写 terminal-only cancelled 审计；不写 start，不执行 Git，不保留 run 态。
    func cancelPrepared(_ plan: UpdatePlan) async {
        await audit.recordUpdateCancelled(runID: plan.runID, plan: plan.auditPlan)
    }

    // L4 IN: plan 是 prepareUpdate 返回且由用户明确确认的冻结值。
    // OUT: 仅在精确 SHA ff 与 post-verify 成功后返回事实，并写同 run ID 的 started/success terminal 审计。
    // FAIL: 漂移、命令与验证失败归一到九类 UpdateRunFailure；失败零重试零回滚。
    // TEST: repo://ReefwardTests/CheckRunTests.swift（HEAD 漂移 fail closed、scratch 成功与审计）。
    func executeConfirmed(
        _ plan: UpdatePlan,
        checkContinuing: @Sendable () async throws -> Void,
        recheckImpact: @Sendable (CheckoutGitFacts) async throws -> Void
    ) async throws -> UpdateExecutionSuccess {
        try await checkContinuing()
        await audit.recordUpdateStarted(runID: plan.runID, plan: plan.auditPlan)
        do {
            try await checkContinuing()
            let beforeFetch = await gitInspector.inspectCheckout(at: plan.checkoutCanonicalPath, scope: .afterSuccessfulCheck)
            try await checkContinuing()
            let upstream = try executionUpstream(beforeFetch, plan: plan, fetched: false)
            do {
                try await gitExecutor.fetch(remote: upstream.remoteName, upstreamRef: upstream.ref, at: plan.checkoutCanonicalPath)
            } catch {
                try await checkContinuing()
                if error is CancellationError { throw error }
                let reason: UpdateRunFailureReason = (error as? GitCommandError)?.indicatesLockBusy == true ? .lockBusy : .fetchFailure
                throw UpdateRunFailure(reason: reason)
            }
            try await checkContinuing()
            let refreshed = await gitInspector.inspectCheckout(at: plan.checkoutCanonicalPath, scope: .afterSuccessfulCheck)
            try await checkContinuing()
            _ = try executionUpstream(refreshed, plan: plan, fetched: true)
            try await recheckImpact(refreshed)
        } catch let failure as UpdateRunFailure {
            await recordFailure(failure, plan: plan)
            throw failure
        }

        try await checkContinuing()
        do {
            try await gitExecutor.fastForward(to: plan.targetSHA, at: plan.checkoutCanonicalPath)
        } catch {
            try await checkContinuing()
            if error is CancellationError { throw error }
            let failure: UpdateRunFailure
            if (error as? GitCommandError)?.indicatesLockBusy == true {
                failure = UpdateRunFailure(reason: .lockBusy)
            } else {
                let classification = await classificationAfterFastForwardFailure(plan)
                try await checkContinuing()
                failure = UpdateRunFailure(reason: classification.reason, blockingState: classification.blockingState)
            }
            await recordFailure(failure, plan: plan)
            throw failure
        }
        try await checkContinuing()
        let postFacts = await gitInspector.inspectCheckout(
            at: plan.checkoutCanonicalPath,
            scope: .afterSuccessfulCheck
        )
        try await checkContinuing()
        guard postFacts.head?.sha == plan.targetSHA,
              postFacts.upstream?.sha == plan.targetSHA,
              postFacts.upstream?.remoteName == plan.upstreamRemote,
              SkillSourceKey(checkoutPath: postFacts.checkoutPath, facts: postFacts) == plan.sourceKey,
              !postFacts.dirty.isDirty,
              postFacts.dirty.operations.isEmpty,
              CheckoutEligibility.identityDigest(
                  facts: postFacts,
                  sourceKey: plan.sourceKey
              ) == plan.identityDigest,
              CheckoutEligibility.evaluate(facts: postFacts, sourceKey: plan.sourceKey) == .upToDate else {
            var failure = UpdateRunFailure(reason: .verificationFailed)
            failure.actualHeadSHA = postFacts.head?.sha
            await recordFailure(failure, plan: plan)
            throw failure
        }

        await audit.recordUpdateSucceeded(runID: plan.runID, plan: plan.auditPlan)
        return UpdateExecutionSuccess(plan: plan, postVerificationFacts: postFacts)
    }

    private func executionUpstream(_ facts: CheckoutGitFacts, plan: UpdatePlan, fetched: Bool) throws -> GitUpstream {
        guard CheckoutEligibility.identityDigest(facts: facts, sourceKey: plan.sourceKey) == plan.identityDigest,
              SkillSourceKey(checkoutPath: facts.checkoutPath, facts: facts) == plan.sourceKey,
              let upstream = facts.upstream, upstream.remoteName == plan.upstreamRemote else {
            throw UpdateRunFailure(reason: identityMismatchReason(facts))
        }
        let state = CheckoutEligibility.evaluate(facts: facts, sourceKey: plan.sourceKey)
        guard facts.head?.sha == plan.currentHeadSHA else {
            throw UpdateRunFailure(reason: .preconditionChanged, blockingState: state == .diverged ? state : nil)
        }
        if fetched, upstream.sha != plan.targetSHA {
            var failure = UpdateRunFailure(reason: .tipChanged)
            failure.actualTipSHA = upstream.sha
            throw failure
        }
        if state != .updateAvailable && (fetched || state == .dirty || state == .diverged || state == .siblingConflict) {
            throw UpdateRunFailure(reason: .preconditionChanged, blockingState: state)
        }
        return upstream
    }

    private func identityMismatchReason(_ facts: CheckoutGitFacts) -> UpdateRunFailureReason {
        switch facts.inspectionFailure {
        case .none, .notAWorkTree:
            return .identityChanged
        case .launchFailed, .timedOut, .commandFailed:
            return .commandFailure
        }
    }

    private func classificationAfterFastForwardFailure(
        _ plan: UpdatePlan
    ) async -> (reason: UpdateRunFailureReason, blockingState: CheckoutGitState?) {
        let currentFacts = await gitInspector.inspectCheckout(
            at: plan.checkoutCanonicalPath,
            scope: .afterSuccessfulCheck
        )
        if case .notAWorkTree = currentFacts.inspectionFailure {
            return (.identityChanged, nil)
        }
        guard CheckoutEligibility.identityDigest(
            facts: currentFacts,
            sourceKey: plan.sourceKey
        ) == plan.identityDigest else {
            let reason: UpdateRunFailureReason = currentFacts.inspectionFailure == nil
                ? .identityChanged
                : .commandFailure
            return (reason, nil)
        }
        let state = CheckoutEligibility.evaluate(facts: currentFacts, sourceKey: plan.sourceKey)
        switch state {
        case .dirty:
            return (.preconditionChanged, state)
        case .diverged:
            return (.fastForwardRejected, nil)
        default:
            return (.commandFailure, nil)
        }
    }

    private func recordFailure(_ failure: UpdateRunFailure, plan: UpdatePlan) async {
        await audit.recordUpdateFailed(
            runID: plan.runID,
            target: plan.auditTarget,
            plan: plan.auditPlan,
            reasonCode: failure.reason.rawValue
        )
    }
}

private extension CheckRunOutcome {
    var auditOutcome: AuditRecord.Outcome {
        switch self {
        case .complete: return .complete
        case .partial: return .partial
        case .failed: return .failed
        }
    }
}
