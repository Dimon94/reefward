import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationObservesIndexedOrdinaryProjectAlias() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let original = fixture.checkout.appendingPathComponent("alpha")
        let project = fixture.directory.appendingPathComponent("project")
        let otherProject = fixture.directory.appendingPathComponent("other")
        let listed = project.appendingPathComponent("listed")
        let unlisted = project.appendingPathComponent("unlisted")
        try fixture.link(original, at: listed)
        try fixture.link(original, at: unlisted)
        try FileManager.default.createDirectory(at: otherProject, withIntermediateDirectories: true)
        try fixture.write("H-17", at: original.appendingPathComponent("fixture-resource.txt"))
        try fixture.commit("Add the independent resource", at: fixture.checkout)
        XCTAssertEqual(try fixture.text(listed.appendingPathComponent("fixture-resource.txt")), "H-17")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [project, otherProject], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()

        let a = original.appendingPathComponent("SKILL.md").path
        let l = listed.appendingPathComponent("SKILL.md").path
        let u = unlisted.appendingPathComponent("SKILL.md").path
        let betaPath = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            try writeInvocationIndex([("beta", betaPath), ("alpha", l)], host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: mode)
            let other = SurfaceScope(host: .codex, version: "fixture", workspace: otherProject.path, mode: mode)
            func check(_ label: String, _ named: String, _ matched: String,
                       in probe: SurfaceScope, reportScope: SurfaceScope, accepted: Bool) {
                let dimensions: [(SurfaceObservation.Dimension, EvidenceRef.Proof, String)] = [
                    (.firstRequest, .firstRequestIndexedListExposed, "工具前完整中性首轮平铺目录、名称与独有标记"),
                    (.indexDiscovery, .indexResourceRead, "独立业务检索命中并实读正文与 H-17")
                ]
                let samples = dimensions.map { dimension, proof, basis in
                    let ref = EvidenceRef(sessionAlias: "fixture-\(dimension)", observedAt: Date(),
                                          location: "fixture://\(dimension)", matchedTarget: matched, basis: basis, proof: proof)
                    return SurfaceObservation(target: .path(named), scope: probe, level: .manualOnly,
                                              dimension: dimension, result: .yes(ref))
                }
                let report = model.readModel.surface(for: .skill(alpha), in: reportScope, observations: samples)
                let first = report.firstRequest == samples[0].result
                let index = report.indexDiscovery == samples[1].result
                print("LIB03 project alias · \(mode) \(label) · 收录 \(report.indexMembership == .included(mode, paths: [l])) · 首轮 \(first) · 检索 \(index) · 偏差 \(report.deviations.count)")
                XCTAssertEqual(report.indexMembership, reportScope == scope ? .included(mode, paths: [l]) : .notIncluded(mode))
                if accepted {
                    XCTAssertTrue(first, label)
                    XCTAssertTrue(index, label)
                } else {
                    XCTAssertTrue(isUnknown(report.firstRequest), label)
                    XCTAssertTrue(isUnknown(report.indexDiscovery), label)
                }
                XCTAssertEqual(report.deviations, accepted ? [.firstRequest, .indexDiscovery] : [], label)
                XCTAssertTrue(isUnknown(report.nativeCall))
                XCTAssertEqual(report.installation, .present)
                XCTAssertEqual(report.impacts.filter(\.isInstallation).map(\.asFoundPath),
                               [fixture.projection(.codex, "alpha").path])
            }
            check("L/A", l, a, in: scope, reportScope: scope, accepted: true)
            check("A/L", a, l, in: scope, reportScope: scope, accepted: true)
            check("U/A", u, a, in: scope, reportScope: scope, accepted: false)
            check("A/U", a, u, in: scope, reportScope: scope, accepted: false)
            check("旧工作区证据", l, a, in: scope, reportScope: other, accepted: false)
            check("错工作区别名", l, a, in: other, reportScope: other, accepted: false)
            for proof in [EvidenceRef.Proof.firstRequestInjected, .nativeResourceRead] {
                let reference = EvidenceRef(sessionAlias: "non-index", observedAt: Date(), location: "fixture://native",
                                            matchedTarget: a, basis: "读取原件资源", proof: proof)
                let sample = SurfaceObservation(target: .path(l), scope: scope, level: .manualOnly,
                                                dimension: proof == .nativeResourceRead ? .nativeCall : .firstRequest,
                                                result: .yes(reference))
                let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [sample])
                XCTAssertTrue(isUnknown(report.nativeCall))
                XCTAssertTrue(isUnknown(report.firstRequest))
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testInvocationIndexReportsUnattributedLinkAndPhysicalTarget() async throws {
        let fixture = try makeFixture()
        let original = fixture.directory.appendingPathComponent("loose/alpha")
        let link = fixture.projection(.codex, "loose-alpha")
        let unlisted = fixture.directory.appendingPathComponent("unlisted")
        let a = original.appendingPathComponent("SKILL.md")
        let l = link.appendingPathComponent("SKILL.md")
        try fixture.writeSkill("alpha", description: "来源不明软链接", at: a)
        try fixture.link(original, at: link)
        try fixture.link(original, at: unlisted)
        let project = fixture.directory.appendingPathComponent("project")
        let projectOriginal = fixture.directory.appendingPathComponent("project-original/alpha")
        let projectBody = projectOriginal.appendingPathComponent("SKILL.md")
        try fixture.writeSkill("project-alpha", description: "仅项目入口", at: projectBody)
        try fixture.link(projectOriginal, at: project.appendingPathComponent(".agents/skills/alpha"))
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed, .pi: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        try await driver.choose("来源不明", in: "全部来源")

        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            await model.setIndexMode(mode, for: .pi)
            let piBeta = fixture.projection(.pi, "beta").appendingPathComponent("SKILL.md").path
            try writeInvocationIndex([("beta", piBeta), ("alpha", a.path)], host: .pi, mode: mode, fixture: fixture)
            let codexBeta = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
            let managedAlpha = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md").path
            for (label, path, included) in [("L", l.path, true), ("A", a.path, true),
                                            ("U", unlisted.appendingPathComponent("SKILL.md").path, false)] {
                try writeInvocationIndex([("beta", codexBeta), ("alpha", path), ("alpha", managedAlpha),
                                          ("alpha", projectBody.path)], host: .codex, mode: mode, fixture: fixture)
                let before = try invocationTree(fixture.directory)
                await model.inspectInvocationSurface()
                let data = model.readModel
                let item = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == original.path })
                let projectItem = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == projectOriginal.path })
                let node = SkillDirectoryNode.unattributedInstallation(item.id)
                let projectNode = SkillDirectoryNode.unattributedInstallation(projectItem.id)
                let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
                let pi = SurfaceScope(host: .pi, version: "fixture", workspace: "", mode: mode)
                let inProject = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: mode)
                let report = data.surface(for: node, in: scope, observations: [])
                let entry = try XCTUnwrap(report.impacts.first(where: \.isInstallation))
                XCTAssertEqual(entry.asFoundPath, link.path)
                XCTAssertEqual(entry.canonicalTarget, original.path)
                XCTAssertNil(entry.identity)
                XCTAssertEqual(entry.hostImpacts.map(\.host), [.codex])
                XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(entry.hostImpacts.first).authority))
                let row = try XCTUnwrap(data.entryInventory.entries.first {
                    $0.kind == .indexRow(path) && $0.hostImpacts.map(\.host) == [.codex]
                })
                XCTAssertEqual(row.asFoundPath, fixture.index(.codex, mode.dataFileName).path)
                XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
                XCTAssertTrue(row.registrations.isEmpty)
                let expected: SurfaceReport.IndexMembership = included ? .included(mode, paths: [path]) : .notIncluded(mode)
                print("LIB03 unattributed index · \(mode) \(label) · 收录 \(report.indexMembership == .included(mode, paths: [path])) · 完整清单保留原行")
                XCTAssertEqual(report.indexMembership, expected)
                XCTAssertEqual(report.impacts.contains(row), included)
                XCTAssertEqual(report.installation, .present)
                XCTAssertEqual(data.surface(for: node, in: pi, observations: []).indexMembership, .notIncluded(mode))
                XCTAssertEqual(data.surface(for: projectNode, in: scope, observations: []).indexMembership, .notIncluded(mode))
                XCTAssertEqual(data.surface(for: projectNode, in: inProject, observations: []).indexMembership,
                               .included(mode, paths: [projectBody.path]))
                XCTAssertEqual(data.surface(for: .skill(alpha), in: scope, observations: []).indexMembership,
                               .included(mode, paths: [managedAlpha]))
                XCTAssertEqual(data.surface(for: .skill(beta), in: scope, observations: []).indexMembership,
                               .included(mode, paths: [codexBeta]))
                if mode == .catalog && label == "A" {
                    try await driver.openSurface("调用面 alpha", model: model)
                    _ = try await driver.element("磁盘收录 已收录 静态 catalog.tsv")
                    _ = try await driver.element("原件 来源不明 · 无登记原件")
                    try await attachSkillSurfaceWindow(driver, named: "unattributed-physical-index")
                    try await driver.press("关闭")
                    try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
                }
                XCTAssertEqual(try invocationTree(fixture.directory), before)
            }
        }
    }

    @MainActor
    func testInvocationInventoryFindsManualIndexResidueByFullPath() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed, .pi: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let projection = fixture.projection(.codex, "alpha")
        let marker = projection.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let originalMarker = try Data(contentsOf: marker)
        let alphaBody = projection.appendingPathComponent("SKILL.md")
        let originalBody = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        let betaBody = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md")
        let unrelatedBody = fixture.home.appendingPathComponent("other/alpha/SKILL.md")
        let piBetaBody = fixture.projection(.pi, "beta").appendingPathComponent("SKILL.md")
        XCTAssertTrue(fixture.exists(alphaBody))
        XCTAssertTrue(fixture.exists(betaBody))
        try writeInvocationIndex([("beta", piBetaBody.path), ("alpha", alphaBody.path)], host: .pi, mode: .catalog, fixture: fixture)
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            let index = fixture.index(.codex, mode.dataFileName)
            for target in [alphaBody, originalBody] {
                if target == alphaBody {
                    try fixture.write(#"{"schemaVersion":1,"kind":"skill-projection","host":"codex"}"#, at: marker)
                }
                try writeInvocationIndex([("beta", betaBody.path), ("alpha", target.path), ("alpha", unrelatedBody.path)],
                                         host: .codex, mode: mode, fixture: fixture)
                let before = try invocationTree(fixture.directory)
                await model.inspectInvocationSurface()
                let result = model.readModel
                let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: mode)
                let manual = result.surface(for: .skill(alpha), in: scope, observations: [])
                let indexed = result.surface(for: .skill(beta), in: scope, observations: [])
                let matches = result.matches(.init(host: .codex, status: .residueOrConflict))
                let expected = SurfaceReport.IndexMembership.included(mode, paths: [target.path])
                let indexRow = try XCTUnwrap(result.entryInventory.entries.first {
                    $0.kind == .indexRow(target.path) && $0.asFoundPath == index.path
                })
                let piRow = try XCTUnwrap(result.entryInventory.entries.first {
                    $0.kind == .indexRow(alphaBody.path) && $0.asFoundPath == fixture.index(.pi, "catalog.tsv").path
                })
                print("LIB03 read · \(mode) \(target.path.replacingOccurrences(of: fixture.directory.path, with: "<fixture>")) 仅手动 alpha 收录 \(manual.indexMembership == expected)，残留命中 \(matches.count)，安装 \(manual.installation)，关联 Pi 行 \(manual.impacts.contains(piRow))")
                XCTAssertEqual(matches, [.skill(alpha)])
                XCTAssertEqual(manual.claim, .manualOnly)
                XCTAssertEqual(manual.installation, target == alphaBody ? .unknown : .present)
                XCTAssertEqual(manual.indexMembership, expected)
                XCTAssertTrue(manual.impacts.contains(indexRow))
                XCTAssertEqual(manual.impacts.contains(piRow), target == originalBody)
                XCTAssertFalse(indexed.impacts.contains(indexRow))
                XCTAssertTrue(manual.nameConflicts.isEmpty)
                XCTAssertEqual(manual.impacts.filter(\.isInstallation).map(\.asFoundPath), [projection.path])
                XCTAssertTrue([manual.firstRequest, manual.indexDiscovery, manual.nativeCall].allSatisfy(isUnknown))
                if target == originalBody {
                    let original = try XCTUnwrap(manual.originals.first { $0.checkout == fixture.checkout.path })
                    XCTAssertTrue(original.isAvailable && original.isRegistered)
                }
                XCTAssertNil(indexRow.identity)
                XCTAssertNil(indexRow.checkout)
                XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(indexRow.hostImpacts.first).authority))
                XCTAssertEqual(indexRow.hostImpacts.map(\.host), [.codex])
                XCTAssertEqual(indexed.claim, .indexed)
                XCTAssertEqual(indexed.indexMembership, .included(mode, paths: [betaBody.path]))
                XCTAssertTrue(result.matches(.init(host: .pi, status: .residueOrConflict)).isEmpty)
                XCTAssertEqual(try invocationTree(fixture.directory), before)
                if target == alphaBody { try originalMarker.write(to: marker) }
            }
        }
    }
}
