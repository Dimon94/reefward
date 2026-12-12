import XCTest
@testable import Reefward

final class InvocationSurfaceContractTests: XCTestCase {
    func testSharedPathKeepsConfirmedHostsAndVersionCandidate() throws {
        let project = try makeDirectory()
        let skill = project.appendingPathComponent(".agents/skills/example")
        let fm = FileManager.default
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        try "---\nname: example\ndescription: Shared project entry\n---\n".write(
            to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )

        let scan = Discovery.scanAll(personalRoots: [], projectRoots: [project.path])
        let discovered = try XCTUnwrap(scan.skills.first)
        let path = try XCTUnwrap(scan.entryPaths.first)
        XCTAssertEqual(scan.outcome, .complete)
        XCTAssertEqual(path.asFoundPath, skill.path)
        XCTAssertEqual(HostProfiles.hosts(for: path.asFoundPath, scope: .project), [.codex, .antigravity])
        XCTAssertEqual(HostProfiles.pi.entryImpact(at: path.asFoundPath, scope: .project),
                       [.candidate(runtime: "Pi", version: "1.9.1")])
        XCTAssertEqual(HostProfiles.pi.nativeCommand(name: discovered.name), "/skill:example")
    }

    @MainActor
    func testMissingIndexEvidenceStaysUnknownWithoutCreatingHostOrRegistryData() async throws {
        let home = try makeDirectory()
        let data = home.appendingPathComponent("registry")
        let skill = home.appendingPathComponent("checkout/example")
        let identity = SkillIdentity(sourceKey: .localPath(skill.deletingLastPathComponent().path),
                                     repositoryRelativePath: "example")
        let desired = DesiredManagedSkill(
            identity: identity, upstreamCheckoutCanonicalPath: skill.deletingLastPathComponent().path,
            upstreamSkillCanonicalPath: skill.path, directorySlug: "example", levelsByHost: [.codex: .indexed],
            actualSourceKey: identity.sourceKey, confirmedSharedLinks: []
        )
        let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
        let inspection = try reconciler.inspectEntries(for: .codex, desired: [desired], requested: .catalog,
                                                       homeDirectory: home)
        guard case .unknown = inspection.indexCoverage else {
            return XCTFail("缺失的索引不能证明收录情况")
        }

        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data))
        await model.inspectInvocationSurface()
        let node = SkillDirectoryNode.skill(identity)
        let scope = SurfaceScope(host: .codex, version: "fixture", workspace: home.path, mode: .catalog)
        let report = model.readModel.surface(for: node, in: scope, observations: [])
        XCTAssertTrue(model.readModel.matches(LibraryFilter(query: "missing")).isEmpty)
        XCTAssertEqual(model.readModel.entryInventory.entries.count, 0)
        XCTAssertEqual(report.installation, .unknown)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationUnattributedObservationCountsPhysicalTargetsInScope() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let personal = fixture.projection(.codex, "loose")
        let copy = project.appendingPathComponent(".agents/skills/loose")
        let body = personal.appendingPathComponent("SKILL.md")
        for directory in [personal, copy] {
            try fixture.writeSkill("loose", body: "L-31", at: directory.appendingPathComponent("SKILL.md"))
        }
        let alias = fixture.home.appendingPathComponent(".agents/skills/loose-alias")
        try fixture.link(personal, at: alias)
        try await seedInvocationRegistry(fixture, levels: [:], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let data = model.readModel
        let group = try XCTUnwrap(data.unattributedInstallations.first)
        XCTAssertEqual(Set(group.installations.map(\.canonicalPath)), [personal.path, copy.path])
        XCTAssertTrue(data.entryInventory.entries.contains { $0.asFoundPath == alias.path && $0.canonicalTarget == personal.path })
        let node = SkillDirectoryNode.unattributedInstallation(group.id)
        let evidence = EvidenceRef(sessionAlias: "fixture-loose", observedAt: Date(), location: "fixture://loose",
                                   matchedTarget: body.path, basis: "裸命令实读 L-31", proof: .nativeResourceRead)
        func native(in workspace: String, target: SurfaceObservation.Target) -> Observation {
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: workspace, mode: .catalog)
            return data.surface(for: node, in: scope, observations: [
                .init(target: target, scope: scope, level: nil, dimension: .nativeCall, result: .yes(evidence)),
            ]).nativeCall
        }
        let personalRead = native(in: "", target: .node(node))
        let projectRead = native(in: project.path, target: .node(node))
        print("LIB03 scoped · 来源不明同指纹 · 个人 \(personalRead) · 项目 \(projectRead)")
        XCTAssertEqual(personalRead, .yes(evidence))
        XCTAssertEqual(projectRead, .unknown("此条目包含多个物理目标。请按确切路径复核。"))
        XCTAssertEqual(native(in: project.path, target: .path(body.path)), .yes(evidence))
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }
}
