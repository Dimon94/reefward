import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import Reefward

@MainActor
final class UpdateBatchE2ETests: XCTestCase {
    func testS1S2S4NativeSelectionCancelAndConfirmExactPaths() async throws {
        let fixture = try makeFixture()
        let alpha = try fixture.repository("a", skills: ["alpha", "alpha-extra"])
        let beta = try fixture.repository("b", skills: ["beta"])
        let control = try fixture.clone(alpha, as: "c")
        try fixture.expose(control, skill: "alpha", as: "control")
        try fixture.disk.link(alpha.local.appendingPathComponent("alpha"),
                              at: fixture.disk.home.appendingPathComponent(".agents/skills/alpha-alias"))
        try fixture.disk.writeSkill("local", at: fixture.disk.home.appendingPathComponent(".codex/skills/local/SKILL.md"))
        let one = try fixture.advance(alpha, revision: "V2")
        let two = try fixture.advance(beta, revision: "V2")
        await fixture.check([alpha, beta, control])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        let probe = ExitWindowProbe(ContentView(model: model))
        defer { probe.close() }
        try await waitFor { model.canStartCheckRun }
        _ = try await probe.element("检查更新", enabled: true)
        XCTAssertEqual(model.selectedUpdatePaths, [])
        XCTAssertEqual(model.readModel.checkoutCards(for: fixture.key(alpha, model: model)).map(\.id).sorted(),
                       [alpha.local.path, control.local.path])
        _ = try await probe.element("本机个人技能")
        let callsBeforeClear = await git.fetches
        model.setUpdateSelected(true, checkoutPath: alpha.local.path)
        model.clearUpdateSelection()
        let callsAfterClear = await git.fetches
        XCTAssertEqual(callsBeforeClear, callsAfterClear)
        XCTAssertEqual(model.selectedUpdatePaths, [])
        model.setUpdateSelected(true, checkoutPath: alpha.local.path)
        model.setUpdateSelected(true, checkoutPath: beta.local.path)
        try await model.prepareSelectedUpdates()
        let first = try await waitForBatch(model)
        XCTAssertEqual(first.ready.map(\.id), [alpha.local.path, beta.local.path])
        XCTAssertEqual(first.ready.first?.plan.affectedSkills.map(\.displayName), ["alpha", "alpha-extra"])
        XCTAssertEqual(first.ready.first?.impact.linkedEntries.count, 3)
        let registry = try Data(contentsOf: fixture.disk.registry)
        let review = probe
        _ = try await review.element("1 个新提交", exact: false)
        _ = try await review.element("alpha、alpha-extra")
        _ = try await review.element("Claude Code", exact: false)
        try await review.press("查看版本与入口详情")
        _ = try await review.element(one, exact: false)
        add(try review.screenshot("S2 原生确认 · 完整 SHA 与入口"))
        try await review.press("取消")
        try await waitFor { model.updateBatchResult != nil }
        XCTAssertEqual(try Data(contentsOf: fixture.disk.registry), registry)
        XCTAssertEqual(try fixture.head(alpha), alpha.initial)
        XCTAssertEqual(try fixture.head(beta), beta.initial)
        await assertStale(model, first.id)
        let history = await fixture.persistence.loadAuditEvidence()
        let cancelled = history.records.filter { $0.outcome == .cancelled }
        XCTAssertEqual(cancelled.count, 2)
        XCTAssertEqual(history.records.filter { $0.updateRunPhase == .started }.count, 0)

        model.searchQuery = ""
        try await probe.press("检查更新")
        try await waitFor { model.checkRunSummary != nil && model.activeRun == nil }
        model.setUpdateSelected(true, checkoutPath: alpha.local.path)
        model.setUpdateSelected(true, checkoutPath: beta.local.path)
        try await model.prepareSelectedUpdates()
        let nextReview = probe
        try await nextReview.press("update-batch-confirm")
        try await waitFor { model.updateBatchResult != nil }
        let resultsProbe = ExitWindowProbe(ScrollView {
            if let report = model.updateBatchResult { UpdateResultsView(model: model, report: report) }
        })
        defer { resultsProbe.close() }
        _ = try await resultsProbe.element("Git 成功 2 / 2 项")
        XCTAssertEqual(try fixture.head(alpha), one)
        XCTAssertEqual(try fixture.head(beta), two)
        XCTAssertEqual(try fixture.head(control), control.initial)
        XCTAssertEqual(model.updateBatchResult?.items.count, 2)
        XCTAssertEqual(model.activeRun, nil)
        add(try probe.screenshot("S2 原生原页结果"))
        record("S1–S2/S4 A \(one)；B \(two)；未选 \(control.initial)；取消两条，未写 Registry。")
    }

