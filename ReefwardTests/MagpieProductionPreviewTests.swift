import Darwin
import XCTest
@testable import Reefward

extension MagpiePreviewTests {
    @MainActor
    func testProductionPreviewLocksManualClaimForTheSameManagedOriginal() async throws {
        let disk = try MagpiePreviewFixtures.Disk()
        defer { disk.remove() }
        let key = "github.com/demo/reef"
        let checkout = disk.path("projects/managed")
        let foreignCheckout = disk.path("projects/foreign")
        for source in ["managed", "foreign"] {
            try disk.skill("projects/\(source)/reed")
            try disk.write("projects/\(source)/.git/config", "[remote \"origin\"]\nurl = https://\(key).git\n")
        }
        let registeredCheckout = (checkout as NSString).standardizingPath
        for (slot, source) in [("matched", "managed"), ("closed", "managed"), ("unverified", "managed"), ("foreign", "foreign")] {
            try disk.link("old/library/skills/\(slot)", "projects/\(source)/reed")
        }
        try disk.skill("home/.codex/skills/reed", flags: "disable-model-invocation: true\nuser-invocable: true\n")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: key, repositoryRelativePath: "reed",
                                            upstreamCheckoutCanonicalPath: registeredCheckout)
        try disk.write("home/.codex/skills/reed/" + ManagedOwnershipMarker.fileName, JSONEncoder().encode(marker))
        var registry = RegistryDocument.empty
        let projects = (disk.path("projects") as NSString).standardizingPath
        registry.projectScanRoots = [.init(canonicalPath: projects, asFoundPath: projects)]
        registry.managedSkills = [.init(skillSourceKey: key, repositoryRelativePath: "reed",
                                        upstreamCheckoutCanonicalPath: registeredCheckout, directorySlug: "reed")]
        registry.visibilityClaims = [.init(skillSourceKey: key, repositoryRelativePath: "reed", host: .codex,
                                            exposureLevel: .manualOnly)]
        try disk.write("data/registry.json", JSONEncoder().encode(registry))
        try disk.write("data/audit-history.json", JSONEncoder().encode(AuditDocument.empty))
        let model = AppModel(homeDirectory: disk.home, persistence: Persistence(directoryURL: disk.root.appendingPathComponent("data")),
                             projectionReconciler: ReadOnlyPreviewProjections())
        await model.start()
        guard model.registryReady else { return XCTFail("合成 Registry 未加载") }

        func record(_ name: String, source: [String: String]? = nil, closed: Bool = false) -> [String: Any] {
            var record: [String: Any] = ["name": name, "called": "reed", "agents": ["codex", "claude"],
                                         "router": "unsupported", "offHere": closed, "home": ["dir": checkout + "/reed"]]
            record["source"] = source
            return record
        }
        let gitSource = ["kind": "github", "repo": "demo/reef", "path": "reed"]
        let sourceKey = SkillSourceKey.remoteURL(key)
        for kind in ["folder", "github"] {
            let folder = kind == "folder"
            let source = folder ? ["kind": "folder", "dir": checkout + "/reed"] : gitSource
            let foreignSource = folder ? ["kind": "folder", "dir": foreignCheckout + "/reed"] : gitSource
            try disk.manifest(["skills": [record("matched", source: source), record("foreign", source: foreignSource),
                                           record("unverified"), record("closed", source: source, closed: true)]])
            let before = try disk.inventory()
            await model.previewMagpie(.open(disk.old))
            let state = try preview(model)
            let sorted = state.rows.values.sorted { $0.id.rawValue < $1.id.rawValue }
            XCTAssertEqual(sorted.count, 4)
            let matched = try XCTUnwrap(sorted.first)
            let foreign = try XCTUnwrap(sorted.dropFirst().first)
            let unverified = try XCTUnwrap(sorted.dropFirst(2).first)
            let closed = try XCTUnwrap(sorted.last)
            let skillURL = URL(fileURLWithPath: checkout + "/reed", isDirectory: false)
            XCTAssertEqual(matched.original, .verified(folder ? .folder(root: skillURL, skill: skillURL)
                : .git(sourceKey: sourceKey, checkout: URL(fileURLWithPath: checkout, isDirectory: false), relativePath: "reed")), kind)
            XCTAssertFalse(matched.record.rules.contains { $0.origin == .original }, kind)
            let fact = try XCTUnwrap(matched.entries.first?.hostsByRecord[matched.id]?[.codex])
            XCTAssertEqual(fact.authority, .known(.reefward), kind)
            XCTAssertTrue(fact.hasEnabledDistribution, kind)
            XCTAssertEqual(matched.claims, [.codex: .manualOnly], kind)
            XCTAssertEqual(state.suggestion(matched.id, .codex), .manualOnly, kind)
            XCTAssertEqual(matched.marks[.claude], .partial, kind)
            XCTAssertNil(foreign.claims, kind)
            XCTAssertEqual(state.suggestion(foreign.id, .codex), .unknown, kind)
            XCTAssertNil(unverified.claims, kind)
            XCTAssertEqual(state.suggestion(unverified.id, .codex), .unknown, kind)
            XCTAssertEqual(state.suggestion(closed.id, .codex), .inactive, kind)

            await model.previewMagpie(.suggest(matched.id, .codex, .direct))
            let inline = try preview(model)
            XCTAssertTrue(inline.selection.isEmpty, kind)
            XCTAssertEqual(inline.suggestion(matched.id, .codex), .manualOnly, kind)
            await model.previewMagpie(.select(Set(state.rows.keys)))
            XCTAssertTrue(try preview(model).adjustmentTargets.isEmpty, kind)
            await model.previewMagpie(.adjust(.codex, .direct))
            let batch = try preview(model)
            XCTAssertTrue(batch.adjustments.isEmpty, kind)
            XCTAssertEqual(batch.suggestion(matched.id, .codex), .manualOnly, kind)
            await model.previewMagpie(.cancel)
            XCTAssertEqual(try disk.inventory(), before, kind)
        }

