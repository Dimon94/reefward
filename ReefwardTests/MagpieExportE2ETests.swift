import SwiftUI
import XCTest
@testable import Reefward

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
        let reject = f.directory.appendingPathComponent("reject-handoff")
        let model = f.model(persistence: Persistence(directoryURL: f.registry.deletingLastPathComponent()) {
            if FileManager.default.fileExists(atPath: reject.path) { throw CocoaError(.fileWriteOutOfSpace) }
        })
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
        await model.recheckMagpieStop()
        XCTAssertFalse(model.canConfirmTakeover)
        let untouched = f.projection(.claude, "legacy")
        let beta = f.projection(.codex, "beta")
        let unrelated = try [f.linkTarget(untouched), f.linkTarget(beta)]
        let manifest = library.appendingPathComponent("library.json")
        try f.write(try f.text(manifest).replacingOccurrences(of: #""codex","claude""#, with: #""claude""#), at: manifest)
        try FileManager.default.removeItem(at: f.projection(.codex, "legacy"))
        await model.recheckMagpieStop()
        XCTAssertTrue(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
        let registry = try Data(contentsOf: f.registry)
        try f.write("reject", at: reject)
        await model.confirmTakeover()
        XCTAssertEqual(try Data(contentsOf: f.registry), registry)
        XCTAssertNil(model.readModel.managedSkill(for: receipt.identity))
        XCTAssertNotNil(model.magpieHandoff?.registrationRetry)
        let projection = f.projection(.codex, "legacy")
        let projectedBody = projection.appendingPathComponent("SKILL.md")
        let originalBody = try f.text(projectedBody)
        let index = f.index(.codex, "catalog.tsv")
        let originalIndex = try Data(contentsOf: index)
        let directory = try XCTUnwrap(DiskDirectoryIdentity(projection.path))
        try FileManager.default.removeItem(at: reject)
        try f.write(originalBody + "\nuser edit", at: projectedBody)
        await model.confirmTakeover()
        XCTAssertEqual(try f.text(projectedBody), originalBody + "\nuser edit")
        XCTAssertEqual(try Data(contentsOf: f.registry), registry)
        try f.write(originalBody, at: projectedBody)
        for path in [projectedBody, projection] {
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int)
            let changed = mode & ~0o222
            try FileManager.default.setAttributes([.posixPermissions: changed], ofItemAtPath: path.path)
            await model.confirmTakeover()
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int, changed)
            XCTAssertEqual(try Data(contentsOf: f.registry), registry, "\(path.lastPathComponent) 权限变化后仍补登记")
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path.path)
        }
        await model.confirmTakeover()
        XCTAssertEqual(DiskDirectoryIdentity(projection.path), directory)
        XCTAssertEqual(try Data(contentsOf: index), originalIndex)
        XCTAssertEqual(model.readModel.managedSkill(for: receipt.identity)?.handoff?.host, .codex,
                       String(describing: model.magpieHandoff?.state))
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
    func testLIB08RefusesVacantHostRoots() async throws {
        let (f, library, source, folder) = try exportFixture()
        let renamed = source.deletingLastPathComponent().appendingPathComponent("skills")
        try FileManager.default.moveItem(at: source, to: renamed)
        let manifest = library.appendingPathComponent("library.json")
        try f.write(try f.text(manifest).replacingOccurrences(of: #""name":"legacy""#, with: #""name":"skills""#),
                    at: manifest)
        try f.writeSkill("skills", at: renamed.appendingPathComponent("SKILL.md"))
        try f.writeSkill("child", at: renamed.appendingPathComponent("child/SKILL.md"))
        let model = f.model()
        await model.start()
        await model.previewMagpie(.open(library))
        let id = MagpieImport.RecordID(rawValue: "skills[0]")
        let sensitive = try XCTUnwrap(folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames)
        let routes = [
            ("project/.claude", "project/.CLAUDE"),
            ("candidate/.codex", "candidate/.CODEX"),
            ("home/.pi/agent", "home/.PI/AGENT")
        ]
        for (standard, variant) in routes {
            let selected = f.directory.appendingPathComponent(sensitive ? standard : variant)
            try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
            let paths = sensitive ? [standard] : [standard, variant]
            let before = try MagpiePreviewFixtures.Disk.inventory(at: f.directory)
            for path in paths {
                let parent = f.directory.appendingPathComponent(path)
                XCTAssertEqual(DiskDirectoryIdentity(parent.path), DiskDirectoryIdentity(selected.path))
                do {
                    let preview = try await model.prepareMagpieExport(id, in: parent)
                    try await model.confirmMagpieExport(preview)
                    XCTFail("迁出创建了尚不存在的宿主根：\(parent.path)")
                } catch MagpieExport.Failure.invalidDestination {}
                XCTAssertTrue(try MagpiePreviewFixtures.Disk.inventory(at: f.directory) == before, parent.path)
            }
        }
        let allowed = f.directory.appendingPathComponent(sensitive ? "plain/.CLAUDE" : "plain/not-claude")
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        let preview = try await model.prepareMagpieExport(id, in: allowed)
        try await model.confirmMagpieExport(preview)
        XCTAssertTrue(f.exists(preview.destination.appendingPathComponent("child/SKILL.md")))
        XCTAssertTrue(model.exportedMagpieOriginal?.registered == true)
    }

    @MainActor
    func testLIB08RefusesExternalLinksAndLateOccupation() async throws {
        let (f, library, source, folder) = try exportFixture()
        let model = f.model()
        await model.start()
        await model.previewMagpie(.open(library))
        let id = MagpieImport.RecordID(rawValue: "skills[0]")
        let sensitive = try XCTUnwrap(folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames)
        var protectedRoutes = [".claude/skills", ".agents/skills", ".pi/skills", ".agent/skills"]
        if !sensitive { protectedRoutes += [".CLAUDE/skills", ".CODEX/SKILLS", ".AGENTS/SKILLS"] }
        var protected = try protectedRoutes.enumerated().map { i, route in
            let workspace = f.directory.appendingPathComponent("workspace-\(i)/" + route)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            return workspace
        }
        let alias = f.directory.appendingPathComponent("project-alias")
        try f.link(protected[0], at: alias)
        protected.append(alias)
        if !sensitive {
            let personal = f.home.appendingPathComponent(".PI/AGENT/SKILLS")
            try FileManager.default.createDirectory(at: personal, withIntermediateDirectories: true)
            protected.append(personal)
            protected.append(library.deletingLastPathComponent().appendingPathComponent("MAGPIE"))
        }
        for workspace in protected {
            let before = try MagpiePreviewFixtures.Disk.inventory(at: f.directory)
            do {
                let preview = try await model.prepareMagpieExport(id, in: workspace)
                try await model.confirmMagpieExport(preview)
                XCTFail("仅确认迁出即可写入受保护目录：\(workspace.path)")
            } catch MagpieExport.Failure.invalidDestination {}
            XCTAssertTrue(try MagpiePreviewFixtures.Disk.inventory(at: f.directory) == before, workspace.path)
        }
        let ordinary = f.directory.appendingPathComponent(sensitive ? "ordinary/.CLAUDE/skills" : "ordinary/.claude/skills-old")
        try FileManager.default.createDirectory(at: ordinary, withIntermediateDirectories: true)
        _ = try await model.prepareMagpieExport(id, in: ordinary)
        model.cancelMagpieExport()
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

    @MainActor
    func testLIB08UnsupportedHostEvidenceGatesRelocatedHandoff() async throws {
        for host in ["cursor", "copilot"] {
            let (f, library, _, folder) = try exportFixture()
            let manifest = library.appendingPathComponent("library.json")
            try f.write(try f.text(manifest).replacingOccurrences(of: #""codex","claude""#,
                                                                  with: #""codex","claude","\#(host)""#), at: manifest)
            let model = f.model()
            await model.start()
            await model.previewMagpie(.open(library))
            let id = MagpieImport.RecordID(rawValue: "skills[0]")
            let review = try await model.prepareMagpieExport(id, in: folder)
            try await model.confirmMagpieExport(review)
            await model.reviewExportedMagpieHandoff(for: .codex)
            XCTAssertEqual(model.magpieHandoff?.state, .awaitingStop, String(describing: model.magpieHandoff?.state))
            let unaffected = model.magpieHandoff?.entries.contains("Copilot CLI · 在名单 · 分发不受本次交接影响")
            XCTAssertEqual(unaffected, host == "copilot")
            let receipt = try XCTUnwrap(model.exportedMagpieOriginal)
            try f.write(try f.text(manifest).replacingOccurrences(of: #""codex","claude","\#(host)""#,
                                                                  with: #""claude","\#(host)""#), at: manifest)
            try FileManager.default.removeItem(at: f.projection(.codex, "legacy"))
            await model.recheckMagpieStop()
            if host == "cursor" {
                XCTAssertFalse(model.canConfirmTakeover)
                await model.confirmTakeover()
                XCTAssertFalse(f.exists(f.projection(.codex, "legacy")))
                model.approveMagpieHandoff(true)
                try f.write(try f.text(manifest).replacingOccurrences(of: #""claude","cursor""#,
                                                                      with: #""claude","cursor","alma""#), at: manifest)
                await model.confirmTakeover()
                XCTAssertTrue(model.magpieHandoff?.state.message.contains("上次确认已作废") == true,
                              String(describing: model.magpieHandoff?.state))
                XCTAssertFalse(f.exists(f.projection(.codex, "legacy")))
                await model.recheckMagpieStop()
                XCTAssertFalse(model.canConfirmTakeover)
                model.approveMagpieHandoff(true)
            }
            XCTAssertTrue(model.canConfirmTakeover, String(describing: model.magpieHandoff?.state))
            await model.confirmTakeover()
            XCTAssertEqual(model.readModel.managedSkill(for: receipt.identity)?.handoff?.host, .codex)
        }
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    private func choose(_ folder: URL, in driver: SkillSurfaceWindowDriver, message: String? = nil, prompt: String? = nil) async throws {
        let panel = try await driver.waitFor("目录选择器") {
            NSApp.windows.lazy.compactMap { $0 as? NSOpenPanel }.first(where: \.isVisible)
        }
        defer { if panel.isVisible { panel.cancel(nil) } }
        if let message { XCTAssertEqual(panel.message, message) }
        if let prompt { XCTAssertEqual(panel.prompt, prompt) }
        panel.directoryURL = folder
        let expected = folder.resolvingSymlinksInPath().path
        _ = try await driver.waitFor("选择器定位到夹具目录") {
            panel.url?.resolvingSymlinksInPath().path == expected ? true : nil
        }
        try XCTUnwrap(panel.sheetParent).endSheet(panel, returnCode: .OK)
        _ = try await driver.waitFor("选择器关闭") { panel.isVisible ? nil : true }
    }

    @MainActor
    private func openMainWindow(_ model: AppModel, _ menu: MainWindowMenu) async throws -> SkillSurfaceWindowDriver {
        await model.start()
        let driver = SkillSurfaceWindowDriver(rootView: MainWindowMenuHost(model: model, menu: menu))
        _ = try await driver.element("添加")
        driver.window.becomeKey()
        _ = try await driver.waitFor("菜单可用") { menu.show == nil ? nil : true }
        return driver
    }

    @MainActor
    func testVAL07MenuPicksMagpieLibrary() async throws {
        let (f, library, _, _) = try exportFixture()
        let menu = MainWindowMenu(directory: library)
        let driver = try await openMainWindow(f.model(), menu)
        defer { driver.close() }

        menu.show?(.magpie)
        try await choose(library, in: driver, message: "选择 Magpie 库目录。Reefward 只读预览，不改动旧库。", prompt: "预览迁移")
        _ = try await driver.waitFor("原件待核实") { driver.find { $0.hasPrefix("原件待核实") } }
    }

    @MainActor
    func testVAL07MagpiePreviewPicksExportFolder() async throws {
        let (f, library, _, folder) = try exportFixture()
        let model = f.model()
        let menu = MainWindowMenu(directory: folder)
        let driver = try await openMainWindow(model, menu)
        defer { driver.close() }

        await model.previewMagpie(.open(library))
        try await driver.press("迁出原件…")
        try await driver.press("选择文件夹…")
        try await choose(folder, in: driver)
        _ = try await driver.element("新位置")
    }

    @MainActor
    func testVAL07MenuPicksProjectScanRoot() async throws {
        let f = try makeFixture()
        let model = f.model()
        let menu = MainWindowMenu(directory: f.checkout)
        let driver = try await openMainWindow(model, menu)
        defer { driver.close() }

        menu.show?(.scanRoots)
        try await driver.press("添加项目文件夹…")
        try await choose(f.checkout, in: driver, message: "选择一个项目文件夹。Reefward 会只读列出其中的技能。", prompt: "添加项目文件夹")
        _ = try await driver.waitFor("扫描范围已登记") { model.readModel.projectScanRoots.isEmpty ? nil : true }
    }

    @MainActor
    func testVAL07AddSourcePicksFolderForLibraryOnly() async throws {
        let f = try makeFixture()
        let model = f.model()
        let folder = f.directory.appendingPathComponent("local/alpha")
        try f.writeSkill("alpha", at: folder.appendingPathComponent("SKILL.md"))
        let menu = MainWindowMenu(directory: folder)
        let driver = try await openMainWindow(model, menu)
        defer { driver.close() }

        menu.show?(.localFolder)
        try await driver.press("选择文件夹…")
        try await choose(folder, in: driver)
        _ = try await driver.waitFor("文件夹预览") { model.sourceChoices.isEmpty ? nil : true }
        try await driver.press("选择 alpha")
        try await driver.press("仅加入我的 Skill")
        _ = try await driver.waitFor("仅加入预览") { model.pendingInstallPreview?.items.isEmpty == true ? true : nil }
    }
}

@MainActor
private final class MainWindowMenu {
    let directory: URL
    var show: ((MainWindowPanel) -> Void)?

    init(directory: URL) { self.directory = directory }
}

private struct MainWindowMenuHost: View {
    let model: AppModel
    let menu: MainWindowMenu
    @FocusedValue(\.showMainWindowPanel) private var show

    var body: some View {
        let _ = menu.show = show
        ContentView(model: model)
            .fileDialogDefaultDirectory(menu.directory)
    }
}