    func testS3ExcludedItemsAndRestrictedEntrances() async throws {
        let fixture = try makeFixture()
        let newest = try fixture.repository("a-newest")
        let dirty = try fixture.repository("b-dirty")
        let fork = try fixture.repository("c-fork")
        let unavailable = try fixture.repository("d-unavailable")
        let ready = try fixture.repository("e-ready")
        let dirtyControl = try fixture.repository("f-dirty-before-check")
        let mixedNewest = try fixture.repository("g-newest")
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        for repo in [newest, dirty, fork, unavailable, ready, dirtyControl, mixedNewest] {
            _ = try fixture.advance(repo, revision: "remote")
        }
        try fixture.disk.write("keep", at: dirtyControl.local.appendingPathComponent("scratch.txt"))
        await fixture.check([newest, dirty, fork, unavailable, ready, dirtyControl, mixedNewest])
        let window = ExitWindowProbe(ContentView(model: model))
        defer { window.close() }
        try await waitFor { model.registryReady }
        _ = try await window.element("检查更新", enabled: true)
        model.setUpdateSelected(true, checkoutPath: dirtyControl.local.path)
        XCTAssertTrue(model.selectedUpdatePaths.isEmpty)
        for repo in [newest, dirty, fork, unavailable] { model.setUpdateSelected(true, checkoutPath: repo.local.path) }
        try fixture.disk.git(["merge", "--ff-only", "origin/main"], at: newest.local)
        try fixture.disk.write("keep", at: dirty.local.appendingPathComponent("scratch.txt"))
        try fixture.disk.write("diverged", at: fork.local.appendingPathComponent("fork.txt"))
        try fixture.disk.commit("local", at: fork.local)
        try FileManager.default.moveItem(at: unavailable.remote, to: unavailable.remote.appendingPathExtension("offline"))
        try await model.prepareSelectedUpdates()
        XCTAssertNil(model.pendingUpdateBatch)
        assertOutcomes(model.updateBatchResult?.items, [.upToDate, .failed(.init(reason: .preconditionChanged, blockingState: .dirty)),
            .failed(.init(reason: .preconditionChanged, blockingState: .diverged)), .failed(.init(reason: .fetchFailure))])
        XCTAssertEqual(try fixture.head(dirty), dirty.initial)
        XCTAssertEqual(try fixture.head(unavailable), unavailable.initial)
        XCTAssertEqual(try fixture.disk.text(dirty.local.appendingPathComponent("scratch.txt")), "keep")
        let applied = await git.applied
        XCTAssertTrue(applied.isEmpty)

        model.setUpdateSelected(true, checkoutPath: mixedNewest.local.path)
        model.setUpdateSelected(true, checkoutPath: ready.local.path)
        try fixture.disk.git(["merge", "--ff-only", "origin/main"], at: mixedNewest.local)
        try await model.prepareSelectedUpdates()
        let batch = try XCTUnwrap(model.pendingUpdateBatch)
        XCTAssertEqual(batch.ready.map(\.id), [ready.local.path])
        XCTAssertEqual(batch.excluded.map(\.outcome), [.upToDate])
        _ = try await window.element("本次不更新 · 已是最新")
        add(try window.screenshot("S3 排除项与可执行项"))
        try await model.confirmUpdate(batch.id)
        XCTAssertEqual(model.updateBatchResult?.items.last?.outcome, .upToDate)

        let root = fixture.disk.directory.appendingPathComponent("lost")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        await model.addProjectScanRoot(root)
        try FileManager.default.removeItem(at: root)
        await model.rescan()
        XCTAssertFalse(model.canStartUpdateRun)
        try Data("corrupt".utf8).write(to: fixture.disk.registry)
        let restricted = fixture.model()
        await restricted.start()
        XCTAssertNotNil(restricted.registryRecovery)
        XCTAssertFalse(restricted.canStartUpdateRun)
        record("S3 无合格项直接发布四种结果；混合核对保留已最新项；部分扫描和受限 Registry 禁止更新。")
    }