        try disk.link("home/.codex/skills/tide", "old/library/skills/matched")
        let folderSource = ["kind": "folder", "dir": checkout + "/reed"]
        var alias = record("matched")
        alias["called"] = "tide"
        alias["agents"] = ["codex"]
        for kind in ["folder", "github"] {
            let folder = kind == "folder"
            alias["source"] = folder ? folderSource : gitSource
            try disk.manifest(["skills": [alias]])
            let before = try disk.inventory()
            await model.previewMagpie(.open(disk.old))
            let state = try preview(model)
            XCTAssertEqual(state.rows.count, 1, kind)
            let row = try XCTUnwrap(state.rows.values.first)
            let skillURL = URL(fileURLWithPath: checkout + "/reed", isDirectory: false)
            XCTAssertEqual(row.original, .verified(folder ? .folder(root: skillURL, skill: skillURL)
                : .git(sourceKey: sourceKey, checkout: URL(fileURLWithPath: checkout, isDirectory: false), relativePath: "reed")), kind)
            XCTAssertEqual(row.entries.map(\.location.asFoundURL.path), [disk.path("home/.codex/skills/tide")], kind)
            let fact = try XCTUnwrap(row.entries.first?.hostsByRecord[row.id]?[.codex])
            XCTAssertEqual(fact.authority, .known(.magpie), kind)
            XCTAssertTrue(fact.hasEnabledDistribution, kind)
            XCTAssertEqual(row.claims, [.codex: .manualOnly], kind)
            XCTAssertEqual(state.suggestion(row.id, .codex), .manualOnly, kind)

            await model.previewMagpie(.suggest(row.id, .codex, .direct))
            let inline = try preview(model)
            XCTAssertTrue(inline.selection.isEmpty, kind)
            XCTAssertEqual(inline.suggestion(row.id, .codex), .manualOnly, kind)
            await model.previewMagpie(.select([row.id]))
            XCTAssertTrue(try preview(model).adjustmentTargets.isEmpty, kind)
            await model.previewMagpie(.adjust(.codex, .direct))
            let batch = try preview(model)
            XCTAssertTrue(batch.adjustments.isEmpty, kind)
            XCTAssertEqual(batch.suggestion(row.id, .codex), .manualOnly, kind)
            await model.previewMagpie(.cancel)
            XCTAssertEqual(try disk.inventory(), before, kind)
        }

