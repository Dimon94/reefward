import AppKit
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    private struct HandoffSample {
        let f: Fixture
        var library: URL { f.home.appendingPathComponent(".config/magpie") }
        var manifest: URL { library.appendingPathComponent("library.json") }
        var original: URL { f.checkout.appendingPathComponent("alpha") }
        var slot: URL { library.appendingPathComponent("library/skills/alpha") }
        var codex: URL { f.projection(.codex, "alpha") }
        var claude: URL { f.projection(.claude, "alpha") }
        var shared: URL { f.home.appendingPathComponent(".agents/skills/alpha") }
        var id: SkillIdentity { f.localIdentity("alpha") }

        func list(_ codex: Bool, shared: Bool = false, extra: String = "", alphaAgents: String? = nil) throws {
            let agents = alphaAgents ?? (codex ? #""codex","claude""# : #""claude""#)
            try f.write("""
            {"skills":[{"name":"alpha","source":{"kind":"folder","dir":"\(original.path)"},"agents":[\(agents)]},
            {"name":"beta","agents":["codex"]}],"sharedSkills":\(shared)\(extra)}
            """, at: manifest)
        }

        func stop() throws {
            try list(false)
            try FileManager.default.removeItem(at: codex)
        }

        func inventory(protectedOnly: Bool = false) throws -> [String: MagpiePreviewFixtures.Disk.EntryState] {
            try MagpiePreviewFixtures.Disk.inventory(at: f.directory).filter { key, _ in
                if key.hasPrefix("checkout/.git/") { return false }
                return !protectedOnly || key.hasPrefix("checkout/") || key.hasPrefix("home/.config/") ||
                    key.hasPrefix("home/.claude/") || key.hasSuffix("/beta")
            }
        }

        func verifyProjection() throws {
            let data = try Data(contentsOf: f.index(.codex, "catalog.tsv"))
            let rows = try SkillIndexArtifact(bytes: data, mode: .catalog).rows
            XCTAssertEqual(rows.map(\.skill_md_path), [codex.path + "/SKILL.md"])
            let marker = try Data(contentsOf: codex.appendingPathComponent(ManagedOwnershipMarker.fileName))
            XCTAssertEqual(try JSONDecoder().decode(ManagedOwnershipMarker.self, from: marker)
                .upstreamCheckoutCanonicalPath, f.checkout.path)
            XCTAssertTrue(try f.text(codex.appendingPathComponent("SKILL.md")).contains("Original body"))
        }

        @MainActor
        func review(_ model: AppModel, host: AgentHost = .codex) async {
            model.requestTakeover(for: id, host: host, initialLevel: .indexed)
            await model.reviewMagpieHandoff(at: library)
        }

        @MainActor
        func stopped(_ model: AppModel) async throws {
            await review(model)
            XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop)
            try stop()
            let before = try inventory()
            await model.recheckMagpieStop()
            XCTAssertTrue(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
            XCTAssertEqual(try inventory(), before)
        }
    }

    @MainActor
    private func handoffSample(in root: URL? = nil, usingPrivatePaths: Bool = false) async throws -> (HandoffSample, AppModel) {
        let sample = HandoffSample(f: try makeFixture(in: root))
        let f = sample.f
        try sample.list(true)
        try f.link(sample.original, at: sample.slot)
        try f.link(sample.slot, at: sample.codex)
        try f.link(sample.slot, at: sample.claude)
        let beta = sample.library.appendingPathComponent("library/skills/beta")
        try f.link(f.checkout.appendingPathComponent("beta"), at: beta)
        try f.link(beta, at: f.projection(.codex, "beta"))
        let model: AppModel
        let checkout: URL
        if usingPrivatePaths {
            model = AppModel(
                homeDirectory: URL(fileURLWithPath: "/private" + f.home.path, isDirectory: true),
                persistence: Persistence(directoryURL: f.registry.deletingLastPathComponent())
            )
            checkout = URL(fileURLWithPath: "/private" + f.checkout.path, isDirectory: true)
        } else {
            model = f.model()
            checkout = f.checkout
        }
        await model.start()
        await model.addProjectScanRoot(checkout)
        return (sample, model)
    }

    @MainActor
    func testFirstLevelChangeStopsAtMagpieDistribution() async throws {
        let (s, model) = try await handoffSample()
        for command in ["claude", "codex"] { try s.f.install(command) }
        await model.rescan()
        let before = try s.inventory()
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }

        try await driver.press { $0.hasPrefix("展开 ") }
        try await driver.press { $0 == "alpha，常驻自动" }
        try await driver.press("仅手动")
        _ = try await driver.element("这个技能由 Magpie 分发", exact: false)
        XCTAssertNil(model.readModel.managedSkill(for: s.id))
        XCTAssertEqual(try s.f.linkTarget(s.codex), s.slot.path)
        XCTAssertEqual(try s.f.linkTarget(s.claude), s.slot.path)
        XCTAssertEqual(try s.inventory(), before)

        try await driver.press("去交接 alpha")
        _ = try await driver.element("交接 Magpie 原件")
        XCTAssertEqual(model.pendingTakeoverPreview?.skillIdentity, s.id)
        XCTAssertNil(driver.find { $0 == "交接 beta" })
        XCTAssertEqual(try s.inventory(), before)
    }

    @MainActor
    func testLIB07S1S2S2rS6() async throws {
        let (s, model) = try await handoffSample()
        try await s.stopped(model)
        XCTAssertTrue(model.magpieHandoff?.entries.contains { $0.contains("Claude Code") && $0.contains("未选，继续由 Magpie 分发") } == true)
        let before = try s.inventory(protectedOnly: true)
        await model.confirmTakeover()
        XCTAssertNil(model.magpieHandoff, String(describing: model.magpieHandoff?.state))
        try s.verifyProjection()
        XCTAssertEqual(try s.inventory(protectedOnly: true), before)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let registry = try decoder.decode(RegistryDocument.self, from: Data(contentsOf: s.f.registry))
        XCTAssertEqual(registry.managedSkills.count, 1)
        let relation = try XCTUnwrap(registry.managedSkills.first?.externalHandoff)
        XCTAssertEqual(relation.host, .codex)
        XCTAssertEqual(relation.entryPath, s.codex.path)
        XCTAssertEqual(relation.distributor, .magpie)
        XCTAssertEqual(registry.visibilityClaims.map(\.host), [.codex])
        try s.list(false)
        await model.rescan()
        XCTAssertTrue(model.readModel.managedSkill(for: s.id)?.conflicts.isEmpty == true)
        try s.verifyProjection()
        try FileManager.default.moveItem(at: s.library, to: s.f.directory.appendingPathComponent("offline"))
        let reopened = s.f.model()
        await reopened.start()
        try s.verifyProjection()
        XCTAssertEqual(reopened.readModel.managedSkill(for: s.id)?.handoff, relation)
        try FileManager.default.moveItem(at: s.f.directory.appendingPathComponent("offline"), to: s.library)
        try FileManager.default.removeItem(at: s.codex)
        try s.f.link(s.slot, at: s.codex)
        await reopened.rescan()
        XCTAssertTrue(reopened.readModel.managedSkill(for: s.id)?.conflicts.contains {
            $0.reason == .externalEntryReturned && $0.recoverySuggestion.contains("外部入口重新出现")
        } == true)
        XCTAssertEqual(try s.f.linkTarget(s.codex), s.slot.path)
    }

    @MainActor
    func testLIB07HandoffThroughSystemPathAlias() async throws {
        let (s, model) = try await handoffSample(in: URL(fileURLWithPath: "/tmp", isDirectory: true), usingPrivatePaths: true)
        let slotAlias = "/tmp/\(s.f.directory.lastPathComponent)/home/.config/magpie/library/skills/alpha"
        try FileManager.default.removeItem(at: s.codex)
        try FileManager.default.createSymbolicLink(atPath: s.codex.path, withDestinationPath: slotAlias)
        XCTAssertEqual(try s.f.linkTarget(s.codex), slotAlias)
        let before = try s.inventory()
        await s.review(model)
        XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop)
        XCTAssertFalse(model.canConfirmTakeover)
        XCTAssertEqual(try s.inventory(), before)

        try FileManager.default.removeItem(at: s.codex)
        try s.f.link(s.library.appendingPathComponent("library/skills/beta"), at: s.codex)
        let retargeted = try s.inventory()
        await s.review(model)
        guard case .blocked = model.magpieHandoff?.state else { return XCTFail("更换目标后仍允许交接") }
        XCTAssertFalse(model.canConfirmTakeover)
        XCTAssertEqual(try s.inventory(), retargeted)

        try FileManager.default.removeItem(at: s.codex)
        try FileManager.default.createSymbolicLink(atPath: s.codex.path, withDestinationPath: slotAlias)
        try await s.stopped(model)
        let protected = try s.inventory(protectedOnly: true)
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: s.id)?.handoff?.host, .codex)
        try s.verifyProjection()
        XCTAssertEqual(try s.inventory(protectedOnly: true), protected)
    }

    @MainActor
    func testLIB07S4S5() async throws {
        let (s, model) = try await handoffSample()
        let before = try s.inventory()
        let driver = SkillSurfaceWindowDriver(rootView: MagpieHandoffSheet(model: model))
        defer { driver.close() }
        func canPressConfirm() async throws -> Bool {
            (try await driver.element("确认交接") as AnyObject).isAccessibilityEnabled?() == true
        }
        try await driver.press("交接 alpha")
        model.requestTakeover(for: s.id, host: .codex, initialLevel: .indexed)
        XCTAssertTrue(model.canConfirmTakeover)
        _ = try await driver.element("核对 Magpie 分发…")
        let unreviewed = try await canPressConfirm()
        XCTAssertFalse(unreviewed, "未核对 Magpie 名单时不能确认")
        await s.review(model)
        _ = try await driver.element("复核停发")
        let distributed = try await canPressConfirm()
        XCTAssertFalse(distributed, "未停发时不能确认")
        XCTAssertFalse(model.canConfirmTakeover)
        await model.confirmTakeover()
        await model.recheckMagpieStop()
        XCTAssertEqual(model.magpieHandoff?.state, .blocked(.stillDistributed(listed: true, bodyPresent: true)))
        model.cancelTakeover()
        XCTAssertEqual(try s.inventory(), before)
        try await s.stopped(model)
        let stopped = try s.inventory()
        model.cancelTakeover()
        model.requestTakeover(for: s.id, host: .codex)
        XCTAssertNil(model.magpieHandoff)
        XCTAssertNotNil(model.pendingTakeoverPreview)
        XCTAssertEqual(try s.inventory(), stopped)
        try s.list(true)
        try s.f.link(s.slot, at: s.codex)
        await model.rescan()
        try await s.stopped(model)
        try await driver.press("确认交接")
        _ = try await driver.element("已交接", exact: false)
        try s.verifyProjection()
        XCTAssertEqual(model.readModel.managedSkill(for: s.id)?.handoff?.entryPath, s.codex.path)
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB07S3S10() async throws {
        let (s, model) = try await handoffSample()
        try s.list(true, shared: true)
        try s.f.link(s.slot, at: s.shared)
        try FileManager.default.removeItem(at: s.codex)
        try s.f.link(s.shared, at: s.codex)
        let before = try s.inventory()
        await s.review(model)
        guard case .blocked(.sharedEntry) = model.magpieHandoff?.state else { return XCTFail("未阻断共享入口") }
        XCTAssertTrue(model.magpieHandoff?.entries.contains { $0.contains("Pi") && $0.contains(".agents/skills") } == true)
        XCTAssertEqual(try s.inventory(), before)
        try s.list(false, shared: true)
        let after = try s.inventory()
        await model.recheckMagpieStop()
        await model.confirmTakeover()
        XCTAssertFalse(model.canConfirmTakeover)
        XCTAssertEqual(try s.inventory(), after)
        try FileManager.default.removeItem(at: s.shared)
        try FileManager.default.removeItem(at: s.codex)
        try s.f.link(s.slot, at: s.codex)
        try s.list(true)
        await model.reviewMagpieHandoff(at: s.library)
        XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop)
        try s.stop()
        await model.recheckMagpieStop()
        await model.confirmTakeover()
        try s.verifyProjection()
    }

    @MainActor
    func testLIB07UnsupportedHostEvidenceGatesHandoff() async throws {
        let (s, model) = try await handoffSample()
        try s.list(true, alphaAgents: #""codex","claude","copilot""#)
        await s.review(model)
        XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop, String(describing: model.magpieHandoff?.state))
        XCTAssertTrue(model.magpieHandoff?.entries.contains("Copilot CLI · 在名单 · 分发不受本次交接影响") == true,
                      String(describing: model.magpieHandoff?.entries))
        try s.list(false, alphaAgents: #""claude","copilot""#)
        try FileManager.default.removeItem(at: s.codex)
        await model.recheckMagpieStop()
        XCTAssertTrue(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
        await model.confirmTakeover()
        try s.verifyProjection()
    }

    @MainActor
    func testVAL07CompatibleReadersNeedOneExplicitApproval() async throws {
        let (s, model) = try await handoffSample()
        let driver = SkillSurfaceWindowDriver(rootView: MagpieHandoffSheet(model: model))
        defer { driver.close() }
        let approve = "我已了解以上影响，同意本次交接"
        func enabled(_ label: String) async throws -> Bool {
            (try await driver.element(label) as AnyObject).isAccessibilityEnabled?() == true
        }
        func stop() async throws {
            try s.list(true, alphaAgents: #""codex","claude","cursor","alma""#)
            if !s.f.exists(s.codex) { try s.f.link(s.slot, at: s.codex) }
            await model.rescan()
            await s.review(model)
            XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop, String(describing: model.magpieHandoff?.state))
            try s.list(false, alphaAgents: #""claude","cursor","alma""#)
            try FileManager.default.removeItem(at: s.codex)
            await model.recheckMagpieStop()
            XCTAssertFalse(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
        }
        try await driver.press("交接 alpha")
        try await stop()
        _ = try await driver.element("会读取此入口的不支持宿主")
        _ = try await driver.element("Alma")
        _ = try await driver.element("无法确定是否读取此入口的宿主")
        _ = try await driver.element("Cursor")
        _ = try await driver.element("会看到 Reefward 写入的版本", exact: false)
        _ = try await driver.element("也可能影响它们", exact: false)

        let before = try s.inventory()
        let unapproved = try await enabled("确认交接")
        XCTAssertFalse(unapproved, "未确认影响时不能交接")
        await model.confirmTakeover()
        XCTAssertEqual(try s.inventory(), before)
        try await driver.press(approve)
        model.cancelTakeover()
        XCTAssertEqual(try s.inventory(), before)

        try await driver.press("交接 alpha")
        try await stop()
        let carriedOver = try await enabled("确认交接")
        XCTAssertFalse(carriedOver, "上次确认不能沿用")
        try await driver.press(approve)
        try await driver.press("确认交接")
        _ = try await driver.element("已交接", exact: false)
        try s.verifyProjection()
    }

    @MainActor
    func testVAL07ChangedReadersVoidApproval() async throws {
        enum Drift: CaseIterable { case listed, reader }
        for drift in Drift.allCases {
            let (s, model) = try await handoffSample()
            let driver = SkillSurfaceWindowDriver(rootView: MagpieHandoffSheet(model: model))
            defer { driver.close() }
            let approve = "我已了解以上影响，同意本次交接"
            try s.list(true, alphaAgents: #""codex","claude","copilot","alma""#)
            try await driver.press("交接 alpha")
            await s.review(model)
            XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop, String(describing: model.magpieHandoff?.state))
            try s.list(false, alphaAgents: #""claude","copilot","alma""#)
            try FileManager.default.removeItem(at: s.codex)
            await model.recheckMagpieStop()
            try await driver.press(approve)
            switch drift {
            case .listed: try s.list(false, alphaAgents: #""claude","copilot","alma","cursor""#)
            case .reader:
                try s.f.link(s.codex.deletingLastPathComponent(), at: s.f.home.appendingPathComponent(".copilot/skills"))
            }
            let before = try s.inventory()
            try await driver.press("确认交接")
            _ = try await driver.element("上次确认已作废", exact: false)
            XCTAssertFalse(model.canConfirmTakeover)
            XCTAssertEqual(try s.inventory(), before)

            try await driver.press("复核停发")
            _ = try await driver.element("无法确定是否读取此入口的宿主")
            _ = try await driver.element(drift == .listed ? "Cursor" : "Copilot CLI")
            XCTAssertFalse(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
            await model.confirmTakeover()
            XCTAssertEqual(try s.inventory(), before)
            try await driver.press(approve)
            try await driver.press("确认交接")
            _ = try await driver.element("已交接", exact: false)
            try s.verifyProjection()
        }
    }

    @MainActor
    func testVAL07ApprovalCannotReleaseHardBlocks() async throws {
        enum Origin: CaseIterable { case shared, ownership, emptyList, distributed }
        for origin in Origin.allCases {
            let (s, model) = try await handoffSample()
            try s.list(true, alphaAgents: #""codex","claude","alma""#)
            switch origin {
            case .shared:
                try s.list(true, shared: true, alphaAgents: #""codex","claude","alma""#)
                try s.f.link(s.slot, at: s.shared)
                try FileManager.default.removeItem(at: s.codex)
                try s.f.link(s.shared, at: s.codex)
            case .ownership:
                try FileManager.default.removeItem(at: s.codex)
                try s.f.link(s.original, at: s.codex)
            case .emptyList: try s.list(true, alphaAgents: "")
            case .distributed: break
            }
            await model.rescan()
            await s.review(model)
            if origin == .distributed { await model.recheckMagpieStop() }
            let before = try s.inventory()
            guard case .blocked(let block) = model.magpieHandoff?.state else {
                XCTFail("未阻断 \(origin)：\(String(describing: model.magpieHandoff?.state))")
                continue
            }
            switch origin {
            case .shared:
                guard case .sharedEntry = block else { XCTFail(block.message); continue }
            case .distributed: XCTAssertEqual(block, .stillDistributed(listed: true, bodyPresent: true))
            default: XCTAssertTrue(block.message.contains("无法核实 Magpie 分发归属"), block.message)
            }
            model.approveMagpieHandoff(true)
            XCTAssertFalse(model.canConfirmTakeover)
            await model.confirmTakeover()
            XCTAssertEqual(try s.inventory(), before)
        }
    }

    @MainActor
    func testLIB07S7() async throws {
        enum Drift: CaseIterable { case original, listed, occupied }
        for drift in Drift.allCases {
            let (s, model) = try await handoffSample()
            try await s.stopped(model)
            switch drift {
            case .original:
                try FileManager.default.moveItem(at: s.original, to: s.f.directory.appendingPathComponent("prior"))
                try s.f.writeSkill("alpha", at: s.original.appendingPathComponent("SKILL.md"))
            case .listed: try s.list(true)
            case .occupied: try s.f.link(s.f.directory.appendingPathComponent("missing"), at: s.codex)
            }
            let before = try s.inventory()
            await model.confirmTakeover()
            let state = try XCTUnwrap(model.magpieHandoff?.state)
            switch drift {
            case .original: XCTAssertTrue(state.message.contains("原件已变化"))
            case .listed: XCTAssertEqual(state, .awaitingStop)
            case .occupied: XCTAssertEqual(state, .blocked(.stillDistributed(listed: false, bodyPresent: true)))
            }
            XCTAssertFalse(model.canConfirmTakeover)
            XCTAssertEqual(try s.inventory(), before)
        }
    }

    @MainActor
    func testLIB07S8() async throws {
        let (s, model) = try await handoffSample()
        try await s.stopped(model)
        let dir = s.codex.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir) }
        let before = try s.inventory()
        await model.confirmTakeover()
        guard case .failed(let reason) = model.magpieHandoff?.state else { return XCTFail("写入失败未披露") }
        XCTAssertTrue(reason.contains(s.codex.path))
        XCTAssertTrue(model.magpieHandoff?.state.message.contains("重新核对") == true)
        XCTAssertEqual(try s.inventory(), before)
    }

    @MainActor
    func testLIB07S8b() async throws {
        let (s, _) = try await handoffSample()
        let model = s.f.model(persistence: Persistence(directoryURL: s.f.registry.deletingLastPathComponent()) {
            throw CocoaError(.fileWriteOutOfSpace)
        })
        await model.start()
        try await s.stopped(model)
        let registry = try Data(contentsOf: s.f.registry)
        let before = try s.inventory(protectedOnly: true)
        await model.confirmTakeover()
        XCTAssertEqual(try Data(contentsOf: s.f.registry), registry)
        XCTAssertEqual(try s.inventory(protectedOnly: true), before)
        try s.verifyProjection()
        XCTAssertNil(model.readModel.managedSkill(for: s.id))
        let message = try XCTUnwrap(model.magpieHandoff?.state.message)
        for detail in ["重新核对", "未登记的落盘实物", s.codex.path, s.f.index(.codex, "SKILL.md").deletingLastPathComponent().path] {
            XCTAssertTrue(message.contains(detail), message)
        }
        XCTAssertFalse(model.canConfirmTakeover)
        await model.reviewMagpieHandoff(at: s.library)
        XCTAssertFalse(model.canConfirmTakeover)
    }

    @MainActor
    func testLIB07S9() async throws {
        enum Origin: CaseIterable { case legacy, project, router, command, unreadable }
        for origin in Origin.allCases {
            let (s, model) = try await handoffSample()
            switch origin {
            case .legacy:
                try FileManager.default.removeItem(at: s.slot)
                try FileManager.default.copyItem(at: s.original, to: s.slot)
            case .project:
                try s.f.link(s.slot, at: s.f.checkout.appendingPathComponent(".agents/skills/alpha"))
            case .router:
                let router = s.library.appendingPathComponent("skill-router/012345abcdef")
                try s.f.link(s.slot, at: router.appendingPathComponent(".skills/alpha"))
                try s.f.link(router, at: s.codex.deletingLastPathComponent().appendingPathComponent("magpie-skills"))
            case .command:
                let command = s.f.home.appendingPathComponent(".claude/commands/alpha.md")
                try s.f.write("command", at: command)
                try s.list(true, extra: #","applied":{"claude":{"routerCommands":[{"name":"alpha","path":"\#(command.path)","hash":"unknown"}]}}"#)
            case .unreadable: try s.f.write("{", at: s.manifest)
            }
            let before = try s.inventory()
            await s.review(model, host: origin == .command ? .claude : .codex)
            guard case .blocked(let reason) = model.magpieHandoff?.state else { return XCTFail("未阻断 \(origin)") }
            switch origin {
            case .legacy: XCTAssertEqual(reason, .originalOnlyInLibrary)
            case .unreadable: XCTAssertTrue(reason.message.contains("无法识别"))
            default: XCTAssertTrue(reason.message.contains("V1 不支持"), reason.message)
            }
            await model.confirmTakeover()
            XCTAssertFalse(model.canConfirmTakeover)
            XCTAssertEqual(try s.inventory(), before)
        }
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB07LocalFolder() async throws {
        let f = try makeFixture()
        let model = f.model()
        await model.start()
        let folder = f.directory.appendingPathComponent("standalone")
        try f.writeSkill("standalone", at: folder.appendingPathComponent("SKILL.md"))
        let choices = try await model.previewLocalFolder(folder)
        let choice = try XCTUnwrap(choices.first)
        let preview = try await model.preview(Selection(skill: choice, targets: [:]))
        guard case .stored = try await model.confirm(preview) else { return XCTFail("入库失败") }
        let library = f.home.appendingPathComponent(".config/magpie")
        let slot = library.appendingPathComponent("library/skills/standalone")
        let link = f.projection(.codex, "standalone")
        try f.link(folder, at: slot)
        try f.link(slot, at: link)
        let manifest = library.appendingPathComponent("library.json")
        let row = #"{"skills":[{"name":"standalone","source":{"kind":"folder","dir":"\#(folder.path)"},"agents":["codex"]}]}"#
        try f.write(row, at: manifest)
        await model.rescan()
        model.requestTakeover(for: choice.id, host: .codex, initialLevel: .manualOnly)
        await model.reviewMagpieHandoff(at: library)
        XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop)
        try f.write(row.replacingOccurrences(of: #"["codex"]"#, with: "[]"), at: manifest)
        try FileManager.default.removeItem(at: link)
        await model.recheckMagpieStop()
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: choice.id)?.handoff?.host, .codex)
        XCTAssertFalse(f.exists(f.index(.codex, "catalog.tsv")))
        XCTAssertTrue(f.exists(link.appendingPathComponent(ManagedOwnershipMarker.fileName)))
    }
}
