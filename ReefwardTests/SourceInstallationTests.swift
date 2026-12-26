import CryptoKit
import os
import SwiftUI
import XCTest
@testable import Reefward

private let fixtureAddress = "https://git.example.invalid/group/Skills.git"

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB01S1() async throws {
        let fixture = try makeFixture()
        let publicSample = ProcessInfo.processInfo.environment["REEFWARD_LIB01_PUBLIC"] == "1"
        if !publicSample {
            try fixture.write("unique-a", at: fixture.checkout.appendingPathComponent("alpha/reference.md"))
            try fixture.commit("Add reference", at: fixture.checkout)
        }
        try fixture.installTestHost(.codex)
        let model = fixture.sourceModel(executor: publicSample ? GitClient() : SourceFixtureGit(fixture))
        let window = MagpiePreviewFixtures.NativePreviewWindow(model: model)
        defer { window.window.orderOut(nil) }
        _ = try await window.element("检查更新", in: window.host)
        let add = try await window.element("添加", in: window.host)
        XCTAssertEqual((add as AnyObject).accessibilityPerformPress?(), true)
        _ = try await window.element("预览", in: window.sheet)
        let names = publicSample ? ["composer", "strategist"] : ["alpha", "beta", "gamma"]
        let choices = try await model.previewSource(publicSample
            ? "https://github.com/lishix520/academic-paper-skills.git" : fixtureAddress)
        XCTAssertEqual(choices.map(\.id.repositoryRelativePath), names)
        let a = choices[0]
        _ = try await window.element("选择 \(a.name)", in: window.sheet)
        self.add(try window.attachment("LIB01-S1-主窗口来源选择", XCTUnwrap(window.sheet)))
        if publicSample { XCTAssertEqual(a.revision, "c325557646e9418939ccc7b99171b149ad6314f1") }
        _ = try await model.preview(choices[1].install())
        let preview = try await model.preview(a.install())
        let outcome = try await model.confirm(preview)
        let installed = try completed(outcome)
        let resource = publicSample ? "references/section_guides.md" : "reference.md"
        let linked = fixture.projection(.codex, names[0]).appendingPathComponent(resource)
        let retained = URL(fileURLWithPath: installed.selection.skill.checkoutPath)
        let original = retained.appendingPathComponent(names[0] + "/" + resource)
        XCTAssertEqual(Discovery.resolveCanonical(linked.path), original.path)
        let digest = try digestAt(linked)
        if publicSample {
            XCTAssertEqual(digest, "8dacb0926a368fb2370b6e6b2f515d35e382fe9b8ce7bc0b20138d3d3b525852")
            XCTAssertEqual(try digestAt(retained.appendingPathComponent("strategist/references/search_strategy.md")),
                           "3e9380074499a8017130e8005910d691b248743f293155c4cf25038e18ade63e")
        }
        XCTAssertEqual(model.readModel.projectScanRoots.map(\.canonicalPath), [installed.selection.skill.originalPath])
        XCTAssertEqual(model.readModel.managedSkills.map(\.id), [a.id])
        XCTAssertEqual(model.readModel.visibilityClaims(for: a.id).map(\.host), [.codex])
        XCTAssertNil(model.readModel.skillEntry(for: choices[1].id))
        XCTAssertTrue(fixture.exists(retained.appendingPathComponent(names[1] + "/SKILL.md")))
        XCTAssertEqual(try fixture.indexRows(.codex, .catalog).map(\.skill_md_path), [fixture.body(names[0]).path])
        for host in Fixture.hosts where host != .codex { XCTAssertFalse(fixture.exists(fixture.projection(host, names[0]))) }
        XCTAssertFalse(fixture.exists(URL(fileURLWithPath: a.checkoutPath)))
        sourceEvidence("S1 HEAD \(a.revision) · \(names) · 选定 \(a.id.repositoryRelativePath) · Codex 1 行 · 资源 SHA256 \(digest)")
    }

    @MainActor
    func testLIB01S2() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let model = fixture.sourceModel()
        await model.start()
        let choices = try await model.previewSource(fixtureAddress)
        _ = try await completed(model.confirm(model.preview(choices[0].install())))
        let restarted = fixture.sourceModel()
        await restarted.start()
        let rows = try fixture.indexRows(.codex, .catalog)
        XCTAssertEqual(rows.map(\.name), ["alpha"])
        XCTAssertTrue(try fixture.text(fixture.body("alpha")).contains("disable-model-invocation: true"))
        XCTAssertNil(restarted.readModel.skillEntry(for: choices[1].id))
        XCTAssertEqual(restarted.reconciliationWriteOperationsCount, 0)
        sourceEvidence("S2 隔离磁盘与重启 · 仅 alpha 索引，双原语保留 · 实际 Codex 业务与显式新会话 Unknown")
    }

    @MainActor
    func testLIB01S3() async throws {
        let fixture = try makeFixture()
        let model = fixture.sourceModel()
        await model.start()
        for (url, reason) in [
            ("https://user:token@example.invalid/Repo", "不含凭据"),
            ("file:///tmp/Repo", "HTTPS"),
            ("https://unreachable.invalid/Repo", "匿名读取"),
            ("https://empty.invalid/Repo", "没有提交"),
            ("https://noskill.invalid/Repo", "没有可用的 Skill"),
            ("https://partial.invalid/Repo", "扫描不完整")
        ] {
            await reject(reason) { _ = try await model.previewSource(url) }
            XCTAssertTrue(model.sourceChoices.isEmpty)
            XCTAssertFalse(fixture.exists(fixture.registry))
            XCTAssertFalse(fixture.exists(fixture.home))
        }
        let fixed = try await model.previewSource(fixtureAddress)
        XCTAssertEqual(fixed.map(\.name), ["alpha", "beta", "gamma"])
        model.cancelPreview()
        XCTAssertEqual(try fixture.children(fixture.registry.deletingLastPathComponent().appendingPathComponent("SourcePreviews")), [])
        sourceEvidence("S3 公开地址校验与受控传输失败 · 无效、不可达、空仓、无 Skill、扫描不完整 · 纠正后 3 条 · Registry 和主张零写")
    }

    @MainActor
    func testLIB01S4() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let gate = SourceGate()
        let model = fixture.sourceModel(executor: SourceFixtureGit(fixture, delay: gate))
        await model.start()
        let late = Task { try await model.previewSource(fixtureAddress) }
        let temporary = await gate.waitForPause()
        model.cancelPreview()
        await gate.release()
        await reject("已失效") { _ = try await late.value }
        XCTAssertFalse(fixture.exists(URL(fileURLWithPath: temporary)))
        let fresh = try await model.previewSource(fixtureAddress)
        let preview = try await model.preview(fresh[0].install())
        model.cancelPreview()
        await reject("已失效") { _ = try await model.confirm(preview) }
        XCTAssertFalse(fixture.exists(URL(fileURLWithPath: fresh[0].checkoutPath)))
        XCTAssertFalse(fixture.exists(fixture.registry))
        XCTAssertFalse(fixture.exists(fixture.body("alpha")))
        sourceEvidence("S4 暂停点在检出已完成、返回前 · 晚到丢弃与临时清理 · 已出预览取消后也不可提交")
    }

    @MainActor
    func testLIB01S5() async throws {
        for emptyHostRoot in [false, true] {
            let fixture = try makeFixture()
            if emptyHostRoot {
                try FileManager.default.createDirectory(at: fixture.projection(.codex, "alpha").deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
            }
            let model = fixture.sourceModel()
            await model.start()
            let address = emptyHostRoot ? "https://git.example.invalid:8443/group/Skills" : fixtureAddress
            let choices = try await model.previewSource(address)
            XCTAssertEqual(model.availability(for: .codex), .absent)
            await reject("尚未检测") { _ = try await model.preview(choices[0].install()) }
            let preview = try await model.preview(.init(skill: choices[0], targets: [:]))
            guard case .stored(let a) = try await model.confirm(preview) else { return XCTFail("仅入库未完成") }
            XCTAssertTrue(model.readModel.managedSkills.isEmpty)
            XCTAssertFalse(fixture.exists(fixture.body("alpha")))
            XCTAssertFalse(fixture.exists(fixture.index(.codex, "catalog.tsv")))
            let restarted = fixture.sourceModel()
            await restarted.start()
            XCTAssertEqual(restarted.readModel.matches(.init(query: "alpha")), [.skill(a.id)])
            XCTAssertNil(restarted.readModel.skillEntry(for: choices[1].id))
            XCTAssertTrue(restarted.skillMarkdown(canonicalPath: a.originalPath)?.contains("Original body") == true)
            try fixture.installTestHost(.codex)
            let retained = try await restarted.previewRetainedSource(a.id)
            XCTAssertEqual(retained.checkoutPath, a.checkoutPath)
            _ = try await completed(restarted.confirm(restarted.preview(retained.install())))
            XCTAssertEqual(restarted.readModel.projectScanRoots.count, 1)
            XCTAssertEqual(restarted.readModel.visibilityClaims(for: a.id).map(\.host), [.codex])
            if emptyHostRoot { XCTAssertEqual(a.id.sourceKey.registryValue, "git.example.invalid:8443/group/Skills") }
            sourceEvidence("S5 初始空宿主根 \(emptyHostRoot) · 重启搜索和正文可读 · 检测到隔离可执行入口后按原检出安装")
        }
    }

    @MainActor
    func testLIB01S6() async throws {
        for change in ["replace", "head", "body", "selection", "host", "occupy"] {
            let fixture = try makeFixture()
            try fixture.installTestHost(.codex)
            let model = fixture.sourceModel()
            await model.start()
            let choices = try await model.previewSource(fixtureAddress)
            let a = choices[0]
            let preview = try await model.preview(a.install())
            let checkout = URL(fileURLWithPath: a.checkoutPath)
            let fm = FileManager.default
            let expected: String
            switch change {
            case "replace":
                let moved = fixture.directory.appendingPathComponent("displaced")
                try fm.moveItem(at: checkout, to: moved)
                try fm.copyItem(at: moved, to: checkout)
                expected = "已变化"
            case "head":
                try fixture.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                 "commit", "--allow-empty", "-m", "advance"], at: checkout)
                expected = "已变化"
            case "body":
                try fixture.writeSkill("alpha", body: "changed", at: checkout.appendingPathComponent("alpha/SKILL.md"))
                expected = "本地修改"
            case "selection":
                _ = try await model.preview(choices[1].install())
                expected = "已失效"
            case "host":
                try fm.removeItem(at: fixture.hostExecutable(.codex))
                expected = "尚未检测"
            default:
                try fixture.write("occupant", at: fixture.body("alpha"))
                expected = "已有安装"
            }
            await reject(expected) { _ = try await model.confirm(preview) }
            XCTAssertFalse(fixture.exists(fixture.registry), change)
            if change == "occupy" {
                XCTAssertEqual(try fixture.text(fixture.body("alpha")), "occupant")
            } else {
                XCTAssertFalse(fixture.exists(fixture.body("alpha")))
            }
            model.cancelPreview()
            try fixture.installTestHost(.codex)
            let revised = try await model.previewSource(fixtureAddress)
            XCTAssertNotEqual(revised[0].checkoutPath, a.checkoutPath)
            sourceEvidence("S6 \(change) · 旧确认拒绝「\(expected)」 · Registry 零写 · 新检出独立")
            model.cancelPreview()
        }
    }

    @MainActor
    func testLIB01S7() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let target = fixture.checkout.appendingPathComponent("alpha")
        let project = fixture.directory.appendingPathComponent("selected-project")
        let projectLink = project.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(target, at: shared)
        try fixture.link(target, at: projectLink)
        let model = fixture.sourceModel()
        await model.start()
        await model.addProjectScanRoot(project)
        let previousRegistry = try Data(contentsOf: fixture.registry)
        let canary = try await model.previewSource(fixtureAddress)[0]
        let preview = try await model.preview(canary.install())
        let sharedImpact = try XCTUnwrap(preview.impact?.preservedEntries.first { $0.asFoundPath == shared.path })
        XCTAssertEqual(sharedImpact.scope, .personal)
        XCTAssertEqual(sharedImpact.canonicalTarget, target.path)
        XCTAssertEqual(Set(sharedImpact.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertTrue(sharedImpact.hostImpacts.contains { if case .unknown = $0.authority { true } else { false } })
        let scoped = try XCTUnwrap(preview.impact?.preservedEntries.first { $0.asFoundPath == projectLink.path })
        XCTAssertEqual(scoped.projectRoot, project.path)
        XCTAssertTrue(scoped.hostImpacts.contains { if case .candidate = $0.reach { true } else { false } })
        XCTAssertEqual(preview.blockedPaths, [shared.path])
        model.cancelPreview()
        XCTAssertEqual(try fixture.linkTarget(shared), target.path)
        XCTAssertEqual(try fixture.linkTarget(projectLink), target.path)
        XCTAssertEqual(try Data(contentsOf: fixture.registry), previousRegistry)
        sourceEvidence("S7 \(sharedImpact.scope) · \(sharedImpact.hostImpacts.map { ($0.host, $0.reach, $0.authority) }) · 项目候选 \(scoped.hostImpacts.map(\.reach)) · 原见链接和 Registry 保留")

        try fixture.installTestHost(.claude)
        try fixture.installTestHost(.pi)
        let installed = try await fixture.installSourceSkill(0, with: model, host: .claude, level: .direct)
        let original = URL(fileURLWithPath: installed.selection.skill.originalPath)
        let library = fixture.directory.appendingPathComponent("magpie")
        let manifest = library.appendingPathComponent("library.json")
        let slot = library.appendingPathComponent("library/skills/alpha")
        let codex = fixture.home.appendingPathComponent(".codex/skills/alpha")
        let recorded = #"{"skills":[{"name":"alpha","source":{"kind":"folder","dir":"\#(original.path)"},"agents":["codex"]}],"sharedSkills":true}"#
        try fixture.write(recorded, at: manifest)
        try fixture.link(original, at: slot)
        try FileManager.default.removeItem(at: shared)
        try fixture.link(slot, at: shared)
        try fixture.link(slot, at: codex)
        let registry = try Data(contentsOf: fixture.registry)
        let body = original.appendingPathComponent("SKILL.md")
        let originalDigest = try digestAt(body)

        let retained = try await model.previewRetainedSource(installed.selection.skill.id)
        let unselected = try await model.preview(retained.install(.pi))
        XCTAssertNil(unselected.magpieReview)
        let missing = try await model.checkMagpieDistribution(at: library.appendingPathComponent("missing"), for: unselected)
        guard case .failed(_, .missingManifest) = missing.magpieReview else { return XCTFail("应披露清单缺失") }
        XCTAssertEqual(missing.disclosedEntries, unselected.disclosedEntries)
        let verified = try await model.checkMagpieDistribution(at: library, for: missing)
        XCTAssertEqual(verified.impact, unselected.impact)
        XCTAssertEqual(verified.blockedPaths, [shared.path])
        for path in [shared.path, codex.path] {
            let entry = try XCTUnwrap(verified.disclosedEntries.first { $0.asFoundPath == path })
            let host = try XCTUnwrap(entry.hostImpacts.first { $0.host == .codex })
            XCTAssertEqual(host.authority, .verified(.external("Magpie 分发")))
            XCTAssertFalse(host.authorityEvidence.isEmpty)
        }
        let unchanged = verified.disclosedEntries.flatMap(\.hostImpacts).filter { $0.host != .codex }
        XCTAssertEqual(unchanged, unselected.disclosedEntries.flatMap(\.hostImpacts).filter { $0.host != .codex })
        XCTAssertEqual(verified.disclosedEntries.first { $0.asFoundPath == projectLink.path },
                       unselected.disclosedEntries.first { $0.asFoundPath == projectLink.path })
        await reject("已失效") { _ = try await model.confirm(unselected) }
        await reject("旧入口") { _ = try await model.confirm(verified) }

        let renewed = try await model.preview(retained.install(.pi))
        XCTAssertNil(renewed.magpieReview)
        let stillVerified = try await model.checkMagpieDistribution(at: library, for: renewed)
        let changed = recorded.replacingOccurrences(of: original.path, with: target.path)
        try fixture.write(changed, at: manifest)
        await reject("影响已变化") { _ = try await model.confirm(stillVerified) }
        let again = try await model.preview(retained.install(.pi))
        let foreign = try await model.checkMagpieDistribution(at: library, for: again)
        XCTAssertEqual(foreign.disclosedEntries, again.disclosedEntries)
        model.cancelPreview()
        XCTAssertNil(model.pendingInstallPreview)
        await reject("已失效") { _ = try await model.confirm(foreign) }
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registry)
        XCTAssertEqual(try digestAt(body), originalDigest)
        XCTAssertEqual(try fixture.text(manifest), changed)
        XCTAssertEqual(try fixture.linkTarget(slot), original.path)
        XCTAssertEqual(try fixture.linkTarget(shared), slot.path)
        XCTAssertEqual(try fixture.linkTarget(codex), slot.path)
        XCTAssertFalse(fixture.exists(fixture.projection(.pi, "alpha")))
        sourceEvidence("S7 Magpie 选库 · Codex 两条入口归属有据 · 其他宿主与项目候选保留 · 清单缺失、异根、旧确认、共享阻断、确认前漂移与取消均已核对")
    }

    @MainActor
    func testLIB01S8() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let gate = SourceGate()
        let failFirstSave = OSAllocatedUnfairLock(initialState: true)
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent(), beforeAtomicReplace: {
            if failFirstSave.withLock({ state in let prior = state; state = false; return prior }) { throw CocoaError(.fileWriteNoPermission) }
        })
        let model = fixture.sourceModel(persistence: persistence, inspector: GatedSourceInspector(gate: gate))
        await model.start()
        let a = try await model.previewSource(fixtureAddress)[0]
        let occupied = try await model.preview(a.install())
        let location = URL(fileURLWithPath: occupied.destination)
        try fixture.write("占用", at: location.appendingPathComponent("sentinel"))
        await reject("被占用") { _ = try await model.confirm(occupied) }
        XCTAssertEqual(try fixture.text(location.appendingPathComponent("sentinel")), "占用")
        XCTAssertFalse(fixture.exists(fixture.registry))
        try FileManager.default.removeItem(at: location)
        let preview = try await model.preview(a.install())
        await gate.arm()
        let first = Task { try await model.confirm(preview) }
        _ = await gate.waitForPause()
        await reject("另一个操作") { _ = try await model.confirm(preview) }
        do {
            try await model.prepareUpdate(skillIdentity: a.id, checkoutPath: a.checkoutPath)
            XCTFail("确认进行中不得开始更新")
        } catch {
            XCTAssertEqual(error as? UpdateRunContractError, .runInProgress)
        }
        await gate.release()
        await reject("无法保存选择") { _ = try await first.value }
        XCTAssertTrue(fixture.exists(location.appendingPathComponent("beta/SKILL.md")))
        XCTAssertFalse(fixture.exists(fixture.registry))
        XCTAssertFalse(fixture.exists(fixture.body("alpha")))
        let saved = try XCTUnwrap(model.sourceChoices.first)
        XCTAssertEqual(saved.checkoutPath, location.path)
        await reject("已失效") { _ = try await model.confirm(preview) }
        let retried = try await model.preview(saved.install())
        _ = try await completed(model.confirm(retried))
        XCTAssertEqual(model.readModel.projectScanRoots.map(\.canonicalPath), [saved.originalPath])
        sourceEvidence("S8 落位不覆盖 · 暂停确认阻断重复与更新 · 保存失败无登记和投影 · 从保留检出重选后成功")
    }

    @MainActor
    func testLIB01S9() async throws {
        for obstructProjection in [false, true] {
            try await sourceRepair(obstructProjection: obstructProjection)
        }
    }

    @MainActor
    private func sourceRepair(obstructProjection: Bool) async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let occupant = obstructProjection ? fixture.body("alpha") : fixture.index(.codex, "sentinel")
        let injected = OSAllocatedUnfairLock(initialState: false)
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent(), beforeAtomicReplace: {
            if injected.withLock({ state in let prior = state; state = true; return !prior }) {
                try fixture.write("原路径占位", at: occupant)
            }
        })
        let model = fixture.sourceModel(persistence: persistence)
        await model.start()
        let a = try await model.previewSource(fixtureAddress)[0]
        let preview = try await model.preview(a.install())
        guard case .incomplete(let result) = try await model.confirm(preview) else { return XCTFail("占位必须报告待修复") }
        XCTAssertEqual(result.projectionVerified, !obstructProjection)
        XCTAssertFalse(result.indexVerified)
        XCTAssertEqual(model.readModel.visibilityClaims(for: a.id).count, 1)
        XCTAssertEqual(try fixture.text(occupant), "原路径占位")
        try FileManager.default.removeItem(at: occupant.deletingLastPathComponent())
        if !obstructProjection {
            try FileManager.default.removeItem(at: fixture.projection(.codex, "alpha"))
        }
        await model.inspectInvocationSurface()
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.skillIdentity == a.id && $0.reason == .projectionMissing })
        let retained = try await model.previewRetainedSource(a.id)
        let repaired = try await completed(model.confirm(model.preview(retained.install())))
        XCTAssertTrue(repaired.projectionVerified && repaired.indexVerified)
        XCTAssertEqual(model.readModel.visibilityClaims(for: a.id).count, 1)
        sourceEvidence("S9 \(obstructProjection ? "投影" : "索引")占位 · 已保存 1 个主张 · 投影 \(result.projectionVerified) 索引 \(result.indexVerified) · 重查入口缺失 · 再次确认修复")
    }

    @MainActor
    func testLIB01S10() async throws {
        for mode in [SkillIndexMode.catalog, .cliTop5] {
            for installA in [false, true] {
                let fixture = try makeFixture()
                try fixture.installTestHost(.codex)
                try await fixture.seedSourceMode(mode)
                let model = fixture.sourceModel()
                await model.start()
                let b = try await fixture.installSourceSkill(1, with: model)
                let marker = fixture.projection(.codex, "beta").appendingPathComponent(ManagedOwnershipMarker.fileName)
                let markerBytes = try Data(contentsOf: marker)
                let bRow = try XCTUnwrap(fixture.indexRows(.codex, mode).first)
                let entry = fixture.index(.codex, "SKILL.md")
                let oldBody = switch mode {
                case .catalog:
                    "打开同目录的 catalog.tsv，按名称和描述查找适合当前任务的技能。\n找到后读取 skill_md_path 指向的 SKILL.md，按其中的说明操作。"
                case .cliTop5:
                    "在本 SKILL.md 所在的索引目录执行 `./search '关键词'`。使用一个非空关键词，程序最多返回五条技能路径，每行一条。\n读取返回路径指向的 SKILL.md，按其中的说明操作。"
                }
                let oldEntry = "---\nname: reefward-skill-index\ndescription: 在当前宿主按需查找由 Reefward 管理的技能。\n---\n" + oldBody
                try fixture.write(oldEntry, at: entry)
                let body = fixture.body("beta")
                try fixture.writeSkill("beta", description: "手写本地说明", body: "手写正文", at: body)
                let edited = try Data(contentsOf: body)
                let original = try digestAt(URL(fileURLWithPath: b.selection.skill.originalPath + "/SKILL.md"))
                let sentinel = fixture.projection(.pi, "sentinel")
                try fixture.write("其他宿主", at: sentinel)
                if installA { _ = try await fixture.installSourceSkill(0, with: model) }
                XCTAssertEqual(try fixture.indexRows(.codex, mode).map(\.name), installA ? ["alpha", "beta"] : ["beta"])
                let bytes = try Data(contentsOf: fixture.index(.codex, mode.dataFileName))
                let registry = AppRegistry(persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()),
                                           homeDirectory: fixture.home, personalRoots: [])
                _ = await registry.load()
                let claims = await registry.visibilityClaims()
                XCTAssertEqual(claims.count, installA ? 2 : 1)
                XCTAssertEqual(try Data(contentsOf: body), edited)
                let restarted = fixture.sourceModel()
                await restarted.start()
                let updatedEntry = try fixture.text(entry)
                XCTAssertTrue(updatedEntry.contains("用户无需提供技能名。"))
                XCTAssertTrue(updatedEntry.contains("也把它作为候选。"))
                XCTAssertTrue(updatedEntry.contains("直接读取并使用匹配的正文说明和资源"), "\(mode) 重建后的索引应指引直接读取按需技能及资源")
                XCTAssertTrue(updatedEntry.contains("章节指南、模板或规则，先读取对应资源"))
                XCTAssertTrue(updatedEntry.contains(mode == .catalog ? "skill_md_path" : "查询返回"))
                XCTAssertEqual(try Data(contentsOf: body), edited)
                XCTAssertEqual(try Data(contentsOf: marker), markerBytes)
                XCTAssertEqual(try Data(contentsOf: fixture.index(.codex, mode.dataFileName)), bytes)
                XCTAssertTrue(try fixture.indexRows(.codex, mode).contains {
                    $0.name == bRow.name && $0.description == bRow.description && $0.skill_md_path == bRow.skill_md_path
                })
                XCTAssertEqual(try digestAt(URL(fileURLWithPath: b.selection.skill.originalPath + "/SKILL.md")), original)
                XCTAssertEqual(try fixture.text(sentinel), "其他宿主")
                XCTAssertTrue(restarted.projectionConflicts.contains { $0.reason == .projectionBodyModified && $0.targetPath == body.path })
                if mode == .cliTop5 { XCTAssertEqual(try fixture.runSearch("beta"), body.path) }
                sourceEvidence("S10 \(mode) 装 A \(installA) · Registry \(claims.count) · 原行和正文、标记字节未改 · \(mode == .cliTop5 ? "CLI 实际命中 beta" : "静态表读回")")
                if !installA {
                    let editedEntry = oldEntry + "\n手写入口"
                    try fixture.write(editedEntry, at: entry)
                    await restarted.rescan()
                    XCTAssertTrue(restarted.projectionConflicts.contains { $0.reason == .indexUnavailable(.invalidEntry) })
                    XCTAssertEqual(try fixture.text(entry), editedEntry)
                    let url = fixture.index(.codex, mode.dataFileName)
                    XCTAssertEqual(try Data(contentsOf: url), bytes)

                    let corrupt = bRow.skill_md_path.replacingOccurrences(of: "/beta/", with: "/unknown/")
                    try fixture.write(oldEntry, at: entry)
                    let unknown = SkillIndexRow(name: bRow.name, description: bRow.description, skill_md_path: corrupt)
                    try SkillIndexArtifact.encode([unknown], as: mode).write(to: url)
                    let unverified = try Data(contentsOf: url)
                    let choices = try await restarted.previewSource(fixtureAddress)
                    let preview = try await restarted.preview(choices[0].install())
                    guard case .incomplete(let readback) = try await restarted.confirm(preview) else { return XCTFail("不可核实旧行必须保留整表") }
                    XCTAssertTrue(readback.projectionVerified)
                    XCTAssertFalse(readback.indexVerified)
                    XCTAssertTrue(readback.issues.contains { $0.contains(corrupt) && $0.contains("保留整份索引") })
                    XCTAssertEqual(try Data(contentsOf: url), unverified)
                    XCTAssertEqual(try fixture.text(entry), oldEntry)
                    await restarted.rescan()
                    XCTAssertEqual(try Data(contentsOf: url), unverified)
                    XCTAssertEqual(try fixture.text(entry), oldEntry)
                    sourceEvidence("S10 \(mode) 未核实旧行 · A 投影成功、索引失败 · 安装和重扫均保留索引原字节")
                }
            }
        }
    }

    @MainActor
    func testLIB01S11() async throws {
        for host in Fixture.hosts {
            for level in [ExposureLevel.direct, .indexed, .manualOnly] {
                let fixture = try makeFixture()
                try fixture.installTestHost(host)
                let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
                if host == .antigravity { try fixture.write("user rules\n", at: rule) }
                let model = fixture.sourceModel()
                await model.start()
                let a = try await model.previewSource(fixtureAddress)[0]
                let cancelled = try await model.preview(a.install(host, level))
                if host == .antigravity && level == .indexed { XCTAssertEqual(cancelled.impact?.rule?.file.path, rule.path) }
                model.cancelPreview()
                XCTAssertFalse(fixture.exists(fixture.projection(host, "alpha")))
                if host == .antigravity { XCTAssertEqual(try fixture.text(rule), "user rules\n") }
                _ = try await fixture.installSourceSkill(0, with: model, host: host, level: level)
                let projected = fixture.projection(host, "alpha")
                let isolated = level != .direct
                XCTAssertEqual(try fixture.text(projected.appendingPathComponent("SKILL.md")).contains("disable-model-invocation: true"), isolated)
                XCTAssertEqual(fixture.exists(projected.appendingPathComponent("agents/openai.yaml")), isolated)
                XCTAssertEqual(fixture.exists(fixture.index(host, "catalog.tsv")), level == .indexed)
                if host == .claude && level == .indexed {
                    let entry = try fixture.text(fixture.index(host, "SKILL.md"))
                    XCTAssertTrue(entry.contains("disable-model-invocation 只关闭宿主自动启动原生命令"), "Claude Code 按需索引应解释原生自动调用的限制")
                }
                if host == .antigravity {
                    let rules = try fixture.text(rule)
                    XCTAssertTrue(rules.hasPrefix("user rules\n"))
                    XCTAssertEqual(rules.contains("reefward-skill-index"), level == .indexed)
                }
                for another in Fixture.hosts where host != another { XCTAssertFalse(fixture.exists(fixture.projection(another, "alpha"))) }
                sourceEvidence("S11 \(host.displayName) \(level.displayName) · 双原语与收录已读回 · 原生会话三项 Unknown")
            }
        }
    }

    @MainActor
    func testPublicInstallQuotesInvalidPlainDescriptionInPiProjection() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.pi)
        let description = #"Use when users want to: (1) draft "Methods" or revise an author's paper."#
        let source = "---\nname: academic-paper-composer\ndescription: \(description)\n---\nOriginal body\n"
        try fixture.write(source, at: fixture.checkout.appendingPathComponent("alpha/SKILL.md"))
        try fixture.commit("Add composer description", at: fixture.checkout)
        let model = fixture.sourceModel()
        await model.start()

        let choice = try await model.previewSource(fixtureAddress)[0]
        let installed = try await completed(model.confirm(model.preview(choice.install(.pi))))
        XCTAssertEqual(installed.selection.skill.id, choice.id)
        XCTAssertTrue(installed.projectionVerified && installed.indexVerified)
        let original = URL(fileURLWithPath: installed.selection.skill.originalPath).appendingPathComponent("SKILL.md")
        XCTAssertEqual(try Data(contentsOf: original), Data(source.utf8))

        let projected = fixture.projection(.pi, "alpha").appendingPathComponent("SKILL.md")
        let body = try fixture.text(projected)
        let quoted = #"description: 'Use when users want to: (1) draft "Methods" or revise an author''s paper.'"#
        XCTAssertEqual(body, "---\nname: academic-paper-composer\n\(quoted)\ndisable-model-invocation: true\n---\nOriginal body\n")
        let rows = try fixture.indexRows(.pi, .catalog)
        XCTAssertEqual(rows.map(\.name), ["academic-paper-composer"])
        XCTAssertEqual(rows.map(\.description), [description])
        XCTAssertEqual(rows.map(\.skill_md_path), [projected.path])

        let restarted = fixture.sourceModel()
        await restarted.start()
        XCTAssertEqual(restarted.reconciliationWriteOperationsCount, 0)
        XCTAssertTrue(restarted.projectionConflicts.isEmpty)
        sourceEvidence("Pi 按需投影 \(projected.path)\n\(body)原件字节与索引描述保留，重启零写。")
    }

    @MainActor
    func testLIB01S12() async throws {
        let fixture = try makeFixture()
        let storage = fixture.registry.deletingLastPathComponent()
        let publicTransport = ProcessInfo.processInfo.environment["REEFWARD_LIB01_PUBLIC"] == "1"
        let transport = GitClient()
        await reject("匿名读取") {
            let invalid = try PublicGitAddress("https://reefward-unreachable.invalid/no-repository.git")
            _ = try await transport.stagePublicRepository(invalid, at: storage)
        }
        for (url, key) in [
            ("https://github.com/octocat/Hello-World", "github.com/octocat/Hello-World"),
            ("https://gitlab.com/gitlab-org/gitlab-test.git", "gitlab.com/gitlab-org/gitlab-test"),
            ("https://git.sr.ht/~sircmpwn/scdoc", "git.sr.ht/~sircmpwn/scdoc")
        ] {
            let address = try PublicGitAddress(url)
            XCTAssertEqual(address.sourceKey.registryValue, key)
            guard publicTransport else { continue }
            do {
                let staged = try await transport.stagePublicRepository(address, at: storage)
                defer { staged.discard() }
                let root = Discovery.resolveCanonical(staged.temporary.path)
                let facts = await transport.inspectCheckout(at: root, scope: .localOnly)
                let head = try XCTUnwrap(facts.head?.sha)
                XCTAssertEqual(facts.originRemoteURL.flatMap(SkillSourceKey.normalize(remoteURL:)), address.sourceKey)
                let result = Discovery.scanPublicCheckout(root)
                XCTAssertEqual(result.skills.count, 0)
                sourceEvidence("S12 \(key) · HEAD \(head) · 扫描 \(result.outcome)，无 Skill")
            } catch {
                XCTFail("\(key) · \(error.localizedDescription)")
                sourceEvidence("S12 \(key) · \(error.localizedDescription)")
            }
        }
        XCTAssertFalse(fixture.exists(fixture.registry) || fixture.exists(fixture.home))
        sourceEvidence(publicTransport ? "S12 生产匿名入口 · 不可达对照及三个公开服务" : "S12 生产匿名入口拒绝不可达 · 三类地址键 · 公开传输未运行")
    }

    @MainActor
    func testLIB01S13() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let model = fixture.sourceModel()
        await model.start()
        _ = try await fixture.installSourceSkill(1, with: model)
        let projection = fixture.projection(.codex, "beta")
        let marker = projection.appendingPathComponent(ManagedOwnershipMarker.fileName)
        var old = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: marker))
        old.generatedBodySHA256 = nil
        let oldBytes = try JSONEncoder().encode(old)
        try oldBytes.write(to: marker)
        let same = fixture.sourceModel()
        await same.start()
        XCTAssertEqual(same.reconciliationWriteOperationsCount, 0)
        XCTAssertEqual(try Data(contentsOf: marker), oldBytes)
        let body = fixture.body("beta")
        try fixture.writeSkill("beta", body: "保留本地编辑", at: body)
        let edited = try Data(contentsOf: body)
        let oldIndex = try Data(contentsOf: fixture.index(.codex, "catalog.tsv"))
        let different = fixture.sourceModel()
        await different.start()
        XCTAssertTrue(different.projectionConflicts.contains { $0.reason == .projectionBodyUnverified && $0.targetPath == body.path })
        XCTAssertEqual(try Data(contentsOf: marker), oldBytes)
        XCTAssertEqual(try Data(contentsOf: body), edited)
        XCTAssertEqual(try Data(contentsOf: fixture.index(.codex, "catalog.tsv")), oldIndex)
        let moved = fixture.directory.appendingPathComponent("kept-edit")
        try FileManager.default.moveItem(at: projection, to: moved)
        await different.rescan()
        let generated = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: marker))
        XCTAssertEqual(generated.generatedBodySHA256, try digestAt(body))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("SKILL.md")), edited)
        sourceEvidence("S13 同值零写 · 异值缺证保留正文、标记和索引 · 移出后 rescan 重建摘要 \(generated.generatedBodySHA256 ?? "缺失")")
    }

    @MainActor
    func testLIB01S14() async throws {
        for installA in [false, true] {
            let fixture = try makeFixture()
            try fixture.installTestHost(.codex)
            let model = fixture.sourceModel()
            await model.start()
            let b = try await fixture.installSourceSkill(1, with: model)
            if installA { _ = try await fixture.installSourceSkill(0, with: model) }
            let registry = try Data(contentsOf: fixture.registry)
            let original = URL(fileURLWithPath: b.selection.skill.originalPath + "/SKILL.md")
            try fixture.writeSkill("beta", description: "Updated description", body: "Updated upstream body", at: original)
            let upstream = try digestAt(original)
            let restarted = fixture.sourceModel()
            await restarted.start()
            let projected = fixture.body("beta")
            XCTAssertTrue(try fixture.text(projected).contains("Updated upstream body"))
            let markerURL = projected.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)
            let marker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: markerURL))
            XCTAssertEqual(marker.generatedBodySHA256, try digestAt(projected))
            XCTAssertEqual(try fixture.indexRows(.codex, .catalog).first { $0.name == "beta" }?.description, "Updated description")
            XCTAssertEqual(try digestAt(original), upstream)
            XCTAssertEqual(try Data(contentsOf: fixture.registry), registry)
            let repeated = fixture.sourceModel()
            await repeated.start()
            XCTAssertEqual(repeated.reconciliationWriteOperationsCount, 0)
            sourceEvidence("S14 装 A \(installA) · B 上游、摘要和索引更新 · 原件、主张、模式不变 · 再启动零写")
        }
    }

    @MainActor
    func testBatchInstallWithGitHubShorthandAndRememberedHosts() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        try fixture.installTestHost(.claude)
        let model = fixture.sourceModel()
        await model.start()

        let choices = try await model.previewSource("vercel-labs/agent-skills")
        XCTAssertEqual(choices.map(\.id.repositoryRelativePath), ["alpha", "beta", "gamma"])
        let selection = Selection(
            skills: choices,
            targets: [.codex: .enabled(.indexed), .claude: .enabled(.indexed)]
        )
        let preview = try await model.preview(selection)
        XCTAssertTrue(preview.canConfirm)
        XCTAssertEqual(preview.items.count, 6)
        guard case .batchInstalled(let batch) = try await model.confirm(preview) else {
            return XCTFail("批量多技能多宿主安装应全部完成")
        }
        XCTAssertEqual(batch.items.count, 6)
        XCTAssertTrue(batch.allVerified)
        let retainedRoots = Set(batch.selection.skills.map(\.checkoutPath))
        XCTAssertEqual(retainedRoots.count, 1)
        XCTAssertEqual(model.readModel.projectScanRoots.count, 3)
        XCTAssertEqual(model.readModel.managedSkills.count, 3)
        for skill in choices {
            XCTAssertEqual(Set(model.readModel.visibilityClaims(for: skill.id).map(\.host)), [.codex, .claude])
        }
        XCTAssertEqual(try fixture.indexRows(.codex, .catalog).map(\.name).sorted(), ["alpha", "beta", "gamma"])
        XCTAssertEqual(try fixture.indexRows(.claude, .catalog).map(\.name).sorted(), ["alpha", "beta", "gamma"])
        XCTAssertFalse(fixture.exists(URL(fileURLWithPath: choices[0].checkoutPath)))
        XCTAssertEqual(model.rememberedInstallHosts, [.codex, .claude])

        let restarted = fixture.sourceModel()
        await restarted.start()
        XCTAssertEqual(restarted.rememberedInstallHosts, [.codex, .claude])
        try FileManager.default.removeItem(at: fixture.hostExecutable(.claude))
        XCTAssertEqual(restarted.rememberedInstallHosts, [.codex])
    }

    @MainActor
    func testGitHubTreeURLClonesBranchAndPreselectsSubpath() async throws {
        let fixture = try makeFixture()
        let defaultBranch = try fixture.git(["rev-parse", "--abbrev-ref", "HEAD"], at: fixture.checkout)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["checkout", "-b", "feature-skills"], at: fixture.checkout)
        try fixture.writeSkill("target-skill", at: fixture.checkout.appendingPathComponent("nested/target-skill/SKILL.md"))
        try fixture.commit("Add branch skill", at: fixture.checkout)
        try fixture.git(["checkout", defaultBranch], at: fixture.checkout)

        let model = fixture.sourceModel()
        await model.start()
        let choices = try await model.previewSource("https://github.com/owner/repo/tree/feature-skills/nested/target-skill")
        XCTAssertEqual(model.sourcePreferredSubpath, "nested/target-skill")
        XCTAssertTrue(choices.contains { $0.id.repositoryRelativePath == "nested/target-skill" })
        XCTAssertEqual(model.preselectedSourceChoices.map(\.id.repositoryRelativePath), ["nested/target-skill"])
        model.cancelPreview()
    }

    @MainActor
    func testBatchLibraryOnlyInstallWithoutHosts() async throws {
        let fixture = try makeFixture()
        let model = fixture.sourceModel()
        await model.start()

        let choices = try await model.previewSource("owner/repo")
        let selected = Array(choices.prefix(2))
        let preview = try await model.preview(Selection(skills: selected, targets: [:]))
        XCTAssertTrue(preview.canConfirm)
        guard case .storedBatch(let stored) = try await model.confirm(preview) else {
            return XCTFail("多技能仅入库应返回 storedBatch")
        }
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(Set(stored.map(\.checkoutPath)).count, 1)
        XCTAssertEqual(model.readModel.projectScanRoots.count, 2)
        XCTAssertTrue(model.readModel.managedSkills.isEmpty)
        XCTAssertTrue(model.rememberedInstallHosts.isEmpty)
    }

    @MainActor
    func testBatchInstallBlocksDuplicateSlugAndPreservesStagedCheckout() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        try fixture.writeSkill("shared-a", at: fixture.checkout.appendingPathComponent("group-a/shared/SKILL.md"))
        try fixture.writeSkill("shared-b", at: fixture.checkout.appendingPathComponent("group-b/shared/SKILL.md"))
        try fixture.commit("Add colliding slug skills", at: fixture.checkout)

        let model = fixture.sourceModel()
        await model.start()
        let choices = try await model.previewSource("owner/repo")
        let colliding = choices.filter { $0.id.repositoryRelativePath.hasSuffix("/shared") }
        XCTAssertEqual(colliding.count, 2)

        let preview = try await model.preview(Selection(skills: colliding, targets: [.codex: .enabled(.indexed)]))
        XCTAssertFalse(preview.canConfirm)
        XCTAssertTrue(preview.issues.contains { $0.contains("同一个宿主路径") })
        await reject("同一个宿主路径") { _ = try await model.confirm(preview) }
        XCTAssertTrue(fixture.exists(URL(fileURLWithPath: colliding[0].checkoutPath)))

        let resolved = try await model.preview(Selection(skill: colliding[0], targets: [.codex: .enabled(.indexed)]))
        XCTAssertTrue(resolved.canConfirm)
        _ = try await completed(model.confirm(resolved))
        XCTAssertEqual(model.readModel.managedSkills.map(\.id), [colliding[0].id])
    }

    @MainActor
    func testBatchInstallDeduplicatesCheckoutInspectionForSingleRepository() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let inspector = CountingSourceInspector()
        let model = fixture.sourceModel(inspector: inspector)
        await model.start()

        let choices = try await model.previewSource(fixtureAddress)
        XCTAssertEqual(choices.count, 3)
        inspector.reset()

        let preview = try await model.preview(Selection(skills: choices, targets: [.codex: .enabled(.indexed)]))
        XCTAssertTrue(preview.canConfirm)
        let previewCalls = inspector.snapshot()
        XCTAssertEqual(previewCalls.count, 1)
        XCTAssertEqual(previewCalls.map(\.checkoutPath), [choices[0].checkoutPath])
        XCTAssertEqual(previewCalls.map(\.scope), [.localOnly])

        guard case .batchInstalled(let batch) = try await model.confirm(preview) else {
            return XCTFail("批量安装应完成")
        }
        XCTAssertTrue(batch.allVerified)
        let totalCalls = inspector.snapshot()
        XCTAssertEqual(totalCalls.count, 3)
        XCTAssertEqual(
            totalCalls.map(\.checkoutPath),
            [choices[0].checkoutPath, choices[0].checkoutPath, preview.destination]
        )
        XCTAssertEqual(totalCalls.map(\.scope), [.localOnly, .localOnly, .localOnly])
    }

    @MainActor
    func testInspectCheckoutBasesDeduplicatesAcrossDistinctCheckoutsAndLocalSkills() async throws {
        let fixture = try makeFixture()
        let secondAddress = "https://git.example.invalid/group/SecondSkills.git"
        try fixture.git(["remote", "add", "origin", fixtureAddress], at: fixture.checkout)
        let secondCheckout = fixture.directory.appendingPathComponent("second-repo")
        try fixture.git(["clone", "--no-local", "--", fixture.checkout.path, secondCheckout.path], at: fixture.directory)
        try fixture.git(["remote", "set-url", "origin", secondAddress], at: secondCheckout)

        let localDir = fixture.directory.appendingPathComponent("local-skill")
        try fixture.writeSkill("local-only", at: localDir.appendingPathComponent("SKILL.md"))

        let checkoutA = Discovery.resolveCanonical(fixture.checkout.path)
        let checkoutB = Discovery.resolveCanonical(secondCheckout.path)
        let localPath = Discovery.resolveCanonical(localDir.path)
        let factsA = await GitClient().inspectCheckout(at: checkoutA, scope: .localOnly)
        let factsB = await GitClient().inspectCheckout(at: checkoutB, scope: .localOnly)
        let headA = try XCTUnwrap(factsA.head?.sha)
        let headB = try XCTUnwrap(factsB.head?.sha)
        let keyA = try PublicGitAddress(fixtureAddress).sourceKey
        let keyB = try PublicGitAddress(secondAddress).sourceKey
        let localIdentity = try XCTUnwrap(DiskDirectoryIdentity(localPath))

        let skills = [
            SelectedSkill(id: SkillIdentity(sourceKey: keyA, repositoryRelativePath: "alpha"),
                          checkoutPath: checkoutA, revision: headA, name: "alpha", description: ""),
            SelectedSkill(id: SkillIdentity(sourceKey: keyB, repositoryRelativePath: "alpha"),
                          checkoutPath: checkoutB, revision: headB, name: "alpha", description: ""),
            SelectedSkill(id: SkillIdentity(sourceKey: keyA, repositoryRelativePath: "beta"),
                          checkoutPath: checkoutA, revision: headA, name: "beta", description: ""),
            SelectedSkill(id: SkillIdentity(sourceKey: keyB, repositoryRelativePath: "gamma"),
                          checkoutPath: checkoutB, revision: headB, name: "gamma", description: ""),
            SelectedSkill(id: SkillIdentity(sourceKey: .localPath(localPath), repositoryRelativePath: ""),
                          checkoutPath: localPath, revision: "", name: "local-only", description: "",
                          localDirectory: localIdentity)
        ]

        let inspector = CountingSourceInspector()
        let model = fixture.sourceModel(inspector: inspector)

        let firstPass = try await model.inspectCheckoutBases(for: skills)
        XCTAssertEqual(firstPass.count, 5)
        let firstCalls = inspector.snapshot()
        XCTAssertEqual(firstCalls.count, 2)
        XCTAssertEqual(firstCalls.map(\.checkoutPath), [checkoutA, checkoutB])
        XCTAssertEqual(firstCalls.map(\.scope), [.localOnly, .localOnly])

        let secondPass = try await model.inspectCheckoutBases(for: skills)
        XCTAssertEqual(secondPass, firstPass)
        let secondCalls = inspector.snapshot()
        XCTAssertEqual(secondCalls.count, 4)
        XCTAssertEqual(secondCalls.map(\.checkoutPath), [checkoutA, checkoutB, checkoutA, checkoutB])
    }

    @MainActor
    func testBatchInstallBasisInspectionAndFingerprintingRunOffMainThread() async throws {
        struct FingerprintThreadRecord: Sendable {
            var callCount = 0
            var mainThreadPaths: [String] = []
        }

        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let record = OSAllocatedUnfairLock(initialState: FingerprintThreadRecord())
        let model = fixture.sourceModel(contentFingerprint: { path, boundary in
            let isMain = Thread.isMainThread
            record.withLock {
                $0.callCount += 1
                if isMain { $0.mainThreadPaths.append(path) }
            }
            return Discovery.contentFingerprint(ofSkillAtCanonicalPath: path, checkoutBoundary: boundary)
        })
        await model.start()

        let choices = try await model.previewSource(fixtureAddress)
        let preview = try await model.preview(Selection(skills: choices, targets: [.codex: .enabled(.indexed)]))
        guard case .batchInstalled(let batch) = try await model.confirm(preview) else {
            return XCTFail("批量安装应完成")
        }
        XCTAssertTrue(batch.allVerified)

        let snapshot = record.withLock { $0 }
        XCTAssertEqual(snapshot.callCount, choices.count * 2)
        XCTAssertTrue(snapshot.mainThreadPaths.isEmpty, "contentFingerprint ran on main thread: \(snapshot.mainThreadPaths)")
    }

    @MainActor
    func testBatchInstallDeterministicErrorOrderAndRegressionPaths() async throws {
        let dirtyFixture = try makeFixture()
        try dirtyFixture.installTestHost(.codex)
        let dirtyModel = dirtyFixture.sourceModel()
        await dirtyModel.start()
        let dirtyChoices = try await dirtyModel.previewSource(fixtureAddress)
        let dirtyPreview = try await dirtyModel.preview(Selection(skills: dirtyChoices, targets: [.codex: .enabled(.indexed)]))
        try dirtyFixture.writeSkill("beta", body: "dirty-change",
                                    at: URL(fileURLWithPath: dirtyChoices[1].originalPath).appendingPathComponent("SKILL.md"))
        do {
            _ = try await dirtyModel.confirm(dirtyPreview)
            XCTFail("应拒绝脏检出")
        } catch SourceInstallationError.dirty(let path) {
            XCTAssertEqual(path, dirtyChoices[0].checkoutPath)
        }

        let changedFixture = try makeFixture()
        try changedFixture.installTestHost(.codex)
        let changedModel = changedFixture.sourceModel()
        await changedModel.start()
        let changedChoices = try await changedModel.previewSource(fixtureAddress)
        let changedPreview = try await changedModel.preview(Selection(skills: changedChoices, targets: [.codex: .enabled(.indexed)]))
        try changedFixture.git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                                "commit", "--allow-empty", "-m", "advance-head"],
                               at: URL(fileURLWithPath: changedChoices[0].checkoutPath))
        do {
            _ = try await changedModel.confirm(changedPreview)
            XCTFail("应拒绝 HEAD 变化")
        } catch SourceInstallationError.sourceChanged(let path) {
            XCTAssertEqual(path, changedChoices[0].originalPath)
        }

        let incompleteFixture = try makeFixture()
        try incompleteFixture.installTestHost(.codex)
        let failSkillPath = OSAllocatedUnfairLock<String?>(initialState: nil)
        let incompleteModel = incompleteFixture.sourceModel(contentFingerprint: { path, boundary in
            if failSkillPath.withLock({ $0 }) == path { return nil }
            return Discovery.contentFingerprint(ofSkillAtCanonicalPath: path, checkoutBoundary: boundary)
        })
        await incompleteModel.start()
        let incompleteChoices = try await incompleteModel.previewSource(fixtureAddress)
        let incompletePreview = try await incompleteModel.preview(Selection(skills: incompleteChoices, targets: [.codex: .enabled(.indexed)]))
        failSkillPath.withLock { $0 = incompleteChoices[1].originalPath }
        do {
            _ = try await incompleteModel.confirm(incompletePreview)
            XCTFail("应拒绝不完整指纹")
        } catch SourceInstallationError.scanIncomplete(let path) {
            XCTAssertEqual(path, incompleteChoices[1].originalPath)
        }

        let orderMismatch = SelectedSkill(
            id: incompleteChoices[0].id,
            checkoutPath: incompleteChoices[0].checkoutPath,
            revision: "0000000000000000000000000000000000000000",
            name: incompleteChoices[0].name,
            description: incompleteChoices[0].description
        )
        do {
            _ = try await incompleteModel.inspectCheckoutBases(for: [orderMismatch, incompleteChoices[1]])
            XCTFail("应按选择顺序优先抛出首个失败技能的错误")
        } catch SourceInstallationError.sourceChanged(let path) {
            XCTAssertEqual(path, orderMismatch.originalPath)
        }

        let installChangedFixture = try makeFixture()
        try installChangedFixture.installTestHost(.codex)
        let installChangedModel = installChangedFixture.sourceModel()
        await installChangedModel.start()
        let installChangedChoices = try await installChangedModel.previewSource(fixtureAddress)
        let installChangedPreview = try await installChangedModel.preview(Selection(skills: installChangedChoices, targets: [.codex: .enabled(.indexed)]))
        try installChangedFixture.write("occupant", at: installChangedFixture.body("alpha"))
        do {
            _ = try await installChangedModel.confirm(installChangedPreview)
            XCTFail("应拒绝安装影响变化")
        } catch SourceInstallationError.installationChanged(let path) {
            XCTAssertEqual(path, installChangedPreview.impacts.first?.target.entryPath)
        }
    }

    @MainActor
    func testBatchInstallTwentySkillSingleRepositoryBenchmark() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        for index in 0..<20 {
            let slug = String(format: "bench-%02d", index)
            let skillDir = fixture.checkout.appendingPathComponent(slug)
            try fixture.writeSkill(slug, description: "Benchmark skill \(index)", body: "Benchmark body \(index)",
                                   at: skillDir.appendingPathComponent("SKILL.md"))
            for fileIndex in 0..<4 {
                let payload = String(repeating: "\(slug)-payload-\(fileIndex)-", count: 512)
                try fixture.write(payload, at: skillDir.appendingPathComponent("payload-\(fileIndex).txt"))
            }
        }
        try fixture.commit("Add 20 benchmark skills", at: fixture.checkout)

        let inspector = CountingSourceInspector()
        let model = fixture.sourceModel(inspector: inspector)
        await model.start()

        let choices = try await model.previewSource(fixtureAddress)
        let twentySkills = choices.filter { $0.id.repositoryRelativePath.hasPrefix("bench-") }
        XCTAssertEqual(twentySkills.count, 20)
        inspector.reset()

        let monitor = InstallMainActorStallMonitor()
        let clock = ContinuousClock()
        monitor.start()
        let startedAt = clock.now
        let preview = try await model.preview(Selection(skills: twentySkills, targets: [.codex: .enabled(.indexed)]))
        guard case .batchInstalled(let batch) = try await model.confirm(preview) else {
            _ = monitor.stop()
            return XCTFail("20-skill 批量安装应完成")
        }
        let elapsed = startedAt.duration(to: clock.now)
        let metrics = monitor.stop()

        let wallSeconds = Double(elapsed.components.seconds) +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
        let inspectCount = inspector.snapshot().count

        XCTAssertTrue(batch.allVerified)
        XCTAssertEqual(batch.items.count, 20)
        XCTAssertEqual(inspectCount, 3)
        XCTAssertGreaterThan(metrics.samples, 0)
        XCTAssertLessThan(
            metrics.maxStallSeconds,
            0.1,
            "MainActor stalled for \(metrics.maxStallSeconds)s during 20-skill batch install"
        )
        sourceEvidence(
            "20-skill batch · inspectCheckout=\(inspectCount) · peakMainStall=\(String(format: "%.4fs", metrics.maxStallSeconds)) · wallClock=\(String(format: "%.4fs", wallSeconds))"
        )
    }

    func testStagePublicRepositoryHTTPSAnonymousFallbackToSystemCredentials() throws {
        let fixture = try makeFixture()
        let storage = fixture.registry.deletingLastPathComponent()
        let address = try PublicGitAddress("https://github.com/acme/private-skills.git")
        struct RecordedCall: Sendable {
            let arguments: [String]
            let anonymous: Bool
            let allowedProtocols: Set<String>
        }
        let calls = OSAllocatedUnfairLock(initialState: [RecordedCall]())
        let staged = try GitClient.stagePublicRepository(
            address,
            at: storage,
            timeoutSeconds: 3,
            networkTimeoutSeconds: 10
        ) { arguments, _, _, anonymous, allowedProtocols in
            let index = calls.withLock { state -> Int in
                state.append(RecordedCall(arguments: arguments, anonymous: anonymous, allowedProtocols: allowedProtocols))
                return state.count
            }
            if index == 1 {
                if let destination = arguments.last {
                    let partial = URL(fileURLWithPath: destination).appendingPathComponent("partial-temp")
                    try? Data("partial".utf8).write(to: partial)
                }
                throw GitCommandError.commandFailed(
                    exitCode: 128,
                    stderr: "fatal: could not read Username for 'https://github.com': terminal prompts disabled"
                )
            }
            if index == 2 {
                if let destination = arguments.last {
                    let entries = try FileManager.default.contentsOfDirectory(atPath: destination)
                    XCTAssertTrue(entries.isEmpty)
                }
            }
            return GitCommandOutput(stdout: "0123456789abcdef0123456789abcdef01234567", stderr: "", exitCode: 0)
        }
        defer { staged.discard() }

        XCTAssertEqual(staged.credentialMode, .httpsSystemCredentials)
        let recorded = calls.withLock { $0 }
        XCTAssertEqual(recorded.count, 3)
        XCTAssertTrue(recorded[0].anonymous)
        XCTAssertEqual(recorded[0].allowedProtocols, ["https"])
        XCTAssertTrue(recorded[0].arguments.contains("credential.helper="))
        XCTAssertFalse(recorded[1].anonymous)
        XCTAssertEqual(recorded[1].allowedProtocols, ["https"])
        XCTAssertFalse(recorded[1].arguments.contains("credential.helper="))
        XCTAssertEqual(recorded[2].arguments, ["rev-parse", "--verify", "HEAD"])
    }

    func testStagePublicRepositoryHTTPSUnreachableDoesNotRetryAndCleansPreviews() throws {
        let fixture = try makeFixture()
        let storage = fixture.registry.deletingLastPathComponent()
        let address = try PublicGitAddress("https://reefward-unreachable.invalid/acme/repo.git")
        let count = OSAllocatedUnfairLock(initialState: 0)

        XCTAssertThrowsError(
            try GitClient.stagePublicRepository(
                address,
                at: storage,
                timeoutSeconds: 3,
                networkTimeoutSeconds: 10
            ) { _, _, _, _, _ in
                count.withLock { $0 += 1 }
                throw GitCommandError.commandFailed(
                    exitCode: 128,
                    stderr: "fatal: unable to access 'https://reefward-unreachable.invalid/acme/repo.git/': Could not resolve host: reefward-unreachable.invalid"
                )
            }
        ) { error in
            XCTAssertEqual(error as? PublicCheckoutError, .unreachable)
        }
        XCTAssertEqual(count.withLock { $0 }, 1)
        XCTAssertEqual(try fixture.children(storage.appendingPathComponent("SourcePreviews")), [])
    }

    func testStagePublicRepositoryHTTPSAuthFailureReturnsTypedErrorAndCleansPreviews() throws {
        let fixture = try makeFixture()
        let storage = fixture.registry.deletingLastPathComponent()
        let address = try PublicGitAddress("https://github.com/acme/private-skills.git")
        let count = OSAllocatedUnfairLock(initialState: 0)

        XCTAssertThrowsError(
            try GitClient.stagePublicRepository(
                address,
                at: storage,
                timeoutSeconds: 3,
                networkTimeoutSeconds: 10
            ) { _, _, _, _, _ in
                count.withLock { $0 += 1 }
                throw GitCommandError.commandFailed(
                    exitCode: 128,
                    stderr: "remote: Invalid username or token.\nfatal: Authentication failed for 'https://github.com/acme/private-skills.git/'"
                )
            }
        ) { error in
            let checkoutError = error as? PublicCheckoutError
            XCTAssertEqual(checkoutError, .httpsAuthenticationRequired)
            XCTAssertTrue(checkoutError?.recoverySuggestion?.contains("gh auth login") == true)
        }
        XCTAssertEqual(count.withLock { $0 }, 2)
        XCTAssertEqual(try fixture.children(storage.appendingPathComponent("SourcePreviews")), [])
    }

    func testStagePublicRepositorySSHUsesNonAnonymousSSHProtocolAndMapsAuthErrors() throws {
        let fixture = try makeFixture()
        let storage = fixture.registry.deletingLastPathComponent()
        let address = try PublicGitAddress("git@github.com:acme/private-skills.git")
        let captured = OSAllocatedUnfairLock(initialState: (arguments: [String](), anonymous: true, protocols: Set<String>()))

        let staged = try GitClient.stagePublicRepository(
            address,
            at: storage,
            timeoutSeconds: 3,
            networkTimeoutSeconds: 10
        ) { arguments, _, _, anonymous, allowedProtocols in
            if arguments.contains("clone") {
                captured.withLock { $0 = (arguments, anonymous, allowedProtocols) }
            }
            return GitCommandOutput(stdout: "0123456789abcdef0123456789abcdef01234567", stderr: "", exitCode: 0)
        }
        defer { staged.discard() }

        XCTAssertEqual(staged.credentialMode, .sshSystemCredentials)
        let cloneCall = captured.withLock { $0 }
        XCTAssertFalse(cloneCall.anonymous)
        XCTAssertEqual(cloneCall.protocols, ["ssh"])
        XCTAssertTrue(cloneCall.arguments.contains("protocol.ssh.allow=always"))
        XCTAssertTrue(cloneCall.arguments.contains("git@github.com:acme/private-skills.git"))

        XCTAssertThrowsError(
            try GitClient.stagePublicRepository(
                address,
                at: storage,
                timeoutSeconds: 3,
                networkTimeoutSeconds: 10
            ) { _, _, _, _, _ in
                throw GitCommandError.commandFailed(
                    exitCode: 128,
                    stderr: "Host key verification failed.\nfatal: Could not read from remote repository."
                )
            }
        ) { error in
            let checkoutError = error as? PublicCheckoutError
            XCTAssertEqual(checkoutError, .sshHostKeyVerificationFailed(host: "github.com"))
            XCTAssertTrue(checkoutError?.recoverySuggestion?.contains("ssh-keyscan github.com") == true)
        }

        XCTAssertThrowsError(
            try GitClient.stagePublicRepository(
                address,
                at: storage,
                timeoutSeconds: 3,
                networkTimeoutSeconds: 10
            ) { _, _, _, _, _ in
                throw GitCommandError.commandFailed(
                    exitCode: 128,
                    stderr: "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository."
                )
            }
        ) { error in
            let checkoutError = error as? PublicCheckoutError
            XCTAssertEqual(checkoutError, .sshAuthenticationFailed)
            XCTAssertTrue(checkoutError?.recoverySuggestion?.contains("ssh-add") == true)
        }
        XCTAssertEqual(
            GitClient.classifyCheckoutError(
                .commandFailed(
                    exitCode: 128,
                    stderr: "ssh: Could not resolve hostname github.com: nodename nor servname provided\nfatal: Could not read from remote repository."
                ),
                address: address
            ),
            .unreachable
        )
        XCTAssertEqual(try fixture.children(storage.appendingPathComponent("SourcePreviews")), [])
    }

    @MainActor
    func testSSHSourcePreviewInstallAndRetainedFetch() async throws {
        let fixture = try makeFixture()
        try fixture.installTestHost(.codex)
        let model = fixture.sourceModel()
        await model.start()

        let sshAddress = "git@github.com:acme/private-skills.git"
        let choices = try await model.previewSource(sshAddress)
        XCTAssertEqual(choices.map(\.name), ["alpha", "beta", "gamma"])
        XCTAssertEqual(model.sourceCredentialMode, .sshSystemCredentials)

        let preview = try await model.preview(choices[0].install())
        let installed = try completed(try await model.confirm(preview))

        let retainedRoot = URL(fileURLWithPath: installed.selection.skill.checkoutPath)
        let bareOrigin = fixture.directory.appendingPathComponent("ssh-origin.git")
        try fixture.git(["clone", "--bare", "--", fixture.checkout.path, bareOrigin.path], at: fixture.directory)
        try fixture.git(["remote", "set-url", "origin", bareOrigin.path], at: retainedRoot)
        let defaultBranch = try fixture.git(["rev-parse", "--abbrev-ref", "HEAD"], at: retainedRoot)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try fixture.git(["branch", "--set-upstream-to=origin/\(defaultBranch)", defaultBranch], at: retainedRoot)

        let fetchClient = GitClient(allowedProtocols: ["file", "https", "ssh"])
        try await fetchClient.fetch(remote: "origin", upstreamRef: "origin/\(defaultBranch)", at: retainedRoot.path)
    }

    private func sourceEvidence(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "LIB01-readback"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func reject(_ fragment: String, _ action: () async throws -> Void) async {
        do { try await action(); XCTFail("应拒绝：\(fragment)") }
        catch { XCTAssertTrue(error.localizedDescription.contains(fragment), error.localizedDescription) }
    }
}

