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

        func list(_ codex: Bool, shared: Bool = false, extra: String = "") throws {
            let agents = codex ? #""codex","claude""# : #""claude""#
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
    private func handoffSample() async throws -> (HandoffSample, AppModel) {
        let sample = HandoffSample(f: try makeFixture())
        let f = sample.f
        try sample.list(true)
        try f.link(sample.original, at: sample.slot)
        try f.link(sample.slot, at: sample.codex)
        try f.link(sample.slot, at: sample.claude)
        let beta = sample.library.appendingPathComponent("library/skills/beta")
        try f.link(f.checkout.appendingPathComponent("beta"), at: beta)
        try f.link(beta, at: f.projection(.codex, "beta"))
        let model = f.model()
        await model.start()
        await model.addProjectScanRoot(f.checkout)
        return (sample, model)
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
    func testLIB07S4S5() async throws {
        let (s, model) = try await handoffSample()
        let before = try s.inventory()
        await s.review(model)
        let native = MagpiePreviewTests.NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }
        _ = try await native.element("核对 Magpie 分发…", in: native.host)
        _ = try await native.element("复核停发", in: native.host)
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

extension ControlPlaneE2ETests {
    private func exportFixture(shared: Bool = false) throws -> (fixture: Fixture, library: URL, source: URL, folder: URL) {
        let f = try makeFixture()
        let library = f.home.appendingPathComponent(".config/magpie")
        let source = library.appendingPathComponent("library/skills/legacy")
        let folder = f.directory.appendingPathComponent("exported")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = library.appendingPathComponent("library.json")
        try f.write("""
        {"skills":[{"name":"legacy","agents":["codex","claude"]},{"name":"beta","agents":["codex"]}],"sharedSkills":\(shared)}
        """, at: manifest)
        try f.writeSkill("legacy", body: "Use resources/guide.txt and scripts/check.sh.", at: source.appendingPathComponent("SKILL.md"))
        try f.write("unique-legacy-guide", at: source.appendingPathComponent("resources/guide.txt"))
        let script = source.appendingPathComponent("scripts/check.sh")
        try f.write("#!/bin/sh\nprintf export-script-ok", at: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("reference.txt").path,
                                                   withDestinationPath: "resources/guide.txt")
        try f.writeSkill("beta", at: library.appendingPathComponent("library/skills/beta/SKILL.md"))
        try f.link(source, at: f.projection(.claude, "legacy"))
        try f.link(source, at: shared ? f.home.appendingPathComponent(".agents/skills/legacy") : f.projection(.codex, "legacy"))
        try f.link(library.appendingPathComponent("library/skills/beta"), at: f.projection(.codex, "beta"))
        return (f, library, source, folder)
    }

    @MainActor
    func testLIB08CopiesAndHandsOffAnIndependentOriginal() async throws {
        let (f, library, source, folder) = try exportFixture()
        let model = f.model()
        await model.start()
        await model.previewMagpie(.open(library))
        let id = MagpieImport.RecordID(rawValue: "skills[0]")
        let first = try await model.prepareMagpieExport(id, in: folder)
        let beforeCancel = try MagpiePreviewFixtures.Disk.inventory(at: f.directory)
        model.cancelMagpieExport()
        do {
            try await model.confirmMagpieExport(first)
            XCTFail("取消后的预览仍然能迁出")
        } catch SourceInstallationError.expired {}
        XCTAssertEqual(try MagpiePreviewFixtures.Disk.inventory(at: f.directory), beforeCancel)
        let review = try await model.prepareMagpieExport(id, in: folder)
        try await model.confirmMagpieExport(review)
        let receipt = try XCTUnwrap(model.exportedMagpieOriginal)
        XCTAssertTrue(receipt.registered, receipt.registrationProblem ?? "")
        XCTAssertTrue(review.destinationMatches(receipt.directory))
        XCTAssertEqual(try f.linkTarget(review.destination.appendingPathComponent("reference.txt")), "resources/guide.txt")
        do {
            try await model.confirmMagpieExport(review)
            XCTFail("同一确认可重复迁出")
        } catch SourceInstallationError.expired {}
        await model.reviewExportedMagpieHandoff(for: .codex)
        XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop)
        XCTAssertFalse(model.canConfirmTakeover)
        let untouched = f.projection(.claude, "legacy")
        let beta = f.projection(.codex, "beta")
        let unrelated = try [f.linkTarget(untouched), f.linkTarget(beta)]
        let manifest = library.appendingPathComponent("library.json")
        try f.write(try f.text(manifest).replacingOccurrences(of: #""codex","claude""#, with: #""claude""#), at: manifest)
        try FileManager.default.removeItem(at: f.projection(.codex, "legacy"))
        await model.recheckMagpieStop()
        XCTAssertTrue(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
        await model.confirmTakeover()
        XCTAssertEqual(model.readModel.managedSkill(for: receipt.identity)?.handoff?.host, .codex)
        XCTAssertEqual(try [f.linkTarget(untouched), f.linkTarget(beta)], unrelated)
        XCTAssertEqual(try f.text(source.appendingPathComponent("resources/guide.txt")), "unique-legacy-guide")
        try FileManager.default.moveItem(at: library, to: f.directory.appendingPathComponent("offline-library"))
        let reopened = f.model()
        await reopened.start()
        XCTAssertEqual(reopened.retainedSourcePath(for: receipt.identity), review.destination.path)
        let installed = f.projection(.codex, "legacy")
        XCTAssertEqual(try f.text(installed.appendingPathComponent("resources/guide.txt")), "unique-legacy-guide")
        let script = installed.appendingPathComponent("scripts/check.sh")
        let process = Process()
        let output = Pipe()
        process.executableURL = script
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                       "export-script-ok")
    }

    @MainActor
    func testLIB08RefusesExternalLinksAndLateOccupation() async throws {
        let (f, library, source, folder) = try exportFixture()
        let model = f.model()
        await model.start()
        await model.previewMagpie(.open(library))
        let id = MagpieImport.RecordID(rawValue: "skills[0]")
        let external = source.appendingPathComponent("external.txt")
        try f.link(library.appendingPathComponent("library/skills/beta/SKILL.md"), at: external)
        do {
            _ = try await model.prepareMagpieExport(id, in: folder)
            XCTFail("允许复制依赖旧库的链接")
        } catch MagpieExport.Failure.legacyDependency(let path) {
            XCTAssertEqual(MagpieImportReader.ScopedDisk.path(path), MagpieImportReader.ScopedDisk.path(external.path))
        }
        try FileManager.default.removeItem(at: external)
        let stale = try await model.prepareMagpieExport(id, in: folder)
        let resource = source.appendingPathComponent("resources/guide.txt")
        try f.write("edited after preview", at: resource)
        do {
            try await model.confirmMagpieExport(stale)
            XCTFail("原件变化后仍然发布了目标")
        } catch MagpieExport.Failure.originalChanged {}
        XCTAssertFalse(f.exists(stale.destination))
        let readOnly = try await model.prepareMagpieExport(id, in: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        do {
            try await model.confirmMagpieExport(readOnly)
            XCTFail("只读目录返回已迁出")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(try f.children(folder), [])
        let review = try await model.prepareMagpieExport(id, in: folder)
        try f.write("keep", at: review.destination)
        let oldManifest = try Data(contentsOf: library.appendingPathComponent("library.json"))
        do {
            try await model.confirmMagpieExport(review)
            XCTFail("覆盖已占用目标")
        } catch MagpieExport.Failure.occupied {}
        XCTAssertEqual(try f.text(review.destination), "keep")
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("library.json")), oldManifest)
        XCTAssertEqual(try f.linkTarget(f.projection(.codex, "legacy")), source.path)
        XCTAssertFalse(f.exists(f.registry))
    }

    @MainActor
    func testLIB08KeepsCopyWhenRegistryFailsAndBlocksSharedTakeover() async throws {
        let (f, library, _, folder) = try exportFixture(shared: true)
        let initial = f.model()
        await initial.start()
        await initial.addProjectScanRoot(f.checkout)
        let failure = f.model(persistence: Persistence(directoryURL: f.registry.deletingLastPathComponent()) {
            throw CocoaError(.fileWriteOutOfSpace)
        })
        await failure.start()
        await failure.previewMagpie(.open(library))
        let id = MagpieImport.RecordID(rawValue: "skills[0]")
        let review = try await failure.prepareMagpieExport(id, in: folder)
        let oldRegistry = try Data(contentsOf: f.registry)
        try await failure.confirmMagpieExport(review)
        let saved = try XCTUnwrap(failure.exportedMagpieOriginal)
        XCTAssertFalse(saved.registered)
        XCTAssertNotNil(saved.registrationProblem)
        XCTAssertTrue(review.destinationMatches(saved.directory))
        await failure.retryMagpieExportRegistration()
        XCTAssertEqual(try Data(contentsOf: f.registry), oldRegistry)
        XCTAssertTrue(review.destinationMatches(saved.directory))

        let otherFolder = folder.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: false)
        let model = f.model()
        await model.start()
        await model.previewMagpie(.open(library))
        let second = try await model.prepareMagpieExport(id, in: otherFolder)
        try await model.confirmMagpieExport(second)
        await model.reviewExportedMagpieHandoff(for: .codex)
        guard case .blocked(.sharedEntry) = model.magpieHandoff?.state else {
            return XCTFail(String(describing: model.magpieHandoff?.state))
        }
        XCTAssertFalse(model.canConfirmTakeover)
        model.cancelMagpieExport()
        XCTAssertNil(model.magpieHandoff)
        XCTAssertNil(model.pendingTakeoverPreview)
        XCTAssertTrue(f.exists(second.destination.appendingPathComponent("SKILL.md")))
    }
}
