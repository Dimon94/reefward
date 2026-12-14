import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB09S1() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let project = fixture.directory.appendingPathComponent("project")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed, .antigravity: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let original = fixture.checkout.appendingPathComponent("alpha")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let workspace = project.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(original, at: workspace)
        try fixture.link(original, at: shared)
        let model = fixture.model()
        await model.start()
        XCTAssertTrue(model.readModel.matches(.init(host: .codex, status: .exposure(.indexed))).contains(.skill(alpha)))
        let before = try invocationTree(fixture.directory)
        var seen: [String] = []
        for intent in [ExitIntent.disable(.codex), .disableAll, .release] {
            await model.previewExit(intent, for: alpha)
            let preview = try exitReview(model)
            let entries = preview.impact.scope.affected
            let projectEntry = try XCTUnwrap(entries.first { $0.asFoundPath == workspace.path })
            let personalEntry = try XCTUnwrap(entries.first { $0.asFoundPath == shared.path })
            XCTAssertEqual(Set(personalEntry.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
            XCTAssertTrue(projectEntry.hostImpacts.contains { if case .candidate = $0.reach { true } else { false } })
            XCTAssertTrue(entries.contains { $0.asFoundPath == fixture.projection(.antigravity, "alpha").path })
            let managed = try XCTUnwrap(entries.first { $0.asFoundPath == fixture.projection(.antigravity, "alpha").path })
            let reaches = managed.hostImpacts.filter { $0.host == .antigravity }.map(\.reach)
            XCTAssertTrue(reaches.contains(.confirmed))
            XCTAssertTrue(reaches.contains { if case .candidate = $0 { true } else { false } })
            XCTAssertFalse(preview.claims.contains { $0.host == .pi })
            model.searchQuery = "不存在的技能"
            let ui = try await exitWindowText(model, "S1-筛选后预览-\(intent)")
            model.searchQuery = ""
            XCTAssertTrue(ui.contains(shared.path) && ui.contains(workspace.path) && ui.contains("候选（不计安装）"), ui)
            XCTAssertTrue(ui.contains("关联入口 \(entries.filter { !$0.isExpectedPath }.count) 个"), ui)
            model.cancelExit()
            await model.confirmExit()
            XCTAssertNil(model.exitPhase)
            let same = try invocationTree(fixture.directory) == before
            XCTAssertTrue(same)
            seen.append("\(intent) · \(entries.count) 个关联入口 · 共享读者 \(personalEntry.hostImpacts.map(\.host)) · 项目读者 \(projectEntry.hostImpacts.map(\.reach)) · 零写 \(same) · 筛选空列表时窗口仍列完整读者与候选")
        }
        recordLIB09Readback(seen.joined(separator: "\n"))
    }

    @MainActor
    func testLIB09S2() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .indexed, .antigravity: .indexed], beta: [.codex: .indexed]
        ], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let other = try invocationTree(fixture.projection(.antigravity, "alpha"))
        let original = try invocationTree(fixture.checkout)
        let b = try invocationTree(fixture.projection(.codex, "beta"))
        await model.previewExit(.disable(.codex), for: alpha)
        XCTAssertEqual(try exitReview(model).impact.scope.selected, [.codex])
        await model.confirmExit()
        let result = try exitResult(model)
        XCTAssertEqual(result.registration, .disabled([.codex]))
        let ui = try await exitWindowText(model, "S2-单宿主停用结果")
        XCTAssertTrue(ui.contains("已停用 alpha 在 Codex 上的入口。") && ui.contains("登记 · 已保存停用档位"), ui)
        XCTAssertTrue(ui.contains("Codex · 首轮隐式 Unknown"), ui)

        let reboot = fixture.model()
        await reboot.start()
        let levels = reboot.readModel.managedSkill(for: alpha)?.levelsByHost
        XCTAssertEqual(levels, [.codex: .disabled, .antigravity: .indexed])
        let catalog = try fixture.text(fixture.index(.codex, "catalog.tsv"))
        XCTAssertTrue(catalog.contains(fixture.projection(.codex, "beta").path + "/SKILL.md"))
        XCTAssertFalse(catalog.contains(fixture.projection(.codex, "alpha").path))
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        XCTAssertFalse(fixture.exists(fixture.projection(.pi, "alpha")))
        XCTAssertFalse(fixture.exists(fixture.home.appendingPathComponent(".agents/skills/alpha")))
        XCTAssertEqual(try invocationTree(fixture.projection(.codex, "beta")), b)
        XCTAssertEqual(try invocationTree(fixture.projection(.antigravity, "alpha")), other)
        XCTAssertEqual(try invocationTree(fixture.checkout), original)
        XCTAssertEqual(reboot.reconciliationWriteOperationsCount, 0)
        recordLIB09Readback("重启档位 \(String(describing: levels)) · Codex 静态表 \(catalog) · 调和写入 \(String(describing: reboot.reconciliationWriteOperationsCount)) · 窗口 \(ui.split(separator: "\n").first ?? "")")
    }

    @MainActor
    func testLIB09S3() async throws {
        for all in [false, true] {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let levels: [AgentHost: ExposureLevel] = all ? [.codex: .indexed, .antigravity: .indexed] : [.antigravity: .indexed]
            try await seedInvocationRegistry(fixture, levels: [alpha: levels], roots: [], checkout: fixture.checkout)
            let model = fixture.model()
            await model.start()
            await model.setIndexMode(.cliTop5, for: .antigravity)
            let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
            XCTAssertTrue(fixture.exists(rule))
            await model.previewExit(all ? .disableAll : .disable(.antigravity), for: alpha)
            await model.confirmExit()
            XCTAssertEqual(try exitResult(model).registration, .disabled(Set(levels.keys)))
            let ui = try await exitWindowText(model, "S3-\(all ? "全停" : "末项")结果")
            let stopped = all ? "已停用 alpha 在 Antigravity、Codex 上的入口。" : "已停用 alpha 在 Antigravity 上的入口。"
            XCTAssertTrue(ui.contains(stopped), ui)
            let reboot = fixture.model()
            await reboot.start()
            let paused = reboot.readModel.managedSkill(for: alpha)?.levelsByHost
            XCTAssertEqual(paused, levels.mapValues { _ in ExposureLevel.disabled })
            XCTAssertNotNil(reboot.readSkillFile(named: "SKILL.md", for: .skill(alpha)))
            XCTAssertFalse(fixture.exists(rule))
            XCTAssertFalse(fixture.exists(fixture.index(.antigravity, "index.json")))
            let before = try invocationTree(fixture.directory)
            await reboot.previewExit(.release, for: alpha)
            XCTAssertTrue(try exitChanges(exitReview(reboot)).isEmpty)
            let releaseUI = try await exitWindowText(reboot, "S3-全停后解除预览", details: false)
            XCTAssertTrue(releaseUI.contains("解除 alpha 的管理"), releaseUI)
            reboot.cancelExit()
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            let enabledWithoutDisclosure = await reboot.toggleVerifiedHost(.antigravity, for: alpha)
            XCTAssertFalse(enabledWithoutDisclosure)
            XCTAssertNotNil(reboot.pendingExposureChange)
            let enabled = await reboot.confirmExposureChange()
            XCTAssertTrue(enabled)
            let resumed = reboot.readModel.managedSkill(for: alpha)?.levelsByHost
            XCTAssertEqual(resumed, levels.mapValues { _ in ExposureLevel.disabled }
                .merging([.antigravity: .indexed]) { _, indexed in indexed })
            let document = try await exitDocument(fixture)
            XCTAssertEqual(document.indexModes[.antigravity], .cliTop5)
            XCTAssertTrue(fixture.exists(rule))
            recordLIB09Readback("\(all ? "全停" : "末项") \(String(describing: paused)) · 首次规则确认后 \(String(describing: resumed)) · 偏好 \(String(describing: document.indexModes[.antigravity])) · 窗口 \(stopped)")
        }
    }

    @MainActor
    func testLIB09S4() async throws {
        for discovered in [false, true] {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let mapped = fixture.home.appendingPathComponent(".claude/skills/copy")
            try fixture.writeSkill("beta-copy", at: mapped.appendingPathComponent("SKILL.md"))
            try await seedInvocationRegistry(fixture, levels: [
                alpha: [.codex: discovered ? .disabled : .indexed], beta: [.pi: .manualOnly]
            ], roots: discovered ? [fixture.checkout] : [], checkout: fixture.checkout,
                sourceMappings: [mapped.path: .init(skillSourceKey: beta.sourceKey.registryValue, repositoryRelativePath: "beta")])
            let model = fixture.model()
            await model.start()
            await model.setIndexMode(.cliTop5, for: .codex)
            let document = try await exitDocument(fixture)
            let original = try invocationTree(fixture.checkout)
            await model.previewExit(.release, for: alpha)
            await model.confirmExit()
            XCTAssertEqual(try exitResult(model).registration, .released)
            let ui = try await exitWindowText(model, "S4-解除结果-\(discovered ? "可发现" : "不可发现")")
            XCTAssertTrue(ui.contains("已解除 alpha 的管理，原件已保留。") && ui.contains("登记 · 已移除接管记录和主张"), ui)
            XCTAssertFalse(ui.contains("重查") || ui.contains("仍可能经") || ui.contains("原件失联"), ui)
            let after = try await exitDocument(fixture)
            var expected = document
            expected.managedSkills.removeAll { $0.repositoryRelativePath == "alpha" }
            expected.visibilityClaims.removeAll { $0.repositoryRelativePath == "alpha" }
            XCTAssertEqual(after, expected)
            let reboot = fixture.model()
            await reboot.start()
            await reboot.rescan()
            XCTAssertNil(reboot.readModel.managedSkill(for: alpha))
            let found = reboot.readModel.matches(.init()).contains(.skill(alpha))
            XCTAssertEqual(found, discovered)
            XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
            XCTAssertEqual(reboot.reconciliationWriteOperationsCount, 0)
            XCTAssertEqual(try invocationTree(fixture.checkout), original)
            let retainedResult = try exitResult(model)
            recordLIB09Readback("受管结果 \(retainedResult.registration) · 重启重扫发现 \(found) · 剩余登记 \(after.managedSkills.map(\.directorySlug)) · 根 \(after.projectScanRoots.count) · 映射 \(after.sourceMappings.count) · 窗口 \(exitNotes(ui, ["已解除", "收起详情", "登记 ·", "重查"]))")
        }
    }

    @MainActor
    func testLIB09S5() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let project = fixture.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly, .antigravity: .manualOnly]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let target = fixture.projection(.codex, "alpha")
        let shared = project.appendingPathComponent(".agents/skills/dependent")
        await model.previewExit(.disableAll, for: alpha)
        _ = try exitReview(model)
        try fixture.link(target, at: shared)
        let changed = try invocationTree(fixture.directory)
        await model.confirmExit()
        let afterDrift = try exitAttention(model)
        XCTAssertTrue(afterDrift.recovery?.contains(shared.path) == true)
        let driftUI = try await exitWindowText(model, "S5-消费者变化阻断")
        XCTAssertTrue(driftUI.contains(try XCTUnwrap(afterDrift.recovery)) && driftUI.contains("重查"), driftUI)
        XCTAssertEqual(try invocationTree(fixture.directory), changed)
        await model.confirmExit()
        XCTAssertEqual(try invocationTree(fixture.directory), changed)
        XCTAssertTrue(fixture.exists(shared.appendingPathComponent("SKILL.md")))
        await model.previewExit(.disable(.antigravity), for: alpha)
        XCTAssertEqual(try exitReview(model).impact.scope.selected, [.antigravity])
        await model.previewExit(.release, for: alpha)
        XCTAssertEqual(try exitAttention(model).registration, .unchanged)
        try FileManager.default.removeItem(at: shared)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        await model.recheckExit()
        let revised = try exitReview(model)
        XCTAssertTrue(revised.impact.scope.affected.contains { $0.asFoundPath == shared.path })
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let bytes = try Data(contentsOf: marker)
        try bytes.write(to: marker, options: .atomic)
        let marked = try invocationTree(fixture.directory)
        await model.confirmExit()
        let markerDrift = try exitAttention(model)
        XCTAssertEqual(try invocationTree(fixture.directory), marked)
        recordLIB09Readback("消费者变化 \(afterDrift.recovery ?? "") · 分离后计划宿主 \(revised.impact.hosts.keys.sorted()) · 标记换件 \(markerDrift.recovery ?? "") · 窗口直接显示恢复与重查")
    }

    @MainActor
    func testLIB09S6() async throws {
        for intent in [ExitIntent.disable(.codex), .release] {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let project = fixture.directory.appendingPathComponent("project")
            let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
            let workspace = project.appendingPathComponent(".agents/skills/alpha")
            let copy = project.appendingPathComponent(".claude/skills/alpha")
            let original = fixture.checkout.appendingPathComponent("alpha")
            let pi = fixture.home.appendingPathComponent(".pi/agent/extensions/pagugu-visibility/index.ts")
            let unknown = fixture.home.appendingPathComponent(".codex/config.toml")
            try fixture.link(original, at: shared)
            try fixture.link(original, at: workspace)
            try fixture.writeSkill("alpha", body: "独立项目副本", at: copy.appendingPathComponent("SKILL.md"))
            try fixture.write("export const PAGUGU_PI_EXTENSION_VERSION = '1';", at: pi)
            try fixture.write("[[skills.config]]\nenabled = false\n", at: unknown)
            try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [project], checkout: fixture.checkout)
            let model = fixture.model()
            await model.start()
            let before = try invocationTree(project)
            await model.previewExit(intent, for: alpha)
            await model.confirmExit()
            let result = try exitResult(model)
            let retained = try XCTUnwrap(result.withdrawal).hosts.values.joined().compactMap { outcome -> EntryImpact? in
                if case .retained(let entry, _) = outcome { entry } else { nil }
            }
            XCTAssertTrue(retained.contains { $0.asFoundPath == shared.path })
            XCTAssertTrue(retained.contains { $0.asFoundPath == workspace.path })
            let independentCopy = try XCTUnwrap(retained.first { $0.asFoundPath == copy.path })
            XCTAssertNotEqual(independentCopy.identity, alpha)
            XCTAssertEqual(try fixture.linkTarget(shared), original.path)
            XCTAssertEqual(try invocationTree(project), before)
            let ui = try await exitWindowText(model, "S6-独立入口与旧线索-\(intent)")
            let warning = exitNotes(ui, ["仍可能经"])
            XCTAssertTrue(warning.contains("仍可能经 2 个独立入口调用 alpha") && !warning.contains("Pagugu"), ui)
            XCTAssertTrue(ui.contains(shared.path) && ui.contains(workspace.path), ui)
            XCTAssertTrue(ui.contains(copy.path) && ui.contains("同名独立副本 · 不属于 alpha"), ui)
            XCTAssertTrue(ui.contains(unknown.path) && ui.contains(pi.path) && ui.contains("宿主级旧线索 · Pi"), ui)
            let piHint = try XCTUnwrap(result.inventory.entries.first { $0.asFoundPath == pi.path })
            XCTAssertNil(piHint.identity)
            XCTAssertEqual(piHint.hostImpacts.first?.authority, .verified(.external("Pagugu")))
            let unknownHint = try XCTUnwrap(result.inventory.entries.first { $0.asFoundPath == unknown.path })
            XCTAssertNil(unknownHint.identity)
            guard case .unknown = unknownHint.hostImpacts.first?.authority else { return XCTFail("旧配置必须显示 Unknown") }
            let report = model.readModel.surface(for: .skill(alpha), in: .init(host: .codex, version: nil, workspace: "", mode: nil), observations: [])
            let dimensions = [report.firstRequest, report.indexDiscovery, report.nativeCall]
            for observation in dimensions {
                guard case .unknown = observation else { return XCTFail("未测调用面必须显示 Unknown") }
            }
            recordLIB09Readback("\(intent) · 残留 \(retained.map(\.asFoundPath)) · Pi 旧扩展 \(String(describing: piHint.hostImpacts.first?.authority)) · 三项 \(dimensions) · 窗口 \(exitNotes(ui, ["已停用", "已撤回", "已解除", "仍可能经", "同名独立副本", "宿主级旧线索"]))")
        }
    }

    @MainActor
    func testLIB09S7() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed, .antigravity: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let source = fixture.checkout.appendingPathComponent("alpha")
        let resource = source.appendingPathComponent("notes.txt")
        try fixture.write("原件资源", at: resource)
        let initial = fixture.model()
        await initial.start()
        let target = fixture.projection(.codex, "alpha")
        let body = target.appendingPathComponent("SKILL.md")
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let validBody = try Data(contentsOf: body)
        let validMarker = try Data(contentsOf: marker)
        let savedRow = try Data(contentsOf: fixture.index(.codex, "catalog.tsv"))
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let validRule = try Data(contentsOf: rule)
        try fixture.writeSkill("alpha", body: "本地编辑", at: body)
        await initial.previewExit(.disable(.codex), for: alpha)
        let modified = try XCTUnwrap(exitAttention(initial).recovery)
        XCTAssertTrue(modified.contains("正文已修改"))
        let reboot = fixture.model()
        await reboot.start()
        XCTAssertTrue(try fixture.text(body).contains("本地编辑"))
        XCTAssertEqual(try Data(contentsOf: marker), validMarker)
        XCTAssertEqual(try Data(contentsOf: fixture.index(.codex, "catalog.tsv")), savedRow)
        XCTAssertEqual(try Data(contentsOf: rule), validRule)

        var oldMarker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: validMarker)
        oldMarker.generatedBodySHA256 = nil
        let oldBytes = try JSONEncoder().encode(oldMarker)
        try oldBytes.write(to: marker)
        await reboot.previewExit(.disable(.codex), for: alpha)
        let unverified = try XCTUnwrap(exitAttention(reboot).recovery)
        XCTAssertTrue(unverified.contains("无法核实投影正文"))
        try validBody.write(to: body)
        let extra = target.appendingPathComponent("extra")
        try fixture.write("额外文件", at: extra)
        await reboot.recheckExit()
        let extraIssue = try XCTUnwrap(exitAttention(reboot).recovery)
        try FileManager.default.removeItem(at: extra)
        let link = target.appendingPathComponent("notes.txt")
        try FileManager.default.removeItem(at: link)
        try fixture.link(source, at: link)
        await reboot.recheckExit()
        let linkIssue = try XCTUnwrap(exitAttention(reboot).recovery)
        try FileManager.default.removeItem(at: link)
        try fixture.link(resource, at: link)
        let before = try invocationTree(fixture.directory)
        await reboot.recheckExit()
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        XCTAssertEqual(try Data(contentsOf: marker), oldBytes)
        _ = try exitReview(reboot)

        let patched = String(decoding: validRule, as: UTF8.self).replacingOccurrences(of: "需要为当前任务", with: "手改：需要为当前任务")
        try fixture.write(patched, at: rule)
        await reboot.previewExit(.disable(.antigravity), for: alpha)
        let changedRule = try XCTUnwrap(exitAttention(reboot).recovery)
        XCTAssertTrue(changedRule.contains(rule.path))
        let ruleReboot = fixture.model()
        await ruleReboot.start()
        XCTAssertEqual(try fixture.text(rule), patched)
        try validRule.write(to: rule)
        try validMarker.write(to: marker)
        try fixture.writeSkill("alpha", body: "只改上游", at: source.appendingPathComponent("SKILL.md"))
        await reboot.rescan()
        XCTAssertTrue(try fixture.text(body).contains("只改上游"))
        recordLIB09Readback([modified, unverified, extraIssue, linkIssue, changedRule, try fixture.text(body)].joined(separator: "\n"))
    }

    @MainActor
    func testLIB09S8() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .indexed, .antigravity: .indexed], beta: [.codex: .indexed, .antigravity: .indexed]
        ], roots: [], checkout: fixture.checkout)
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let user = "我的规则\r\n\r\n"
        try fixture.write(user, at: rule)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: rule.path)
        let model = fixture.model()
        await model.start()
        await model.setIndexMode(.cliTop5, for: .antigravity)
        let ruleWithBoth = try Data(contentsOf: rule)
        for host in [AgentHost.codex, .antigravity] {
            try fixture.writeSkill("beta", body: "B 的保留编辑", at: fixture.projection(host, "beta").appendingPathComponent("SKILL.md"))
        }
        await model.previewExit(.release, for: alpha)
        await model.confirmExit()
        XCTAssertEqual(try exitResult(model).registration, .released)
        let catalog = try fixture.text(fixture.index(.codex, "catalog.tsv"))
        XCTAssertTrue(catalog.contains(fixture.projection(.codex, "beta").path))
        XCTAssertFalse(catalog.contains(fixture.projection(.codex, "alpha").path))
        XCTAssertEqual(try Data(contentsOf: rule), ruleWithBoth)
        let search = Process()
        search.executableURL = fixture.index(.antigravity, "search")
        search.currentDirectoryURL = fixture.index(.antigravity, "index.json").deletingLastPathComponent()
        search.arguments = ["beta"]
        let pipe = Pipe()
        search.standardOutput = pipe
        try search.run()
        let hits = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        search.waitUntilExit()
        XCTAssertEqual(search.terminationStatus, 0)
        XCTAssertEqual(hits, fixture.projection(.antigravity, "beta").path + "/SKILL.md\n")
        XCTAssertTrue(try fixture.text(fixture.projection(.antigravity, "beta").appendingPathComponent("SKILL.md")).contains("B 的保留编辑"))

        for host in [AgentHost.codex, .antigravity] {
            let source = fixture.checkout.appendingPathComponent("beta/SKILL.md")
            let rendered = try SkillMarkdown(at: source).rendered(setting: "disable-model-invocation", to: "true")
            try rendered.write(to: fixture.projection(host, "beta").appendingPathComponent("SKILL.md"))
        }
        await model.previewExit(.disableAll, for: beta)
        await model.confirmExit()
        XCTAssertEqual(try exitResult(model).registration, .disabled([.codex, .antigravity]))
        XCTAssertEqual(try fixture.text(rule), user)
        let permissions = try FileManager.default.attributesOfItem(atPath: rule.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o640)
        XCTAssertFalse(fixture.exists(fixture.index(.antigravity, "index.json")))
        XCTAssertFalse(fixture.exists(fixture.index(.codex, "catalog.tsv")))
        recordLIB09Readback("静态表 \(catalog) · CLI \(hits) · 末项后规则字节 \(Array(try Data(contentsOf: rule))) · 权限 \(String(describing: permissions))")
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB09S9() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let project = fixture.directory.appendingPathComponent("project")
        let original = fixture.checkout.appendingPathComponent("alpha")
        let workspace = project.appendingPathComponent(".agents/skills/alpha")
        let independent = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(original, at: independent)
        try fixture.link(original, at: workspace)
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .disabled], beta: [.codex: .indexed]
        ], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let fm = FileManager.default
        let table = fixture.index(.codex, "catalog.tsv")
        let bytes = try Data(contentsOf: table)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: table.path)
        let dataBefore = try Data(contentsOf: fixture.registry)
        await model.previewExit(.release, for: alpha)
        let unread = try exitAttention(model)
        XCTAssertEqual(try Data(contentsOf: fixture.registry), dataBefore)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: table.path)
        XCTAssertEqual(try Data(contentsOf: table), bytes)
        try fixture.write("损坏行", at: table)
        let broken = try invocationTree(fixture.directory)
        await model.recheckExit()
        let invalid = try exitAttention(model)
        XCTAssertEqual(try invocationTree(fixture.directory), broken)
        try bytes.write(to: table)

        let target = fixture.projection(.codex, "alpha")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: alpha.sourceKey.registryValue, repositoryRelativePath: "alpha",
                                            upstreamCheckoutCanonicalPath: fixture.checkout.path)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try JSONEncoder().encode(marker).write(to: target.appendingPathComponent(ManagedOwnershipMarker.fileName))
        let missingBody = target.appendingPathComponent("SKILL.md").path
        let betaRows = try SkillIndexArtifact(bytes: bytes, mode: .catalog).rows
        let alphaRow = SkillIndexRow(name: "alpha", description: "正文缺失", skill_md_path: missingBody)
        try SkillIndexArtifact.encode([alphaRow] + betaRows, as: .catalog).write(to: table)
        let incomplete = try invocationTree(fixture.directory)
        await model.recheckExit()
        let noBody = try exitAttention(model)
        let retained = try XCTUnwrap(noBody.inventory.entries.first { $0.kind == .indexRow(missingBody) })
        XCTAssertNil(retained.canonicalTarget)
        XCTAssertNil(noBody.inventory.entries.first { $0.asFoundPath == target.path }?.canonicalTarget)
        XCTAssertEqual(try invocationTree(fixture.directory), incomplete)
        try fm.removeItem(at: target)
        try bytes.write(to: table)

        let orphan = fixture.home.appendingPathComponent(".agents/skills/orphan")
        try fixture.writeSkill("alpha", at: orphan.appendingPathComponent("SKILL.md"))
        try JSONEncoder().encode(marker).write(to: orphan.appendingPathComponent(ManagedOwnershipMarker.fileName))
        let orphaned = try invocationTree(fixture.directory)
        await model.recheckExit()
        let rootMarker = try exitAttention(model)
        XCTAssertTrue(rootMarker.recovery?.contains(orphan.path) == true)
        let markerUI = try await exitWindowText(model, "S9-根标记阻断")
        XCTAssertTrue(markerUI.contains(try XCTUnwrap(rootMarker.recovery)) && markerUI.contains("重查"), markerUI)
        XCTAssertEqual(try invocationTree(fixture.directory), orphaned)
        try fm.removeItem(at: orphan)
        await model.recheckExit()
        let safe = try exitReview(model)
        XCTAssertTrue(exitChanges(safe).isEmpty)
        XCTAssertTrue(safe.impact.scope.affected.contains { $0.asFoundPath == workspace.path })
        XCTAssertTrue(safe.impact.scope.affected.contains { $0.asFoundPath == independent.path })
        model.cancelExit()

        let other = try makeFixture()
        let a = other.localIdentity("alpha")
        let b = other.localIdentity("beta")
        let oldA = exitRecord(other, "alpha", slug: "slot")
        let oldB = exitRecord(other, "beta", slug: "slot")
        try await writeExitDocument(other, levels: [a: [.codex: .disabled], b: [.codex: .manualOnly]], records: [oldA, oldB])
        let collision = other.model()
        await collision.start()
        let before = try invocationTree(other.directory)
        await collision.previewExit(.release, for: a)
        let foreign = try exitAttention(collision)
        let occupied = try XCTUnwrap(foreign.inventory.entries.first { $0.asFoundPath == other.projection(.codex, "slot").path })
        XCTAssertEqual(occupied.identity, b)
        XCTAssertEqual(Set(occupied.registrations.map(\.identity)), [a, b])
        XCTAssertEqual(try invocationTree(other.directory), before)
        recordLIB09Readback([unread.recovery, invalid.recovery, noBody.recovery, rootMarker.recovery, foreign.recovery]
            .compactMap { $0 }.joined(separator: "\n") + "\n独立入口 \(safe.impact.scope.affected.map(\.asFoundPath)) · 待撤 \(exitChanges(safe).count) · 窗口直接显示阻断定位与重查")
    }

    @MainActor
    func testLIB09S10() async throws {
        let fm = FileManager.default
        for arm in ["无产物", "未读", "未设档", "仍启用", "待交接", "残留", "另一个检出", "规则段残留", "父路径受阻"] {
            let fixture = try makeFixture()
            let original = fixture.checkout.appendingPathComponent("alpha")
            let link = fixture.home.appendingPathComponent(".agents/skills/alpha")
            let disk = ProjectionDisk(home: fixture.home)
            try fixture.link(original, at: link)
            let same = try XCTUnwrap(disk.sharedLink(at: link.path, pointingTo: original.path))
            var roots: [ProjectScanRootRecord] = []
            let identity: SkillIdentity
            if arm == "另一个检出" {
                let other = fixture.directory.appendingPathComponent("other")
                let remote = "https://example.invalid/fixtures/library.git"
                try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
                try fixture.git(["clone", "--local", fixture.checkout.path, other.path], at: fixture.directory)
                try fixture.git(["remote", "set-url", "origin", remote], at: other)
                identity = .init(sourceKey: try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote)), repositoryRelativePath: "alpha")
                roots = [.init(canonicalPath: other.path, asFoundPath: other.path)]
            } else {
                identity = fixture.localIdentity("alpha")
            }
            let hosts: [AgentHost: ExposureLevel] = switch arm {
            case "未设档": [:]
            case "规则段残留", "父路径受阻": [.antigravity: .disabled]
            case "仍启用", "残留": [.codex: .indexed]
            default: [.codex: .disabled]
            }
            let record = ManagedSkillRecord(
                skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: "alpha",
                upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "alpha",
                confirmedSharedLinks: arm == "待交接" ? [same] : nil
            )
            let parked = fixture.directory.appendingPathComponent("parked")
            if arm != "残留" { try fm.moveItem(at: fixture.checkout, to: parked) }
            try await writeExitDocument(fixture, levels: [identity: hosts], records: [record], roots: roots)
            let active = fixture.model()
            await active.start()
            if arm == "残留" {
                try fm.moveItem(at: fixture.checkout, to: parked)
                let current = try await exitDocument(fixture)
                var disabled = current
                disabled.visibilityClaims = [VisibilityClaim(
                    skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: "alpha", host: .codex, exposureLevel: .disabled
                )]
                let replacement = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
                _ = await replacement.loadRegistry()
                try await replacement.saveRegistry(disabled)
            }
            let model = fixture.model()
            await model.start()
            XCTAssertEqual(model.readModel.managedSkill(for: identity)?.upstreamSkillCanonicalPath, original.path)
            let profile = try XCTUnwrap(HostProfiles.all.first { $0.host == .antigravity })
            let rule = try XCTUnwrap(DiscoveryRuleImpact(profile: profile, home: fixture.home))
            let parent = rule.file.deletingLastPathComponent()
            if arm == "规则段残留" {
                try fixture.write("用户规则\n", at: rule.file)
                _ = try DiscoveryRule.reconcile(rule, wantsRule: true)
                XCTAssertFalse(fixture.exists(rule.indexEntry.deletingLastPathComponent()))
            } else if arm == "父路径受阻" {
                try fixture.write("占用父路径", at: parent)
            }
            if arm == "未读" {
                let badIndex = fixture.index(.codex, "catalog.tsv")
                try fixture.write("读不到的表", at: badIndex)
                try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: badIndex.path)
                defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: badIndex.path) }
                await model.previewExit(.release, for: identity)
                await model.recheckExit()
                let report = try exitAttention(model)
                XCTAssertEqual(report.registration, .unchanged)
                XCTAssertTrue(report.recovery?.contains("索引") == true)
                XCTAssertEqual(try fixture.linkTarget(link), original.path)
                recordLIB09Readback("\(arm) · \(report.recovery ?? "") · \(report.registration)")
                continue
            }

            let before = try invocationTree(fixture.home)
            let bytes = try Data(contentsOf: fixture.registry)
            await model.previewExit(.release, for: identity)
            await model.recheckExit()
            if arm == "无产物" {
                let review = try exitReview(model)
                XCTAssertTrue(exitChanges(review).isEmpty)
                XCTAssertTrue(review.inventory.originals.contains { $0.path == original.path && !$0.isAvailable })
                XCTAssertTrue(review.impact.scope.affected.contains { $0.asFoundPath == link.path })
                let lostUI = try await exitWindowText(model, "S10-原件失联解除预览")
                XCTAssertTrue(lostUI.contains("确认后将失去 alpha 在 \(original.path) 的登记定位和自动维护。") && lostUI.contains("确认解除管理"), lostUI)
                XCTAssertTrue(lostUI.contains("1 个独立旧入口保持原样") && lostUI.contains(link.path), lostUI)
                await model.confirmExit()
                let result = try exitResult(model)
                XCTAssertEqual(result.registration, .released)
                let releasedUI = try await exitWindowText(model, "S10-原件失联解除结果")
                XCTAssertTrue(releasedUI.contains("已解除 alpha 的管理，原件仍失联。") && releasedUI.contains(link.path), releasedUI)
                XCTAssertTrue(releasedUI.contains("1 个旧入口仍断开") && !releasedUI.contains("原件已保留"), releasedUI)
                let document = try await exitDocument(fixture)
                XCTAssertTrue(document.managedSkills.isEmpty)
                XCTAssertTrue(document.visibilityClaims.isEmpty)
                let reboot = fixture.model()
                await reboot.start()
                XCTAssertNil(reboot.readModel.managedSkill(for: identity))
                XCTAssertEqual(reboot.reconciliationWriteOperationsCount, 0)
                recordLIB09Readback("\(arm) · 原件 \(review.inventory.originals.map(\.path)) · 旧链 \(try fixture.linkTarget(link)) · \(result.registration) · 预览 \(exitNotes(lostUI, ["将失去", "独立旧入口"])) · 结果 \(exitNotes(releasedUI, ["已解除", "断开"]))")
            } else {
                let report = try exitAttention(model)
                let blockedUI = try await exitWindowText(model, "S10-\(arm)")
                XCTAssertTrue(blockedUI.contains(try XCTUnwrap(report.recovery)), blockedUI)
                await model.confirmExit()
                XCTAssertEqual(try Data(contentsOf: fixture.registry), bytes)
                XCTAssertEqual(report.registration, .unchanged)
                if arm == "残留" {
                    XCTAssertTrue(fixture.exists(fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md")))
                    XCTAssertTrue(try fixture.text(fixture.index(.codex, "catalog.tsv")).contains("/alpha/SKILL.md"))
                }
                if arm == "规则段残留" {
                    let entry = try XCTUnwrap(report.inventory.entries.first { $0.kind == .ruleSegment })
                    XCTAssertEqual(entry.hostImpacts.map(\.authority), [.verified(.reefward)])
                    XCTAssertNil(entry.canonicalTarget)
                    XCTAssertEqual(report.inventory.indexes[.antigravity]?.coverage, .notGenerated)
                    XCTAssertTrue(report.recovery?.contains(rule.file.path) == true)
                } else if arm == "父路径受阻" {
                    let path = fixture.projection(.antigravity, "alpha").path
                    let entry = try XCTUnwrap(report.inventory.entries.first { $0.asFoundPath == path })
                    XCTAssertEqual(entry.expectedHosts, [.antigravity])
                    XCTAssertTrue(entry.hostImpacts.isEmpty)
                    XCTAssertTrue(report.recovery?.contains(parent.path) == true)
                }
                recordLIB09Readback("\(arm) · \(report.recovery ?? "") · \(report.registration) · 窗口恢复可见 \(blockedUI.contains(report.recovery ?? "-"))")
            }
            XCTAssertEqual(try invocationTree(fixture.home), before)
            XCTAssertEqual(try fixture.linkTarget(link), original.path)
            if arm == "父路径受阻" {
                try fm.removeItem(at: parent)
                let restored = try invocationTree(fixture.home)
                await model.recheckExit()
                XCTAssertTrue(try exitChanges(exitReview(model)).isEmpty)
                XCTAssertEqual(try Data(contentsOf: fixture.registry), bytes)
                XCTAssertEqual(try invocationTree(fixture.home), restored)
                recordLIB09Readback("恢复父路径 · 已证无索引与规则段 · 重查可确认 · 待撤 0")
            }
        }

        for mode in SkillIndexMode.allCases {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let original = fixture.checkout.appendingPathComponent("alpha")
            let target = original.appendingPathComponent("SKILL.md").path
            let link = fixture.home.appendingPathComponent(".agents/skills/alpha")
            try fixture.link(original, at: link)
            try fm.moveItem(at: original, to: fixture.directory.appendingPathComponent("parked"))
            try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .disabled], beta: [.codex: .indexed]],
                                             roots: [], checkout: fixture.checkout)
            let model = fixture.model()
            await model.start()
            if mode != .catalog { await model.setIndexMode(mode, for: .codex) }

            let index = fixture.index(.codex, mode.dataFileName)
            let betaRows = try SkillIndexArtifact(bytes: Data(contentsOf: index), mode: mode).rows
            XCTAssertEqual(betaRows.map(\.skill_md_path), [fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path])
            XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
            let registry = try Data(contentsOf: fixture.registry)

            for related in [false, true] {
                if related {
                    let row = SkillIndexRow(name: "alpha", description: "失联原件", skill_md_path: target)
                    try SkillIndexArtifact.encode([row] + betaRows, as: mode).write(to: index)
                }
                let before = try invocationTree(fixture.home)
                for recheck in [false, true] {
                    let stage = "\(mode) · \(related ? "alpha + beta" : "beta") · \(recheck ? "重查" : "预览")"
                    if recheck { await model.recheckExit() } else { await model.previewExit(.release, for: alpha) }

                    let registryUnchanged = try Data(contentsOf: fixture.registry) == registry
                    let homeUnchanged = try invocationTree(fixture.home) == before
                    XCTAssertTrue(registryUnchanged && homeUnchanged, stage)
                    let phase: String
                    let inventory: EntryInventory
                    switch model.exitPhase {
                    case .review(let preview):
                        XCTAssertFalse(related, "\(stage) · 关联索引行存在时须阻断")
                        XCTAssertTrue(exitChanges(preview).isEmpty, stage)
                        phase = "可确认 · 待撤 \(exitChanges(preview).count)"
                        inventory = preview.inventory
                    case .attention(let report):
                        XCTAssertTrue(related, stage)
                        XCTAssertEqual(report.registration, .unchanged, stage)
                        let recovery = try XCTUnwrap(report.recovery)
                        XCTAssertTrue(recovery.contains("索引") && recovery.contains(index.path) && recovery.contains(target), stage)
                        XCTAssertTrue(recovery.contains("恢复同一原件") && recovery.contains("重查"), stage)
                        phase = "阻断 · \(recovery.replacingOccurrences(of: fixture.directory.path, with: "<fixture>"))"
                        inventory = report.inventory
                    default:
                        XCTFail("\(stage) · 缺少退出结果")
                        continue
                    }
                    XCTAssertEqual(inventory.indexes[.codex]?.actualMode, mode, stage)
                    XCTAssertEqual(inventory.entries.contains { $0.kind == .indexRow(target) && $0.asFoundPath == index.path }, related, stage)
                    XCTAssertTrue(inventory.originals.contains { $0.path == original.path && $0.isRegistered && !$0.isAvailable }, stage)
                    recordLIB09Readback("\(stage) · \(phase) · 登记保留 \(registryUnchanged) · 全表与宿主实物保留 \(homeUnchanged)")
                }
            }
        }
    }

    @MainActor
    func testLIB09S11() async throws {
        for rebuild in [false, true] {
            for saveFails in [false, true] {
                let fixture = try makeFixture()
                let alpha = fixture.localIdentity("alpha")
                let beta = fixture.localIdentity("beta")
                try await seedInvocationRegistry(fixture, levels: [
                    alpha: [.codex: .manualOnly, .pi: .indexed], beta: [.pi: .indexed]
                ], roots: [], checkout: fixture.checkout)
                let reject = fixture.directory.appendingPathComponent("reject")
                let model = fixture.model(persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()) {
                    if FileManager.default.fileExists(atPath: reject.path) { throw CocoaError(.fileWriteOutOfSpace) }
                })
                await model.start()
                let piIndex = fixture.index(.pi, "catalog.tsv").deletingLastPathComponent()
                let old = try Data(contentsOf: fixture.registry)
                if saveFails {
                    try fixture.write("拒写登记", at: reject)
                } else {
                    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: piIndex.path)
                }
                await model.previewExit(.release, for: alpha)
                XCTAssertEqual(try exitChanges(exitReview(model)).count, 3)
                await model.confirmExit()
                let failure = try exitAttention(model)
                XCTAssertEqual(failure.registration, .unchanged)
                let outcomes = try XCTUnwrap(failure.withdrawal).hosts
                let failureUI = try await exitWindowText(model, "S11-\(saveFails ? "登记拒写" : "次宿主拒写")")
                XCTAssertTrue(failureUI.contains(try XCTUnwrap(failure.recovery)) && failureUI.contains("重查"), failureUI)
                XCTAssertTrue(failureUI.contains("已撤回"), failureUI)
                XCTAssertEqual(failureUI.contains("未执行"), !saveFails, failureUI)
                XCTAssertEqual(try Data(contentsOf: fixture.registry), old)
                XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost, [.codex: .manualOnly, .pi: .indexed])
                XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
                XCTAssertEqual(fixture.exists(fixture.projection(.pi, "alpha")), !saveFails)
                XCTAssertEqual(outcomes.values.joined().filter { if case .withdrawn = $0 { true } else { false } }.count, saveFails ? 3 : 1)
                XCTAssertEqual(outcomes.values.joined().filter { if case .notExecuted = $0 { true } else { false } }.count, saveFails ? 0 : 1)
                if saveFails {
                    try FileManager.default.removeItem(at: reject)
                } else {
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piIndex.path)
                }
                let recovery: AppModel
                if rebuild {
                    let reopened = fixture.model()
                    await reopened.start()
                    XCTAssertTrue(fixture.exists(fixture.projection(.codex, "alpha")))
                    XCTAssertTrue(fixture.exists(fixture.projection(.pi, "alpha")))
                    await reopened.previewExit(.release, for: alpha)
                    recovery = reopened
                } else {
                    recovery = model
                }
                let before = try invocationTree(fixture.directory)
                await recovery.recheckExit()
                let remaining = try exitChanges(exitReview(recovery))
                XCTAssertEqual(try invocationTree(fixture.directory), before)
                XCTAssertEqual(remaining.count, rebuild ? 3 : (saveFails ? 0 : 2))
                await recovery.confirmExit()
                let result = try exitResult(recovery)
                XCTAssertEqual(result.registration, .released)
                let after = try await exitDocument(fixture)
                XCTAssertEqual(after.managedSkills.map(\.directorySlug), ["beta"])
                XCTAssertTrue(try fixture.text(fixture.index(.pi, "catalog.tsv")).contains("/beta/SKILL.md"))
                recordLIB09Readback("\(saveFails ? "登记拒写" : "次宿主拒写") / \(rebuild ? "重启" : "直接") · 实际 \(outcomes) · 待撤 \(remaining.map(\.asFoundPath)) · 登记 \(after.managedSkills.map(\.directorySlug)) · 窗口逐项已撤/未执行与恢复可见")
            }
        }
    }

    @MainActor
    func testLIB09S12() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly]], roots: [], checkout: fixture.checkout)
        let inspector = InvocationGitInspector()
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        let model = AppModel(homeDirectory: fixture.home, persistence: persistence, gitInspector: inspector)
        await model.start()
        await model.previewExit(.release, for: alpha)
        _ = try exitReview(model)
        let before = try invocationTree(fixture.directory)
        await inspector.pauseInspection(at: fixture.checkout.path)
        let confirming = Task { await model.confirmExit() }
        await inspector.waitForPause()
        await model.confirmExit()
        let updated = await model.setExposureLevel(.indexed, for: alpha, host: .codex)
        XCTAssertFalse(updated)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        await model.previewExit(.disable(.codex), for: fixture.localIdentity("beta"))
        await inspector.resumeInspection()
        await confirming.value
        XCTAssertNil(model.exitPhase)
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        await model.previewExit(.release, for: alpha)
        let external = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        guard case .ready(var document) = await external.loadRegistry() else { return XCTFail("隔离登记不可读") }
        document.indexModes[.pi] = .cliTop5
        try await external.saveRegistry(document)
        let drift = try invocationTree(fixture.directory)
        await model.confirmExit()
        let blocked = try exitAttention(model)
        XCTAssertTrue(blocked.recovery?.contains("外部修改") == true)
        XCTAssertEqual(try invocationTree(fixture.directory), drift)

        let data = fixture.registry.deletingLastPathComponent()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path) }
        let unread = fixture.model(persistence: Persistence(directoryURL: data) {
            let pending = try FileManager.default.contentsOfDirectory(at: data, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix(".registry.json.") }
            guard let pending else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: pending.path)
            try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: data.path)
        })
        await unread.start()
        await unread.previewExit(.release, for: alpha)
        await unread.confirmExit()
        let awaiting = try exitAttention(unread)
        XCTAssertEqual(awaiting.registration, .unverified)
        XCTAssertTrue(awaiting.recovery?.contains("暂不可读") == true)
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        await unread.recheckExit()
        XCTAssertEqual(try exitAttention(unread).registration, .unverified)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.registry.path)
        let durable = try await exitDocument(fixture)
        XCTAssertTrue(durable.managedSkills.isEmpty)
        XCTAssertTrue(durable.visibilityClaims.isEmpty)
        let after = try invocationTree(fixture.directory)
        await unread.recheckExit()
        let read = try exitResult(unread)
        XCTAssertEqual(read.registration, .released)
        await unread.confirmExit()
        XCTAssertNil(unread.readModel.managedSkill(for: alpha))
        XCTAssertEqual(try invocationTree(fixture.directory), after)
        recordLIB09Readback("争用改档 \(updated) · 登记漂移 \(blocked.recovery ?? "") · 落盘待核 \(awaiting.registration) → \(read.registration) · 磁盘登记 \(durable.managedSkills.count)")
    }

    @MainActor
    func testLIB09S13() async throws {
        for arm in ["单停", "全停", "拒写", "竞争", "未退出"] {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let fm = FileManager.default
            let shared = fixture.home.appendingPathComponent(".agents/skills/exit-shared")
            let archived = fixture.directory.appendingPathComponent("old-link")
            let a = fixture.checkout.appendingPathComponent("alpha")
            let b = fixture.checkout.appendingPathComponent("beta")
            let disk = ProjectionDisk(home: fixture.home)
            try fixture.link(b, at: shared)
            let stale = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: b.path))
            try fm.removeItem(at: shared)
            try fixture.link(a, at: shared)
            let live = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: a.path))
            XCTAssertNotEqual(live, stale)
            let aRecord = exitRecord(fixture, "alpha", links: [live])
            let bRecord = exitRecord(fixture, "beta", links: [stale])
            var records = [aRecord, bRecord]
            var levels: [SkillIdentity: [AgentHost: ExposureLevel]] = [
                alpha: [.codex: .indexed, .antigravity: .indexed], beta: [.pi: .manualOnly]
            ]
            if arm == "竞争" {
                let alias = fixture.directory.appendingPathComponent("other")
                try fm.createDirectory(at: alias, withIntermediateDirectories: true)
                let different = SkillIdentity(sourceKey: .remoteURL("example.invalid/shared"), repositoryRelativePath: "alpha")
                records.append(ManagedSkillRecord(skillSourceKey: different.sourceKey.registryValue, repositoryRelativePath: "alpha",
                                                  upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "foreign",
                                                  confirmedSharedLinks: [live]))
                levels[different] = [.pi: .disabled]
            }
            try fm.moveItem(at: shared, to: archived)
            try await writeExitDocument(fixture, levels: levels, records: records)
            let model = arm == "拒写" ? fixture.model(persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()) {
                throw CocoaError(.fileWriteOutOfSpace)
            }) : fixture.model()
            await model.start()
            try fm.moveItem(at: archived, to: shared)
            XCTAssertEqual(try disk.sharedLink(at: shared.path, pointingTo: a.path), live)
            let intent: ExitIntent = arm == "全停" ? .disableAll : .disable(.codex)
            let before = try invocationTree(fixture.directory)
            await model.previewExit(intent, for: alpha)
            if arm == "竞争" {
                let issue = try exitAttention(model)
                XCTAssertTrue(issue.recovery?.contains(shared.path) == true, issue.recovery ?? "")
                await model.confirmExit()
                XCTAssertEqual(try invocationTree(fixture.directory), before)
                recordLIB09Readback("\(arm) · \(issue.recovery ?? "")")
                continue
            }
            let plan = try exitReview(model)
            XCTAssertEqual(plan.impact.endHandoffs, [live])
            XCTAssertTrue(plan.impact.hosts.values.joined().contains {
                if case .retain(let entry, _) = $0 { return entry.asFoundPath == shared.path && entry.hostImpacts.count == 3 }
                return false
            })
            let previewUI = try await exitWindowText(model, "S13-\(arm)预览")
            XCTAssertTrue(previewUI.contains("将结束此链接的移除授权，链接本身保留") && previewUI.contains(shared.path), previewUI)
            await model.recheckExit()
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            if arm == "未退出" {
                model.cancelExit()
            } else {
                await model.confirmExit()
            }
            var notes = exitNotes(previewUI, ["移除授权"])
            let durable = try await exitDocument(fixture)
            let oldA = try XCTUnwrap(durable.managedSkills.first { $0.directorySlug == "alpha" })
            let oldB = try XCTUnwrap(durable.managedSkills.first { $0.directorySlug == "beta" })
            XCTAssertEqual(oldB, bRecord)
            if arm == "拒写" {
                let report = try exitAttention(model)
                XCTAssertEqual(report.registration, .unchanged)
                XCTAssertEqual(report.handoffsMayStillRun, [live])
                let handoffUI = try await exitWindowText(model, "S13-拒写旧授权风险")
                XCTAssertTrue(handoffUI.contains(try XCTUnwrap(report.handoffRecovery)), handoffUI)
                XCTAssertTrue(handoffUI.contains("旧链接移除授权仍可能生效") && !handoffUI.contains("已结束此链接的移除授权"), handoffUI)
                notes = exitNotes(handoffUI, ["旧链接移除授权", "未完成"])
                let afterFailure = try invocationTree(fixture.directory)
                await model.recheckExit()
                XCTAssertEqual(try invocationTree(fixture.directory), afterFailure)
                XCTAssertEqual(try exitReview(model).impact.endHandoffs, [live])
            }
            let success = arm == "单停" || arm == "全停"
            if success {
                let result = try exitResult(model)
                XCTAssertTrue(result.handoffsMayStillRun.isEmpty)
                XCTAssertTrue(result.inventory.entries.contains { $0.asFoundPath == shared.path && $0.canonicalTarget == a.path })
                XCTAssertTrue(oldA.confirmedSharedLinks?.isEmpty == true)
                let resultUI = try await exitWindowText(model, "S13-\(arm)结果")
                XCTAssertTrue(resultUI.contains("已结束此链接的移除授权") && !resultUI.contains("仍可能生效"), resultUI)
                notes = exitNotes(resultUI, ["已停用", "已撤回", "移除授权", "仍可能经"])
            } else {
                XCTAssertEqual(oldA, aRecord)
            }
            let reopened = fixture.model()
            await reopened.start()
            await reopened.rescan()
            let current = try disk.sharedLink(at: shared.path, pointingTo: a.path)
            XCTAssertEqual(current, success ? live : nil)
            recordLIB09Readback("\(arm) · 读者 \(plan.impact.scope.affected.first { $0.asFoundPath == shared.path }?.hostImpacts.map(\.host) ?? []) · A/B 授权 \(oldA.confirmedSharedLinks?.count ?? 0)/\(oldB.confirmedSharedLinks?.count ?? 0) · 重启重扫同一实链 \(current == live) · 窗口 \(notes)")
        }
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    private func exitReview(_ model: AppModel) throws -> ExitPreview {
        guard case .review(let preview) = model.exitPhase else {
            let detail = if case .attention(let report) = model.exitPhase { report.recovery ?? "" } else { "" }
            throw ExitScenarioFailure(message: "需要可确认的预览。\(detail)")
        }
        return preview
    }

    @MainActor
    private func exitAttention(_ model: AppModel) throws -> ExitReport {
        guard case .attention(let report) = model.exitPhase else {
            throw ExitScenarioFailure(message: "需要退出阻断或恢复结果。")
        }
        return report
    }

    @MainActor
    private func exitResult(_ model: AppModel) throws -> ExitReport {
        guard case .finished(let report) = model.exitPhase else {
            let detail = if case .attention(let report) = model.exitPhase {
                "\(report.recovery ?? "") \(String(describing: report.withdrawal))"
            } else { "" }
            throw ExitScenarioFailure(message: "需要已完成的退出结果。\(detail)")
        }
        return report
    }

    private struct ExitScenarioFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func exitChanges(_ preview: ExitPreview) -> [EntryImpact] {
        preview.impact.hosts.values.joined().compactMap { item in
            if case .withdraw(let entry) = item { entry } else { nil }
        }
    }

    private func exitRecord(
        _ fixture: Fixture, _ skill: String, slug: String? = nil, links: [ManagedSkillRecord.ConfirmedSharedLink]? = nil
    ) -> ManagedSkillRecord {
        ManagedSkillRecord(skillSourceKey: fixture.localIdentity(skill).sourceKey.registryValue, repositoryRelativePath: skill,
                           upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: slug ?? skill, confirmedSharedLinks: links)
    }

    @MainActor
    private func exitDocument(_ fixture: Fixture) async throws -> RegistryDocument {
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        guard case .ready(let document) = await persistence.loadRegistry() else {
            throw ExitScenarioFailure(message: "需要可读回的隔离登记。")
        }
        return document
    }

    @MainActor
    private func writeExitDocument(
        _ fixture: Fixture, levels: [SkillIdentity: [AgentHost: ExposureLevel]], records: [ManagedSkillRecord],
        roots: [ProjectScanRootRecord] = []
    ) async throws {
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: 3, projectScanRoots: roots, sourceMappings: [:], checkoutObservations: [:], managedSkills: records,
            visibilityClaims: levels.flatMap { identity, hosts in
                hosts.map { host, level in
                    VisibilityClaim(skillSourceKey: identity.sourceKey.registryValue,
                                    repositoryRelativePath: identity.repositoryRelativePath, host: host, exposureLevel: level)
                }
            }
        ))
    }
}