private func digestAt(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

@MainActor
private func completed(_ result: InstallResult) throws -> InstallReadback {
    guard case .installed(let readback) = result else {
        throw NSError(domain: "LIB01", code: 1, userInfo: [NSLocalizedDescriptionKey: "未完成安装 · \(result)"])
    }
    return readback
}

private extension SelectedSkill {
    func install(_ host: AgentHost = .codex, _ level: ExposureLevel = .indexed) -> Selection {
        Selection(skill: self, targets: [host: .enabled(level)])
    }
}

private extension ControlPlaneE2ETests.Fixture {
    @MainActor
    func sourceModel(
        persistence: Persistence? = nil,
        executor: (any GitExecuting)? = nil,
        inspector: any GitInspecting = GitClient(),
        contentFingerprint: @escaping @Sendable (String, String?) -> String? = {
            Discovery.contentFingerprint(ofSkillAtCanonicalPath: $0, checkoutBoundary: $1)
        }
    ) -> AppModel {
        AppModel(
            homeDirectory: home,
            persistence: persistence ?? Persistence(directoryURL: registry.deletingLastPathComponent()),
            gitInspector: inspector,
            gitExecutor: executor ?? SourceFixtureGit(self),
            contentFingerprint: contentFingerprint
        )
    }

    @MainActor
    func installSourceSkill(_ index: Int, with model: AppModel, host: AgentHost = .codex,
                            level: ExposureLevel = .indexed) async throws -> InstallReadback {
        let skills = try await model.previewSource(fixtureAddress)
        let preview = try await model.preview(skills[index].install(host, level))
        return try await completed(model.confirm(preview))
    }

    func hostExecutable(_ host: AgentHost) -> URL { home.appendingPathComponent(".local/bin/" + host.rawValue) }

    func installTestHost(_ host: AgentHost) throws {
        let entry = hostExecutable(host)
        try write("#!/bin/sh\nexit 0\n", at: entry)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: entry.path)
    }

    func body(_ slug: String) -> URL { projection(.codex, slug).appendingPathComponent("SKILL.md") }

    func indexRows(_ host: AgentHost, _ mode: SkillIndexMode) throws -> [SkillIndexRow] {
        try SkillIndexArtifact(bytes: Data(contentsOf: index(host, mode.dataFileName)), mode: mode).rows
    }

    func seedSourceMode(_ mode: SkillIndexMode) async throws {
        let registry = AppRegistry(persistence: Persistence(directoryURL: registry.deletingLastPathComponent()),
                                   homeDirectory: home, personalRoots: [])
        _ = await registry.load()
        try await registry.setIndexMode(mode, for: .codex)
    }

    func runSearch(_ query: String) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = index(.codex, "search")
        process.currentDirectoryURL = process.executableURL?.deletingLastPathComponent()
        process.arguments = [query]
        process.standardOutput = output
        try process.run()
        let content = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: content, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}

