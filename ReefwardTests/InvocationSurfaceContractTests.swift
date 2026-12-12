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