    func testS5S7MixedBatchDuringRealFastForward() async throws {
        let fixture = try makeFixture()
        let repos = try ["a-first", "b-edited", "c-diverged", "d-remote", "e-locked", "f-last"].map { try fixture.repository($0) }
        let tips = try repos.map { try fixture.advance($0, revision: "V2") }
        await fixture.check(repos)
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        await model.start()
        await fixture.takeover(model, repo: repos[0], skills: repos[0].skills)
        XCTAssertNotNil(model.readModel.managedSkill(for: fixture.identity(repos[0], model: model)))
        for repo in repos { model.setUpdateSelected(true, checkoutPath: repo.local.path) }

        await git.pause(.fetch, at: repos[0].local.path)
        let preparing = Task { try await model.prepareSelectedUpdates() }
        await git.waitForPause()
        XCTAssertEqual(model.activeRun, .updatePreparing)
        await model.checkNow()
        let noGradeDuringPreparation = await model.setExposureLevel(.manualOnly, for: fixture.identity(repos[0], model: model), host: .codex)
        XCTAssertFalse(noGradeDuringPreparation)
        await git.resume()
        try await preparing.value
        let batch = try XCTUnwrap(model.pendingUpdateBatch)
        XCTAssertEqual(batch.ready.count, 6)
        let checkBefore = await git.fetches
        await model.checkNow()
        let checkAfter = await git.fetches
        XCTAssertEqual(checkBefore, checkAfter)

        await git.pause(.beforeApply, at: repos[0].local.path)
        let executing = Task { try await model.confirmUpdate(batch.id) }
        await git.waitForPause()
        await assertStale(model, batch.id, reason: .runInProgress)
        await model.checkNow()
        let noGradeDuringExecution = await model.setExposureLevel(.manualOnly, for: fixture.identity(repos[0], model: model), host: .codex)
        XCTAssertFalse(noGradeDuringExecution)
        try fixture.disk.write("local edit", at: repos[1].local.appendingPathComponent("edit.txt"))
        try fixture.disk.write("local commit", at: repos[2].local.appendingPathComponent("commit.txt"))
        try fixture.disk.commit("fork", at: repos[2].local)
        let forked = try fixture.head(repos[2])
        let drift = try fixture.advance(repos[3], revision: "V3")
        XCTAssertEqual(try fixture.tracking(repos[3]), tips[3])
        try fixture.disk.write("", at: repos[4].local.appendingPathComponent(".git/index.lock"))
        await git.pause(.beforeRefresh, at: repos[0].local.path)
        await git.resume()
        await git.waitForPause()
        await assertStale(model, batch.id, reason: .runInProgress)
        await model.checkNow()
        let noGradeDuringRefresh = await model.setExposureLevel(.manualOnly, for: fixture.identity(repos[0], model: model), host: .codex)
        XCTAssertFalse(noGradeDuringRefresh)
        await git.resume()
        try await executing.value

        let results = try XCTUnwrap(model.updateBatchResult?.items)
        XCTAssertEqual(results.map(\.id), repos.map { $0.local.path })
        XCTAssertEqual(results.compactMap { item -> UpdateRunFailureReason? in
            if case .failed(let failure) = item.outcome { return failure.reason }
            return nil
        }, [.preconditionChanged, .preconditionChanged, .tipChanged, .lockBusy])
        XCTAssertEqual(try repos.map(fixture.head), [tips[0], repos[1].initial, forked, repos[3].initial, repos[4].initial, tips[5]])
        XCTAssertEqual(try fixture.tracking(repos[3]), drift)
        XCTAssertEqual(try fixture.disk.text(repos[1].local.appendingPathComponent("edit.txt")), "local edit")
        let applied = await git.applied
        XCTAssertEqual(applied, [repos[0], repos[4], repos[5]].map { $0.local.path })
        let history = await fixture.persistence.loadAuditEvidence()
        XCTAssertEqual(history.records.filter { $0.updateRunPhase == .started }.count, 6)
        XCTAssertEqual(history.records.filter { $0.action == .updateRun && $0.outcome == .success }.count, 2)
        XCTAssertTrue(model.canStartUpdateRun)
        record("S5/S7 首尾精确更新，四项失败保持本地事实，重新 fetch 发现 \(drift)，Git 锁仅尝试一次，其余不交错。")
    }

