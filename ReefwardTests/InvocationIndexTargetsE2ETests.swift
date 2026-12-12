import Foundation
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationIndexKeepsSecondCheckoutTargetInScope() async throws {
        let fixture = try makeFixture()
        let remote = "https://example.invalid/fixtures/library.git"
        let foreignRemote = "https://example.invalid/fixtures/unrelated.git"
        let project = fixture.directory.appendingPathComponent("project")
        let second = fixture.directory.appendingPathComponent("other-checkout")
        let foreign = fixture.directory.appendingPathComponent("unrelated")
        let projectOnly = fixture.directory.appendingPathComponent("project-checkout")
        try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
        for (checkout, origin) in [(second, remote), (foreign, foreignRemote), (projectOnly, remote)] {
            try fixture.git(["clone", "--local", fixture.checkout.path, checkout.path], at: fixture.directory)
            try fixture.git(["remote", "set-url", "origin", origin], at: checkout)
        }
        let source = try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote))
        let alpha = SkillIdentity(sourceKey: source, repositoryRelativePath: "alpha")
        let beta = SkillIdentity(sourceKey: source, repositoryRelativePath: "beta")
        let piLink = fixture.home.appendingPathComponent(".pi/agent/skills/from-second")
        let projectLink = project.appendingPathComponent(".agents/skills/from-project")
        try fixture.link(projectOnly.appendingPathComponent("alpha"), at: projectLink)
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        try fixture.link(second.appendingPathComponent("alpha"), at: piLink)
        try fixture.link(foreign.appendingPathComponent("alpha"), at: fixture.home.appendingPathComponent(".pi/agent/skills/foreign"))
        let target = second.appendingPathComponent("alpha/SKILL.md").path
        let foreignTarget = foreign.appendingPathComponent("alpha/SKILL.md").path
        let projectTarget = projectOnly.appendingPathComponent("alpha/SKILL.md").path
        let betaTarget = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            try writeInvocationIndex([("beta", betaTarget), ("alpha", target), ("alpha", foreignTarget),
                                      ("alpha", projectTarget)], host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let readModel = model.readModel
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let report = readModel.surface(for: .skill(alpha), in: scope, observations: [])
            let projectScope = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: mode)
            let projectReport = readModel.surface(for: .skill(alpha), in: projectScope, observations: [])
            let residues = readModel.matches(.init(host: .codex, status: .residueOrConflict, workspace: ""))
            print("LIB03 read · \(mode) 第二检出收录 \(report.indexMembership == .included(mode, paths: [target]))，仅手动残留 \(residues.count)")
            XCTAssertEqual(report.indexMembership, .included(mode, paths: [target]))
            XCTAssertEqual(projectReport.indexMembership, .included(mode, paths: [target, projectTarget].sorted()))
            XCTAssertEqual(residues, [.skill(alpha)])
            XCTAssertTrue(report.indexMembership.isManualResidue(for: report.claim))
            XCTAssertEqual(report.installation, .present)
            XCTAssertEqual(Set(report.impacts.filter { $0.isInstallation && $0.hostImpacts.contains { $0.host == .codex } }
                .map(\.asFoundPath)), [fixture.projection(.codex, "alpha").path])
            XCTAssertEqual(Set(report.originals.filter(\.isRegistered).map(\.checkout)), [fixture.checkout.path])
            XCTAssertEqual(report.originals.first { $0.checkout == second.path }?.discoveredPaths, [piLink.path])
            let row = try XCTUnwrap(readModel.entryInventory.entries.first { $0.kind == .indexRow(target) })
            XCTAssertTrue(report.impacts.contains(row))
            XCTAssertNil(row.identity)
            XCTAssertNil(row.checkout)
            XCTAssertEqual(row.hostImpacts.map(\.host), [.codex])
            XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
            let piScope = SurfaceScope(host: .pi, version: nil, workspace: "", mode: nil)
            let piReport = readModel.surface(for: .skill(alpha), in: piScope, observations: [])
            XCTAssertFalse(piReport.indexMembership.isManualResidue(for: piReport.claim))
            XCTAssertTrue(piReport.impacts.contains { $0.asFoundPath == piLink.path && $0.hostImpacts.map(\.host) == [.pi] })
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testInvocationIndexObservationAcceptsExactOriginalWithoutNativeRoute() async throws {
        let fixture = try makeFixture()
        try fixture.write("H-17", at: fixture.checkout.appendingPathComponent("alpha/fixture-resource.txt"))
        try fixture.commit("Add discovery control resource", at: fixture.checkout)
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly, .pi: .indexed], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md").path
        let projection = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md").path
        let piDirectory = fixture.projection(.pi, "alpha")
        let piProjection = piDirectory.appendingPathComponent("SKILL.md").path
        XCTAssertTrue(try fixture.text(piDirectory.appendingPathComponent("SKILL.md")).contains("Original body"))
        XCTAssertEqual(try fixture.text(piDirectory.appendingPathComponent("fixture-resource.txt")), "H-17")
        let foreignCheckout = fixture.directory.appendingPathComponent("unrelated")
        try fixture.git(["clone", "--local", fixture.checkout.path, foreignCheckout.path], at: fixture.directory)
        try fixture.git(["remote", "remove", "origin"], at: foreignCheckout)
        let foreignLink = fixture.projection(.pi, "foreign")
        try fixture.link(foreignCheckout.appendingPathComponent("alpha"), at: foreignLink)
        let foreign = foreignLink.appendingPathComponent("SKILL.md").path
        let betaTarget = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let wrongScope = SurfaceScope(host: .codex, version: "fixture", workspace: fixture.checkout.path, mode: mode)
            func observation(_ target: String, read: String, dimension: SurfaceObservation.Dimension = .indexDiscovery,
                             proof: EvidenceRef.Proof?, in selection: SurfaceScope? = nil) -> (SurfaceObservation, EvidenceRef) {
                let reference = EvidenceRef(sessionAlias: "fixture-query", observedAt: Date(), location: "fixture://query",
                                            matchedTarget: read, basis: "独立业务查询命中后读取正文和独有资源", proof: proof)
                return (.init(target: .path(target), scope: selection ?? scope, level: .manualOnly,
                              dimension: dimension, result: .yes(reference)), reference)
            }
            let (piObservation, piReference) = observation(piProjection, read: piProjection, proof: .indexResourceRead)
            try writeInvocationIndex([("beta", betaTarget), ("alpha", original), ("alpha", projection)],
                                     host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let withoutPiRow = model.readModel.surface(for: .skill(alpha), in: scope, observations: [piObservation])
            XCTAssertEqual(withoutPiRow.indexMembership, .included(mode, paths: [original, projection].sorted()))
            XCTAssertTrue(isUnknown(withoutPiRow.indexDiscovery))
            for path in [projection, original] {
                let (sample, reference) = observation(path, read: path, proof: .indexResourceRead)
                let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [sample])
                XCTAssertEqual(report.indexDiscovery, .yes(reference))
                XCTAssertEqual(report.deviations, [.indexDiscovery])
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)

            try writeInvocationIndex([("beta", betaTarget), ("alpha", piProjection), ("alpha", foreign)],
                                     host: .codex, mode: mode, fixture: fixture)
            let withPiRow = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let result = model.readModel
            func report(_ samples: SurfaceObservation...) -> SurfaceReport {
                result.surface(for: .skill(alpha), in: scope, observations: samples)
            }
            let empty = report()
            XCTAssertEqual(empty.indexMembership, .included(mode, paths: [piProjection]))
            XCTAssertTrue(isUnknown(empty.indexDiscovery))
            let entry = try XCTUnwrap(empty.impacts.first { $0.asFoundPath == piDirectory.path })
            XCTAssertEqual(entry.identity, alpha)
            XCTAssertEqual(entry.checkout, fixture.checkout.path)
            XCTAssertEqual(entry.canonicalTarget, piDirectory.path)
            XCTAssertEqual(entry.hostImpacts.map(\.host), [.pi])
            let row = try XCTUnwrap(empty.impacts.first { $0.kind == .indexRow(piProjection) })
            XCTAssertEqual(row.hostImpacts.map(\.host), [.codex])
            XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
            XCTAssertTrue(row.registrations.isEmpty)
            let observed = report(piObservation)
            print("LIB03 observed · \(mode) Pi 投影已收录，索引正证 \(observed.indexDiscovery == .yes(piReference))，仅索引偏差 \(observed.deviations == [.indexDiscovery])")
            XCTAssertEqual(observed.indexDiscovery, .yes(piReference))
            XCTAssertEqual(observed.deviations, [.indexDiscovery])
            XCTAssertTrue([observed.firstRequest, observed.nativeCall].allSatisfy(isUnknown))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: piProjection, proof: nil).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: foreign, proof: .indexResourceRead).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(foreign, read: foreign, proof: .indexResourceRead).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: piProjection, proof: .indexResourceRead, in: wrongScope).0).indexDiscovery))
            for path in [original, piProjection] {
                XCTAssertTrue(isUnknown(report(observation(path, read: path, dimension: .nativeCall, proof: .nativeResourceRead).0).nativeCall))
            }
            let native = observation(projection, read: projection, dimension: .nativeCall, proof: .nativeResourceRead)
            XCTAssertEqual(report(native.0).nativeCall, .yes(native.1))
            XCTAssertEqual(try invocationTree(fixture.directory), withPiRow)
        }
    }

    @MainActor
    func testInvocationIndexShowsRuleConflictForManualOriginal() async throws {
        let host = AgentHost.antigravity
        for mode in SkillIndexMode.allCases {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let gamma = fixture.localIdentity("gamma")
            try await seedInvocationRegistry(fixture, levels: [alpha: [host: .manualOnly], beta: [host: .indexed],
                                                               gamma: [host: .manualOnly]], roots: [], checkout: fixture.checkout)
            let model = fixture.model()
            let driver = SkillSurfaceWindowDriver(model: model)
            defer { driver.close() }
            _ = try await driver.element("调用面 alpha")
            try await driver.waitFor("主窗启动结束") { model.activeRun == nil ? () : nil }
            await model.setIndexMode(mode, for: host)
            let ruleFile = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
            let ruleText = try fixture.text(ruleFile)
            XCTAssertTrue(ruleText.contains("再按索引查找。"))
            try fixture.write(ruleText.replacingOccurrences(of: "再按索引查找。", with: "改为手工检索。"), at: ruleFile)
            let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md").path
            let betaTarget = fixture.projection(host, "beta").appendingPathComponent("SKILL.md").path
            try writeInvocationIndex([("beta", betaTarget), ("alpha", original)], host: host, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            try driver.choose(host.displayName, in: "全部宿主")
            try await driver.press("调用面 alpha")
            let hint = "Antigravity 技能索引仍收录仅手动技能"
            _ = try await driver.element(hint, exact: false)
            let result = model.readModel
            let scope = SurfaceScope(host: host, version: "fixture", workspace: "", mode: mode)
            let report = result.surface(for: .skill(alpha), in: scope, observations: [])
            let betaReport = result.surface(for: .skill(beta), in: scope, observations: [])
            let gammaReport = result.surface(for: .skill(gamma), in: scope, observations: [])
            let rule = try XCTUnwrap(result.entryInventory.entries.first { $0.kind == .ruleSegment })
            let hosts = rule.hostImpacts.map(\.host)
            let consumers = Set(rule.pathEvidence.map(\.location))
            print("LIB03 rule · \(mode) 详情含规则段 \(report.impacts.contains(rule))，完整清单含其他消费者 \(consumers.contains(betaTarget))")
            XCTAssertEqual(report.indexMembership, .included(mode, paths: [original]))
            XCTAssertEqual(rule.asFoundPath, ruleFile.path)
            XCTAssertEqual(hosts, [host])
            XCTAssertTrue(consumers.isSuperset(of: [original, betaTarget]))
            XCTAssertTrue(betaReport.impacts.contains(rule))
            XCTAssertFalse(gammaReport.impacts.contains(rule))
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            XCTAssertTrue(report.impacts.contains(rule))
            if report.impacts.contains(rule) {
                _ = try await driver.element("Antigravity 分发方冲突", exact: false)
                try await driver.press("完整路径、归属与依据")
                _ = try await driver.element("依据 \(betaTarget) · 当前索引行的目标。", exact: false)
                print("LIB03 rule · \(mode) 窗口可见分发方冲突与 beta 的索引路径")
            }
            try await driver.press("关闭")
        }
    }

    private func writeInvocationIndex(_ targets: [(name: String, path: String)], host: AgentHost,
                                      mode: SkillIndexMode, fixture: Fixture) throws {
        let rows = targets.map { SkillIndexRow(name: $0.name, description: "Fixture skill", skill_md_path: $0.path) }
        try SkillIndexArtifact.encode(rows, as: mode).write(to: fixture.index(host, mode.dataFileName))
    }
}
