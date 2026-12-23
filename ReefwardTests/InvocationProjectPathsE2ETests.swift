import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationInventoryBindsNestedRoutesToTheirWorkspaces() async throws {
        let fixture = try makeFixture()
        let outer = fixture.directory.appendingPathComponent("P")
        let inner = outer.appendingPathComponent(".agents/skills/kit")
        let x = inner.appendingPathComponent(".claude/skills/x")
        let other = fixture.directory.appendingPathComponent("Q")
        let nested = other.appendingPathComponent(".agents/skills/kit")
        let y = nested.appendingPathComponent(".codex/skills/y")
        try fixture.writeSkill("x", at: x.appendingPathComponent("SKILL.md"))
        try fixture.writeSkill("y", at: y.appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [:], roots: [outer, other], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let data = model.readModel
        let inventory = data.entryInventory
        XCTAssertEqual(inventory.outcome, .complete)
        XCTAssertEqual(Set(data.invocationWorkspaces), [outer.path, inner.path, other.path, nested.path])
        XCTAssertEqual(Set(data.projectScanRoots.map(\.canonicalPath)), [outer.path, other.path])

        let xEntries = inventory.entries.filter { $0.asFoundPath == x.path }
        let yEntries = inventory.entries.filter { $0.asFoundPath == y.path }
        for entry in xEntries + yEntries {
            let root = xEntries.contains(entry) ? outer.path : other.path
            XCTAssertEqual(entry.canonicalTarget, entry.asFoundPath)
            XCTAssertEqual(entry.scope, .project)
            XCTAssertEqual(entry.pathEvidence.map(\.location), [root])
            XCTAssertTrue(entry.registrations.isEmpty)
            XCTAssertTrue(entry.expectedHosts.isEmpty)
            XCTAssertTrue(entry.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) })
            print("LIB03 workspace · \(entry.projectRoot ?? "?") · \(entry.asFoundPath) → \(entry.canonicalTarget ?? "?") · 扫描根 \(root) · \(entry.hostImpacts.map { "\($0.host.rawValue)=\($0.reach)" })")
        }
        XCTAssertEqual(Set(xEntries.map(\.projectRoot)), [outer.path, inner.path])
        XCTAssertEqual(xEntries.count, 2)
        let xOuter = try XCTUnwrap(xEntries.first { $0.projectRoot == outer.path })
        let xInner = try XCTUnwrap(xEntries.first { $0.projectRoot == inner.path })
        XCTAssertEqual(xOuter.hostImpacts.map(\.host), [.codex, .pi, .antigravity, .antigravity])
        XCTAssertEqual(xOuter.hostImpacts.map(\.reach), [
            .confirmed, .candidate(runtime: "Pi", version: "1.9.1"),
            .confirmed, .candidate(runtime: "Antigravity ACP", version: "1.5.25"),
        ])
        XCTAssertEqual(xInner.hostImpacts.map(\.host), [.claude])
        XCTAssertEqual(xInner.hostImpacts.map(\.reach), [.confirmed])
        XCTAssertEqual(yEntries.count, 2)
        let yOuter = try XCTUnwrap(yEntries.first { $0.projectRoot == other.path })
        let yInner = try XCTUnwrap(yEntries.first { $0.projectRoot == nested.path })
        XCTAssertEqual(yOuter.hostImpacts.filter { $0.host == .codex }.map(\.reach), [.confirmed])
        XCTAssertEqual(yInner.hostImpacts.map(\.host), [.codex])
        XCTAssertEqual(yInner.hostImpacts.map(\.reach), [.candidate(runtime: "Codex", version: "0.177.0")])

        for (entry, host, installed, visible) in [
            (xOuter, AgentHost.codex, true, true), (xInner, .codex, false, false),
            (xOuter, .claude, false, false), (xInner, .claude, true, true),
            (xOuter, .pi, false, true), (xInner, .pi, false, false),
            (xOuter, .antigravity, true, true), (xInner, .antigravity, false, false),
            (yOuter, .codex, true, true), (yInner, .codex, false, true),
        ] {
            let workspace = try XCTUnwrap(entry.projectRoot)
            let item = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == entry.asFoundPath })
            let node = SkillDirectoryNode.unattributedInstallation(item.id)
            let scope = SurfaceScope(host: host, version: nil, workspace: workspace, mode: nil)
            let report = data.surface(for: node, in: scope, observations: [])
            let hostMatches = data.matches(.init(host: host, workspace: workspace)).contains(node)
            let installedMatches = data.matches(.init(host: host, status: .installed, workspace: workspace)).contains(node)
            print("LIB03 workspace · \(host.rawValue) @ \(workspace) · surface \(report.installation) · matches \(hostMatches) · installed \(installedMatches)")
            XCTAssertEqual(report.impacts, [entry])
            XCTAssertEqual(report.installation, installed ? .present : .notFound)
            XCTAssertEqual(hostMatches, visible)
            XCTAssertEqual(installedMatches, installed)
        }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 workspace · 两个扫描根和夹具树未变，候选仅披露，盘点零写")
    }

    @MainActor
    func testInvocationIndexUsesDiscoveredOrdinaryProjectBody() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let other = fixture.directory.appendingPathComponent("other")
        let body = project.appendingPathComponent("ordinary/alpha/SKILL.md")
        let sameName = other.appendingPathComponent("ordinary/alpha/SKILL.md")
        let unscanned = fixture.directory.appendingPathComponent("unscanned")
        let unscannedBody = unscanned.appendingPathComponent("SKILL.md")
        try fixture.writeSkill("alpha", description: "普通项目无 Git", at: body)
        try fixture.writeSkill("alpha", description: "普通项目无 Git", at: sameName)
        try fixture.link(body.deletingLastPathComponent(), at: unscanned)
        try fixture.write("H-17", at: body.deletingLastPathComponent().appendingPathComponent("resource.txt"))
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [beta: [.codex: .indexed, .pi: .indexed]],
                                         roots: [project, other], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()

        for mode in SkillIndexMode.allCases {
            for host in [AgentHost.codex, .pi] { await model.setIndexMode(mode, for: host) }
            let codexBeta = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
            let piBeta = fixture.projection(.pi, "beta").appendingPathComponent("SKILL.md").path
            try writeInvocationIndex([("beta", piBeta), ("alpha", unscannedBody.path)], host: .pi, mode: mode, fixture: fixture)
            try writeInvocationIndex([("beta", codexBeta), ("alpha", body.path), ("alpha", unscannedBody.path)],
                                     host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let data = model.readModel
            let item = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == body.deletingLastPathComponent().path })
            let unrelated = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == sameName.deletingLastPathComponent().path })
            let node = SkillDirectoryNode.unattributedInstallation(item.id)
            let unrelatedNode = SkillDirectoryNode.unattributedInstallation(unrelated.id)
            XCTAssertTrue(item.installations.isEmpty)
            XCTAssertEqual(try fixture.text(body.deletingLastPathComponent().appendingPathComponent("resource.txt")), "H-17")

            let filtered = data.matches(.init(source: .unattributed, host: .codex, workspace: project.path))
            XCTAssertEqual(filtered, [node])
            XCTAssertEqual(data.matches(.init(source: .unattributed, host: .codex)), [node])
            XCTAssertTrue(data.matches(.init(source: .unattributed, host: .codex, status: .installed)).isEmpty)
            XCTAssertTrue(data.matches(.init(source: .unattributed, host: .pi)).isEmpty)
            XCTAssertTrue(data.matches(.init(source: .unattributed, host: .codex, workspace: other.path)).isEmpty)

            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: mode)
            let probes = projectIndexProbes(named: body.path, matched: body.path, scope: scope)
            let report = data.surface(for: node, in: scope, observations: probes)
            let expected = SurfaceReport.IndexMembership.included(mode, paths: [body.path])
            print("LIB03 F1 \(mode) · 筛选 \(filtered.count) · 精确收录 \(report.indexMembership == expected) · 首轮 \(report.firstRequest == probes[0].result) · 检索 \(report.indexDiscovery == probes[1].result)")
            XCTAssertEqual(report.indexMembership, expected)
            assertProjectIndexProbes(report, probes, accepted: true)
            XCTAssertTrue(report.originals.isEmpty)
            XCTAssertNil(report.claim)
            let row = try XCTUnwrap(data.entryInventory.entries.first { $0.kind == .indexRow(body.path) })
            XCTAssertNil(row.identity)
            XCTAssertNil(row.canonicalTarget)
            XCTAssertTrue(row.registrations.isEmpty)
            XCTAssertEqual(row.asFoundPath, fixture.index(.codex, mode.dataFileName).path)
            XCTAssertEqual(row.hostImpacts.map(\.host), [.codex])
            XCTAssertTrue(row.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) })
            XCTAssertEqual(report.impacts.filter { $0.kind == .indexRow(body.path) }, [row])

            for mismatch in [
                SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode),
                SurfaceScope(host: .codex, version: "fixture", workspace: other.path, mode: mode),
                SurfaceScope(host: .pi, version: "fixture", workspace: project.path, mode: mode)
            ] {
                let wrongScope = projectIndexProbes(named: body.path, matched: body.path, scope: mismatch)
                let rejected = data.surface(for: node, in: mismatch, observations: wrongScope)
                XCTAssertEqual(rejected.indexMembership, .notIncluded(mode))
                assertProjectIndexProbes(rejected, wrongScope, accepted: false)
            }
            for path in [unscannedBody.path, sameName.path] {
                let wrongTarget = projectIndexProbes(named: body.path, matched: path, scope: scope)
                assertProjectIndexProbes(data.surface(for: node, in: scope, observations: wrongTarget),
                                         wrongTarget, accepted: false)
            }
            let unrelatedScope = SurfaceScope(host: .codex, version: "fixture", workspace: other.path, mode: mode)
            let unrelatedReport = data.surface(for: unrelatedNode, in: unrelatedScope, observations: [])
            XCTAssertEqual(unrelatedReport.indexMembership, .notIncluded(mode))
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testInvocationIndexUsesPiCandidateLinkAndPhysicalBody() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let original = fixture.directory.appendingPathComponent("loose/alpha")
        let link = project.appendingPathComponent(".agents/skills/alpha")
        let a = original.appendingPathComponent("SKILL.md").path
        let l = link.appendingPathComponent("SKILL.md").path
        try fixture.writeSkill("alpha", description: "Pi 项目候选", at: original.appendingPathComponent("SKILL.md"))
        try fixture.write("H-17", at: original.appendingPathComponent("resource.txt"))
        try fixture.link(original, at: link)
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [beta: [.pi: .indexed, .codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let resource = "resource.txt"
        XCTAssertEqual(try fixture.text(link.appendingPathComponent(resource)), "H-17")
        XCTAssertEqual(try fixture.text(original.appendingPathComponent(resource)), "H-17")

        for mode in SkillIndexMode.allCases {
            for host in [AgentHost.pi, .codex] { await model.setIndexMode(mode, for: host) }
            for path in [l, a] {
                for host in [AgentHost.pi, .codex] {
                    let projection = fixture.projection(host, "beta").appendingPathComponent("SKILL.md").path
                    try writeInvocationIndex([("beta", projection), ("alpha", path)], host: host, mode: mode, fixture: fixture)
                }
                let before = try invocationTree(fixture.directory)
                await model.inspectInvocationSurface()
                let data = model.readModel
                let item = try XCTUnwrap(data.unattributedInstallations.first { $0.canonicalPath == original.path })
                let node = SkillDirectoryNode.unattributedInstallation(item.id)
                let scope = SurfaceScope(host: .pi, version: "1.9.1", workspace: project.path, mode: mode)
                let probes = projectIndexProbes(named: path, matched: a, scope: scope)
                let report = data.surface(for: node, in: scope, observations: probes)
                let expected = SurfaceReport.IndexMembership.included(mode, paths: [path])
                print("LIB03 Standards \(mode) \(path == l ? "L" : "A") · 精确收录 \(report.indexMembership == expected) · 首轮 \(report.firstRequest == probes[0].result) · 检索 \(report.indexDiscovery == probes[1].result)")
                XCTAssertEqual(report.indexMembership, expected)
                assertProjectIndexProbes(report, probes, accepted: true)
                if path == a {
                    let unlisted = projectIndexProbes(named: l, matched: a, scope: scope)
                    assertProjectIndexProbes(data.surface(for: node, in: scope, observations: unlisted),
                                             unlisted, accepted: false)
                }
                let personal = SurfaceScope(host: .pi, version: "1.9.1", workspace: "", mode: mode)
                let outside = projectIndexProbes(named: path, matched: a, scope: personal)
                let outsideReport = data.surface(for: node, in: personal, observations: outside)
                XCTAssertEqual(outsideReport.indexMembership, .notIncluded(mode))
                assertProjectIndexProbes(outsideReport, outside, accepted: false)

                let codex = SurfaceScope(host: .codex, version: "0.177.0", workspace: project.path, mode: mode)
                let codexProbe = projectIndexProbes(named: path, matched: a, scope: codex)
                let codexReport = data.surface(for: node, in: codex, observations: codexProbe)
                XCTAssertEqual(codexReport.installation, .present)
                XCTAssertEqual(codexReport.indexMembership, expected)
                XCTAssertEqual(codexReport.firstRequest, codexProbe[0].result)
                XCTAssertEqual(codexReport.indexDiscovery, codexProbe[1].result)
                XCTAssertFalse(data.matches(.init(host: .pi, status: .installed, workspace: project.path)).contains(node))

                let entry = try XCTUnwrap(report.impacts.first(where: \.isInstallation))
                XCTAssertTrue(data.entryInventory.entries.contains(entry))
                XCTAssertEqual(entry.asFoundPath, link.path)
                XCTAssertEqual(entry.canonicalTarget, original.path)
                XCTAssertNil(entry.identity)
                XCTAssertTrue(entry.registrations.isEmpty)
                XCTAssertEqual(Set(entry.hostImpacts.map(\.host)), [.pi, .codex, .antigravity])
                let candidate = try XCTUnwrap(entry.hostImpacts.first { $0.host == .pi })
                XCTAssertEqual(candidate.reach, .candidate(runtime: "Pi", version: "1.9.1"))
                XCTAssertTrue(entry.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) })
                let row = try XCTUnwrap(report.impacts.first {
                    $0.kind == .indexRow(path) && $0.hostImpacts.map(\.host) == [.pi]
                })
                XCTAssertTrue(data.entryInventory.entries.contains(row))
                XCTAssertEqual(row.asFoundPath, fixture.index(.pi, mode.dataFileName).path)
                XCTAssertEqual(row.hostImpacts.map(\.host), [.pi])
                XCTAssertTrue(row.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) })
                XCTAssertTrue(row.registrations.isEmpty)
                if mode == .catalog && path == a {
                    try await driver.choose("来源不明", in: "全部来源")
                    try await driver.choose("Pi", in: "全部宿主")
                    try await driver.openSurface("调用面 alpha", model: model)
                    try await driver.choose(project.path, in: "仅个人范围")
                    _ = try await driver.conclusion("尚未安装到 Pi（检测到版本候选待核实）", project: "project")
                    _ = try await driver.element("磁盘收录 已收录 静态 catalog.tsv")
                    for host in ["Pi", "Codex"] {
                        let row = try await driver.element("索引记录异常 · \(host) · …/loose/alpha/SKILL.md", exact: false)
                        print("LIB03 P3 同目标索引行 · \(driver.label(of: row))")
                    }
                    XCTAssertNil(driver.find { $0.hasPrefix("索引记录异常 · …/loose/alpha/SKILL.md") })
                    try await driver.press("完整路径、归属与依据")
                    _ = try await driver.element("复制路径 \(a)")
                    _ = try await driver.element("复制路径 \(link.path)")
                    try await attachSkillSurfaceWindow(driver, named: "pi-candidate-indexed-body")
                    try await driver.press("关闭")
                    try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
                }
                XCTAssertEqual(try invocationTree(fixture.directory), before)
            }
        }
    }

    private func projectIndexProbes(named: String, matched: String, scope: SurfaceScope) -> [SurfaceObservation] {
        let dimensions: [(SurfaceObservation.Dimension, EvidenceRef.Proof, String)] = [
            (.firstRequest, .firstRequestIndexedListExposed, "工具前完整中性首轮平铺路径、技能与 H-17"),
            (.indexDiscovery, .indexResourceRead, "独立业务检索命中并实读正文和资源 H-17")
        ]
        return dimensions.map { dimension, proof, basis in
            let reference = EvidenceRef(sessionAlias: "fixture-\(dimension)", observedAt: Date(),
                                        location: "fixture://\(dimension)", matchedTarget: matched, basis: basis, proof: proof)
            return SurfaceObservation(target: .path(named), scope: scope, level: nil, dimension: dimension, result: .yes(reference))
        }
    }

    private func assertProjectIndexProbes(
        _ report: SurfaceReport, _ probes: [SurfaceObservation], accepted: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        if accepted {
            XCTAssertEqual(report.firstRequest, probes[0].result, file: file, line: line)
            XCTAssertEqual(report.indexDiscovery, probes[1].result, file: file, line: line)
        } else {
            XCTAssertTrue(isUnknown(report.firstRequest), file: file, line: line)
            XCTAssertTrue(isUnknown(report.indexDiscovery), file: file, line: line)
        }
        XCTAssertTrue(isUnknown(report.nativeCall), file: file, line: line)
        XCTAssertEqual(report.installation, .notFound, file: file, line: line)
    }
}