    func testS10QuitDuringSecondCheckoutDoesNotReplay() async throws {
        let fixture = try makeFixture()
        let one = try fixture.repository("a")
        let two = try fixture.repository("b")
        let three = try fixture.repository("c")
        let target = try fixture.advance(one, revision: "V2")
        _ = try fixture.advance(two, revision: "V2")
        _ = try fixture.advance(three, revision: "V2")
        await fixture.check([one, two, three])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        await model.start()
        let batch = try await prepare(model, [one, two, three])
        await git.pause(.fetch, at: two.local.path)
        let running = Task { try await model.confirmUpdate(batch.id) }
        await git.waitForPause()
        model.terminateInFlightGitProcesses()
        await git.resume()
        do {
            try await running.value
            XCTFail("退出后应停止派发")
        } catch is CancellationError {}
        let reopened = fixture.model()
        await reopened.start()
        XCTAssertNil(reopened.pendingUpdateBatch)
        XCTAssertNil(reopened.updateBatchResult)
        XCTAssertEqual(try fixture.head(one), target)
        XCTAssertEqual(try fixture.head(two), two.initial)
        XCTAssertEqual(try fixture.head(three), three.initial)
        let history = await fixture.persistence.loadAuditEvidence()
        let activity = history.records.filter { $0.action == .updateRun }
        XCTAssertEqual(activity.map(\.updateRunPhase), [.started, .terminal, .started])
        XCTAssertTrue(reopened.auditHistory.items.contains { $0.outcome == .interruptedUnknown })
        record("S10 退出前首项 \(target) 已成功，第二项只有 started，第三项没有派发；冷启动无批次。")
    }