private struct SourceFixtureGit: GitExecuting {
    let fixture: ControlPlaneE2ETests.Fixture
    let delay: SourceGate?

    init(_ fixture: ControlPlaneE2ETests.Fixture, delay: SourceGate? = nil) {
        self.fixture = fixture
        self.delay = delay
    }

    func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws { throw PublicCheckoutError.unreachable }
    func fastForward(to targetSHA: String, at checkoutPath: String) async throws { throw PublicCheckoutError.unreachable }

    func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout {
        if address.url.host == "unreachable.invalid" { throw PublicCheckoutError.unreachable }
        if address.url.host == "empty.invalid" { throw PublicCheckoutError.empty }
        let name = UUID().uuidString
        let credentialMode: RemoteCredentialMode = address.transport == .ssh ? .sshSystemCredentials : .anonymous
        let staged = try StagedCheckout(temporary: directory.appendingPathComponent("SourcePreviews/" + name),
                                        destination: directory.appendingPathComponent("Sources/" + name),
                                        credentialMode: credentialMode)
        var cloneArguments = ["clone", "--no-local"]
        if let branch = address.branch {
            cloneArguments += ["--branch", branch]
        }
        cloneArguments += ["--", fixture.checkout.path, staged.temporary.path]
        do {
            try fixture.git(cloneArguments, at: fixture.directory)
        } catch {
            staged.discard()
            if let branch = address.branch {
                throw PublicCheckoutError.branchNotFound(branch)
            }
            throw error
        }
        try fixture.git(["remote", "set-url", "origin", address.cloneTarget], at: staged.temporary)
        if address.url.host == "noskill.invalid" {
            for slug in ["alpha", "beta", "gamma"] {
                try FileManager.default.removeItem(at: staged.temporary.appendingPathComponent(slug + "/SKILL.md"))
            }
        }
        if address.url.host == "partial.invalid" {
            try fixture.write("broken", at: staged.temporary.appendingPathComponent("broken/SKILL.md"))
        }
        if let delay { await delay.pauseOnce(staged.temporary.path, initiallyArmed: true) }
        return staged
    }
}

