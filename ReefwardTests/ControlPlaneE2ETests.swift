import Darwin
import SQLite3
import SwiftUI
import XCTest
@testable import Reefward

final class ControlPlaneE2ETests: XCTestCase {
    @MainActor
    func testMainWindowSharedTakeoverAndHostControls() async throws {
        let fixture = try makeFixture()
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        let markdown = upstream.appendingPathComponent("SKILL.md")
        try fixture.write("---\nname: alpha\ndescription: >-\n  共享安装示例\n  描述续行\n---\n# 使用说明\n\n- 打开 **参考文件**\n", at: markdown)
        try fixture.write("参考文本", at: upstream.appendingPathComponent("guide.txt"))
        try fixture.commit("Add reader files", at: fixture.checkout)
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let before = try Data(contentsOf: markdown)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }
        let host = driver.host

        func find(_ label: String) -> NSObject? {
            func descend(_ node: NSObject) -> NSObject? {
                let values = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
                    node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
                }
                if values.contains(label) { return node }
                let count = node.accessibilityArrayAttributeCount(.children)
                for case let child as NSObject in node.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count) {
                    if let match = descend(child) { return match }
                }
                return nil
            }
            return descend(host)
        }

        func element(_ label: String, enabled: Bool = false) async throws -> NSObject {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if let match = find(label), !enabled || (match as AnyObject).isAccessibilityEnabled?() == true {
                    return match
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "ReefwardWindow", code: 1, userInfo: [NSLocalizedDescriptionKey: "窗口未出现可用控件「\(label)」"])
        }

        func press(_ label: String) async throws {
            let control = try await element(label, enabled: true)
            XCTAssertEqual((control as AnyObject).accessibilityPerformPress?(), true, label)
        }

        func attach(_ name: String) throws {
            host.display()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        _ = try await element("欢迎使用 Reefward")
        try attach("初次发现空态")
        try fixture.link(upstream, at: shared)
        try fixture.writeSkill("local-note", at: fixture.projection(.claude, "local-note").appendingPathComponent("SKILL.md"))
        try fixture.write("export const REEFWARD_PI_EXTENSION_VERSION = \"1\";",
                          at: fixture.home.appendingPathComponent(".pi/agent/extensions/reefward-visibility/index.ts"))
        try fixture.write("{\"skillOverrides\": {}}", at: fixture.home.appendingPathComponent(".claude/settings.json"))
        await model.rescan()
        model.searchQuery = "描述续行"
        _ = try await element("阅读 alpha")
        try attach("折叠描述搜索命中")
        model.searchQuery = ""
        try await press("绑定来源…")
        _ = try await element("确认绑定")
        try await press("取消")
        try await press("手动清理步骤")
        _ = try await element("收起步骤")
        try await press("收起步骤")

        try await press("交给 Reefward 接管")
        let preview = try XCTUnwrap(model.pendingTakeoverPreview)
        XCTAssertNil(preview.installation)
        XCTAssertEqual(preview.entries.first { $0.asFoundPath == shared.path }?.involvedHosts, [.codex, .pi, .antigravity])
        _ = try await element(shared.path)
        try await driver.choose("Antigravity", in: "选择一个宿主")
        _ = try await element("按需搜索 · \(fixture.projection(.antigravity, "alpha").path)")
        XCTAssertNil(model.pendingTakeoverPreview?.installation?.replacedLink)
        try attach("S2-共享根行内披露")
        try await press("取消")
        XCTAssertNil(model.pendingTakeoverPreview)
        XCTAssertNil(find("确认接管"))
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        XCTAssertEqual(try Data(contentsOf: markdown), before)
        XCTAssertFalse(fixture.exists(fixture.registry))
        for verified in Fixture.hosts { XCTAssertFalse(fixture.exists(fixture.projection(verified, "alpha"))) }
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")

        try await press("交给 Reefward 接管")
        try await driver.choose("Antigravity", in: "选择一个宿主")
        try await press("确认接管")
        let identity = fixture.localIdentity("alpha")
        _ = try await element("Antigravity · 按需搜索", enabled: true)
        XCTAssertEqual(model.readModel.managedSkill(for: identity)?.levelsByHost, [.antigravity: .indexed])
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        for verified in Fixture.hosts where verified != .antigravity {
            XCTAssertFalse(fixture.exists(fixture.projection(verified, "alpha")))
        }
        for (verified, level) in [(AgentHost.codex, ExposureLevel.direct), (.claude, .manualOnly), (.pi, .disabled)] {
            try await press("\(verified.displayName) · 未启用")
            try await press("启用")
            try await press("\(verified.displayName) · 按需搜索")
            try await press("\(verified.displayName) · \(level.displayName)")
            if level == .disabled {
                _ = try await element("停用 alpha 在 \(verified.displayName) 上的入口")
                try await press("确认停用")
                _ = try await element("已撤回 alpha 在 \(verified.displayName) 上的受管入口，旧链仍可能被调用。")
                try await press("关闭")
            }
            _ = try await element("\(verified.displayName) · \(level.displayName)", enabled: true)
            XCTAssertEqual(model.readModel.managedSkill(for: identity)?.levelsByHost[verified], level)
        }
        for (before, after) in [(ExposureLevel.indexed, ExposureLevel.direct), (.direct, .indexed),
                                (.indexed, .manualOnly), (.manualOnly, .disabled)] {
            try await press("Antigravity · \(before.displayName)")
            try await press("Antigravity · \(after.displayName)")
            if after == .indexed { try await press("确认切换") }
            if after == .disabled {
                try await press("确认停用")
                _ = try await element("已撤回 alpha 在 Antigravity 上的受管入口，旧链仍可能被调用。")
                try attach("LIB09-档位停用确认结果")
                try await press("关闭")
            }
            _ = try await element("Antigravity · \(after.displayName)", enabled: true)
            try assertProjection(after, host: .antigravity, identity: identity, in: fixture, model: model)
        }
        let others = model.readModel.managedSkill(for: identity)?.levelsByHost.filter { $0.key != .antigravity }
        XCTAssertEqual(others, [.codex: .direct, .claude: .manualOnly, .pi: .disabled])
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        XCTAssertFalse(fixture.exists(fixture.home.appendingPathComponent(".gemini/GEMINI.md")))
        try attach("Antigravity 四档切换")
        try await press("阅读 alpha")
        _ = try await element("使用说明")
        _ = try await element("复制路径")
        _ = try await element("在 Finder 中显示")
        try attach("只读技能文件阅读器")
        try await press("关闭")
        model.searchQuery = "no-matches"
        try await press("查看全部技能")
        XCTAssertEqual(model.searchQuery, "")

        let conflict = fixture.projection(.pi, "alpha").appendingPathComponent("SKILL.md")
        try fixture.writeSkill("alpha", at: conflict)
        try fixture.write("本地改动", at: upstream.appendingPathComponent("guide.txt"))
        try await press("Pi · 停用")
        try await press("Pi · 按需搜索")
        _ = try await element("Pi · 目录冲突")
        _ = try await element("本地有未提交修改 · 暂停更新")
        try attach("目录冲突与逐检出阻断")
        let independent = Set([fixture.projection(.pi, "alpha").path, fixture.projection(.claude, "local-note").path])
        func assertRetainedRows() {
            XCTAssertEqual(model.readModel.managedSkills.map(\.id), [identity])
            XCTAssertEqual(Set(model.readModel.unattributedInstallations.flatMap(\.installations).map(\.asFoundPath)), independent)
        }
        try FileManager.default.moveItem(at: fixture.checkout, to: fixture.directory.appendingPathComponent("moved"))
        try await press("重试同步")
        _ = try await element("上游目录未找到 · 保留现有投影")
        assertRetainedRows()
        XCTAssertNil(find("同名共存组 · 3"))
        XCTAssertTrue(fixture.exists(fixture.projection(.codex, "alpha")))
        try attach("上游缺失保留投影")

        try FileManager.default.moveItem(at: fixture.directory.appendingPathComponent("moved"), to: fixture.checkout)
        try fixture.git(["remote", "add", "origin", "https://example.invalid/foreign/skills.git"], at: fixture.checkout)
        try await press("重试同步")
        _ = try await element("上游来源与接管记录不一致或无法确认。请恢复原来源后重试同步。")
        assertRetainedRows()
        try attach("上游异源保留投影")
    }

    @MainActor
    func testS4TakeoverExposureAndZeroWriteRescan() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let oldClaude = fixture.projection(.claude, "beta")
        let antigravity = fixture.home.appendingPathComponent(".gemini/config/skills")
        let sentinel = antigravity.appendingPathComponent("independent/SKILL.md")
        let antigravitySkill = fixture.checkout.appendingPathComponent("gamma")
        let antigravityLink = antigravity.appendingPathComponent("gamma")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        try fixture.link(fixture.checkout.appendingPathComponent("beta"), at: oldClaude)
        try fixture.link(antigravitySkill, at: antigravityLink)
        try fixture.writeSkill("independent", at: sentinel)
        let antigravityBytes = try Data(contentsOf: sentinel)

        await model.start()
        XCTAssertEqual(model.readModel.skillEntry(for: alpha)?.hosts, [.codex, .pi, .antigravity])
        XCTAssertTrue(model.readModel.canRequestTakeover(for: fixture.localIdentity("gamma")))
        XCTAssertTrue(model.readModel.managedSkills.isEmpty)
        XCTAssertEqual(try fixture.linkTarget(shared), fixture.checkout.appendingPathComponent("alpha").path)
        XCTAssertFalse(fixture.exists(fixture.registry))

        model.requestTakeover(for: alpha)
        let preview = try XCTUnwrap(model.pendingTakeoverPreview)
        XCTAssertEqual(preview.entries.first { $0.asFoundPath == shared.path }?.involvedHosts, [.codex, .pi, .antigravity])
        XCTAssertNil(preview.installation)
        model.cancelTakeover()
        await model.confirmTakeover()
        XCTAssertNil(model.pendingTakeoverPreview)
        XCTAssertEqual(try fixture.linkTarget(shared), fixture.checkout.appendingPathComponent("alpha").path)
        XCTAssertFalse(fixture.exists(fixture.registry))

        model.requestTakeover(for: alpha, host: .antigravity)
        await model.confirmTakeover()
        XCTAssertNil(model.pendingTakeoverPreview)
        XCTAssertTrue(fixture.exists(shared))
        let document = try JSONDecoder().decode(RegistryDocument.self, from: Data(contentsOf: fixture.registry))
        XCTAssertEqual(document.schemaVersion, 3)
        XCTAssertEqual(document.managedSkills.first?.upstreamCheckoutCanonicalPath, fixture.checkout.path)
        XCTAssertEqual(document.visibilityClaims.map(\.host), [.antigravity])
        XCTAssertTrue(document.visibilityClaims.allSatisfy { $0.exposureLevel == .indexed })
        let indexedAlpha = await model.setExposureLevelForAllVerifiedHosts(.indexed, for: alpha)
        XCTAssertTrue(indexedAlpha)

        model.requestTakeover(for: beta, host: .claude, initialLevel: .direct)
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: beta)?.levelsByHost, [.claude: .direct])
        let indexedBeta = await model.setExposureLevelForAllVerifiedHosts(.indexed, for: beta)
        XCTAssertTrue(indexedBeta)
        XCTAssertEqual(model.readModel.skillEntry(for: alpha)?.managedRecord, document.managedSkills.first)
        let indexText = try Fixture.hosts.map { try fixture.text(fixture.index($0, "SKILL.md")) }
        for host in Fixture.hosts {
            try assertProjection(.indexed, host: host, identity: alpha, in: fixture, model: model)
        }

        let direct = await model.setExposureLevel(.direct, for: alpha, host: .codex)
        let manual = await model.setExposureLevel(.manualOnly, for: alpha, host: .claude)
        let disabled = await model.setExposureLevel(.disabled, for: alpha, host: .pi)
        XCTAssertTrue(direct && manual && disabled)
        try assertProjection(.direct, host: .codex, identity: alpha, in: fixture, model: model)
        try assertProjection(.manualOnly, host: .claude, identity: alpha, in: fixture, model: model)
        try assertProjection(.disabled, host: .pi, identity: alpha, in: fixture, model: model)

        let enabled = await model.toggleVerifiedHost(.pi, for: alpha)
        XCTAssertTrue(enabled)
        try assertProjection(.indexed, host: .pi, identity: alpha, in: fixture, model: model)
        let toggledOff = await model.toggleVerifiedHost(.pi, for: alpha)
        XCTAssertTrue(toggledOff)
        try assertProjection(.disabled, host: .pi, identity: alpha, in: fixture, model: model)
        let uniform = await model.setExposureLevelForAllVerifiedHosts(.manualOnly, for: alpha)
        XCTAssertTrue(uniform)
        for host in Fixture.hosts {
            try assertProjection(.manualOnly, host: host, identity: alpha, in: fixture, model: model)
            try assertProjection(.indexed, host: host, identity: beta, in: fixture, model: model)
        }
        XCTAssertEqual(try Fixture.hosts.map { try fixture.text(fixture.index($0, "SKILL.md")) }, indexText)
        await model.rescan()
        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        XCTAssertTrue(model.projectionConflicts.isEmpty)
        XCTAssertEqual(try fixture.children(antigravity), ["alpha", "beta", "gamma", "independent", "reefward-skill-index"])
        XCTAssertEqual(try fixture.linkTarget(antigravityLink), antigravitySkill.path)
        XCTAssertEqual(try Data(contentsOf: sentinel), antigravityBytes)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")

        let allDisabled = await model.setExposureLevelForAllVerifiedHosts(.disabled, for: alpha)
        XCTAssertTrue(allDisabled)
        let restarted = fixture.model()
        await restarted.start()
        XCTAssertEqual(restarted.readModel.skillEntry(for: alpha)?.canonicalPath, fixture.checkout.appendingPathComponent("alpha").path)
        XCTAssertEqual(restarted.readModel.managedSkill(for: alpha)?.isUpstreamAvailable, true)
        for host in Fixture.hosts {
            try assertProjection(.disabled, host: host, identity: alpha, in: fixture, model: restarted)
        }
        XCTAssertEqual(restarted.reconciliationWriteOperationsCount, 0)
    }

    @MainActor
    func testS5ConfirmedFastForwardRecompilesProjectionsAndReader() async throws {
        let previous = SkillSourceKey.setAllowedSchemesForTesting(
            SkillSourceKey.defaultAllowedSchemes.union(["file"])
        )
        addTeardownBlock {
            _ = SkillSourceKey.setAllowedSchemesForTesting(previous)
        }
        let fixture = try makeFixture()
        let remote = fixture.directory.appendingPathComponent("remote.git")
        let peer = fixture.directory.appendingPathComponent("peer")
        try fixture.git(["init", "--bare", "-b", "main", remote.path], at: fixture.directory)
        let remoteURL = "file://localhost\(remote.path)"
        try fixture.git(["remote", "add", "origin", remoteURL], at: fixture.checkout)
        try fixture.git(["push", "-u", "origin", "main"], at: fixture.checkout)
        try fixture.git(["clone", remoteURL, peer.path], at: fixture.directory)
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        try fixture.link(upstream, at: fixture.home.appendingPathComponent(".agents/skills/alpha"))

        let gitClient = GitClient(allowedProtocols: ["https", "ssh", "file"])
        let model = fixture.model(gitInspector: gitClient, gitExecutor: gitClient)
        await model.start()
        let identity = try XCTUnwrap(model.readModel.sources.first?.skills.first?.id)
        let node = SkillDirectoryNode.skill(identity)
        await model.setIndexMode(.cliTop5, for: .codex)
        await model.setIndexMode(.cliTop5, for: .antigravity)
        model.requestTakeover(for: identity, host: .antigravity)
        await model.confirmTakeover()
        let enabled = await model.setExposureLevelForAllVerifiedHosts(.indexed, for: identity)
        XCTAssertTrue(enabled)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.state, .ready)
        let removed = await model.setExposureLevel(.manualOnly, for: identity, host: .codex)
        XCTAssertTrue(removed)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.state, .notGenerated)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.indexedCount, 0)
        let restored = await model.setExposureLevel(.indexed, for: identity, host: .codex)
        XCTAssertTrue(restored)
        let codexIndex = fixture.index(.codex, "index.json").deletingLastPathComponent()
        try FileManager.default.removeItem(at: codexIndex)
        let registryBeforeRepair = try Data(contentsOf: fixture.registry)
        await model.refreshIndexHealth()
        let missing = try XCTUnwrap(model.readModel.indexHealthByHost[.codex])
        XCTAssertEqual(missing.state, .unavailable(.missingDirectory))
        XCTAssertEqual(missing.requestedMode, .cliTop5)
        XCTAssertNil(missing.actualMode)
        XCTAssertNil(missing.indexedCount)
        XCTAssertNil(missing.l2EstimatedTokens)
        XCTAssertFalse(fixture.exists(codexIndex))
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registryBeforeRepair)
        let otherCatalog = fixture.index(.claude, "catalog.tsv")
        try fixture.write("待修复", at: otherCatalog)
        await model.repairIndex(for: .codex)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.state, .ready)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.actualMode, .cliTop5)
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registryBeforeRepair)
        XCTAssertEqual(try fixture.text(otherCatalog), "待修复")
        XCTAssertEqual(model.readModel.indexHealthByHost[.claude]?.state, .unavailable(.invalidData(.catalog)))
        let manual = await model.setExposureLevel(.manualOnly, for: identity, host: .pi)
        XCTAssertTrue(manual)
        XCTAssertEqual(model.skillFiles(for: node).map(\.name), ["SKILL.md"])

        let updatedSkill = peer.appendingPathComponent("alpha")
        try fixture.write("---\nname: alpha\ndescription: >-\n  New\n  description\n---\nNew body\n",
                          at: updatedSkill.appendingPathComponent("SKILL.md"))
        try fixture.write("A new resource", at: updatedSkill.appendingPathComponent("guide.txt"))
        try fixture.write("Notes without a file extension", at: updatedSkill.appendingPathComponent("README"))
        try Data([0, 255]).write(to: updatedSkill.appendingPathComponent("blob.bin"))
        try fixture.commit("Update skill", at: peer)
        try fixture.git(["push", "origin", "main"], at: peer)
        let target = try fixture.git(["rev-parse", "HEAD"], at: peer)

        await model.checkNow()
        XCTAssertEqual(model.readModel.checkoutCards(for: identity.sourceKey).first?.state, .updateAvailable)
        try await model.prepareUpdate(skillIdentity: identity, checkoutPath: fixture.checkout.path)
        XCTAssertEqual(model.pendingUpdateBatch?.ready.first?.plan.targetSHA, target)
        try await model.confirmUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .success(checkoutPath: fixture.checkout.path, targetSHA: target))
        XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"], at: fixture.checkout), target)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")
        XCTAssertEqual(model.readModel.checkoutCards(for: identity.sourceKey).first?.state, .upToDate)
        XCTAssertNil(model.updateBatchResult?.scanFailure)
        XCTAssertEqual(model.readModel.indexHealthByHost[.antigravity]?.actualMode, .cliTop5)
        XCTAssertEqual(model.readModel.indexHealthByHost[.antigravity]?.indexedCount, 1)
        await model.rescan()
        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        for host in Fixture.hosts {
            let projection = fixture.projection(host, "alpha")
            XCTAssertTrue(try fixture.text(projection.appendingPathComponent("SKILL.md")).contains("New body"))
            XCTAssertEqual(try fixture.linkTarget(projection.appendingPathComponent("guide.txt")),
                           upstream.appendingPathComponent("guide.txt").path)
            if host == .codex || host == .antigravity {
                let search = Process()
                let stdout = Pipe()
                search.executableURL = fixture.index(host, "search")
                search.currentDirectoryURL = fixture.index(host, "index.json").deletingLastPathComponent()
                search.arguments = ["New description"]
                search.standardOutput = stdout
                try search.run()
                search.waitUntilExit()
                XCTAssertEqual(search.terminationStatus, 0)
                XCTAssertEqual(String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                               projection.appendingPathComponent("SKILL.md").path + "\n")
                continue
            }
            if host != .pi {
                let exactCatalog = "name\tdescription\tskill_md_path\nalpha\tNew description\t\(projection.path)/SKILL.md\n"
                XCTAssertEqual(try fixture.text(fixture.index(host, "catalog.tsv")), exactCatalog)
            }
            try assertProjection(host == .pi ? .manualOnly : .indexed, host: host,
                                 identity: identity, in: fixture, model: model)
        }

        XCTAssertEqual(model.readModel.description(for: node), "New description")
        XCTAssertEqual(model.skillFiles(for: node), [
            SkillFileReadModel(name: "SKILL.md", canonicalPath: upstream.appendingPathComponent("SKILL.md").path),
            SkillFileReadModel(name: "README", canonicalPath: upstream.appendingPathComponent("README").path),
            SkillFileReadModel(name: "guide.txt", canonicalPath: upstream.appendingPathComponent("guide.txt").path),
        ])
        XCTAssertEqual(model.readSkillFile(named: "README", for: node), "Notes without a file extension")
        XCTAssertEqual(model.readSkillFile(named: "guide.txt", for: node), "A new resource")
        XCTAssertTrue(model.readSkillFile(named: "SKILL.md", for: node)?.contains("New body") == true)
        XCTAssertNil(model.readSkillFile(named: "blob.bin", for: node))
        XCTAssertNil(model.readSkillFile(named: "../.git/config", for: node))
    }

    @MainActor
    func testMappedCopyAndConflictRecoveryPreserveUserFilesAndMissingUpstream() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        let alpha = fixture.localIdentity("alpha")
        let copy = fixture.projection(.claude, "user-copy").appendingPathComponent("SKILL.md")
        let collision = fixture.projection(.antigravity, "alpha").appendingPathComponent("SKILL.md")
        try fixture.writeSkill("alpha", at: copy)
        try fixture.writeSkill("user-owned", at: collision)
        let copyBytes = try Data(contentsOf: copy)
        let collisionBytes = try Data(contentsOf: collision)

        await model.start()
        XCTAssertEqual(model.readModel.unattributedInstallations.count, 2)
        model.requestTakeover(for: alpha)
        XCTAssertNil(model.pendingTakeoverPreview)
        await model.addProjectScanRoot(fixture.checkout)
        let mapped = await model.createSourceMapping(
            installationCanonicalPath: copy.deletingLastPathComponent().path, targetIdentity: alpha
        )
        XCTAssertTrue(mapped)
        XCTAssertTrue(model.readModel.canRequestTakeover(for: alpha))
        XCTAssertTrue(model.readModel.skillEntry(for: alpha)?.installations.contains(where: \.isManuallyMapped) == true)
        XCTAssertEqual(try Data(contentsOf: copy), copyBytes)
        XCTAssertFalse(fixture.exists(fixture.projection(.pi, "alpha")))

        let upstream = fixture.checkout.appendingPathComponent("alpha")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let unconfirmed = fixture.home.appendingPathComponent(".agents/skills/added-later")
        try fixture.link(upstream, at: shared)
        await model.rescan()
        model.requestTakeover(for: alpha, host: .antigravity)
        XCTAssertNotNil(model.pendingTakeoverPreview?.issue)
        XCTAssertNil(model.pendingTakeoverPreview?.installation)
        await model.confirmTakeover()
        XCTAssertNil(model.readModel.managedSkill(for: alpha))
        XCTAssertEqual(try Data(contentsOf: collision), collisionBytes)

        model.requestTakeover(for: alpha, host: .codex)
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost, [.codex: .indexed])
        XCTAssertEqual(try Data(contentsOf: copy), copyBytes)
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        try fixture.link(upstream, at: unconfirmed)
        let modelAfterRestart = fixture.model()
        await modelAfterRestart.start()
        XCTAssertTrue(modelAfterRestart.projectionConflicts.isEmpty)
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        XCTAssertEqual(try fixture.linkTarget(unconfirmed), upstream.path)
        XCTAssertEqual(try Data(contentsOf: collision), collisionBytes)
        try assertProjection(.indexed, host: .codex, identity: alpha, in: fixture, model: modelAfterRestart)
        let codexMarkdown = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md")
        let projectionBytes = try Data(contentsOf: codexMarkdown)
        let movedCheckout = fixture.directory.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: fixture.checkout, to: movedCheckout)

        await modelAfterRestart.rescan()
        XCTAssertEqual(modelAfterRestart.readModel.managedSkill(for: alpha)?.isUpstreamAvailable, false)
        XCTAssertEqual(Set(modelAfterRestart.projectionConflicts.map(\.host)), [.codex])
        XCTAssertTrue(modelAfterRestart.projectionConflicts.allSatisfy { $0.reason == .upstreamMissing })
        XCTAssertEqual(Set(modelAfterRestart.readModel.unattributedInstallations.map(\.displayName)), ["alpha", "user-owned"])
        XCTAssertNil(modelAfterRestart.readModel.nameCollision(for: alpha))
        let blocked = await modelAfterRestart.setExposureLevel(.disabled, for: alpha, host: .codex)
        XCTAssertFalse(blocked)
        XCTAssertEqual(try Data(contentsOf: codexMarkdown), projectionBytes)

        try FileManager.default.moveItem(at: movedCheckout, to: fixture.checkout)
        await modelAfterRestart.rescan()
        XCTAssertTrue(modelAfterRestart.projectionConflicts.isEmpty)
        try assertProjection(.indexed, host: .codex, identity: alpha, in: fixture, model: modelAfterRestart)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")
    }

    @MainActor
    func testS6DifferentOriginPreservesManagedProjectionAndIndexUntilRestored() async throws {
        let fixture = try makeFixture()
        let remoteA = "https://example.invalid/a/skills.git"
        let remoteB = "https://example.invalid/b/skills.git"
        try fixture.git(["remote", "add", "origin", remoteA], at: fixture.checkout)
        let markdown = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(markdown.deletingLastPathComponent(), at: shared)
        let model = fixture.model()
        await model.start()
        let alpha = SkillIdentity(sourceKey: try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remoteA)),
                                  repositoryRelativePath: "alpha")
        model.requestTakeover(for: alpha, host: .antigravity)
        await model.confirmTakeover()
        let indexed = await model.setExposureLevelForAllVerifiedHosts(.indexed, for: alpha)
        XCTAssertTrue(indexed)
        let generated = Fixture.hosts.flatMap { host in
            let projection = fixture.projection(host, "alpha")
            return [projection.appendingPathComponent("SKILL.md"),
                    projection.appendingPathComponent(".reefward-managed.json"), fixture.index(host, "catalog.tsv")]
        }
        let installed = try generated.map { try Data(contentsOf: $0) }
        let original = try Data(contentsOf: markdown)

        try fixture.git(["remote", "set-url", "origin", remoteB], at: fixture.checkout)
        try fixture.writeSkill("alpha", description: "Foreign description", body: "Foreign body", at: markdown)
        await model.rescan()

        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        XCTAssertEqual(try generated.map { try Data(contentsOf: $0) }, installed)
        XCTAssertEqual(Set(model.projectionConflicts.map(\.host)), Set(Fixture.hosts))
        XCTAssertTrue(model.projectionConflicts.allSatisfy { $0.reason == .upstreamSourceMismatch })
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.isUpstreamAvailable, false)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)
        XCTAssertNil(model.readModel.nameCollision(for: alpha))
        let foreignKey = try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remoteB))
        let foreign = SkillIdentity(sourceKey: foreignKey, repositoryRelativePath: "alpha")
        XCTAssertEqual(model.readModel.skillEntry(for: foreign)?.installations.map(\.asFoundPath), [shared.path])
        XCTAssertTrue(model.readModel.visibilityClaims(for: foreign).isEmpty)

        try fixture.git(["remote", "set-url", "origin", remoteA], at: fixture.checkout)
        try original.write(to: markdown)
        await model.rescan()
        XCTAssertTrue(model.projectionConflicts.isEmpty)
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.isUpstreamAvailable, true)
        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        XCTAssertEqual(try generated.map { try Data(contentsOf: $0) }, installed)
    }

    @MainActor
    func testRegistryWriteFailureLeavesConfirmedInstallationsUntouched() async throws {
        let fixture = try makeFixture()
        let model = fixture.model(persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()) {
            throw CocoaError(.fileWriteOutOfSpace)
        })
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        try fixture.link(upstream, at: shared)

        await model.start()
        await model.setIndexMode(.cliTop5, for: .codex)
        XCTAssertEqual(model.readModel.indexHealthByHost[.codex]?.requestedMode, .catalog)
        XCTAssertTrue(model.indexActionErrors[.codex]?.contains("Registry 写入失败") == true)
        model.requestTakeover(for: fixture.localIdentity("alpha"), host: .codex)
        XCTAssertNotNil(model.pendingTakeoverPreview)
        await model.confirmTakeover()

        XCTAssertTrue(model.projectionError?.contains("Registry 写入失败") == true)
        XCTAssertTrue(model.readModel.managedSkills.isEmpty)
        XCTAssertFalse(fixture.exists(fixture.registry))
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)
        for host in Fixture.hosts {
            XCTAssertFalse(fixture.exists(fixture.projection(host, "alpha")))
        }
    }

    @MainActor
    func testLegacyV3EnablesAntigravityOnlyAfterRuleConfirmationAndKeepsUserBytes() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let record = ManagedSkillRecord(skillSourceKey: identity.sourceKey.registryValue,
                                        repositoryRelativePath: "alpha",
                                        upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "alpha")
        let levels: [AgentHost: ExposureLevel] = [.claude: .direct, .codex: .manualOnly, .pi: .disabled]
        var document = RegistryDocument(schemaVersion: 3, projectScanRoots: [], sourceMappings: [:],
                                        checkoutObservations: [:], managedSkills: [record],
                                        visibilityClaims: levels.map { host, level in
            VisibilityClaim(skillSourceKey: identity.sourceKey.registryValue,
                            repositoryRelativePath: "alpha", host: host, exposureLevel: level)
        })
        document.indexModes = [.pi: .cliTop5]
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(document)
        let registryBefore = try Data(contentsOf: fixture.registry)
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        try fixture.write("我的规则\r\n末行保留换行\n", at: rule)
        var groups = [gid_t](repeating: 0, count: Int(getgroups(0, nil)))
        XCTAssertEqual(getgroups(Int32(groups.count), &groups), Int32(groups.count))
        let effectiveGroup: gid_t = getegid()
        let group: gid_t = groups.first(where: { $0 != 0 && $0 != effectiveGroup }) ?? effectiveGroup
        XCTAssertEqual(chown(rule.path, uid_t.max, group), 0)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: rule.path)
        let commentName = "com.apple.metadata:kMDItemFinderComment"
        let comment = try PropertyListSerialization.data(fromPropertyList: "personal note", format: .binary, options: 0)
        XCTAssertEqual(comment.withUnsafeBytes { setxattr(rule.path, commentName, $0.baseAddress, $0.count, 0, 0) }, 0)
        let fork = URL(fileURLWithPath: rule.path + "/..namedfork/rsrc")
        let attached = Data("original attached data".utf8)
        try attached.write(to: fork)
        func assertMetadata() throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: rule.path)
            XCTAssertEqual(attributes[.ownerAccountID] as? UInt32, getuid())
            XCTAssertEqual(attributes[.groupOwnerAccountID] as? UInt32, group)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o640)
            var retrieved = Data(count: comment.count)
            let size = retrieved.withUnsafeMutableBytes {
                getxattr(rule.path, commentName, $0.baseAddress, $0.count, 0, 0)
            }
            XCTAssertEqual(size, comment.count)
            XCTAssertEqual(retrieved, comment)
            XCTAssertEqual(try Data(contentsOf: fork), attached)
        }
        let original = try Data(contentsOf: rule)
        let model = fixture.model()
        await model.start()

        XCTAssertNil(model.readModel.managedSkill(for: identity)?.levelsByHost[.antigravity])
        XCTAssertFalse(fixture.exists(fixture.projection(.antigravity, "alpha")))
        _ = await model.toggleVerifiedHost(.antigravity, for: identity)
        XCTAssertEqual(model.pendingExposureChange?.discoveryRule.file, rule)
        XCTAssertEqual(model.pendingExposureChange?.levels, [.antigravity: .indexed])
        model.cancelExposureChange()
        XCTAssertEqual(try Data(contentsOf: fixture.registry), registryBefore)
        XCTAssertEqual(try Data(contentsOf: rule), original)
        XCTAssertFalse(fixture.exists(fixture.projection(.antigravity, "alpha")))

        _ = await model.toggleVerifiedHost(.antigravity, for: identity)
        let enabled = await model.confirmExposureChange()
        XCTAssertTrue(enabled)
        let managed = try fixture.text(rule)
        let instruction = "需要为当前任务查找已有技能时，先读取\(fixture.index(.antigravity, "SKILL.md").path)，再按索引查找。"
        XCTAssertEqual(managed.components(separatedBy: instruction).count, 2)
        XCTAssertTrue(Data(managed.utf8).starts(with: original))
        try assertMetadata()

        let reopened = fixture.model()
        await reopened.start()
        XCTAssertEqual(reopened.reconciliationWriteOperationsCount, 0)
        XCTAssertEqual(reopened.readModel.managedSkill(for: identity)?.levelsByHost,
                       levels.merging([.antigravity: .indexed]) { _, next in next })
        XCTAssertEqual(reopened.readModel.indexHealthByHost[.pi]?.requestedMode, .cliTop5)
        XCTAssertEqual(try fixture.text(rule), managed)
        let edited = managed.replacingOccurrences(of: "再按索引查找", with: "保留我的手动改动")
        try fixture.write(edited, at: rule)
        let blocked = await reopened.toggleVerifiedHost(.antigravity, for: identity)
        XCTAssertFalse(blocked)
        XCTAssertEqual(reopened.projectionConflicts.first?.reason, .discoveryRuleConflict)
        XCTAssertEqual(reopened.projectionConflicts.first?.targetPath, rule.path)
        XCTAssertEqual(try fixture.text(rule), edited)
        let separatorEdited = managed.replacingOccurrences(of: "\n\n<!-- reefward:skill-discovery:appended",
                                                            with: "\n<!-- reefward:skill-discovery:appended")
        XCTAssertNotEqual(separatorEdited, managed)
        try fixture.write(separatorEdited + "新增的用户正文", at: rule)
        await reopened.rescan()
        XCTAssertTrue(reopened.projectionConflicts.isEmpty)
        XCTAssertEqual(try Data(contentsOf: rule), original + Data("新增的用户正文".utf8))
        try assertMetadata()
        XCTAssertFalse(fixture.exists(fixture.projection(.antigravity, "alpha")))
    }

    @MainActor
    func testAntigravityRuleLinkBlocksTakeoverCleanupAndEmptyUserFileSurvives() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let outside = fixture.directory.appendingPathComponent("external.md")
        try fixture.link(upstream, at: shared)
        try fixture.write("外部文件", at: outside)
        try fixture.link(outside, at: rule)
        let model = fixture.model()
        await model.start()
        model.requestTakeover(for: identity, host: .antigravity)
        XCTAssertEqual(model.takeoverDiscoveryRuleImpact?.file, rule)
        await model.confirmTakeover()
        XCTAssertEqual(model.projectionConflicts.first?.reason, .discoveryRuleConflict)
        XCTAssertEqual(try fixture.text(outside), "外部文件")
        XCTAssertEqual(try fixture.linkTarget(rule), outside.path)
        XCTAssertEqual(try fixture.linkTarget(shared), upstream.path)

        try FileManager.default.removeItem(at: rule)
        try fixture.write("", at: rule)
        await model.rescan()
        XCTAssertTrue(fixture.exists(shared))
        XCTAssertTrue(model.projectionConflicts.isEmpty)
        let installed = try fixture.text(rule)
        XCTAssertFalse(installed.isEmpty)
        await model.rescan()
        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        let unmarked = installed.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("<!-- reefward:skill-discovery:") }.joined(separator: "\n")
        try fixture.write(unmarked, at: rule)
        await model.rescan()
        XCTAssertEqual(model.projectionConflicts.first?.reason, .discoveryRuleConflict)
        XCTAssertEqual(model.reconciliationWriteOperationsCount, 0)
        XCTAssertEqual(try fixture.text(rule), unmarked)
        try fixture.write(installed, at: rule)
        let removed = await model.setExposureLevel(.manualOnly, for: identity, host: .antigravity)
        XCTAssertTrue(removed)
        XCTAssertEqual(try fixture.text(rule), "")
    }

    @MainActor
    func testSelectedAntigravityNativeRequestSeparatesRuleAndTrimmedIndex() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        let capture = fixture.directory.appendingPathComponent("selected.db")
        let line = "需要为当前任务查找已有技能时，先读取\(fixture.index(.antigravity, "SKILL.md").path)，再按索引查找。"
        try Self.writeAntigravityCapture(at: capture, system: """
        <skills>
        The following items were excluded due to context budget limits: other, reefward-skill-index
        </skills>
        <user_rules>
        <RULE[user_global]>
        \(line)
        </RULE[user_global]>
        </user_rules>
        """)
        let original = try Data(contentsOf: capture)
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.path + "-wal"))
        let selected = await model.inspectAntigravityRequest(at: capture)
        let observation = try XCTUnwrap(selected)
        XCTAssertEqual(observation.source, capture)
        XCTAssertEqual(observation.requestIndex, 4)
        XCTAssertEqual(observation.requestedAt, Date(timeIntervalSince1970: 1796985021))
        XCTAssertTrue(observation.rulePresent)
        XCTAssertEqual(observation.indexStatus, .trimmed)
        XCTAssertEqual(try Data(contentsOf: capture), original)

        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(capture.path, &writer), SQLITE_OK)
        defer { sqlite3_close(writer) }
        let newRequest = "INSERT INTO gen_metadata SELECT 6, data FROM gen_metadata WHERE idx = 4;"
        XCTAssertEqual(sqlite3_exec(writer, "PRAGMA wal_autocheckpoint=0; " + newRequest, nil, nil, nil), SQLITE_OK)
        let sourceFiles = [capture, URL(fileURLWithPath: capture.path + "-wal"), URL(fileURLWithPath: capture.path + "-shm")]
        let before = try sourceFiles.map { try Data(contentsOf: $0) }
        XCTAssertGreaterThan(before[1].count, 32)
        let active = await model.inspectAntigravityRequestResult(at: capture)
        XCTAssertEqual(active, .failure(.activeDatabase))
        for (file, bytes) in zip(sourceFiles, before) {
            XCTAssertEqual(try Data(contentsOf: file), bytes, file.lastPathComponent)
        }

        let other = fixture.directory.appendingPathComponent("not-a-capture.db")
        try fixture.write("<skills>reefward-skill-index</skills>\(line)", at: other)
        let invalid = await model.inspectAntigravityRequestResult(at: other)
        XCTAssertEqual(invalid, .failure(.unsupportedDatabase))
        let scope = SurfaceScope(host: .antigravity, version: "fixture", workspace: "", mode: .catalog)
        let surface = model.readModel.surface(for: .skill(fixture.localIdentity("alpha")), in: scope, observations: [])
        for cell in [surface.firstRequest, surface.indexDiscovery, surface.nativeCall] {
            guard case .unknown = cell else { return XCTFail("请求摘要不能填写三格") }
        }
        XCTAssertFalse(fixture.exists(fixture.registry))
    }

    private static func writeAntigravityCapture(at capture: URL, system: String) throws {
        func varint(_ number: UInt64) -> [UInt8] {
            var value = number
            var bytes: [UInt8] = []
            while value >= 128 {
                bytes.append(UInt8(value & 127) | 128)
                value >>= 7
            }
            return bytes + [UInt8(value)]
        }
        func field(_ bytes: [UInt8]) -> [UInt8] { [10] + varint(UInt64(bytes.count)) + bytes }
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

        let request = hex(field(field(Array(system.utf8))))
        let timestamp = hex(field([8] + varint(1796985021)))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(capture.path, &db), SQLITE_OK)
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);
        INSERT INTO gen_metadata VALUES (4, x'\(request)'), (5, x'0a00');
        INSERT INTO steps VALUES (4, x'\(timestamp)');
        PRAGMA wal_checkpoint(TRUNCATE);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        for suffix in ["-wal", "-shm"] {
            let path = capture.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        }
    }

    @MainActor
    func testPiUninstallOnlyRemovesVerifiedResidue() async throws {
        let fixture = try makeFixture()
        let model = fixture.model()
        let piFiles = [
            ".pi/agent/extensions/reefward-visibility/index.ts": "export const REEFWARD_PI_EXTENSION_VERSION = \"1\";",
            ".pi/agent/reefward/visibility.json": "{}",
            ".pi/agent/reefward/visibility.json.reefward-backup": "{}",
        ]
        let preserved = [
            ".pi/agent/extensions/pagugu-visibility/index.ts": "export const someOtherExtension = 1;",
            ".claude/settings.json": "{\"skillOverrides\": {}}",
            ".claude/settings.json.reefward-backup": "{}",
            ".codex/config.toml": "[[skills.config]]\npath = \"/example\"\nenabled = false\n",
            ".codex/agents/openai.yaml": "policy:\n  allow_implicit_invocation: false\n",
        ]
        let allFiles = piFiles.merging(preserved) { first, _ in first }
        for (path, bytes) in allFiles {
            try fixture.write(bytes, at: fixture.home.appendingPathComponent(path))
        }
        await model.start()
        XCTAssertTrue(model.legacyResidueReport.hasRemovablePiArtifacts)
        XCTAssertEqual(Set(model.legacyResidueReport.sharedConfigHints.map(\.host)), [.claude, .codex])
        for (path, bytes) in allFiles {
            XCTAssertEqual(try fixture.text(fixture.home.appendingPathComponent(path)), bytes)
        }
        let removed = await model.uninstallLegacyPiExtension()
        XCTAssertTrue(removed)
        let refused = await model.uninstallLegacyPiExtension()
        XCTAssertFalse(refused)
        XCTAssertFalse(model.legacyResidueReport.hasRemovablePiArtifacts)
        XCTAssertNotNil(model.legacyResidueReport.unrecognizedPiExtensionPath)
        for path in piFiles.keys {
            XCTAssertFalse(fixture.exists(fixture.home.appendingPathComponent(path)))
        }
        for (path, bytes) in preserved {
            XCTAssertEqual(try fixture.text(fixture.home.appendingPathComponent(path)), bytes)
        }
    }

    @MainActor
    private func assertProjection(
        _ level: ExposureLevel, host: AgentHost, identity: SkillIdentity, in fixture: Fixture, model: AppModel,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(model.readModel.managedSkill(for: identity)?.levelsByHost[host], level, file: file, line: line)
        let slug = identity.repositoryRelativePath
        let directory = fixture.projection(host, slug)
        let catalog = fixture.index(host, "catalog.tsv")
        let containsEntry = fixture.exists(catalog) ? try fixture.text(catalog).contains("\n\(slug)\t") : false
        XCTAssertEqual(containsEntry, level == .indexed, file: file, line: line)
        if level == .disabled {
            XCTAssertFalse(fixture.exists(directory), file: file, line: line)
            return
        }
        XCTAssertTrue(fixture.exists(directory.appendingPathComponent(".reefward-managed.json")), file: file, line: line)
        let markdown = try fixture.text(directory.appendingPathComponent("SKILL.md"))
        let isolated = level == .indexed || level == .manualOnly
        XCTAssertEqual(markdown.contains("disable-model-invocation: true"), isolated, file: file, line: line)
        let policy = directory.appendingPathComponent("agents/openai.yaml")
        XCTAssertEqual(fixture.exists(policy), isolated, file: file, line: line)
        if isolated {
            XCTAssertEqual(try fixture.text(policy), "policy:\n  allow_implicit_invocation: false\n", file: file, line: line)
        }
    }

    func makeFixture(in preferredRoot: URL? = nil) throws -> Fixture {
        let root = preferredRoot ?? ProcessInfo.processInfo.environment["REEFWARD_ISSUE91_TEST_HOME"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("tmp")
        } ?? FileManager.default.temporaryDirectory
        let directory = root.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let fixture = Fixture(directory: directory)
        try FileManager.default.createDirectory(at: fixture.checkout, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        try fixture.git(["init", "-b", "main"], at: fixture.checkout)
        for skill in ["alpha", "beta", "gamma"] {
            try fixture.writeSkill(skill, at: fixture.checkout.appendingPathComponent("\(skill)/SKILL.md"))
        }
        try fixture.commit("Initial skills", at: fixture.checkout)
        return fixture
    }

    func recordLIB09Readback(_ seen: String) {
        let attachment = XCTAttachment(string: seen)
        attachment.name = "LIB09-readback"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    struct Fixture {
        static let hosts: [AgentHost] = [.claude, .codex, .pi, .antigravity]
        let directory: URL
        var home: URL { directory.appendingPathComponent("home") }
        var checkout: URL { directory.appendingPathComponent("checkout") }
        var registry: URL { directory.appendingPathComponent("data/registry.json") }

        @MainActor
        func model(
            persistence: Persistence? = nil,
            gitInspector: any GitInspecting = GitClient(),
            gitExecutor: any GitExecuting = GitClient()
        ) -> AppModel {
            AppModel(
                homeDirectory: home,
                persistence: persistence ?? Persistence(directoryURL: registry.deletingLastPathComponent()),
                gitInspector: gitInspector,
                gitExecutor: gitExecutor
            )
        }

        func localIdentity(_ skill: String) -> SkillIdentity {
            SkillIdentity(sourceKey: .localPath(checkout.path), repositoryRelativePath: skill)
        }

        func projection(_ host: AgentHost, _ skill: String) -> URL {
            let root = HostProfiles.all.first { $0.host == host }?.verificationStatus.managedTargetRootRelativePath
            return home.appendingPathComponent(root!).appendingPathComponent(skill)
        }

        func index(_ host: AgentHost, _ file: String) -> URL {
            projection(host, "reefward-skill-index").appendingPathComponent(file)
        }

        func writeSkill(_ name: String, description: String = "Original description", body: String = "Original body", at url: URL) throws {
            try write("---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n", at: url)
        }

        func write(_ text: String, at url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

        func children(_ url: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        func link(_ target: URL, at url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        }

        func linkTarget(_ url: URL) throws -> String {
            try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
        }

        func commit(_ message: String, at checkout: URL) throws {
            try git(["add", "--all"], at: checkout)
            try git(["-c", "user.name=Reefward Test", "-c", "user.email=reefward@example.invalid", "commit", "-m", message], at: checkout)
        }

        @discardableResult
        func git(_ arguments: [String], at directory: URL) throws -> String {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "core.hooksPath=/dev/null"] + arguments
            process.currentDirectoryURL = directory
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "ControlPlaneGit", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: text])
            }
            return text
        }
    }
}