    func testS11S12SingleEntryRechecksRemoteAndNewBodyConflictStopsOnlyOneCheckout() async throws {
        let fixture = try makeFixture()
        let one = try fixture.repository("a", skills: ["original", "sibling"])
        let two = try fixture.repository("b", skills: ["stable-single"])
        let model = fixture.model()
        await model.start()
        await fixture.takeover(model, repo: one, skills: one.skills)
        let known = fixture.body("sibling")
        try fixture.disk.writeSkill("sibling", body: "keep known edit", at: known)
        let v2 = try fixture.advance(one, revision: "V2")
        let stable = try fixture.advance(two, revision: "V2")
        await model.checkNow()
        XCTAssertEqual(model.eligibleUpdateCheckoutPaths(for: fixture.identity(one, model: model)), [one.local.path])
        let window = ExitWindowProbe(ContentView(model: model))
        defer { window.close() }
        try await model.prepareUpdate(skillIdentity: fixture.identity(one, model: model), checkoutPath: one.local.path)
        let single = try await waitForBatch(model)
        XCTAssertEqual(single.ready.first?.plan.affectedSkills.count, 2)
        XCTAssertEqual(single.ready.first?.impact.projection.preserved.first { $0.host == .codex }?.reason, .projectionBodyModified)
        _ = try await window.element("Codex 将保留 1 份现有文件")
        try await window.press("查看文件位置与恢复步骤")
        _ = try await window.element(known.path)
        add(try window.screenshot("S12 单项 · 确认前已知保留"))
        let originalBody = try Data(contentsOf: fixture.body("original"))
        let knownEdit = try Data(contentsOf: known)
        XCTAssertEqual(try fixture.tracking(one), v2)
        let v3 = try fixture.advance(one, revision: "V3")
        try await window.press("update-batch-confirm")
        try await waitFor { model.updateBatchResult != nil }
        XCTAssertEqual(try fixture.head(one), one.initial)
        if case .failed(let failure) = model.updateBatchResult?.items.first?.outcome {
            XCTAssertEqual(failure.reason, .tipChanged)
            XCTAssertEqual(failure.actualTipSHA, v3)
        } else {
            XCTFail("仅裸远端推进应使原确认失效")
        }
        XCTAssertEqual(try Data(contentsOf: fixture.body("original")), originalBody)
        XCTAssertEqual(try Data(contentsOf: known), knownEdit)
        let driftProbe = ExitWindowProbe(ScrollView {
            if let report = model.updateBatchResult { UpdateResultsView(model: model, report: report) }
        })
        defer { driftProbe.close() }
        try await driftProbe.press("查看版本变化")
        _ = try await driftProbe.element(v3, exact: false)
        add(try driftProbe.screenshot("S11 原页 · 目标漂移完整 SHA"))

        try await model.prepareUpdate(skillIdentity: fixture.identity(two, model: model), checkoutPath: two.local.path)
        let stableBatch = try await waitForBatch(model)
        XCTAssertEqual(stableBatch.ready.first?.plan.targetSHA, stable)
        try await window.press("update-batch-confirm")
        try await waitFor { model.updateBatchResult?.items.first?.checkoutPath == two.local.path }
        XCTAssertEqual(try fixture.head(two), stable)
        assertOutcomes(model.updateBatchResult?.items, [.success(checkoutPath: two.local.path, targetSHA: stable)])

        let other = try fixture.advance(two, revision: "V3")
        await model.checkNow()
        let batch = try await prepare(model, [one, two])
        let changed = fixture.body("original")
        try fixture.disk.writeSkill("original", body: "edit after confirmation", at: changed)
        try await model.confirmUpdate(batch.id)
        XCTAssertEqual(try fixture.head(one), one.initial)
        XCTAssertEqual(try fixture.head(two), other)
        XCTAssertTrue(try fixture.disk.text(changed).contains("edit after confirmation"))
        if case .failed(let failure) = model.updateBatchResult?.items.first?.outcome {
            XCTAssertTrue(failure.changedImpact)
            XCTAssertEqual(failure.projectionConflicts.map(\.targetPath), [changed.path])
        } else {
            XCTFail("后发现的正文冲突应阻断此检出")
        }
        record("S11/S12 单项稳定到 \(stable)，漂移 \(v2) → \(v3) 保留原件与投影；早先已排除正文在确认中；确认后新手改阻断原件，独立检出到 \(other)。")
    }

    func testS8S9S13S14ScopedProjectionAndFormalRescan() async throws {
        for mode in [SkillIndexMode.catalog, .cliTop5] {
            try await projectionScenario(mode: mode)
        }
    }