private struct GatedSourceInspector: GitInspecting {
    let gate: SourceGate
    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        await gate.pauseOnce(checkoutPath)
        return await GitClient().inspectCheckout(at: checkoutPath, scope: scope)
    }
}

private actor SourceGate {
    private var armed = false
    private var pausedOnce = false
    private var pausedPath: String?
    private var waiter: CheckedContinuation<String, Never>?
    private var paused: CheckedContinuation<Void, Never>?

    func arm() { armed = true }

    func pauseOnce(_ path: String, initiallyArmed: Bool = false) async {
        guard !pausedOnce && (armed || initiallyArmed) else { return }
        pausedOnce = true
        await withCheckedContinuation { continuation in
            paused = continuation
            pausedPath = path
            waiter?.resume(returning: path)
            waiter = nil
        }
    }

    func waitForPause() async -> String {
        if let pausedPath { return pausedPath }
        return await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        paused?.resume()
        paused = nil
    }
}

private struct CountingSourceInspector: GitInspecting {
    struct Invocation: Sendable {
        let checkoutPath: String
        let scope: GitInspectionScope
    }

    let invocations = OSAllocatedUnfairLock(initialState: [Invocation]())

    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        invocations.withLock { $0.append(Invocation(checkoutPath: checkoutPath, scope: scope)) }
        return await GitClient().inspectCheckout(at: checkoutPath, scope: scope)
    }

    func snapshot() -> [Invocation] {
        invocations.withLock { $0 }
    }

    func reset() {
        invocations.withLock { $0.removeAll() }
    }
}

private final class InstallMainActorStallMonitor: Sendable {
    private struct State: Sendable {
        var running = false
        var samples = 0
        var maxStallSeconds: Double = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func start() {
        state.withLock {
            $0.running = true
            $0.samples = 0
            $0.maxStallSeconds = 0
        }
        DispatchQueue.global(qos: .userInteractive).async { [state] in
            let clock = ContinuousClock()
            while state.withLock({ $0.running }) {
                let semaphore = DispatchSemaphore(value: 0)
                let enqueued = clock.now
                DispatchQueue.main.async {
                    let elapsed = enqueued.duration(to: clock.now)
                    let seconds = Double(elapsed.components.seconds) +
                        Double(elapsed.components.attoseconds) / 1_000_000_000_000_000_000.0
                    state.withLock {
                        if $0.running {
                            $0.samples += 1
                            if seconds > $0.maxStallSeconds {
                                $0.maxStallSeconds = seconds
                            }
                        }
                    }
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + .seconds(2))
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    func stop() -> (samples: Int, maxStallSeconds: Double) {
        state.withLock {
            $0.running = false
            return ($0.samples, $0.maxStallSeconds)
        }
    }
}
