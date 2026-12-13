import Combine
import Foundation
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowRechecksLegacyConfigFailuresPerHostWithoutWrites() async throws {
        let fixture = try makeFixture()
        let fm = FileManager.default
        let alpha = fixture.localIdentity("alpha")
        let settings = fixture.home.appendingPathComponent(".claude/settings.json")
        let config = fixture.home.appendingPathComponent(".codex/config.toml")
        for hostRoot in [".claude/skills", ".codex/skills"] {
            try fixture.link(fixture.checkout.appendingPathComponent("alpha"),
                             at: fixture.home.appendingPathComponent("\(hostRoot)/alpha"))
        }
        try await seedInvocationRegistry(fixture, levels: [alpha: [:]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        try await driver.choose("Claude Code", in: "全部宿主")
        try await driver.openSurface("调用面 alpha", model: model)
        func recheck() async throws {
            let before = try invocationTree(fixture.directory)
            var started = false
            let run = model.$activeRun.sink { if $0 == .invocationInspection { started = true } }
            defer { run.cancel() }
            try await driver.press("重查")
            try await driver.waitFor("重查完成") { started && model.canInspectInvocationSurface ? () : nil }
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
        func check(host: AgentHost, hints: [AgentHost], failure: (URL, String, String)? = nil) async throws {
            try await driver.choose(host.displayName, in: "Antigravity")
            _ = try await driver.element("\(host.displayName) 在个人范围", exact: false)
            let notice = "旧配置检查失败 · \(host.displayName)"
            XCTAssertEqual(Set(model.legacyResidueReport.sharedConfigHints.map(\.host)), Set(hints))
            XCTAssertFalse(model.legacyResidueReport.hasRemovablePiArtifacts)
            XCTAssertTrue(model.readModel.matches(.init(host: host, status: .installed)).contains(.skill(alpha)))
            XCTAssertTrue(model.readModel.matches(.init(host: host, status: .residueOrConflict)).isEmpty)
            if let (file, reason, recovery) = failure {
                XCTAssertNotNil(driver.find { $0.hasPrefix(notice) && $0.contains(reason) }, "\(notice) · \(reason)")
                XCTAssertNotNil(driver.find { $0 == "复制路径 \(file.path)" }, file.lastPathComponent)
                XCTAssertNotNil(driver.find { $0 == "恢复 · \(recovery)" }, recovery)
                XCTAssertFalse(model.readModel.entryInventory.entries.contains { $0.asFoundPath == file.path })
                XCTAssertNil(driver.find { $0.contains("reefward-fixture-secret") })
            } else {
                XCTAssertNil(driver.find { $0.hasPrefix("旧配置检查失败") })
                if hints.contains(host) {
                    _ = try await driver.element("宿主级线索 · 不归属单个技能")
                    _ = try await driver.element("复制路径 \(host == .claude ? settings.path : config.path)")
                } else {
                    XCTAssertNil(driver.find { $0 == "宿主级线索 · 不归属单个技能" })
                }
            }
        }
        try await check(host: .claude, hints: [])
        try await check(host: .codex, hints: [])
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        try fixture.write("{}", at: settings)
        try fixture.write("# [[skills.config]]\n", at: config)
        try await recheck()
        try await check(host: .claude, hints: [])
        try await check(host: .codex, hints: [])
        try fixture.write(#"{"token":"reefward-fixture-secret","skillOverrides":"#, at: settings)
        try fixture.write("[[skills.config]] # legacy\n", at: config)
        try await recheck()
        try await check(host: .claude, hints: [.codex], failure: (
            settings, "JSON 格式不符合预期。", "请修正为有效的 JSON 对象，再返回重查。"
        ))
        try await attachSkillSurfaceWindow(driver, named: "claude-legacy-json")
        try await check(host: .codex, hints: [.codex])
        let readFailure = ("文件读取失败。", "请核对路径、文件类型和读取权限，再返回重查。")
        try fm.removeItem(at: settings)
        try fm.createDirectory(at: settings, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Data(contentsOf: settings))
        for _ in 0..<2 {
            try await recheck()
            try await check(host: .claude, hints: [.codex], failure: (settings, readFailure.0, readFailure.1))
        }
        try await attachSkillSurfaceWindow(driver, named: "claude-legacy-read")
        try fm.removeItem(at: settings)
        try fixture.write(#"{"skillOverrides":{}}"#, at: settings)
        try fm.removeItem(at: config)
        try fm.createDirectory(at: config, withIntermediateDirectories: false)
        XCTAssertThrowsError(try String(contentsOf: config, encoding: .utf8))
        for _ in 0..<2 {
            try await recheck()
            try await check(host: .codex, hints: [.claude], failure: (config, readFailure.0, readFailure.1))
        }
        try await attachSkillSurfaceWindow(driver, named: "codex-legacy-read")
        try await check(host: .claude, hints: [.claude])

        try fm.removeItem(at: config)
        try fixture.write("[[skills.config]]\n", at: config)
        try await recheck()
        try await check(host: .codex, hints: [.claude, .codex])
        try await driver.scrollDetail(to: 1)
        try await attachSkillSurfaceWindow(driver, named: "codex-legacy-restored")
        let restored = try invocationTree(fixture.directory)
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), restored)
        print("LIB03 S4 · 两宿主磁盘读错各重查两次；成功宿主持续可查；恢复后本轮无旧错；Registry、宿主、配置与链接零写")
    }

    @MainActor
    func testInvocationInventoryFindsManualIndexResidueByFullPath() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let projection = fixture.projection(.codex, "alpha")
        let alphaBody = projection.appendingPathComponent("SKILL.md")
        let originalBody = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        let betaBody = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md")
        XCTAssertTrue(fixture.exists(alphaBody))
        XCTAssertTrue(fixture.exists(betaBody))
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            let index = fixture.index(.codex, mode.dataFileName)
            let old = try Data(contentsOf: index)
            for target in [alphaBody, originalBody] {
                let row = SkillIndexRow(name: "alpha", description: "Original description", skill_md_path: target.path)
                switch mode {
                case .catalog:
                    let table = try XCTUnwrap(String(data: old, encoding: .utf8))
                    XCTAssertTrue(table.contains(betaBody.path))
                    XCTAssertFalse(table.contains(target.path))
                    try fixture.write(table + "\(row.name)\t\(row.description)\t\(row.skill_md_path)\n", at: index)
                case .cliTop5:
                    let rows = try JSONDecoder().decode([SkillIndexRow].self, from: old)
                    XCTAssertEqual(rows.map(\.skill_md_path), [betaBody.path])
                    try JSONEncoder().encode(rows + [row]).write(to: index)
                }
                let before = try invocationTree(fixture.directory)
                await model.inspectInvocationSurface()
                let result = model.readModel
                let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: mode)
                let manual = result.surface(for: .skill(alpha), in: scope, observations: [])
                let indexed = result.surface(for: .skill(beta), in: scope, observations: [])
                let matches = result.matches(.init(host: .codex, status: .residueOrConflict))
                let expected = SurfaceReport.IndexMembership.included(mode, paths: [target.path])
                let indexRow = try XCTUnwrap(result.entryInventory.entries.first { $0.kind == .indexRow(target.path) })
                print("LIB03 read · \(mode) \(target.path.replacingOccurrences(of: fixture.directory.path, with: "<fixture>")) 仅手动 alpha 收录 \(manual.indexMembership == expected)，残留命中 \(matches.count)")
                XCTAssertEqual(matches, [.skill(alpha)])
                XCTAssertEqual(manual.claim, .manualOnly)
                XCTAssertEqual(manual.installation, .present)
                XCTAssertEqual(manual.indexMembership, expected)
                XCTAssertTrue(manual.impacts.contains(indexRow))
                XCTAssertFalse(indexed.impacts.contains(indexRow))
                XCTAssertTrue(manual.nameConflicts.isEmpty)
                XCTAssertEqual(manual.impacts.filter(\.isInstallation).map(\.asFoundPath), [projection.path])
                XCTAssertTrue([manual.firstRequest, manual.indexDiscovery, manual.nativeCall].allSatisfy(isUnknown))
                if target == originalBody {
                    let original = try XCTUnwrap(manual.originals.first { $0.checkout == fixture.checkout.path })
                    XCTAssertTrue(original.isAvailable && original.isRegistered)
                    XCTAssertNil(indexRow.identity)
                    XCTAssertNil(indexRow.checkout)
                    XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(indexRow.hostImpacts.first).authority))
                }
                XCTAssertEqual(indexRow.hostImpacts.map(\.host), [.codex])
                XCTAssertEqual(indexed.claim, .indexed)
                XCTAssertEqual(indexed.indexMembership, .included(mode, paths: [betaBody.path]))
                XCTAssertTrue(result.matches(.init(host: .pi, status: .residueOrConflict)).isEmpty)
                XCTAssertEqual(try invocationTree(fixture.directory), before)
            }
        }
    }

    @MainActor
    func testInvocationInventoryKeepsIndexRowWithoutProjectionBody() async throws {
        let fixture = try makeFixture()
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [beta: [.codex: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let projection = fixture.projection(.codex, "beta")
        let body = projection.appendingPathComponent("SKILL.md")
        let marker = projection.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let index = fixture.index(.codex, "catalog.tsv")
        let indexBytes = try Data(contentsOf: index)
        let markerBytes = try Data(contentsOf: marker)
        try FileManager.default.removeItem(at: body)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let result = model.readModel
        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: .catalog)
        let report = result.surface(for: .skill(beta), in: scope, observations: [])
        let expected = SurfaceReport.IndexMembership.included(.catalog, paths: [body.path])
        print("LIB03 read · 表含完整路径 \(String(decoding: indexBytes, as: UTF8.self).contains(body.path))；详情已收录 \(report.indexMembership == expected)；安装 \(report.installation)")
        XCTAssertEqual(report.indexMembership, expected)
        XCTAssertEqual(report.installation, .unknown, "缺正文时扫描不完整，不能据此断言整个范围无安装")
        let missing = try XCTUnwrap(report.impacts.first { $0.isInstallation && $0.asFoundPath == projection.path })
        XCTAssertNil(missing.canonicalTarget)
        XCTAssertEqual(missing.hostImpacts.map(\.reach), [.confirmed])
        XCTAssertTrue(missing.pathEvidence.contains { $0.location == body.path && $0.detail.contains("缺少 SKILL.md") })
        XCTAssertEqual(report.nativeCommand, "$<name>")
        XCTAssertFalse(result.matches(.init(host: .codex, status: .installed)).contains(.skill(beta)))
        XCTAssertTrue(result.matches(.init(host: .codex, status: .insufficientEvidence)).contains(.skill(beta)))
        let indexed = try XCTUnwrap(result.entryInventory.entries.first { $0.kind == .indexRow(body.path) })
        XCTAssertTrue(report.impacts.contains(indexed))
        XCTAssertEqual(indexed.asFoundPath, index.path)
        XCTAssertNil(indexed.identity)
        XCTAssertNil(indexed.checkout)
        XCTAssertNil(indexed.canonicalTarget)
        XCTAssertEqual(indexed.hostImpacts.map(\.host), [.codex])
        XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(indexed.hostImpacts.first).authority))
        XCTAssertEqual(try Data(contentsOf: index), indexBytes)
        XCTAssertEqual(try Data(contentsOf: marker), markerBytes)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testInvocationInventoryRequiresParseableManagedBodyForInstallation() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .indexed]], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let projection = fixture.projection(.codex, "alpha")
        let body = projection.appendingPathComponent("SKILL.md")
        let marker = projection.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let index = fixture.index(.codex, "catalog.tsv")
        let node = SkillDirectoryNode.skill(alpha)
        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: .catalog)
        let installed = LibraryFilter(host: .codex, status: .installed)
        let conflicting = LibraryFilter(host: .codex, status: .residueOrConflict)
        let membership = SurfaceReport.IndexMembership.included(.catalog, paths: [body.path])

        func inspect() async throws -> SurfaceReport {
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let report = model.readModel.surface(for: node, in: scope, observations: [])
            XCTAssertEqual(report.indexMembership, membership)
            XCTAssertEqual(report.claim, .indexed)
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            return report
        }

        try fixture.write("用户正文", at: body)
        let unreadable = try await inspect()
        let result = model.readModel
        print("LIB03 body 唯一入口改为用户正文；安装 \(unreadable.installation)，已安装筛选 \(result.matches(installed).contains(node))，保留磁盘索引行 \(unreadable.indexMembership == membership)")
        XCTAssertEqual(result.entryInventory.outcome, .partial)
        XCTAssertTrue(result.entryInventory.issues.contains { $0.path == projection.path })
        XCTAssertEqual(unreadable.installation, .unknown)
        XCTAssertFalse(result.matches(installed).contains(node))
        XCTAssertTrue(result.matches(conflicting).contains(node))
        XCTAssertTrue(result.matches(.init(host: .codex, status: .insufficientEvidence)).contains(node))
        XCTAssertEqual(unreadable.nativeCommand, "$<name>")
        let entry = try XCTUnwrap(unreadable.impacts.first { $0.isInstallation })
        XCTAssertEqual(entry.asFoundPath, projection.path)
        XCTAssertEqual(entry.canonicalTarget, projection.path)
        XCTAssertEqual(entry.identity, alpha)
        XCTAssertEqual(entry.checkout, fixture.checkout.path)
        XCTAssertEqual(entry.registrations, [.init(identity: alpha, checkout: fixture.checkout.path)])
        let codex = try XCTUnwrap(entry.hostImpacts.first { $0.host == .codex })
        XCTAssertEqual(codex.reach, .confirmed)
        guard case .conflict = codex.authority else { return XCTFail("缺少实物改动冲突") }
        XCTAssertTrue(codex.authorityEvidence.contains { $0.location == marker.path })
        let conflict = try XCTUnwrap(result.entryInventory.conflicts.first { $0.skillIdentity == alpha && $0.reason == .projectionModified })
        XCTAssertEqual(conflict.targetPath, body.path)
        XCTAssertFalse(conflict.recoverySuggestion.isEmpty)
        XCTAssertTrue(unreadable.impacts.contains { $0.kind == .indexRow(body.path) && $0.asFoundPath == index.path })

        let copy = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.writeSkill("alpha", body: "Independent copy", at: copy.appendingPathComponent("SKILL.md"))
        let brokenWithNamesake = try await inspect()
        print("LIB03 body 与另一个同名副本并存；本条同名诊断 \(brokenWithNamesake.nameConflicts.count)")
        XCTAssertEqual(brokenWithNamesake.installation, .unknown)
        XCTAssertTrue(brokenWithNamesake.nameConflicts.isEmpty)

        let independent = fixture.home.appendingPathComponent(".agents/skills/alpha-independent")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: independent)
        let withIndependent = try await inspect()
        XCTAssertEqual(withIndependent.installation, .present)
        XCTAssertTrue(model.readModel.matches(installed).contains(node))
        let namesake = try XCTUnwrap(withIndependent.nameConflicts.first)
        XCTAssertEqual(namesake.diagnostic?.kind, .ambiguous)
        XCTAssertEqual(Set(namesake.entries.map(\.asFoundPath)), [copy.path, independent.path])

        try FileManager.default.removeItem(at: independent)
        try fixture.writeSkill("alpha", body: "可解析的用户正文", at: body)
        let parseable = try await inspect()
        XCTAssertEqual(parseable.installation, .present)
        XCTAssertTrue(model.readModel.matches(installed).contains(node))
        XCTAssertTrue(model.readModel.matches(conflicting).contains(node))
        XCTAssertEqual(parseable.nameConflicts.first?.diagnostic?.kind, .ambiguous)
        XCTAssertTrue(parseable.nameConflicts.first?.entries.contains { $0.asFoundPath == projection.path } == true)
        print("LIB03 body 独立入口与可解析的改动分别证明安装；保留不同目标的同名歧义；盘点零写")
    }

    @MainActor
    func testInvocationInventoryKeepsActualOccupantsAndEveryRegistration() async throws {
        let fixture = try makeFixture()
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        let other = fixture.directory.appendingPathComponent("other")
        try fixture.writeSkill("beta", at: other.appendingPathComponent("beta/SKILL.md"))
        try fixture.git(["init", "-b", "main"], at: other)
        try fixture.commit("Other source", at: other)
        let beta = SkillIdentity(sourceKey: .localPath(other.path), repositoryRelativePath: "beta")
        let slugs = ["alpha": "slot", "beta": "slot", "gamma": "unmarked"]
        let records = ["beta", "alpha", "gamma"].map { name in
            ManagedSkillRecord(skillSourceKey: (name == "beta" ? beta : fixture.localIdentity(name)).sourceKey.registryValue,
                               repositoryRelativePath: name, upstreamCheckoutCanonicalPath: name == "beta" ? other.path : fixture.checkout.path,
                               directorySlug: slugs[name]!)
        }
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: 3, projectScanRoots: [], sourceMappings: [:], checkoutObservations: [:], managedSkills: records,
            visibilityClaims: records.map {
                VisibilityClaim(skillSourceKey: $0.skillSourceKey, repositoryRelativePath: $0.repositoryRelativePath,
                                host: .codex, exposureLevel: .manualOnly)
            }
        ))
        let slot = fixture.projection(.codex, "slot")
        let unmarked = fixture.projection(.codex, "unmarked")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: beta.sourceKey.registryValue, repositoryRelativePath: "beta",
                                            upstreamCheckoutCanonicalPath: other.path)
        try fixture.writeSkill("beta", at: slot.appendingPathComponent("SKILL.md"))
        try JSONEncoder().encode(marker).write(to: slot.appendingPathComponent(ManagedOwnershipMarker.fileName))
        try fixture.writeSkill("foreign-copy", at: unmarked.appendingPathComponent("SKILL.md"))

        let model = fixture.model(persistence: persistence)
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: nil)
        func report(_ name: String) -> SurfaceReport {
            model.readModel.surface(for: .skill(name == "beta" ? beta : fixture.localIdentity(name)), in: scope, observations: [])
        }
        let occupant = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == slot.path })
        XCTAssertEqual(occupant.identity, beta, "同路径的后一个登记不能覆盖实际身份")
        XCTAssertEqual(occupant.checkout, other.path)
        XCTAssertEqual(Set(occupant.registrations.map(\.checkout)), [other.path, fixture.checkout.path])
        XCTAssertEqual(occupant.hostImpacts.first { $0.host == .codex }?.authority, .verified(.reefward))
        XCTAssertEqual(report("alpha").installation, .notFound)
        XCTAssertEqual(report("beta").installation, .present)
        XCTAssertTrue(report("alpha").impacts.contains { $0.asFoundPath == slot.path })
        XCTAssertEqual(report("gamma").installation, .notFound)
        let copy = try XCTUnwrap(model.readModel.matches(.init(query: "foreign-copy", status: .installed)).first)
        XCTAssertEqual(model.readModel.surface(for: copy, in: scope, observations: []).installation, .present)
        XCTAssertEqual(model.readModel.matches(.init(host: .codex, status: .installed)).count, 2)
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains {
            $0.skillIdentity == fixture.localIdentity("alpha") && $0.reason == .foreignManagedIdentity
        })
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        let body = slot.appendingPathComponent("SKILL.md")
        try FileManager.default.removeItem(at: body)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"),
                         at: fixture.home.appendingPathComponent(".agents/skills/alpha-independent"))
        let missing = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        XCTAssertNil(model.readModel.entryInventory.entries.first { $0.asFoundPath == slot.path }?.canonicalTarget)
        XCTAssertNotEqual(report("beta").installation, .present)
        XCTAssertEqual(report("alpha").installation, .present, "另一个有效独立入口仍能证明 A 已安装")
        XCTAssertEqual(try invocationTree(fixture.directory), missing)
        print("LIB03 S8：实际异源 B 已安装；A 仅有冲突登记；无标记副本独立安装；删正文后目标为空；A 独立入口仍有效；盘点零写。")
    }

    @MainActor
    func testInvocationInventoryS4S5S8RetainsFaultsAndOtherConsumersWithoutReconciliation() async throws {
        let fixture = try makeFixture()
        let fm = FileManager.default
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let gamma = fixture.localIdentity("gamma")
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .manualOnly, .antigravity: .disabled],
            beta: [.codex: .indexed, .claude: .direct, .antigravity: .indexed],
            gamma: [.antigravity: .indexed]
        ], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let shared = fixture.home.appendingPathComponent(".agents/skills/retained")
        let broken = fixture.home.appendingPathComponent(".agents/skills/broken")
        let noMarker = fixture.projection(.pi, "alpha")
        let peg = fixture.home.appendingPathComponent(".pi/agent/extensions/pagugu-visibility/index.ts")
        let unverifiedPi = fixture.home.appendingPathComponent(".pi/agent/extensions/reefward-visibility/index.ts")
        let config = fixture.home.appendingPathComponent(".codex/config.toml")
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let marker = fixture.projection(.codex, "alpha").appendingPathComponent(ManagedOwnershipMarker.fileName)
        let missing = fixture.projection(.claude, "beta")
        let index = fixture.index(.codex, "catalog.tsv")
        let missingOriginal = fixture.checkout.appendingPathComponent("gamma/SKILL.md")
        let changed = fixture.projection(.antigravity, "beta").appendingPathComponent("SKILL.md")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        try fixture.link(fixture.checkout.appendingPathComponent("not-present"), at: broken)
        try fixture.writeSkill("alpha", at: noMarker.appendingPathComponent("SKILL.md"))
        try fixture.write("export const PAGUGU_PI_EXTENSION_VERSION = '1';", at: peg)
        try fixture.write("export const otherVersion = '1';", at: unverifiedPi)
        try fixture.write("[[skills.config]]\nenabled = false\n", at: config)
        let originalRule = try fixture.text(rule)
        try fixture.write(originalRule.replacingOccurrences(of: "需要为当前任务", with: "旧规则：需要为当前任务"), at: rule)
        let originalMarker = try Data(contentsOf: marker)
        try JSONEncoder().encode(ManagedOwnershipMarker(
            schemaVersion: 1, kind: .skillProjection, host: .codex,
            skillSourceKey: "remote:example.invalid/fixtures/other", repositoryRelativePath: "alpha",
            upstreamCheckoutCanonicalPath: fixture.checkout.path
        )).write(to: marker)
        let malformed = fixture.projection(.codex, "malformed").appendingPathComponent(ManagedOwnershipMarker.fileName)
        try fixture.write("{", at: malformed)
        try fm.removeItem(at: missing)
        let indexBytes = try Data(contentsOf: index)
        try fixture.write("不完整的索引", at: index)
        try fixture.writeSkill("beta", body: "用户改动", at: changed)
        try fm.removeItem(at: missingOriginal)
        let tracked = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: tracked.path)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let result = model.readModel
        let inventory = result.entryInventory
        let retained = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == shared.path })
        XCTAssertEqual(retained.identity, alpha)
        XCTAssertEqual(Set(retained.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertTrue(result.matches(.init(host: .antigravity, status: .residueOrConflict)).contains(.skill(alpha)))
        func authority(at path: URL, host: AgentHost) throws -> Authority {
            let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == path.path })
            return try XCTUnwrap(entry.hostImpacts.first { $0.host == host }).authority
        }
        XCTAssertEqual(try authority(at: peg, host: .pi), .verified(.external("Pagugu")))
        XCTAssertTrue(isUnknownAuthority(try authority(at: unverifiedPi, host: .pi)))
        XCTAssertTrue(isUnknownAuthority(try authority(at: noMarker, host: .pi)))
        XCTAssertTrue(isUnknownAuthority(try authority(at: config, host: .codex)))
        XCTAssertEqual(try authority(at: fixture.projection(.codex, "beta"), host: .codex), .verified(.reefward))
        if case .conflict = try authority(at: fixture.projection(.codex, "alpha"), host: .codex) {} else {
            XCTFail("异源标记应呈现冲突")
        }
        let brokenEntry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == broken.path })
        XCTAssertNil(brokenEntry.canonicalTarget)
        XCTAssertNotNil(brokenEntry.recovery)
        XCTAssertEqual(Set(brokenEntry.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertTrue(brokenEntry.pathEvidence.contains { $0.detail.contains("not-present") })
        let ruleEntry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == rule.path })
        if case .conflict = ruleEntry.hostImpacts.first?.authority {} else { XCTFail("应保留规则段冲突") }
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.location == changed.path })
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.location == fixture.projection(.antigravity, "gamma").appendingPathComponent("SKILL.md").path })
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.detail.contains("行") })
        XCTAssertTrue(inventory.entries.contains {
            if case .indexRow(let path) = $0.kind { return path == changed.path && $0.pathEvidence.contains { $0.detail.contains("行") } }
            return false
        })
        XCTAssertTrue(inventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == missing.path })
        XCTAssertTrue(inventory.conflicts.contains { $0.reason == .projectionModified && $0.targetPath == changed.path })
        let anchor = try XCTUnwrap(inventory.originals.first { $0.identity == gamma })
        XCTAssertTrue(anchor.isRegistered)
        XCTAssertFalse(anchor.isAvailable)
        XCTAssertEqual(anchor.checkout, fixture.checkout.path)
        XCTAssertEqual(anchor.path, missingOriginal.deletingLastPathComponent().path)
        XCTAssertNotNil(anchor.recovery)
        let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let report = result.surface(for: .skill(beta), in: scope, observations: [])
        guard case .unknown(let diskReason, let recovery, let path) = report.indexMembership else {
            return XCTFail("损坏的索引必须保持 Unknown")
        }
        XCTAssertFalse(diskReason.isEmpty)
        XCTAssertTrue(recovery.contains("「技能索引」") && recovery.contains("重查"))
        XCTAssertEqual(path, index.path)
        XCTAssertTrue(isUnknown(report.indexDiscovery))
        XCTAssertTrue(inventory.entries.filter { $0.kind == .legacyHint }.allSatisfy { $0.identity == nil })
        XCTAssertEqual(result.entryInventory.entries, inventory.entries)
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.entryInventory.issues, inventory.issues)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        try fm.removeItem(at: broken)
        try fm.removeItem(at: malformed.deletingLastPathComponent())
        try originalMarker.write(to: marker)
        try indexBytes.write(to: index)
        let repaired = try invocationTree(fixture.directory)
        let cancelled = Task { @MainActor in await model.inspectInvocationSurface() }
        cancelled.cancel()
        await cancelled.value
        XCTAssertEqual(model.readModel.entryInventory.issues, inventory.issues)
        XCTAssertEqual(try invocationTree(fixture.directory), repaired)
        await model.inspectInvocationSurface()
        XCTAssertFalse(model.readModel.entryInventory.issues.contains { $0.path == broken.path || $0.path == malformed.path })
        XCTAssertFalse(model.readModel.entryInventory.conflicts.contains { $0.reason == .foreignManagedIdentity })
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == missing.path })
        XCTAssertEqual(try invocationTree(fixture.directory), repaired)
        reportInvocationEntries(
            inventory.entries,
            paths: [shared, broken, peg, unverifiedPi, noMarker, config, rule, missing,
                    fixture.projection(.codex, "alpha"), fixture.projection(.codex, "beta"),
                    fixture.projection(.antigravity, "beta")],
            root: fixture.directory
        )
        print("ISSUE91 S5/S8 磁盘读回：Reefward 标记已核实；Pagugu 独占旧扩展有证；无标记和旧配置 Unknown；异源标记、修改投影与规则为冲突；缺投影和失联原件保留登记锚点；规则保留 2 条当前消费者；失败重查和恢复重查未写入。")
    }
}