    private func projectionScenario(mode: SkillIndexMode) async throws {
        let fixture = try makeFixture()
        let chosenSkills = ["late", "trust", "legacy-same", "legacy-different"]
        let selected = try fixture.repository("a", skills: chosenSkills + ["unselected"])
        let unselected = try fixture.clone(selected, as: "b")
        try FileManager.default.removeItem(at: fixture.disk.home.appendingPathComponent(".claude/skills/unselected"))
        try fixture.expose(unselected, skill: "unselected", as: "unselected")
        let failed = try fixture.repository("c", skills: ["failed"])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        let window = ExitWindowProbe(ContentView(model: model))
        defer { window.close() }
        try await waitFor { model.checkRunSummary != nil && model.activeRun == nil }
        await fixture.takeover(model, repo: selected, skills: chosenSkills.filter { $0 != "trust" })
        await fixture.takeover(model, repo: selected, skills: ["trust"], host: .claude, level: .direct)
        let trust = fixture.identity(selected, skill: "trust", model: model)
        let enabledForCodex = await model.setExposureLevel(.indexed, for: trust, host: .codex)
        XCTAssertTrue(enabledForCodex)
        await fixture.takeover(model, repo: unselected, skills: ["unselected"])
        await fixture.takeover(model, repo: failed, skills: failed.skills)
        XCTAssertEqual(fixture.key(selected, model: model), fixture.key(unselected, model: model))
        let untouched = fixture.identity(unselected, skill: "unselected", model: model)
        XCTAssertEqual(model.readModel.managedSkill(for: untouched)?.upstreamSkillCanonicalPath,
                       unselected.local.appendingPathComponent("unselected").path)
        _ = await model.setExposureLevel(.indexed, for: untouched, host: .antigravity)
        XCTAssertNotNil(model.pendingExposureChange?.discoveryRule)
        let enabledForAntigravity = await model.confirmExposureChange()
        XCTAssertTrue(enabledForAntigravity)
        await model.setIndexMode(mode, for: .codex)
        let enabledForPi = await model.setExposureLevel(.manualOnly, for: trust, host: .pi)
        XCTAssertTrue(enabledForPi)
        let disabledForAntigravity = chosenSkills.map { fixture.identity(selected, skill: $0, model: model) }
            + [fixture.identity(failed, model: model)]
        for identity in disabledForAntigravity {
            let disabled = await model.setExposureLevel(.disabled, for: identity, host: .antigravity)
            XCTAssertTrue(disabled)
        }
        let manual = fixture.disk.projection(.pi, "trust")
        let direct = fixture.disk.projection(.claude, "trust")
        XCTAssertTrue(fixture.disk.exists(manual.appendingPathComponent("agents/openai.yaml")))
        XCTAssertFalse(fixture.disk.exists(direct.appendingPathComponent("agents/openai.yaml")))
        XCTAssertFalse(fixture.disk.exists(fixture.disk.projection(.antigravity, "trust")))
        let otherHost = fixture.disk.projection(.antigravity, "unselected")
        let otherHostFiles = [
            otherHost.appendingPathComponent("SKILL.md"),
            otherHost.appendingPathComponent(ManagedOwnershipMarker.fileName),
            fixture.disk.index(.antigravity, "catalog.tsv")
        ]
        let otherHostBefore = try otherHostFiles.map { try Data(contentsOf: $0) }
        let codexIndex = fixture.disk.index(.codex, mode.dataFileName)
        let same = fixture.body("legacy-same")
        let different = fixture.body("legacy-different")
        for path in [fixture.marker("legacy-same"), fixture.marker("legacy-different")] {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
            json.removeValue(forKey: "generatedBodySHA256")
            try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]).write(to: path)
        }
        let sameBytes = try Data(contentsOf: same)
        let sameMark = try Data(contentsOf: fixture.marker("legacy-same"))
        try fixture.disk.writeSkill("legacy-different", body: "legacy local", at: different)
        let differentBytes = try Data(contentsOf: different)
        let differentMark = try Data(contentsOf: fixture.marker("legacy-different"))
        let oldUnselected = try Data(contentsOf: fixture.body("unselected"))
        let oldFailed = try Data(contentsOf: fixture.body("failed"))
        let oldRows = try fixture.rows(codexIndex, mode: mode)
        let selectedSHA = try fixture.advance(selected, revision: "V2", skills: ["late", "trust", "legacy-different"])
        _ = try fixture.advance(failed, revision: "V2")
        await model.checkNow()
        let batch = try await prepare(model, [selected, failed])
        XCTAssertEqual(batch.ready.first?.impact.projection.preserved.filter { $0.host == .codex }.map(\.reason),
                       [.projectionBodyUnverified])
        let late = fixture.body("late")
        let lateMark = try Data(contentsOf: fixture.marker("late"))
        await git.pause(.afterApply, at: selected.local.path)
        let running = Task { try await model.confirmUpdate(batch.id) }
        await git.waitForPause()
        XCTAssertEqual(try fixture.head(selected), selectedSHA)
        let oldEntry = try fixture.installPreviousIndexEntry(mode)
        try fixture.disk.writeSkill("late", body: "late local edit", at: late)
        let lateBytes = try Data(contentsOf: late)
        try fixture.disk.writeSkill("unselected", description: "unselected local", body: "new original",
                                    at: unselected.local.appendingPathComponent("unselected/SKILL.md"))
        try fixture.disk.write("keep", at: failed.local.appendingPathComponent("dirty.txt"))
        let registry = try Data(contentsOf: fixture.disk.registry)
        await git.resume()
        try await running.value

        XCTAssertEqual(try Data(contentsOf: fixture.disk.registry), registry)
        XCTAssertEqual(try fixture.head(unselected), unselected.initial)
        XCTAssertEqual(try otherHostFiles.map { try Data(contentsOf: $0) }, otherHostBefore)
        XCTAssertEqual(try fixture.head(failed), failed.initial)
        XCTAssertEqual(try Data(contentsOf: late), lateBytes)
        XCTAssertEqual(try Data(contentsOf: fixture.marker("late")), lateMark)
        XCTAssertEqual(try Data(contentsOf: different), differentBytes)
        XCTAssertEqual(try Data(contentsOf: fixture.marker("legacy-different")), differentMark)
        XCTAssertEqual(try Data(contentsOf: same), sameBytes)
        XCTAssertEqual(try Data(contentsOf: fixture.marker("legacy-same")), sameMark)
        XCTAssertEqual(try Data(contentsOf: fixture.body("unselected")), oldUnselected)
        XCTAssertEqual(try Data(contentsOf: fixture.body("failed")), oldFailed)
        XCTAssertTrue(try fixture.disk.text(fixture.body("trust")).contains("V2"))
        let trustBody = try Data(contentsOf: fixture.body("trust"))
        let marker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: fixture.marker("trust")))
        XCTAssertEqual(marker.generatedBodySHA256, SHA256.hash(data: trustBody).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.actualMode, mode)
        XCTAssertEqual(try Data(contentsOf: fixture.disk.index(.codex, "SKILL.md")), oldEntry)
        let refreshedRows = try fixture.rows(codexIndex, mode: mode)
        XCTAssertEqual(refreshedRows.filter { $0.name != "trust" }, oldRows.filter { $0.name != "trust" })
        XCTAssertEqual(refreshedRows.first { $0.name == "trust" }?.description, "V2")
        XCTAssertEqual(model.updateBatchResult?.projectionConflicts.filter { $0.host == .codex }.map(\.reason),
                       [.projectionBodyUnverified, .projectionBodyModified])
        let cold = fixture.model()
        await cold.start()
        XCTAssertTrue(try fixture.disk.text(fixture.body("unselected")).contains("new original"))
        try await coldControl(mode, comparesTo: Data(contentsOf: fixture.body("unselected")))
        let resultsWindow = ExitWindowProbe(ScrollView {
            if let report = model.updateBatchResult { UpdateResultsView(model: model, report: report) }
        })
        defer { resultsWindow.close() }
        _ = try await resultsWindow.element("Codex 已保留 2 份现有文件")
        try await resultsWindow.press("查看文件位置与恢复步骤")
        _ = try await resultsWindow.element(different.path)
        add(try resultsWindow.screenshot("S14 \(mode.rawValue) 原页 · 保留与恢复"))
        try await resultsWindow.press("update-rescan")
        try await waitFor { model.activeRun == .projectionSync }
        try await waitFor { model.activeRun == nil }
        XCTAssertEqual(try Data(contentsOf: late), lateBytes)
        XCTAssertEqual(try Data(contentsOf: different), differentBytes)
        XCTAssertTrue(model.projectionConflicts.contains { $0.targetPath == different.path })
        let retained = fixture.disk.directory.appendingPathComponent("preserved")
        try FileManager.default.moveItem(at: different.deletingLastPathComponent(), to: retained)
        try await resultsWindow.press("update-rescan")
        try await waitFor { model.activeRun == .projectionSync }
        try await waitFor { model.activeRun == nil }
        XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("SKILL.md")), differentBytes)
        XCTAssertTrue(try fixture.disk.text(different).contains("V2"))
        XCTAssertEqual(try fixture.disk.text(selected.local.appendingPathComponent("legacy-different/SKILL.md")).contains("V2"), true)
        let reopened = fixture.model()
        await reopened.start()
        XCTAssertEqual(reopened.reconciliationWriteOperationsCount, 0)
        XCTAssertTrue(try fixture.disk.text(fixture.body("unselected")).contains("new original"))
        XCTAssertEqual(try Data(contentsOf: fixture.marker("legacy-same")), sameMark)
        record("S8/S9/S13/S14 \(mode): \(selectedSHA)；同源未选锚点和只含未选入口的宿主保持原字节；保留手改、标记和旧行；可信摘要匹配；正式重扫仅在移出后重建；冷启动复读。")
    }
}