        try disk.write("projects/managed/.git/config", "[remote \"origin\"]\nurl = https://github.com/other/reef.git\n")
        alias["source"] = folderSource
        try disk.manifest(["skills": [alias]])
        await model.previewMagpie(.open(disk.old))
        let differentSource = try preview(model)
        let row = try XCTUnwrap(differentSource.rows.values.first)
        XCTAssertNil(row.claims)
        XCTAssertEqual(differentSource.suggestion(row.id, .codex), .ambiguous(.manualOnly))
        await model.previewMagpie(.cancel)
    }

    @MainActor
    func testProductionMainWindowPreviewJourney() async throws {
        let disk = try MagpiePreviewFixtures.Disk()
        defer { disk.remove() }
        let source = disk.root.appendingPathComponent("projects/source")
        let skill = source.appendingPathComponent("reed")
        let history = disk.path("history/reed")
        try disk.skill("projects/source/reed")
        try disk.skill("outside/remote")
        try disk.skill("old/library/skills/stock")
        try disk.link("old/library/skills/reed", "projects/source/reed")
        try disk.link("old/library/skills/gone", "projects/source/gone")
        try disk.link("old/library/skills/external", "outside/remote")
        try disk.link("home/.agents/skills/reed", "old/library/skills/reed")
        try disk.link("projects/source/.agents/skills/reed", "old/library/skills/reed")
        try disk.link("home/.codex/skills/stock", "old/library/skills/stock")
        try disk.write("home/.codex/skills/reefward-skill-index/catalog.tsv", "synthetic index")
        try disk.write("home/.gemini/GEMINI.md", "synthetic discovery rule")
        try disk.manifest([
            "sharedSkills": true,
            "skills": [
                ["name": "reed", "agents": ["codex"], "home": ["dir": history],
                 "source": ["kind": "folder", "dir": source.path, "path": "reed"]],
                ["name": "stock", "agents": ["codex"], "router": "unsupported"],
                ["name": "gone"],
                ["name": "external"]
            ],
            "projects": [["dir": source.path, "skills": ["reed": ["codex"]], "placed": [".agents/skills/reed"]]]
        ])
        var registry = RegistryDocument.empty
        let scanRoot = (source.path as NSString).standardizingPath
        registry.projectScanRoots = [.init(canonicalPath: scanRoot, asFoundPath: scanRoot)]
        try disk.write("data/registry.json", JSONEncoder().encode(registry))
        try disk.write("data/audit-history.json", JSONEncoder().encode(AuditDocument.empty))
        let model = AppModel(homeDirectory: disk.home, persistence: Persistence(directoryURL: disk.root.appendingPathComponent("data")))
        let native = NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }
        _ = try await native.element("添加", in: native.host)

        let before = try disk.inventory()
        let queue = kqueue()
        guard queue >= 0 else { return XCTFail("无法创建文件事件队列") }
        defer { close(queue) }
        let descriptors = ([""] + before.keys.sorted()).map { open(disk.path($0), O_EVTONLY | O_SYMLINK) }
        defer { for descriptor in descriptors where descriptor >= 0 { close(descriptor) } }
        guard descriptors.allSatisfy({ $0 >= 0 }) else { return XCTFail("无法监听受保护对象") }
        let changes = descriptors.map { descriptor in
            kevent(ident: UInt(descriptor), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                   fflags: UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_LINK | NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE),
                   data: 0, udata: nil)
        }
        XCTAssertEqual(kevent(queue, changes, Int32(changes.count), nil, 0, nil), 0)

        await model.previewMagpie(.open(disk.root.appendingPathComponent("missing")))
        _ = try await native.element("没有生成预览", in: native.sheet)
        XCTAssertNil(native.sheet.flatMap { native.find("重新核实", in: $0) })
        add(try native.attachment("production-read-failure", XCTUnwrap(native.sheet)))
        _ = try await native.element("另选目录", in: native.sheet)
        await model.previewMagpie(.recheck)
        guard case .failed(.missingManifest) = model.magpieMigration else {
            return XCTFail("失败页不允许原库重核")
        }
        await model.previewMagpie(.open(disk.old))
        _ = try await native.element("重新核实", in: native.sheet)
        let state = try preview(model)
        let reed = try XCTUnwrap(state.rows.values.first { $0.record.name == "reed" })
        let stock = try XCTUnwrap(state.rows.values.first { $0.record.name == "stock" })
        let gone = try XCTUnwrap(state.rows.values.first { $0.record.name == "gone" })
        let external = try XCTUnwrap(state.rows.values.first { $0.record.name == "external" })
        XCTAssertEqual(state.groups.map(\.id), [.source(source.path), .pending])
        XCTAssertEqual(state.groups.first?.recordIDs, [reed.id])
        XCTAssertEqual(Set(state.groups.last?.recordIDs ?? []), [stock.id, gone.id, external.id])
        XCTAssertEqual(reed.original, .verified(.folder(root: source, skill: skill)))
        XCTAssertEqual(reed.record.historicalLocations.map(\.path), [history])
        XCTAssertEqual(state.suggestion(reed.id, .codex), .ordinary(.indexed))
        XCTAssertEqual(stock.original, .legacyOnly)
        XCTAssertEqual(state.suggestion(stock.id, .codex), .ambiguous(.manualOnly))
        XCTAssertEqual(gone.original, .missing)
        guard case .unknown(let reason) = external.original else { return XCTFail("范围外原件应保持 Unknown") }
        XCTAssertEqual(reason.kind, .outsideScope)
        let entry = try XCTUnwrap(reed.entries.first { $0.location.scope == .personal })
        XCTAssertEqual(Set(reed.entries.map(\.location.asFoundURL.path)),
                       [disk.path("home/.agents/skills/reed"), disk.path("projects/source/.agents/skills/reed")])
        XCTAssertEqual(entry.location.asFoundURL.path, disk.path("home/.agents/skills/reed"))
        XCTAssertEqual(entry.hostsByRecord[reed.id]?[.codex]?.authority, .known(.magpie))
        guard case .coupled = entry.sharedConstraint else { return XCTFail("真实共享入口应保持联动") }
        for host in [AgentHost.pi, .antigravity] {
            XCTAssertEqual(reed.marks[host], .readerOnly)
            XCTAssertNil(state.suggestion(reed.id, host))
        }

        _ = try await native.element("projects/source，1 项，已展开", in: native.sheet)
        let ordinary = try await native.element("reed，，沿用原来的宿主。", in: native.sheet)
        XCTAssertEqual((ordinary as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("按需搜索", in: native.sheet)
        _ = try await native.element("版本候选（不赋权）", in: native.sheet)
        _ = try await native.element("版本候选 · Pi 1.9.1", in: native.sheet)
        _ = try await native.element("仅版本候选，不参与调整。", in: native.sheet)
        add(try native.attachment("production-project-candidate", XCTUnwrap(native.sheet)))
        let pending = try await native.element("原件待核实，3 项，已折叠", in: native.sheet)
        XCTAssertEqual((pending as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("stock，仅存旧库，只有旧库保留完整文件，需要另行迁出。", in: native.sheet)
        let export = try await native.element("迁出原件…", in: native.sheet)
        XCTAssertEqual((export as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("选择文件夹…", in: native.sheet)
        add(try native.attachment("production-export-original", XCTUnwrap(native.sheet)))
        let cancelExport = try await native.element("取消", in: native.sheet)
        XCTAssertEqual((cancelExport as AnyObject).accessibilityPerformPress?(), true)
        XCTAssertEqual(before, try disk.inventory())
        _ = try await native.element("external，范围外，超出扫描范围 · 尚未读取原件", in: native.sheet)
        let missing = try await native.element("gone，原件缺失，原件已不存在。找回原件后重新核实。", in: native.sheet)
        XCTAssertEqual((missing as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("关闭详情", in: native.sheet)
        add(try native.attachment("production-missing-original-internal", XCTUnwrap(native.sheet)))

        await model.previewMagpie(.suggest(stock.id, .codex, .indexed))
        XCTAssertEqual(try preview(model).selection, [stock.id])
        XCTAssertEqual(try preview(model).suggestion(stock.id, .codex), .ambiguous(.indexed))
        try await native.closePreview()
        guard case .library = model.magpieMigration else { return XCTFail("关闭后应回到库") }
        XCTAssertEqual(before, try disk.inventory())

        await model.previewMagpie(.open(disk.old))
        let reopened = try preview(model)
        XCTAssertTrue(reopened.selection.isEmpty)
        XCTAssertFalse(reopened.isPicking)
        XCTAssertEqual(reopened.suggestion(stock.id, .codex), .ambiguous(.manualOnly))
        let codexGroup = try await native.element("projects/source · Codex：已列名并启用", in: native.sheet)
        XCTAssertEqual((codexGroup as AnyObject).accessibilityPerformPress?(), true)
        let fact = "宿主档案归因"
        _ = try await native.element(fact, in: NSApp.windows.compactMap(\.contentView).first { native.find(fact, in: $0) != nil })
        _ = try await native.element("保留原建议。", in: NSApp.windows.compactMap(\.contentView)
            .first { native.find("保留原建议。", in: $0) != nil })
        try await native.closePreview()
        await model.previewMagpie(.open(disk.root.appendingPathComponent("missing")))
        _ = try await native.element("没有生成预览", in: native.sheet)
        try await native.closePreview()
        guard case .library = model.magpieMigration else { return XCTFail("关闭失败页后应回到库") }
        XCTAssertEqual(before, try disk.inventory())

        var event = kevent()
        var immediate = timespec()
        XCTAssertEqual(kevent(queue, nil, 0, &event, 1, &immediate), 0, "预览期间受保护对象须保持零写事件")
    }

    @MainActor
    func testV7NativeWindowTabsHostChipsDetailAndBoundaryStates() async throws {
        let deploy = ID(rawValue: "deploy")
        let piCandidate = MagpieImport.HostFact(
            reach: .versionCandidate("Pi 1.9.1"), legacyHostNames: [],
            listed: .known(false), enabled: .unknown(Self.reason("历史版本候选")),
            authority: .unknown(Self.reason("历史版本候选")), control: .unknown,
            evidence: [Self.reason("Pi 1.9.1 曾发现项目路径")]
        )
        let facts = MagpieImport.Facts(
            records: Self.facts.records + [Self.record(deploy, [])],
            entries: Self.facts.entries + [Self.entry(deploy, [.codex: Self.enabled(), .pi: piCandidate])],
            gaps: []
        )
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("reefward-v7-empty-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let model = AppModel(
            personalRoots: [],
            homeDirectory: home,
            persistence: Persistence(directoryURL: home.appendingPathComponent("data")),
            magpieReader: MagpiePreviewFixtures.Reader { facts },
            originalVerdict: {
                if $0.recordID == deploy { return Self.anchor(Self.toolsKey, "deploy") }
                return Self.verdicts[$0.recordID] ?? .missing
            }
        )
        let native = NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }

        _ = try await native.element("添加", in: native.host)
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await native.element("预览 Magpie 迁移", in: native.sheet)
        let panel = try XCTUnwrap(native.sheet)

        XCTAssertNil(native.find("Codex，检测到配置目录", in: panel), "v7 不再渲染固定 4 宿主空列头")
        XCTAssertNil(native.find("Claude Code：未见相关记录", in: panel), "v7 行尾仅显示相关宿主，不渲染无关空列")
        _ = try await native.element("未发现宿主配置。仍可查看旧库记录，实际调用未知。", in: native.sheet)

        _ = try await native.element("全部，7 项", in: native.sheet)
        let verifyTab = try await native.element("待核实，2 项", in: native.sheet)
        _ = try await native.element("有冲突，3 项", in: native.sheet)

        XCTAssertEqual((verifyTab as AnyObject).accessibilityPerformPress?(), true)
        let piChip = try await native.element("sample · Pi：仅共读", in: native.sheet)
        XCTAssertEqual((piChip as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("关闭详情", in: native.sheet)
        _ = try await native.element("仅共读（不赋权）", in: native.sheet)
        _ = try await native.element("Codex 与 Pi 共用入口", in: native.sheet)
        let evidenceToggle = try await native.element("入口与调用证据", in: native.sheet)
        XCTAssertNil(native.find("首轮曝光", in: panel), "三种调用证据默认次级折叠")
        XCTAssertEqual((evidenceToggle as AnyObject).accessibilityPerformPress?(), true)
        for cell in ["首轮曝光", "索引发现", "显式调用"] {
            _ = try await native.element(cell, in: native.sheet)
        }
        add(try native.attachment("v7-host-chip-detail", panel))

        let allTab = try await native.element("全部，7 项", in: native.sheet)
        XCTAssertEqual((allTab as AnyObject).accessibilityPerformPress?(), true)
        let deployCodex = try await native.element("deploy · Codex：已列名并启用", in: native.sheet)
        XCTAssertEqual((deployCodex as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("宿主名单", in: native.sheet)
        XCTAssertNil(native.find("版本候选 · Pi 1.9.1", in: panel), "Codex 证据下不得显示 Pi 历史候选")
        add(try native.attachment("v7-codex-no-pi-candidate", panel))

        try await native.closePreview()

        let unreadableModel = AppModel(
            personalRoots: [],
            homeDirectory: home,
            persistence: Persistence(directoryURL: home.appendingPathComponent("data-unreadable")),
            magpieReader: MagpiePreviewFixtures.Reader {
                .init(records: [], entries: [], gaps: [.init(.unreadable, detail: "清单记录无法解码")])
            }
        )
        let unreadableWindow = NativePreviewWindow(model: unreadableModel)
        defer { unreadableWindow.window.orderOut(nil) }
        _ = try await unreadableWindow.element("添加", in: unreadableWindow.host)
        await unreadableModel.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await unreadableWindow.element("没有可预览的记录", in: unreadableWindow.sheet)
        _ = try await unreadableWindow.element("另选目录", in: unreadableWindow.sheet)
        add(try unreadableWindow.attachment("v7-unreadable-records", XCTUnwrap(unreadableWindow.sheet)))
        try await unreadableWindow.closePreview()
    }

    @MainActor
    func testVAL07ManyGapsKeepSkillRowsReachable() async throws {
        let disk = try MagpiePreviewFixtures.Disk()
        defer { disk.remove() }
        for name in ["reed", "stock"] { try disk.skill("old/library/skills/\(name)") }
        try disk.manifest([
            "skills": [["name": "reed"], ["name": "stock"]],
            "applied": Dictionary(uniqueKeysWithValues: (0..<600).map { ("fixture-\($0)", [String: Any]()) }),
        ])
        let (model, driver, sheet) = try await openPreview(disk)
        defer { driver.close() }
        let gaps = try preview(model).gaps
        XCTAssertGreaterThanOrEqual(gaps.count, 600)
        let detail = try XCTUnwrap(gaps.first?.detail)

        try assertListHeight(in: sheet)
        let search = try XCTUnwrap(descendants(NSTextField.self, in: sheet.contentView).first { $0.isEditable })
        XCTAssertTrue(sheet.makeFirstResponder(search))
        search.currentEditor()?.insertText("stock")
        _ = try await driver.waitFor("搜索生效") { driver.find { $0.hasPrefix("reed，") } == nil ? true : nil }
        try assertListHeight(in: sheet)
        add(try attachment("val07-gaps-collapsed", sheet))
        _ = try await driver.element("\(gaps.count) 条记录缺口")
        XCTAssertNil(driver.find { $0 == detail }, "默认折叠，不逐条渲染")

        try await driver.press("展开缺口")
        _ = try await driver.element(detail)
        try assertListHeight(in: sheet)
        add(try attachment("val07-gaps-expanded", sheet))
        let last = try XCTUnwrap(gaps.last?.detail)
        XCTAssertNil(driver.find { $0 == last }, "未滚到的缺口不预先构建")
        let gapList = try XCTUnwrap(descendants(NSScrollView.self, in: sheet.contentView)
            .first { abs($0.frame.height - DesignTokens.Size.gapListMaxHeight) < 1 })
        _ = try await driver.waitFor("滚到末条缺口") {
            if let document = gapList.documentView {
                document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.maxY : 0))
            }
            return driver.find { $0 == last }
        }
        try await click("迁出原件…", in: sheet, driver)
        _ = try await driver.element("选择文件夹…")

        try await driver.press("收起缺口")
        _ = try await driver.waitFor("缺口收起") { driver.find { $0 == detail } == nil ? true : nil }

        try await driver.press("展开缺口")
        try await driver.press("重新核实")
        _ = try await driver.element("展开缺口")
    }

    @MainActor
    func testVAL07ManyUnreadableRecordsKeepRepickReachable() async throws {
        let disk = try MagpiePreviewFixtures.Disk()
        defer { disk.remove() }
        try disk.manifest(["skills": Array(repeating: ["name": "../fixture"], count: 600)])
        let (model, driver, sheet) = try await openPreview(disk)
        defer { driver.close() }
        XCTAssertTrue(try preview(model).rows.isEmpty)

        _ = try await driver.element("没有可预览的记录")
        var repick = try await driver.element("另选目录")
        XCTAssertTrue(isVisible(repick, in: sheet), "「另选目录」须留在 640px 面板内")
        try await driver.press("展开缺口")
        _ = try await driver.element(XCTUnwrap(preview(model).gaps.first?.detail))
        add(try attachment("val07-unreadable-expanded", sheet))
        repick = try await driver.element("另选目录")
        XCTAssertTrue(isVisible(repick, in: sheet), "「另选目录」须留在 640px 面板内")
    }

    @MainActor
    private func openPreview(_ disk: MagpiePreviewFixtures.Disk) async throws -> (AppModel, SkillSurfaceWindowDriver, NSWindow) {
        try disk.fm.createDirectory(at: disk.home, withIntermediateDirectories: true)
        let model = AppModel(homeDirectory: disk.home, persistence: Persistence(directoryURL: disk.root.appendingPathComponent("data")))
        let driver = SkillSurfaceWindowDriver(model: model)
        _ = try await driver.element("添加")
        await model.previewMagpie(.open(disk.old))
        _ = try await driver.element("重新核实")
        let sheet = try XCTUnwrap(driver.window.attachedSheet)
        sheet.setContentSize(NSSize(width: 1040, height: 640))
        sheet.layoutIfNeeded()
        XCTAssertEqual(sheet.contentLayoutRect.height, 640, accuracy: 1)
        return (model, driver, sheet)
    }

    @MainActor
    private func descendants<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return [view].compactMap { $0 as? V } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    @MainActor
    private func assertListHeight(in sheet: NSWindow, line: UInt = #line) throws {
        let content = try XCTUnwrap(sheet.contentView)
        let list = descendants(NSScrollView.self, in: content).map { $0.convert($0.bounds, to: nil).intersection(content.convert(content.bounds, to: nil)).height }.max()
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(list, line: line), 240, "技能列表高度不足", line: line)
    }

    @MainActor
    private func isVisible(_ element: NSObject, in sheet: NSWindow) -> Bool {
        let frame = (element as AnyObject).accessibilityFrame?() ?? .zero
        return !frame.isEmpty && sheet.convertToScreen(sheet.contentLayoutRect).contains(frame)
    }

    @MainActor
    private func click(_ label: String, in sheet: NSWindow, _ driver: SkillSurfaceWindowDriver) async throws {
        let button = try await driver.element(label)
        XCTAssertTrue(isVisible(button, in: sheet), "「\(label)」须留在 640px 面板内")
        let frame = (button as AnyObject).accessibilityFrame?() ?? .zero
        let point = sheet.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )), atStart: false)
        }
    }

    @MainActor
    private func attachment(_ name: String, _ sheet: NSWindow) throws -> XCTAttachment {
        let view = try XCTUnwrap(sheet.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                       uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        return attachment
    }
}

private struct ReadOnlyPreviewProjections: ProjectionReconciling {
    enum UnexpectedOperation: Error { case takeover, exit }

    func previewInstallation(_ skill: DesiredManagedSkill, host: AgentHost, mode: SkillIndexMode,
                             preserves entries: [EntryImpact], maintainsRule: Bool, homeDirectory: URL) throws -> InstallationImpact {
        throw UnexpectedOperation.takeover
    }

    func previewTakeover(entry: SkillDirectoryEntry, existingClaims: [VisibilityClaim], homeDirectory: URL) throws -> TakeoverPreview {
        throw UnexpectedOperation.takeover
    }

    func executeTakeover(preview: TakeoverPreview, desiredSkills: [DesiredManagedSkill],
                         indexModes: [AgentHost: SkillIndexMode], homeDirectory: URL) throws -> ReconciliationReport {
        throw UnexpectedOperation.takeover
    }

    func reconcile(desiredSkills: [DesiredManagedSkill], indexModes: [AgentHost: SkillIndexMode],
                   homeDirectory: URL, scope: ProjectionScope) throws -> ReconciliationReport {
        .init(writeOperationsCount: 0, indexedCountByHost: [:], conflicts: [])
    }

    func inspectIndex(for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, homeDirectory: URL) throws -> SkillIndexHealth {
        try FileSystemProjectionReconciler().inspectIndex(for: host, requested: requested, expectsIndex: expectsIndex,
                                                         homeDirectory: homeDirectory)
    }

    func inspectEntries(for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode,
                        homeDirectory: URL) throws -> ProjectionInspection {
        try FileSystemProjectionReconciler().inspectEntries(for: host, desired: desired, requested: requested,
                                                            homeDirectory: homeDirectory)
    }

    func planWithdrawal(in scope: WithdrawalScope, desired: [DesiredManagedSkill],
                        modes: [AgentHost: SkillIndexMode], homeDirectory: URL) throws -> WithdrawalPlan {
        throw UnexpectedOperation.exit
    }

    func withdraw(_ plan: WithdrawalPlan, homeDirectory: URL) throws -> WithdrawalReport {
        throw UnexpectedOperation.exit
    }
}
