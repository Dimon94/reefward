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
        let evidence = EntryEvidence(location: discovered.asFoundPath, detail: "隔离项目共享根")
        let entryPath = DiscoveredEntryPath(
            asFoundPath: discovered.asFoundPath, canonicalTarget: discovered.canonicalPath,
            origin: discovered.origin, scanRoot: project.path, projectRoot: project.path, linkTarget: nil
        )
        let fixture = ScanResult(outcome: scan.outcome, skills: scan.skills, issues: scan.issues, entryPaths: [entryPath])
        let path = try XCTUnwrap(fixture.entryPaths.first)
        let confirmed = HostProfiles.hosts(for: path.asFoundPath, scope: .project).sorted().map { host in
            HostImpact(host: host, reach: .confirmed, reachEvidence: [evidence],
                       authority: .unknown("缺少分发依据"), authorityEvidence: [])
        }
        let probe = EntryEvidence(location: "fixture://pi/project-root", detail: "版本候选夹具")
        let candidate = HostImpact(
            host: .pi, reach: .candidate(runtime: "Pi", version: "1.9.1"), reachEvidence: [probe],
            authority: .unknown("缺少分发依据"), authorityEvidence: []
        )
        let entry = EntryImpact(
            kind: .installation(.copy), asFoundPath: path.asFoundPath, canonicalTarget: path.canonicalTarget,
            scope: .project, projectRoot: path.projectRoot, identity: nil, checkout: nil,
            hostImpacts: confirmed + [candidate], pathEvidence: [evidence], recovery: nil
        )
        let inventory = EntryInventory(outcome: scan.outcome, entries: [entry], issues: scan.issues)
        let impacts = try XCTUnwrap(inventory.entries.first).hostImpacts
        XCTAssertEqual(inventory.outcome, .complete)
        XCTAssertEqual(inventory.entries.map(\.asFoundPath), [skill.path])
        XCTAssertEqual(Set(impacts.filter { $0.reach == .confirmed }.map(\.host)), [.codex, .antigravity])
        XCTAssertEqual(impacts.first { $0.host == .pi }?.reach, .candidate(runtime: "Pi", version: "1.9.1"))
        XCTAssertEqual(impacts.first { $0.host == .pi }?.reachEvidence, [probe])

        XCTAssertEqual(HostProfiles.pi.entryImpact(at: path.asFoundPath, scope: .project), [candidate.reach])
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
        let otherScope = SurfaceScope(host: .codex, version: "fixture", workspace: skill.path, mode: .catalog)
        let observation = SurfaceObservation(
            target: .node(node), scope: otherScope, level: .indexed, dimension: .indexDiscovery,
            result: .yes(EvidenceRef(sessionAlias: "fixture-session", observedAt: Date(timeIntervalSince1970: 0),
                                     location: "fixture://query", matchedTarget: skill.path, basis: "合成检索"))
        )
        let report = model.readModel.surface(for: node, in: scope, observations: [observation])
        guard case .unknown = report.indexDiscovery else {
            return XCTFail("其他工作区的观测不能填写当前索引结果")
        }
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
