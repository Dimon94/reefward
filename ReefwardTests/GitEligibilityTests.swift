import Darwin
import XCTest
@testable import Reefward

final class GitEligibilityTests: XCTestCase {
    private let sourceKey = SkillSourceKey.remoteURL("example.com/team/skills")
    private let fileAllowedProtocols: Set<String> = ["https", "ssh", "file"]
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testCheckoutStatePrecedenceMatchesADR0004() {
        let dirty = GitDirtyFacts(staged: true)
        let cases: [(CheckoutGitFacts, SkillSourceKey, CheckoutGitState)] = [
            (facts(inspectionFailure: .notAWorkTree), .localPath("/repo"), .inspectionFailed),
            (facts(head: .detached(sha: "head")), .localPath("/repo"), .noRemote),
            (facts(head: .detached(sha: "head"), upstream: nil), sourceKey, .detached),
            (facts(upstream: nil), sourceKey, .noUpstream),
            (facts(upstream: GitUpstream(ref: "fork/main", remoteName: "fork", remoteURL: "https://example.com/fork/skills.git")), sourceKey, .upstreamMismatch),
            (facts(relativePosition: .unknown, siblingBranchConflict: true), sourceKey, .siblingConflict),
            (facts(dirty: dirty, relativePosition: .unknown), sourceKey, .checkUnknown),
            (facts(dirty: dirty, relativePosition: .diverged(ahead: 1, behind: 1)), sourceKey, .dirty),
            (facts(relativePosition: .diverged(ahead: 1, behind: 1)), sourceKey, .diverged),
            (facts(relativePosition: .aheadOnly(1)), sourceKey, .aheadOnly),
            (facts(relativePosition: .behindOnly(1)), sourceKey, .updateAvailable),
            (facts(relativePosition: .upToDate), sourceKey, .upToDate),
        ]

        XCTAssertEqual(cases.map { CheckoutEligibility.evaluate(facts: $0.0, sourceKey: $0.1) }, cases.map { $0.2 })
    }

    func testObservationFreshnessComparesEveryIdentityFieldAndRemoteTrackingTip() throws {
        let currentFacts = facts(upstream: GitUpstream(
            ref: "origin/main",
            remoteName: "origin",
            remoteURL: "https://example.com/team/skills.git",
            sha: "observed-tip"
        ))
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(
            facts: currentFacts,
            sourceKey: sourceKey
        ))
        let completedAt = Date(timeIntervalSince1970: 1_700_000_000)
        func observation(
            result: CheckoutObservation.Result = .success,
            tip: String? = "observed-tip",
            digest: CheckoutIdentityDigest
        ) -> CheckoutObservation {
            CheckoutObservation(
                result: result,
                completedAt: completedAt,
                remoteTipSHA: tip,
                identityDigest: digest
            )
        }
        let cases: [(String, CheckoutObservation, Bool)] = [
            ("全部一致", observation(digest: digest), true),
            ("失败观察", observation(result: .failure, tip: nil, digest: digest), false),
            ("检出路径", observation(digest: replacing(digest, checkoutPath: "/other")), false),
            ("Git common dir", observation(digest: replacing(digest, gitCommonDirectory: "/other/.git")), false),
            ("规范化 remote", observation(digest: replacing(digest, normalizedRemoteURL: "example.com/other/skills")), false),
            ("branch", observation(digest: replacing(digest, branchName: "other")), false),
            ("upstream ref", observation(digest: replacing(digest, upstreamRefName: "origin/other")), false),
            ("remote-tracking tip", observation(tip: "old-tip", digest: digest), false),
        ]

        for (name, observation, expected) in cases {
            XCTAssertEqual(
                CheckoutEligibility.observationIsFresh(
                    observation,
                    facts: currentFacts,
                    sourceKey: sourceKey
                ),
                expected,
                name
            )
        }