extension UpdateBatchE2ETests {
    func waitFor(_ ready: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(55)
        while !ready() {
            guard ContinuousClock.now < deadline else {
                throw NSError(domain: "UpdateBatchWindow", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "原生状态等待超过 55 秒"])
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func coldControl(_ mode: SkillIndexMode, comparesTo expected: Data) async throws {
        let control = try makeFixture()
        let repo = try control.repository("b", skills: ["unselected"])
        let model = control.model()
        await model.start()
        await control.takeover(model, repo: repo, skills: repo.skills)
        await model.setIndexMode(mode, for: .codex)
        let original = try Data(contentsOf: control.body("unselected"))
        try control.disk.writeSkill("unselected", description: "unselected local", body: "new original",
                                   at: repo.local.appendingPathComponent("unselected/SKILL.md"))
        XCTAssertEqual(try Data(contentsOf: control.body("unselected")), original)
        let reopened = control.model()
        await reopened.start()
        XCTAssertEqual(try Data(contentsOf: control.body("unselected")), expected)
        XCTAssertEqual(reopened.readModel.indexHealthByHost[.codex]?.actualMode, mode)
    }

    func makeFixture() throws -> UpdateBatchFixture {
        let previous = SkillSourceKey.setAllowedSchemesForTesting(
            SkillSourceKey.defaultAllowedSchemes.union(["file"])
        )
        addTeardownBlock {
            _ = SkillSourceKey.setAllowedSchemesForTesting(previous)
        }
        let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: path) }
        return UpdateBatchFixture(disk: .init(directory: path))
    }

    func prepare(_ model: AppModel, _ checkouts: [UpdateBatchFixture.Repository]) async throws -> PreparedUpdateBatch {
        for repo in checkouts { model.setUpdateSelected(true, checkoutPath: repo.local.path) }
        try await model.prepareSelectedUpdates()
        return try XCTUnwrap(model.pendingUpdateBatch)
    }

    func waitForBatch(_ model: AppModel) async throws -> PreparedUpdateBatch {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let batch = model.pendingUpdateBatch { return batch }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try XCTUnwrap(model.pendingUpdateBatch)
    }

    func assertStale(_ model: AppModel, _ id: UUID, reason: UpdateRunContractError = .invalidRequest) async {
        do {
            try await model.confirmUpdate(id)
            XCTFail("该确认已失效")
        } catch {
            XCTAssertEqual(error as? UpdateRunContractError, reason)
        }
    }

    func assertOutcomes(_ items: [UpdateCheckoutResult]?, _ expected: [UpdateResult]) {
        XCTAssertEqual(items?.map(\.outcome), expected)
    }

    func record(_ text: String) {
        let readback = XCTAttachment(string: text)
        readback.name = "LIB10-readback"
        readback.lifetime = .keepAlways
        add(readback)
    }
}
