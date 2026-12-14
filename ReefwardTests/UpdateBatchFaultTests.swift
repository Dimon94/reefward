import XCTest
@testable import Reefward

extension UpdateBatchE2ETests {
    func testS6ChangedProjectEntryAndFailedPostVerify() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("a")
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        let target = try fixture.advance(repo, revision: "V2")
        await fixture.check([repo])
        await model.start()
        await fixture.takeover(model, repo: repo, skills: repo.skills)
        let project = fixture.disk.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        await model.addProjectScanRoot(project)
        XCTAssertEqual(model.readModel.projectScanRoots.count, 1)

        let first = try await prepare(model, [repo])
        try fixture.disk.link(repo.local.appendingPathComponent("a"),
                              at: project.appendingPathComponent(".agents/skills/extra-entry"))
        try await model.confirmUpdate(first.id)
        if case .failed(let failure) = model.updateBatchResult?.items.first?.outcome {
            XCTAssertTrue(failure.changedImpact)
        } else {
            XCTFail("确认后新增项目入口应停止更新")
        }
        XCTAssertEqual(try fixture.head(repo), repo.initial)
        let untouched = try Data(contentsOf: fixture.body("a"))
        await model.checkNow()
        let next = try await prepare(model, [repo])
        await git.pause(.afterApply, at: repo.local.path)
        let execution = Task { try await model.confirmUpdate(next.id) }
        await git.waitForPause()
        XCTAssertEqual(try fixture.head(repo), target)
        try fixture.disk.git(["reset", "--hard", repo.initial], at: repo.local)
        await git.resume()
        try await execution.value
        if case .failed(let failure) = model.updateBatchResult?.items.first?.outcome {
            XCTAssertEqual(failure.reason, .verificationFailed)
            XCTAssertEqual(failure.actualHeadSHA, repo.initial)
        } else {
            XCTFail("退出零但 HEAD 改变必须报告复核失败")
        }
        XCTAssertEqual(try Data(contentsOf: fixture.body("a")), untouched)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: fixture.identity(repo, model: model)).isEmpty)
        record("S6 新项目入口阻断快进；成功命令之后的 HEAD \(repo.initial) 不符则保留宿主投影，旧观察锁定。")
    }

    func testS9UnverifiedIndexRowPreservesWholeIndexAndIndependentProjectionSucceeds() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("a", skills: ["good", "missing", "foreign"])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        await model.start()
        await fixture.takeover(model, repo: repo, skills: ["good", "missing"])
        await fixture.takeover(model, repo: repo, skills: ["foreign"], host: .claude)
        let foreignID = fixture.identity(repo, skill: "foreign", model: model)
        let enabledForCodex = await model.setExposureLevel(.indexed, for: foreignID, host: .codex)
        XCTAssertTrue(enabledForCodex)
        try fixture.disk.git(["rm", "-r", "missing"], at: repo.peer)
        let target = try fixture.advance(repo, revision: "V2", skills: ["good", "foreign"])
        await model.checkNow()
        let batch = try await prepare(model, [repo])
        await git.pause(.afterApply, at: repo.local.path)
        let execution = Task { try await model.confirmUpdate(batch.id) }
        await git.waitForPause()
        let index = fixture.disk.index(.codex, "catalog.tsv")
        let orphan = fixture.body("unknown")
        let old = try fixture.disk.text(index) + "unknown\tKeep me\t\(orphan.path)\n"
        try fixture.disk.write(old, at: index)
        let foreign = fixture.disk.projection(.claude, "foreign")
        try FileManager.default.moveItem(at: foreign, to: fixture.disk.directory.appendingPathComponent("preserved-foreign"))
        try fixture.disk.writeSkill("foreign", body: "external", at: foreign.appendingPathComponent("SKILL.md"))
        await git.resume()
        try await execution.value
        XCTAssertEqual(try fixture.head(repo), target)
        XCTAssertEqual(try fixture.disk.text(index), old)
        XCTAssertTrue(try fixture.disk.text(foreign.appendingPathComponent("SKILL.md")).contains("external"))
        XCTAssertTrue(try fixture.disk.text(fixture.body("good")).contains("V2"))
        let problems = try XCTUnwrap(model.updateBatchResult?.projectionConflicts)
        XCTAssertTrue(problems.contains { $0.reason == .indexUnavailable(.unverifiedPreviousRow(orphan.path)) })
        XCTAssertTrue(problems.contains { $0.reason == .unmanagedTargetExists && $0.targetPath == foreign.path })
        XCTAssertTrue(problems.contains { $0.reason == .upstreamMissing })
        record("S9 原件 \(target) 已更新；外部文件与不可核实旧行所在整表保持原字节；缺失原件单报，合格投影仍刷新。")
    }

    func testS6UpstreamRebindAndExecutionFetchFailure() async throws {
        let fixture = try makeFixture()
        let rebound = try fixture.repository("a")
        let offline = try fixture.repository("b")
        for repo in [rebound, offline] {
            _ = try fixture.advance(repo, revision: "V2")
        }
        await fixture.check([rebound, offline])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        await model.start()
        let batch = try await prepare(model, [rebound, offline])
        try fixture.disk.git(["remote", "set-url", "origin", "file://localhost\(offline.remote.path)"], at: rebound.local)
        try FileManager.default.moveItem(at: offline.remote, to: offline.remote.appendingPathExtension("offline"))
        try await model.confirmUpdate(batch.id)

        assertOutcomes(model.updateBatchResult?.items, [
            .failed(.init(reason: .identityChanged)), .failed(.init(reason: .fetchFailure))
        ])
        XCTAssertEqual(try fixture.head(rebound), rebound.initial)
        XCTAssertEqual(try fixture.head(offline), offline.initial)
        let applied = await git.applied
        XCTAssertTrue(applied.isEmpty)
        record("S6 upstream 换绑与执行 fetch 失败分别分类，快进调用 0 次，两个 HEAD 均保留。")
    }

    func testS9S10IndexAndAuditWriteFailuresKeepSuccessfulGit() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("a")
        let model = fixture.model()
        await model.start()
        await fixture.takeover(model, repo: repo, skills: repo.skills)
        let target = try fixture.advance(repo, revision: "V2")
        await model.checkNow()
        let batch = try await prepare(model, [repo])
        let index = fixture.disk.index(.codex, "catalog.tsv")
        let audit = fixture.disk.registry.deletingLastPathComponent().appendingPathComponent("audit-history.json")
        let originalIndex = try Data(contentsOf: index)
        let originalAudit = try Data(contentsOf: audit)
        let fileManager = FileManager.default
        let indexDirectory = index.deletingLastPathComponent()
        let current = try fileManager.attributesOfItem(atPath: indexDirectory.path)
        let permissions = try XCTUnwrap(current[.posixPermissions] as? NSNumber).intValue
        addTeardownBlock {
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: indexDirectory.path)
            try fileManager.setAttributes([.immutable: false], ofItemAtPath: audit.path)
        }
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: indexDirectory.path)
        try fileManager.setAttributes([.immutable: true], ofItemAtPath: audit.path)
        try await model.confirmUpdate(batch.id)

        assertOutcomes(model.updateBatchResult?.items, [.success(checkoutPath: repo.local.path, targetSHA: target)])
        XCTAssertEqual(try fixture.head(repo), target)
        XCTAssertEqual(try Data(contentsOf: index), originalIndex)
        XCTAssertEqual(try Data(contentsOf: audit), originalAudit)
        XCTAssertTrue(try fixture.disk.text(fixture.body("a")).contains("V2"))
        let conflicts = try XCTUnwrap(model.updateBatchResult?.projectionConflicts)
        XCTAssertTrue(conflicts.contains {
            guard $0.host == .codex, $0.concernsIndex, case .ioFailure = $0.reason else { return false }
            return true
        })
        record("S9/S10 索引目录禁止写入，审计文件禁止替换。原索引与活动逐字节保留，投影刷新，Git 保持成功 \(target)。")
    }

    func testS10QuitDuringPrepareAndRefresh() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("a")
        let target = try fixture.advance(repo, revision: "V2")
        await fixture.check([repo])
        let preparingGit = BatchGitAdapter()
        let preparingModel = fixture.model(git: preparingGit)
        await preparingModel.start()
        preparingModel.setUpdateSelected(true, checkoutPath: repo.local.path)
        await preparingGit.pause(.fetch, at: repo.local.path)
        let preparing = Task { try await preparingModel.prepareSelectedUpdates() }
        await preparingGit.waitForPause()
        preparingModel.terminateInFlightGitProcesses()
        await preparingGit.resume()
        do {
            try await preparing.value
            XCTFail("已退出的核对不应发布确认")
        } catch is CancellationError {}
        XCTAssertEqual(try fixture.head(repo), repo.initial)
        XCTAssertNil(preparingModel.pendingUpdateBatch)

        let refreshGit = BatchGitAdapter()
        let refreshModel = fixture.model(git: refreshGit)
        await refreshModel.start()
        await fixture.takeover(refreshModel, repo: repo, skills: repo.skills)
        let confirmed = try await prepare(refreshModel, [repo])
        await refreshGit.pause(.beforeRefresh, at: repo.local.path)
        let refreshing = Task { try await refreshModel.confirmUpdate(confirmed.id) }
        await refreshGit.waitForPause()
        refreshModel.terminateInFlightGitProcesses()
        await refreshGit.resume()
        do {
            try await refreshing.value
            XCTFail("退出期间应放弃批末刷新")
        } catch is CancellationError {}
        XCTAssertEqual(try fixture.head(repo), target)
        XCTAssertTrue(try fixture.disk.text(fixture.body("a")).contains("Original body"))
        let restarted = fixture.model()
        await restarted.start()
        XCTAssertNil(restarted.pendingUpdateBatch)
        XCTAssertNil(restarted.updateBatchResult)
        XCTAssertTrue(try fixture.disk.text(fixture.body("a")).contains("V2"))
        record("S10 核对中退出无确认；刷新前退出保留 Git \(target) 和原投影；重启用磁盘事实调和。")
    }
}