        let changedHeadAndDirty = facts(
            head: .branch(name: "main", sha: "new-head"),
            upstream: currentFacts.upstream,
            dirty: GitDirtyFacts(staged: true)
        )
        XCTAssertTrue(CheckoutEligibility.observationIsFresh(
            observation(digest: digest),
            facts: changedHeadAndDirty,
            sourceKey: sourceKey
        ), "HEAD 与 dirty 是实时裁决事实，不使观察失效")
        XCTAssertFalse(CheckoutEligibility.observationIsFresh(
            observation(digest: digest),
            facts: currentFacts,
            sourceKey: .remoteURL("example.com/other/skills")
        ))
    }

    func testEveryCheckoutStateHasStableCodeChineseNameAndRecovery() {
        XCTAssertEqual(
            CheckoutGitState.allCases.map(\.rawValue),
            [
                "inspection-failed", "no-remote", "detached", "no-upstream",
                "upstream-mismatch", "sibling-conflict", "check-unknown", "dirty",
                "diverged", "ahead-only", "update-available", "up-to-date",
            ]
        )
        for state in CheckoutGitState.allCases {
            XCTAssertFalse(state.displayName.isEmpty)
            XCTAssertFalse(state.recoveryDirection.isEmpty)
        }
    }

    func testRealGitScratchRepositoriesReachAllTwelveStates() async throws {
        enableFileSchemeForTesting()
        let client = GitClient(allowedProtocols: fileAllowedProtocols)

        let invalid = await client.inspectCheckout(
            at: scratch.appendingPathComponent("missing").path,
            scope: .localOnly
        )
        XCTAssertEqual(CheckoutEligibility.evaluate(facts: invalid, sourceKey: .localPath(invalid.checkoutPath)), .inspectionFailed)

        let local = try makeRepository(named: "local", withRemote: false)
        let localFacts = await client.inspectCheckout(at: local.repo.path, scope: .localOnly)
        XCTAssertEqual(CheckoutEligibility.evaluate(facts: localFacts, sourceKey: .localPath(local.repo.path)), .noRemote)

        let detached = try makeRepository(named: "detached")
        try git(["checkout", "--detach"], at: detached.repo)
        let detachedState = try await state(of: detached, client: client)
        XCTAssertEqual(detachedState, .detached)

        let noUpstream = try makeRepository(named: "no-upstream")
        try git(["branch", "--unset-upstream"], at: noUpstream.repo)
        let noUpstreamState = try await state(of: noUpstream, client: client)
        XCTAssertEqual(noUpstreamState, .noUpstream)

        let mismatch = try makeRepository(named: "mismatch")
        let mismatchFacts = await client.inspectCheckout(at: mismatch.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(
            CheckoutEligibility.evaluate(facts: mismatchFacts, sourceKey: .remoteURL("example.com/other/source")),
            .upstreamMismatch
        )

        let sibling = try makeRepository(named: "sibling")
        let siblingPath = scratch.appendingPathComponent("sibling-linked")
        try git(["worktree", "add", "-f", siblingPath.path, "main"], at: sibling.repo)
        let siblingState = try await state(of: sibling, client: client)
        XCTAssertEqual(siblingState, .siblingConflict)

        let unknown = try makeRepository(named: "unknown")
        let unknownFacts = await client.inspectCheckout(at: unknown.repo.path, scope: .localOnly)
        XCTAssertEqual(CheckoutEligibility.evaluate(facts: unknownFacts, sourceKey: try sourceKey(of: unknown)), .checkUnknown)

        let dirty = try makeRepository(named: "dirty")
        try write("changed", to: dirty.repo.appendingPathComponent("tracked.txt"))
        let dirtyState = try await state(of: dirty, client: client)
        XCTAssertEqual(dirtyState, .dirty)

        let diverged = try makeRepository(named: "diverged")
        try commitChange("local", in: diverged.repo)
        try advanceRemote(diverged)
        try git(["fetch", "origin"], at: diverged.repo)
        let divergedState = try await state(of: diverged, client: client)
        XCTAssertEqual(divergedState, .diverged)

        let ahead = try makeRepository(named: "ahead")
        try commitChange("local", in: ahead.repo)
        let aheadState = try await state(of: ahead, client: client)
        XCTAssertEqual(aheadState, .aheadOnly)

        let behind = try makeRepository(named: "behind")
        try advanceRemote(behind)
        try git(["fetch", "origin"], at: behind.repo)
        let behindState = try await state(of: behind, client: client)
        XCTAssertEqual(behindState, .updateAvailable)

        let current = try makeRepository(named: "current")
        let currentState = try await state(of: current, client: client)
        XCTAssertEqual(currentState, .upToDate)
    }

    func testStrictDirtyCoversEveryRequiredKindAndIgnoresIgnoredFiles() async throws {
        let client = GitClient()

        let staged = try makeRepository(named: "dirty-staged")
        try write("staged", to: staged.repo.appendingPathComponent("tracked.txt"))
        try git(["add", "tracked.txt"], at: staged.repo)
        let stagedFacts = await client.inspectCheckout(at: staged.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(stagedFacts.dirty.staged)

        let unstaged = try makeRepository(named: "dirty-unstaged")
        try write("unstaged", to: unstaged.repo.appendingPathComponent("tracked.txt"))
        let unstagedFacts = await client.inspectCheckout(at: unstaged.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(unstagedFacts.dirty.unstaged)

        let untracked = try makeRepository(named: "dirty-untracked")
        try write("new", to: untracked.repo.appendingPathComponent("new.txt"))
        let untrackedFacts = await client.inspectCheckout(at: untracked.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(untrackedFacts.dirty.untracked)

        let unmerged = try makeRepository(named: "dirty-unmerged")
        try git(["checkout", "-b", "side"], at: unmerged.repo)
        try commitChange("side", in: unmerged.repo)
        try git(["checkout", "main"], at: unmerged.repo)
        try commitChange("main", in: unmerged.repo)
        _ = try git(["merge", "side"], at: unmerged.repo, acceptedExitCodes: [0, 1])
        let unmergedFacts = await client.inspectCheckout(at: unmerged.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(unmergedFacts.dirty.unmerged)

        let parent = try makeRepository(named: "dirty-submodule")
        let child = try makeRepository(named: "submodule-child", withRemote: false)
        try git(["-c", "protocol.file.allow=always", "submodule", "add", child.repo.path, "Modules/child"], at: parent.repo)
        try git(["commit", "-am", "add submodule"], at: parent.repo)
        try write("submodule change", to: parent.repo.appendingPathComponent("Modules/child/tracked.txt"))
        let submoduleFacts = await client.inspectCheckout(at: parent.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(submoduleFacts.dirty.submodule)

        for (name, marker, operation) in [
            ("merge", "MERGE_HEAD", GitOperation.merge),
            ("rebase", "rebase-merge", GitOperation.rebase),
            ("cherry", "CHERRY_PICK_HEAD", GitOperation.cherryPick),
        ] {
            let repository = try makeRepository(named: "dirty-operation-\(name)")
            let markerURL = try gitPath(marker, in: repository.repo)
            if marker == "rebase-merge" {
                try FileManager.default.createDirectory(at: markerURL, withIntermediateDirectories: true)
            } else {
                try write("marker", to: markerURL)
            }
            let facts = await client.inspectCheckout(at: repository.repo.path, scope: .afterSuccessfulCheck)
            XCTAssertTrue(facts.dirty.operations.contains(operation), "必须检测 \(name) 进行中")
        }

        let ignored = try makeRepository(named: "dirty-ignored")
        try write("ignored", to: ignored.repo.appendingPathComponent("ignored.tmp"))
        let ignoredFacts = await client.inspectCheckout(at: ignored.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertFalse(ignoredFacts.dirty.isDirty)
    }

    func testInteractiveTransportFailsWithinSecondsWithoutReadingTerminal() async throws {
        let repository = try makeRepository(named: "noninteractive", withRemote: false)
        let bin = scratch.appendingPathComponent("bin")
        let ssh = bin.appendingPathComponent("ssh")
        let evidence = scratch.appendingPathComponent("ssh-environment.txt")
        try write(
            """
            #!/bin/sh
            printf '%s\n%s\n%s\n%s\n' "$GIT_TERMINAL_PROMPT" "$GIT_ASKPASS" "$SSH_ASKPASS" "$*" > "$REEFWARD_GIT_ENV_EVIDENCE"
            if read answer; then exit 78; fi
            parent=$PPID
            while kill -0 "$parent" 2>/dev/null; do sleep 0.05; done
            exit 77
            """,
            to: ssh
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let originalPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", "\(bin.path):\(originalPath)", 1)
        setenv("REEFWARD_GIT_ENV_EVIDENCE", evidence.path, 1)
        defer {
            setenv("PATH", originalPath, 1)
            unsetenv("REEFWARD_GIT_ENV_EVIDENCE")
        }
        try git(["remote", "add", "origin", "ssh://example.invalid/team/skills.git"], at: repository.repo)
        let client = GitClient(timeoutSeconds: 1)
        let started = ContinuousClock.now

        do {
            try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
            XCTFail("需要终端输入的 transport 必须失败")
        } catch let error as GitCommandError {
            XCTAssertEqual(error, .timedOut(seconds: 1))
            XCTAssertLessThan(started.duration(to: .now), .seconds(3))
        } catch {
            XCTFail("错误类型应为 GitCommandError.timedOut：\(error)")
        }

        let lines = try String(contentsOf: evidence, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.prefix(3), ["0", "/usr/bin/false", "/usr/bin/false"])
        let sshArguments = try XCTUnwrap(lines.last)
        XCTAssertTrue(sshArguments.contains("BatchMode=yes"))
        XCTAssertTrue(sshArguments.contains("ConnectTimeout=2"))
        XCTAssertTrue(sshArguments.contains("StrictHostKeyChecking=yes"))
    }

    func testTerminateInFlightStopsGitProcessBeforeItsTimeout() async throws {
        let repository = try makeRepository(named: "terminate-in-flight", withRemote: false)
        let bin = scratch.appendingPathComponent("terminate-bin")
        let ssh = bin.appendingPathComponent("ssh")
        let evidence = scratch.appendingPathComponent("terminate-started")
        try write(
            """
            #!/bin/sh
            touch "$REEFWARD_TERMINATE_EVIDENCE"
            parent=$PPID
            while kill -0 "$parent" 2>/dev/null; do sleep 0.05; done
            exit 77
            """,
            to: ssh
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let originalPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", "\(bin.path):\(originalPath)", 1)
        setenv("REEFWARD_TERMINATE_EVIDENCE", evidence.path, 1)
        defer {
            setenv("PATH", originalPath, 1)
            unsetenv("REEFWARD_TERMINATE_EVIDENCE")
        }
        try git(["remote", "add", "origin", "ssh://example.invalid/team/skills.git"], at: repository.repo)
        let client = GitClient(timeoutSeconds: 30)
        let started = ContinuousClock.now
        let fetch = Task {
            try await client.fetch(
                remote: "origin",
                upstreamRef: "origin/main",
                at: repository.repo.path
            )
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: evidence.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: evidence.path))

        client.terminateInFlight()

        do {
            try await fetch.value
            XCTFail("终止中的 Git 进程必须返回失败")
        } catch is GitCommandError {
            XCTAssertLessThan(started.duration(to: .now), .seconds(3))
        } catch {
            XCTFail("终止应保留 Git typed error，实际为 \(error)")
        }
    }

    func testFetchDisablesRepositoryHooks() async throws {
        let repository = try makeRepository(named: "hooks")
        let evidence = scratch.appendingPathComponent("hook-ran")
        let hook = try gitPath("hooks/reference-transaction", in: repository.repo)
        try write("#!/bin/sh\ntouch '\(evidence.path)'\n", to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try git(["update-ref", "refs/heads/hook-proof", "HEAD"], at: repository.repo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: evidence.path), "测试仓库的 hook 必须可执行")
        try FileManager.default.removeItem(at: evidence)
        try advanceRemote(repository)

        try await GitClient(allowedProtocols: fileAllowedProtocols).fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: evidence.path))
    }

    func testFastForwardAppliesExactFetchedSHAWithoutRunningPostMergeHook() async throws {
        let repository = try makeRepository(named: "fast-forward-hook")
        let evidence = scratch.appendingPathComponent("post-merge-ran")
        let hook = try gitPath("hooks/post-merge", in: repository.repo)
        try write("#!/bin/sh\ntouch '\(evidence.path)'\n", to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try advanceRemote(repository)
        let client = GitClient(allowedProtocols: fileAllowedProtocols)
        try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
        let targetSHA = try git(["rev-parse", "origin/main"], at: repository.repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        try await client.fastForward(to: targetSHA, at: repository.repo.path)

        XCTAssertEqual(
            try git(["rev-parse", "HEAD"], at: repository.repo)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            targetSHA
        )
        XCTAssertEqual(try git(["status", "--porcelain"], at: repository.repo), "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: evidence.path))
    }

    func testFetchTreatsRemoteAsAValueNotAnOption() async throws {
        let repository = try makeRepository(named: "option-like-remote")

        do {
            try await GitClient().fetch(remote: "--all", upstreamRef: "--all/main", at: repository.repo.path)
            XCTFail("类选项 remote 不得扩大为 fetch --all")
        } catch let error as GitCommandError {
            guard case .commandFailed = error else {
                return XCTFail("应按单 remote 失败，实际为 \(error)")
            }
        }
    }

    func testManualFetchInvalidatesObservationUntilAReplacementObservationIsRecorded() async throws {
        enableFileSchemeForTesting()
        let repository = try makeRepository(named: "freshness-fetch")
        let client = GitClient(allowedProtocols: fileAllowedProtocols)
        let key = try sourceKey(of: repository)
        let initialFacts = await client.inspectCheckout(
            at: repository.repo.path,
            scope: .afterSuccessfulCheck
        )
        let initialTip = try XCTUnwrap(initialFacts.upstream?.sha)
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: initialFacts, sourceKey: key))
        let observation = CheckoutObservation(
            result: .success,
            completedAt: Date(timeIntervalSince1970: 1_700_000_000),
            remoteTipSHA: initialTip,
            identityDigest: digest
        )
        XCTAssertTrue(CheckoutEligibility.observationIsFresh(
            observation,
            facts: initialFacts,
            sourceKey: key
        ))

        try advanceRemote(repository)
        try await client.fetch(
            remote: try XCTUnwrap(initialFacts.upstream).remoteName,
            upstreamRef: try XCTUnwrap(initialFacts.upstream).ref,
            at: repository.repo.path
        )
        let movedFacts = await client.inspectCheckout(at: repository.repo.path, scope: .localOnly)

        XCTAssertFalse(CheckoutEligibility.observationIsFresh(
            observation,
            facts: movedFacts,
            sourceKey: key
        ))
        XCTAssertEqual(CheckoutEligibility.evaluate(facts: movedFacts, sourceKey: key), .checkUnknown)

        let checkedFacts = await client.inspectCheckout(
            at: repository.repo.path,
            scope: .afterSuccessfulCheck
        )
        let replacement = CheckoutObservation(
            result: .success,
            completedAt: Date(timeIntervalSince1970: 1_700_000_100),
            remoteTipSHA: try XCTUnwrap(checkedFacts.upstream?.sha),
            identityDigest: try XCTUnwrap(CheckoutEligibility.identityDigest(
                facts: checkedFacts,
                sourceKey: key
            ))
        )
        XCTAssertTrue(CheckoutEligibility.observationIsFresh(
            replacement,
            facts: checkedFacts,
            sourceKey: key
        ))
        XCTAssertEqual(CheckoutEligibility.evaluate(facts: checkedFacts, sourceKey: key), .updateAvailable)
    }

    func testFetchMovesOnlyRemoteTrackingRef() async throws {
        let repository = try makeRepository(named: "fetch-side-effect")
        try git(["checkout", "-b", "other"], at: repository.repo)
        try commitChange("other-initial", in: repository.repo)
        try git(["push", "-u", "origin", "other"], at: repository.repo)
        try git(["checkout", "main"], at: repository.repo)
        try advanceRemote(repository)
        try advanceRemote(repository, branch: "other")
        let branchBefore = try git(["branch", "--show-current"], at: repository.repo)
        let headBefore = try git(["rev-parse", "HEAD"], at: repository.repo)
        let statusBefore = try git(["status", "--porcelain"], at: repository.repo)
        let fileBefore = try Data(contentsOf: repository.repo.appendingPathComponent("tracked.txt"))
        let remoteBefore = try git(["rev-parse", "origin/main"], at: repository.repo)
        let unrelatedRemoteBefore = try git(["rev-parse", "origin/other"], at: repository.repo)

        try await GitClient(allowedProtocols: fileAllowedProtocols).fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)

        XCTAssertEqual(try git(["branch", "--show-current"], at: repository.repo), branchBefore)
        XCTAssertEqual(try git(["rev-parse", "HEAD"], at: repository.repo), headBefore)
        XCTAssertEqual(try git(["status", "--porcelain"], at: repository.repo), statusBefore)
        XCTAssertEqual(try Data(contentsOf: repository.repo.appendingPathComponent("tracked.txt")), fileBefore)
        XCTAssertNotEqual(try git(["rev-parse", "origin/main"], at: repository.repo), remoteBefore)
        XCTAssertEqual(try git(["rev-parse", "origin/other"], at: repository.repo), unrelatedRemoteBefore)
    }

    func testConsolidatedInspectMatchesExpectedFactsAcrossRepositoryStates() async throws {
        let client = GitClient()
        func canonical(_ url: URL) -> String {
            url.standardizedFileURL.resolvingSymlinksInPath().path
        }

        let clean = try makeRepository(named: "consolidated-clean")
        let cleanHead = try git(["rev-parse", "HEAD"], at: clean.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUpstream = try git(["rev-parse", "origin/main"], at: clean.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanChecked = await client.inspectCheckout(at: clean.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(cleanChecked, CheckoutGitFacts(
            checkoutPath: canonical(clean.repo),
            gitCommonDirectory: canonical(clean.repo.appendingPathComponent(".git")),
            head: .branch(name: "main", sha: cleanHead),
            originRemoteURL: clean.remoteURL,
            upstream: GitUpstream(ref: "origin/main", remoteName: "origin", remoteURL: clean.remoteURL, sha: cleanUpstream),
            dirty: .clean,
            relativePosition: .upToDate,
            worktrees: [GitWorktree(path: canonical(clean.repo), branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        ))
        let cleanLocal = await client.inspectCheckout(at: clean.repo.path, scope: .localOnly)
        XCTAssertEqual(cleanLocal, cleanChecked.withRelativePosition(.unknown))

        let dirty = try makeRepository(named: "consolidated-dirty")
        try write("staged", to: dirty.repo.appendingPathComponent("tracked.txt"))
        try git(["add", "tracked.txt"], at: dirty.repo)
        try write("unstaged", to: dirty.repo.appendingPathComponent("tracked.txt"))
        try write("untracked", to: dirty.repo.appendingPathComponent("untracked.txt"))
        let dirtyFacts = await client.inspectCheckout(at: dirty.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(dirtyFacts.dirty, GitDirtyFacts(staged: true, unstaged: true, untracked: true))
        XCTAssertNil(dirtyFacts.inspectionFailure)

        let detached = try makeRepository(named: "consolidated-detached")
        try git(["checkout", "--detach"], at: detached.repo)
        let detachedHead = try git(["rev-parse", "HEAD"], at: detached.repo).trimmingCharacters(in: .whitespacesAndNewlines)
        let detachedFacts = await client.inspectCheckout(at: detached.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(detachedFacts.head, .detached(sha: detachedHead))
        XCTAssertNil(detachedFacts.upstream)
        XCTAssertEqual(detachedFacts.originRemoteURL, detached.remoteURL)
        XCTAssertEqual(detachedFacts.relativePosition, .unknown)

        let mergeRepo = try makeRepository(named: "consolidated-merge")
        try write("marker", to: try gitPath("MERGE_HEAD", in: mergeRepo.repo))
        let mergeFacts = await client.inspectCheckout(at: mergeRepo.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(mergeFacts.dirty.operations, [.merge])

        let rebaseMergeRepo = try makeRepository(named: "consolidated-rebase-merge")
        try FileManager.default.createDirectory(at: try gitPath("rebase-merge", in: rebaseMergeRepo.repo), withIntermediateDirectories: true)
        let rebaseMergeFacts = await client.inspectCheckout(at: rebaseMergeRepo.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(rebaseMergeFacts.dirty.operations, [.rebase])

        let rebaseApplyRepo = try makeRepository(named: "consolidated-rebase-apply")
        try FileManager.default.createDirectory(at: try gitPath("rebase-apply", in: rebaseApplyRepo.repo), withIntermediateDirectories: true)
        let rebaseApplyFacts = await client.inspectCheckout(at: rebaseApplyRepo.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(rebaseApplyFacts.dirty.operations, [.rebase])

        let cherryRepo = try makeRepository(named: "consolidated-cherry")
        try write("marker", to: try gitPath("CHERRY_PICK_HEAD", in: cherryRepo.repo))
        let cherryFacts = await client.inspectCheckout(at: cherryRepo.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertEqual(cherryFacts.dirty.operations, [.cherryPick])

        let sibling = try makeRepository(named: "consolidated-sibling")
        let siblingLinked = scratch.appendingPathComponent("consolidated-sibling-linked")
        try git(["worktree", "add", "-f", siblingLinked.path, "main"], at: sibling.repo)
        let siblingFacts = await client.inspectCheckout(at: sibling.repo.path, scope: .afterSuccessfulCheck)
        XCTAssertTrue(siblingFacts.siblingBranchConflict)
        XCTAssertEqual(Set(siblingFacts.worktrees.map(\.path)), [canonical(sibling.repo), canonical(siblingLinked)])

        let nonWorkTree = scratch.appendingPathComponent("consolidated-non-worktree")
        try FileManager.default.createDirectory(at: nonWorkTree, withIntermediateDirectories: true)
        let nonWorkTreeFacts = await client.inspectCheckout(at: nonWorkTree.path, scope: .localOnly)
        XCTAssertEqual(nonWorkTreeFacts.inspectionFailure, .notAWorkTree)
        XCTAssertEqual(nonWorkTreeFacts.checkoutPath, canonical(nonWorkTree))
    }

    func testRunGitHandlesLargeStdoutWithoutPipeDeadlockAndReapsTimedOutProcess() async throws {
        let repository = try makeRepository(named: "large-stdout", withRemote: false)
        let payload = String(repeating: "x", count: 180_000)
        try write(payload, to: repository.repo.appendingPathComponent("large.txt"))
        try git(["add", "large.txt"], at: repository.repo)
        try git(["commit", "-m", "add large file"], at: repository.repo)

        let started = ContinuousClock.now
        let output = try GitClient.runGit(
            ["show", "HEAD:large.txt"],
            at: repository.repo.path,
            timeoutSeconds: 5
        )
        XCTAssertEqual(output.stdout.utf8.count, 180_000)
        XCTAssertEqual(output.stdout, payload)
        XCTAssertLessThan(started.duration(to: .now), .seconds(3))

        let bin = scratch.appendingPathComponent("timeout-bin")
        let ssh = bin.appendingPathComponent("ssh")
        let pidFile = scratch.appendingPathComponent("git-parent-pid.txt")
        try write(
            """
            #!/bin/sh
            printf '%s\n' "$PPID" > "$REEFWARD_TIMEOUT_PID_FILE"
            parent=$PPID
            while kill -0 "$parent" 2>/dev/null; do sleep 0.05; done
            exit 77
            """,
            to: ssh
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let originalPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", "\(bin.path):\(originalPath)", 1)
        setenv("REEFWARD_TIMEOUT_PID_FILE", pidFile.path, 1)
        defer {
            setenv("PATH", originalPath, 1)
            unsetenv("REEFWARD_TIMEOUT_PID_FILE")
        }
        try git(["remote", "add", "origin", "ssh://example.invalid/team/skills.git"], at: repository.repo)
        let client = GitClient(timeoutSeconds: 0.5)
        let timeoutStart = ContinuousClock.now

        do {
            try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
            XCTFail("超时命令必须抛出 timedOut")
        } catch let error as GitCommandError {
            XCTAssertEqual(error, .timedOut(seconds: 0.5))
            XCTAssertLessThan(timeoutStart.duration(to: .now), .seconds(3))
        }

        let recordedPID = try XCTUnwrap(
            Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
        )
        XCTAssertEqual(kill(recordedPID, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testDefaultClientRejectsFileAndExtRemoteProtocols() async throws {
        let repository = try makeRepository(named: "blocked-protocols")
        try advanceRemote(repository)
        let client = GitClient()

        do {
            try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
            XCTFail("默认 GitClient 必须拒绝 file:// 协议")
        } catch let error as GitCommandError {
            guard case .commandFailed = error else {
                return XCTFail("file:// 拒绝应返回 commandFailed，实际为 \(error)")
            }
        }

        let evidence = scratch.appendingPathComponent("ext-protocol-ran")
        let payload = scratch.appendingPathComponent("ext-payload.sh")
        try write("#!/bin/sh\ntouch '\(evidence.path)'\nexit 0\n", to: payload)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: payload.path)
        try git(["remote", "set-url", "origin", "ext::\(payload.path)"], at: repository.repo)

        do {
            try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
            XCTFail("默认 GitClient 必须拒绝 ext:: 协议")
        } catch let error as GitCommandError {
            guard case .commandFailed = error else {
                return XCTFail("ext:: 拒绝应返回 commandFailed，实际为 \(error)")
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: evidence.path))
    }

    func testInspectFetchAndFastForwardRejectMaliciousLocalConfigWithoutExecuting() async throws {
        let repository = try makeRepository(named: "malicious-local-config")
        try write("* filter=evil\n", to: repository.repo.appendingPathComponent(".gitattributes"))
        try git(["add", ".gitattributes"], at: repository.repo)
        try git(["commit", "-m", "add gitattributes"], at: repository.repo)
        try git(["push", "origin", "main"], at: repository.repo)
        try advanceRemote(repository)
        let client = GitClient(allowedProtocols: fileAllowedProtocols)
        try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
        let targetSHA = try git(["rev-parse", "origin/main"], at: repository.repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let evidence = scratch.appendingPathComponent("local-config-ran")
        let payload = scratch.appendingPathComponent("local-config-payload.sh")
        try write("#!/bin/sh\ntouch '\(evidence.path)'\nexit 0\n", to: payload)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: payload.path)

        let cases: [(String, String)] = [
            ("filter.evil.clean", payload.path),
            ("filter.evil.smudge", payload.path),
            ("filter.evil.process", payload.path),
            ("core.fsmonitor", payload.path),
            ("credential.helper", "!\(payload.path)"),
            ("credential.https://example.invalid.helper", "!\(payload.path)"),
            ("remote.origin.uploadpack", payload.path),
            ("remote.origin.proxy", payload.path),
            ("protocol.ext.allow", "always"),
            ("diff.external", payload.path),
            ("core.sshCommand", payload.path),
        ]

        for (key, value) in cases {
            try git(["config", key, value], at: repository.repo)

            let facts = await client.inspectCheckout(at: repository.repo.path, scope: .localOnly)
            XCTAssertNotNil(facts.inspectionFailure, "inspectCheckout 必须拒绝本地配置项 \(key)")

            do {
                try await client.fetch(remote: "origin", upstreamRef: "origin/main", at: repository.repo.path)
                XCTFail("fetch 必须拒绝本地配置项 \(key)")
            } catch let error as GitCommandError {
                guard case .commandFailed = error else {
                    return XCTFail("fetch 拒绝 \(key) 应返回 commandFailed，实际为 \(error)")
                }
            }

            do {
                try await client.fastForward(to: targetSHA, at: repository.repo.path)
                XCTFail("fastForward 必须拒绝本地配置项 \(key)")
            } catch let error as GitCommandError {
                guard case .commandFailed = error else {
                    return XCTFail("fastForward 拒绝 \(key) 应返回 commandFailed，实际为 \(error)")
                }
            }

            XCTAssertFalse(
                FileManager.default.fileExists(atPath: evidence.path),
                "本地配置项 \(key) 不得执行外部命令"
            )
            try git(["config", "--unset-all", key], at: repository.repo)
        }
    }

    func testConsolidatedConfigParserMatchesPrecedenceEmptyValuesSpecialBranchesAndBlockedKeys() throws {
        let specialBranch = "feat/a.b+c(1)$2"
        let validPayload = [
            "global", "remote.origin.url\nhttps://example.com/global/origin.git",
            "global", "remote.cleared.url\nhttps://example.com/global/cleared.git",
            "global", "core.sshCommand\n/usr/bin/ssh",
            "local", "remote.origin.url\nhttps://example.com/local/origin.git",
            "local", "remote.cleared.url\n   ",
            "local", "branch.\(specialBranch).remote\nup.stream+1",
            "local", "remote.up.stream+1.url\nhttps://example.com/team/special.git",
            "local", "core.fsmonitor\nfalse",
            "local", "core.fsmonitor\n0",
            "local", "core.fsmonitor\nno",
            "local", "core.fsmonitor\n",
            "local", "branch.valueless.remote",
            "worktree", "remote.origin.url\nhttps://example.com/worktree/origin.git",
        ].joined(separator: "\0") + "\0"

        let parsed = try GitClient.parseAndValidateConfig(validPayload)
        XCTAssertEqual(parsed["remote.origin.url"], "https://example.com/worktree/origin.git")
        XCTAssertNil(parsed["remote.cleared.url"])
        XCTAssertEqual(parsed["branch.\(specialBranch).remote"], "up.stream+1")
        XCTAssertEqual(parsed["remote.up.stream+1.url"], "https://example.com/team/special.git")
        XCTAssertNil(parsed["branch.valueless.remote"])

        let blockedEntries: [String] = [
            "core.fsmonitor\n/tmp/evil.sh",
            "core.fsmonitor",
            "core.sshCommand\n/tmp/evil.sh",
            "core.askPass\n/tmp/evil.sh",
            "diff.external\n/tmp/evil.sh",
            "credential.helper\n!/tmp/evil.sh",
            "credential.https://example.invalid.helper\n!/tmp/evil.sh",
            "protocol.allow\nalways",
            "protocol.ext.allow\nalways",
            "filter.evil.clean\n/tmp/evil.sh",
            "filter.evil.smudge\n/tmp/evil.sh",
            "filter.evil.process\n/tmp/evil.sh",
            "remote.origin.uploadpack\n/tmp/evil.sh",
            "remote.origin.receivepack\n/tmp/evil.sh",
            "remote.origin.proxy\nhttp://127.0.0.1:1",
            "diff.evil.textconv\n/tmp/evil.sh",
            "diff.evil.command\n/tmp/evil.sh",
        ]

        for scope in ["local", "worktree"] {
            for entry in blockedEntries {
                let payload = "\(scope)\0\(entry)\0"
                XCTAssertThrowsError(try GitClient.parseAndValidateConfig(payload), "\(scope): \(entry)") { error in
                    guard case GitCommandError.commandFailed(exitCode: -1, _) = error else {
                        return XCTFail("拒绝 \(scope) 配置项应返回 commandFailed(-1)，实际为 \(error)")
                    }
                }
            }
        }
    }

    func testInspectHandlesWorktreeConfigOverrideAndSpecialBranchName() async throws {
        let repository = try makeRepository(named: "special-branch-worktree-config")
        let specialBranch = "feat/a.b+c(1)$2"
        try git(["checkout", "-b", specialBranch], at: repository.repo)
        try git(["push", "-u", "origin", specialBranch], at: repository.repo)
        try git(["config", "extensions.worktreeConfig", "true"], at: repository.repo)
        let overrideURL = "https://example.com/worktree-override/skills.git"
        try git(["config", "--worktree", "remote.origin.url", overrideURL], at: repository.repo)

        let facts = await GitClient().inspectCheckout(at: repository.repo.path, scope: .afterSuccessfulCheck)

        XCTAssertNil(facts.inspectionFailure)
        XCTAssertEqual(facts.head?.branchName, specialBranch)
        XCTAssertEqual(facts.originRemoteURL, overrideURL)
        XCTAssertEqual(facts.upstream?.remoteName, "origin")
        XCTAssertEqual(facts.upstream?.remoteURL, overrideURL)
        XCTAssertEqual(facts.upstream?.ref, "origin/\(specialBranch)")
        XCTAssertNotNil(facts.upstream?.sha)
        XCTAssertEqual(facts.relativePosition, .upToDate)
    }

    private func enableFileSchemeForTesting() {
        let previous = SkillSourceKey.setAllowedSchemesForTesting(
            SkillSourceKey.defaultAllowedSchemes.union(["file"])
        )
        addTeardownBlock {
            _ = SkillSourceKey.setAllowedSchemesForTesting(previous)
        }
    }

    private func replacing(
        _ digest: CheckoutIdentityDigest,
        checkoutPath: String? = nil,
        gitCommonDirectory: String? = nil,
        normalizedRemoteURL: String? = nil,
        branchName: String? = nil,
        upstreamRefName: String? = nil
    ) -> CheckoutIdentityDigest {
        CheckoutIdentityDigest(
            checkoutCanonicalPath: checkoutPath ?? digest.checkoutCanonicalPath,
            gitCommonDirIdentifier: gitCommonDirectory ?? digest.gitCommonDirIdentifier,
            normalizedRemoteURL: normalizedRemoteURL ?? digest.normalizedRemoteURL,
            branchName: branchName ?? digest.branchName,
            upstreamRefName: upstreamRefName ?? digest.upstreamRefName
        )
    }

    private func facts(
        inspectionFailure: GitInspectionFailure? = nil,
        head: GitHead = .branch(name: "main", sha: "head"),
        upstream: GitUpstream? = GitUpstream(
            ref: "origin/main",
            remoteName: "origin",
            remoteURL: "https://example.com/team/skills.git"
        ),
        dirty: GitDirtyFacts = .clean,
        relativePosition: GitRelativePosition = .upToDate,
        siblingBranchConflict: Bool = false
    ) -> CheckoutGitFacts {
        CheckoutGitFacts(
            checkoutPath: "/repo",
            gitCommonDirectory: "/repo/.git",
            head: head,
            originRemoteURL: "https://example.com/team/skills.git",
            upstream: upstream,
            dirty: dirty,
            relativePosition: relativePosition,
            worktrees: [GitWorktree(path: "/repo", branch: "main")],
            siblingBranchConflict: siblingBranchConflict,
            inspectionFailure: inspectionFailure
        )
    }

    private func state(of repository: Repository, client: GitClient) async throws -> CheckoutGitState {
        let facts = await client.inspectCheckout(at: repository.repo.path, scope: .afterSuccessfulCheck)
        return CheckoutEligibility.evaluate(facts: facts, sourceKey: try sourceKey(of: repository))
    }

    private func sourceKey(of repository: Repository) throws -> SkillSourceKey {
        try XCTUnwrap(SkillSourceKey.normalize(remoteURL: repository.remoteURL))
    }

    private struct Repository {
        let repo: URL
        let remoteURL: String
    }

    private func makeRepository(named name: String, withRemote: Bool = true) throws -> Repository {
        let repo = scratch.appendingPathComponent(name)
        let remote = scratch.appendingPathComponent("\(name)-remote.git")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], at: repo)
        try git(["config", "user.name", "Reefward Test"], at: repo)
        try git(["config", "user.email", "reefward@example.invalid"], at: repo)
        try write("ignored.tmp\n", to: repo.appendingPathComponent(".gitignore"))
        try write("initial", to: repo.appendingPathComponent("tracked.txt"))
        try git(["add", ".gitignore", "tracked.txt"], at: repo)
        try git(["commit", "-m", "initial"], at: repo)
        if withRemote {
            try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
            try git(["init", "--bare"], at: remote)
            try git(["remote", "add", "origin", "file://localhost\(remote.path)"], at: repo)
            try git(["push", "-u", "origin", "main"], at: repo)
        }
        return Repository(repo: repo, remoteURL: "file://localhost\(remote.path)")
    }

    private func advanceRemote(_ repository: Repository, branch: String = "main") throws {
        let peer = scratch.appendingPathComponent(UUID().uuidString)
        try git(["clone", "--branch", branch, repository.remoteURL, peer.path], at: scratch)
        try git(["config", "user.name", "Reefward Test"], at: peer)
        try git(["config", "user.email", "reefward@example.invalid"], at: peer)
        try commitChange("remote-\(branch)", in: peer)
        try git(["push", "origin", branch], at: peer)
    }

    private func commitChange(_ value: String, in repo: URL) throws {
        try write(value, to: repo.appendingPathComponent("tracked.txt"))
        try git(["add", "tracked.txt"], at: repo)
        try git(["commit", "-m", value], at: repo)
    }

    private func gitPath(_ name: String, in repo: URL) throws -> URL {
        let output = try git(["rev-parse", "--git-path", name], at: repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return output.hasPrefix("/") ? URL(fileURLWithPath: output) : repo.appendingPathComponent(output)
    }

    @discardableResult
    private func git(
        _ arguments: [String],
        at directory: URL,
        acceptedExitCodes: Set<Int32> = [0]
    ) throws -> String {
        let process = Process()
        let output = Pipe()
        let error = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.currentDirectoryURL = directory
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard acceptedExitCodes.contains(process.terminationStatus) else {
            throw NSError(domain: "GitTest", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: stderr])
        }
        return stdout
    }

    func testInspectChangesValidatesSHAsAndUsesSafeFlags() async {
        let validHead = String(repeating: "a", count: 40)
        let validTarget = String(repeating: "b", count: 40)
        let validSHA256 = String(repeating: "c", count: 64)

        XCTAssertTrue(GitClient.isValidFullSHA(validHead))
        XCTAssertTrue(GitClient.isValidFullSHA(validSHA256))
        XCTAssertFalse(GitClient.isValidFullSHA("abc1234"))
        XCTAssertFalse(GitClient.isValidFullSHA("--exec=evil"))
        XCTAssertFalse(GitClient.isValidFullSHA("origin/main"))
        XCTAssertFalse(GitClient.isValidFullSHA(String(repeating: "z", count: 40)))

        let logArgs = GitClient.changeLogArguments(currentHeadSHA: validHead, targetSHA: validTarget, maxCommits: 20)
        XCTAssertTrue(logArgs.contains("--no-ext-diff"))
        XCTAssertTrue(logArgs.contains("--no-textconv"))
        XCTAssertEqual(logArgs.last, "--")

        let numstatArgs = GitClient.diffNumstatArguments(currentHeadSHA: validHead, targetSHA: validTarget)
        XCTAssertTrue(numstatArgs.contains("--no-ext-diff"))
        XCTAssertTrue(numstatArgs.contains("--no-textconv"))
        XCTAssertEqual(numstatArgs.last, "--")

        let nameStatusArgs = GitClient.diffNameStatusArguments(currentHeadSHA: validHead, targetSHA: validTarget)
        XCTAssertTrue(nameStatusArgs.contains("--no-ext-diff"))
        XCTAssertTrue(nameStatusArgs.contains("--no-textconv"))
        XCTAssertEqual(nameStatusArgs.last, "--")

        let client = GitClient(allowedProtocols: fileAllowedProtocols)
        for (head, target) in [("HEAD", validTarget), (validHead, "--all"), ("short", "sha")] {
            do {
                _ = try await client.inspectChanges(at: scratch.path, currentHeadSHA: head, targetSHA: target)
                XCTFail("Expected invalid SHA to be rejected")
            } catch let error as GitCommandError {
                if case .commandFailed(let exitCode, _) = error {
                    XCTAssertEqual(exitCode, -1)
                } else {
                    XCTFail("Unexpected GitCommandError: \(error)")
                }
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testInspectChangesReadsRealScratchLogAndDiffStatsAndBlocksUnsafeLocalConfig() async throws {
        let repository = try makeRepository(named: "changes-repo", withRemote: false)
        let headSHA = try git(["rev-parse", "HEAD"], at: repository.repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        try write("line1\nline2\n", to: repository.repo.appendingPathComponent("skills/alpha/SKILL.md"))
        try git(["add", "skills/alpha/SKILL.md"], at: repository.repo)
        try git(["commit", "-m", "Add alpha SKILL.md"], at: repository.repo)

        try git(["mv", "tracked.txt", "renamed.txt"], at: repository.repo)
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: repository.repo.appendingPathComponent("asset.bin"))
        try git(["add", "-A"], at: repository.repo)
        try git(["commit", "-m", "Rename tracked file and add binary"], at: repository.repo)

        let targetSHA = try git(["rev-parse", "HEAD"], at: repository.repo)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let client = GitClient(allowedProtocols: fileAllowedProtocols)
        let summary = try await client.inspectChanges(
            at: repository.repo.path,
            currentHeadSHA: headSHA,
            targetSHA: targetSHA,
            maxCommits: 20
        )

        XCTAssertEqual(summary.commits.map(\.subject), [
            "Rename tracked file and add binary",
            "Add alpha SKILL.md",
        ])
        XCTAssertTrue(summary.commits.allSatisfy { !$0.shortHash.isEmpty && !$0.authorDate.isEmpty })

        let skillFile = try XCTUnwrap(summary.changedFiles.first { $0.path == "skills/alpha/SKILL.md" })
        XCTAssertEqual(skillFile.status, "A")
        XCTAssertEqual(skillFile.insertions, 2)
        XCTAssertEqual(skillFile.deletions, 0)

        let renamedFile = try XCTUnwrap(summary.changedFiles.first { $0.path == "renamed.txt" })
        XCTAssertEqual(renamedFile.status, "R")

        let binaryFile = try XCTUnwrap(summary.changedFiles.first { $0.path == "asset.bin" })
        XCTAssertEqual(binaryFile.status, "A")
        XCTAssertNil(binaryFile.insertions)
        XCTAssertNil(binaryFile.deletions)

        try git(["config", "--local", "diff.external", "/usr/bin/false"], at: repository.repo)
        do {
            _ = try await client.inspectChanges(
                at: repository.repo.path,
                currentHeadSHA: headSHA,
                targetSHA: targetSHA,
                maxCommits: 20
            )
            XCTFail("Expected unsafe diff.external local config to be rejected")
        } catch let error as GitCommandError {
            if case .commandFailed(let exitCode, _) = error {
                XCTAssertEqual(exitCode, -1)
            } else {
                XCTFail("Unexpected GitCommandError: \(error)")
            }
        }
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}
