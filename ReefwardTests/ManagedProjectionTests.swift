import CryptoKit
import Foundation
import XCTest
@testable import Reefward

final class ManagedProjectionTests: XCTestCase {
    let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
    let index = "reefward-skill-index"

    func testS1ReconcileLeavesUnclaimedInstallationsUntouched() throws {
        let fixture = try Self.fixture(for: self)
        try fixture.write("用户的技能", at: fixture.target(.claude, "manual/SKILL.md"))
        try fixture.write("来源不明", at: fixture.target(.codex, "unknown/SKILL.md"))
        try fixture.link(fixture.upstream("guide"), at: fixture.target(.pi, "user-link"))
        try fixture.write("用户的索引", at: fixture.target(.pi, "\(index)/SKILL.md"))
        let before = try fixture.snapshot(fixture.home)
        let report = try reconciler.reconcile(desiredSkills: [], indexModes: [:], homeDirectory: fixture.home)

        XCTAssertEqual(report.writeOperationsCount, 0)
        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertEqual(try fixture.snapshot(fixture.home), before)
    }

    func testS2AndS3PreviewAndConfirmSharedLinkTakeover() throws {
        let fixture = try Self.fixture(for: self)
        let shared = fixture.home.appendingPathComponent(".agents/skills/guide")
        let personal = fixture.target(.codex, "guide")
        let project = fixture.dir.appendingPathComponent("project/.agents/skills/guide")
        try fixture.link(fixture.upstream("guide"), at: shared)
        try fixture.link(fixture.upstream("guide"), at: personal)
        try fixture.link(fixture.upstream("guide"), at: project)
        let homeBefore = try fixture.snapshot(fixture.home)
        let upstreamBefore = try fixture.snapshot(fixture.checkout)
        let preview = try reconciler.previewTakeover(
            entry: fixture.entry("guide", links: [shared, personal], projectLink: project),
            existingClaims: [], homeDirectory: fixture.home
        )

        XCTAssertTrue(preview.touchesSharedAgentsRoot)
        XCTAssertEqual(preview.replacedPersonalInstallations.map(\.asFoundPath), [shared.path, personal.path])
        XCTAssertEqual(preview.replacedPersonalInstallations.first?.affectedHosts, [.codex, .pi, .antigravity])
        XCTAssertEqual(preview.upstreamCheckoutCanonicalPath, fixture.checkout.path)
        XCTAssertEqual(preview.targetProjectionPathsByHost, Dictionary(
            uniqueKeysWithValues: Fixture.hosts.map { ($0, fixture.target($0, "guide").path) }
        ))
        XCTAssertEqual(Set(preview.targetLevelsByHost.values), [.indexed])
        XCTAssertEqual(try fixture.snapshot(fixture.home), homeBefore)
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), upstreamBefore)

        let desired = fixture.desired("guide", levels: preview.targetLevelsByHost)
        let report = try reconciler.executeTakeover(preview: preview, desiredSkills: [desired], indexModes: [:], homeDirectory: fixture.home)

        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertGreaterThan(report.writeOperationsCount, 0)
        XCTAssertEqual(report.indexedCountByHost, [.claude: 1, .codex: 1, .pi: 1, .antigravity: 1])
        for host in Fixture.hosts {
            let target = fixture.target(host, "guide")
            let marker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(
                contentsOf: target.appendingPathComponent(".reefward-managed.json")
            ))
            XCTAssertEqual(marker.host, host)
            XCTAssertEqual(marker.kind, .skillProjection)
            XCTAssertEqual(marker.skillSourceKey, desired.identity.sourceKey.registryValue)
            XCTAssertEqual(marker.repositoryRelativePath, desired.identity.repositoryRelativePath)
            XCTAssertEqual(marker.upstreamCheckoutCanonicalPath, fixture.checkout.path)
            try assertIsolated(fixture, host: host)
            XCTAssertEqual(try fixture.linkTarget(target.appendingPathComponent("resources")), fixture.upstream("guide/resources").path)
            XCTAssertEqual(try fixture.linkTarget(target.appendingPathComponent("agents/helper.txt")), fixture.upstream("guide/agents/helper.txt").path)
            XCTAssertEqual(
                try fixture.text(fixture.target(host, "\(index)/catalog.tsv")),
                "name\tdescription\tskill_md_path\nguide\t检索指南\t\(target.path)/SKILL.md\n"
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".gemini/GEMINI.md").path))
        XCTAssertEqual(try fixture.linkTarget(project), fixture.upstream("guide").path)
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), upstreamBefore)
    }

    func testS4ExposureSwitchesKeepIndexFixedAndSecondReconcileMakesNoWrites() throws {
        let fixture = try Self.fixture(for: self)
        try fixture.writeSkill("alpha", description: "第二个技能", body: "第二个正文")
        let upstreamBefore = try fixture.snapshot(fixture.checkout)
        let alpha = fixture.desired("alpha")
        let initial = try reconciler.reconcile(
            desiredSkills: [fixture.desired("guide"), alpha], indexModes: [:], homeDirectory: fixture.home
        )
        XCTAssertTrue(initial.conflicts.isEmpty)
        let indexSkillPath = fixture.target(.codex, "\(index)/SKILL.md")
        let indexSkillBefore = try Data(contentsOf: indexSkillPath)
        XCTAssertTrue(try fixture.text(indexSkillPath).contains("name: reefward-skill-index"))
        let catalogBefore = try fixture.text(fixture.target(.codex, "\(index)/catalog.tsv"))
        XCTAssertEqual(catalogBefore.split(separator: "\n").map { $0.split(separator: "\t")[0] }, ["name", "alpha", "guide"])

        let mixed = fixture.desired("guide", levels: [.codex: .direct, .claude: .manualOnly, .pi: .disabled, .antigravity: .manualOnly])
        let switched = try reconciler.reconcile(desiredSkills: [mixed, alpha], indexModes: [:], homeDirectory: fixture.home)

        XCTAssertTrue(switched.conflicts.isEmpty)
        XCTAssertFalse(try fixture.text(fixture.target(.codex, "guide/SKILL.md")).contains("disable-model-invocation:"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.target(.codex, "guide/agents/openai.yaml").path))
        XCTAssertEqual(try fixture.linkTarget(fixture.target(.codex, "guide/agents/helper.txt")), fixture.upstream("guide/agents/helper.txt").path)
        try assertIsolated(fixture, host: .claude)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.target(.pi, "guide").path))
        for host in Fixture.hosts {
            XCTAssertFalse(try fixture.text(fixture.target(host, "\(index)/catalog.tsv")).contains("guide"))
        }
        XCTAssertEqual(try Data(contentsOf: indexSkillPath), indexSkillBefore)

        let manual = fixture.desired("guide", levels: [.claude: .manualOnly, .codex: .manualOnly, .pi: .manualOnly, .antigravity: .manualOnly])
        let first = try reconciler.reconcile(desiredSkills: [manual], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertTrue(first.conflicts.isEmpty)
        for host in Fixture.hosts {
            try assertIsolated(fixture, host: host)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.target(host, index).path))
        }
        let homeBefore = try fixture.snapshot(fixture.home)
        let second = try reconciler.reconcile(desiredSkills: [manual], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertEqual(second.writeOperationsCount, 0)
        XCTAssertTrue(second.conflicts.isEmpty)
        XCTAssertEqual(try fixture.snapshot(fixture.home), homeBefore)
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), upstreamBefore)
    }

    func testS5UpstreamChangesRefreshBodyLinksAndCatalog() throws {
        let fixture = try Self.fixture(for: self)
        let desired = [fixture.desired("guide")]
        _ = try reconciler.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home)
        try fixture.write("""
            ---
            name: "guide"
            description: >-
              更新后的\t描述
              续行
            'disable-model-invocation' : false
            ---
            新的正文
            """, at: fixture.upstream("guide/SKILL.md"))
        try fixture.write("新增资源", at: fixture.upstream("guide/new.txt"))
        try FileManager.default.removeItem(at: fixture.upstream("guide/resources"))
        try fixture.write("资源目录更名", at: fixture.upstream("guide/Resources/reference.txt"))
        let upstreamBefore = try fixture.snapshot(fixture.checkout)
        let report = try reconciler.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home)

        XCTAssertTrue(report.conflicts.isEmpty)
        XCTAssertGreaterThan(report.writeOperationsCount, 0)
        for host in Fixture.hosts {
            try assertIsolated(fixture, host: host)
            XCTAssertTrue(try fixture.text(fixture.target(host, "guide/SKILL.md")).contains("新的正文"))
            XCTAssertEqual(try fixture.linkTarget(fixture.target(host, "guide/new.txt")), fixture.upstream("guide/new.txt").path)
            let children = try FileManager.default.contentsOfDirectory(atPath: fixture.target(host, "guide").path)
            XCTAssertFalse(children.contains("resources"))
            XCTAssertEqual(try fixture.linkTarget(fixture.target(host, "guide/Resources")), fixture.upstream("guide/Resources").path)
            XCTAssertTrue(try fixture.text(fixture.target(host, "\(index)/catalog.tsv")).contains("guide\t更新后的 描述 续行\t"))
        }
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), upstreamBefore)
        XCTAssertEqual(try reconciler.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home).writeOperationsCount, 0)
    }

    func testS6TakeoverAndReconcilePreserveUserDirectoryAndRecoverAfterConflict() throws {
        let fixture = try Self.fixture(for: self)
        let occupied = fixture.target(.codex, "guide")
        try fixture.write("用户的技能", at: occupied.appendingPathComponent("SKILL.md"))
        let original = try fixture.snapshot(occupied)
        let shared = fixture.home.appendingPathComponent(".agents/skills/guide")
        let retargeted = fixture.home.appendingPathComponent(".agents/skills/retargeted")
        try fixture.link(fixture.upstream("guide"), at: shared)
        try fixture.link(fixture.upstream("guide"), at: retargeted)
        let preview = try reconciler.previewTakeover(
            entry: fixture.entry("guide", links: [shared, retargeted]), existingClaims: [], homeDirectory: fixture.home
        )
        let desired = fixture.desired("guide", confirmedSharedLinks: preview.confirmedSharedLinks)
        let takeover = try reconciler.executeTakeover(preview: preview, desiredSkills: [desired], indexModes: [:], homeDirectory: fixture.home)
        let repeatReport = try reconciler.reconcile(desiredSkills: [desired], indexModes: [:], homeDirectory: fixture.home)
        let expected = HostProjectionConflict(
            skillIdentity: desired.identity, host: .codex, targetPath: occupied.path, reason: .unmanagedTargetExists
        )

        XCTAssertEqual(takeover.conflicts, [expected])
        XCTAssertEqual(repeatReport.conflicts, [expected])
        XCTAssertTrue(takeover.conflicts[0].recoverySuggestion.contains("重试同步"))
        XCTAssertEqual(repeatReport.writeOperationsCount, 0)
        XCTAssertEqual(try fixture.snapshot(occupied), original)
        XCTAssertEqual(try fixture.linkTarget(shared), fixture.upstream("guide").path)
        try assertIsolated(fixture, host: .claude)
        try assertIsolated(fixture, host: .pi)

        try FileManager.default.removeItem(at: retargeted)
        try fixture.link(fixture.upstream("guide/resources"), at: retargeted)
        try FileManager.default.removeItem(at: occupied)
        let recovery = try reconciler.reconcile(desiredSkills: [desired], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertTrue(recovery.conflicts.isEmpty)
        try assertIsolated(fixture, host: .codex)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertEqual(try fixture.linkTarget(retargeted), fixture.upstream("guide/resources").path)
    }

    func testS6MissingUpstreamPreservesProjectionAndForeignIdentityBlocksDeletion() throws {
        let fixture = try Self.fixture(for: self)
        let guide = fixture.desired("guide")
        _ = try reconciler.reconcile(desiredSkills: [guide], indexModes: [:], homeDirectory: fixture.home)
        let existing = fixture.target(.codex, "guide")
        let before = try fixture.snapshot(existing)
        let moved = fixture.dir.appendingPathComponent("moved-checkout")
        try FileManager.default.moveItem(at: fixture.checkout, to: moved)

        let disabled = fixture.desired("guide", levels: [.codex: .disabled])
        let missing = try reconciler.reconcile(desiredSkills: [disabled], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertEqual(missing.conflicts.map(\.reason), [.upstreamMissing])
        XCTAssertEqual(missing.conflicts.map(\.targetPath), [existing.path])
        XCTAssertEqual(try fixture.snapshot(existing), before)

        try FileManager.default.moveItem(at: moved, to: fixture.checkout)
        try fixture.writeSkill("alpha", description: "另一个技能", body: "另一个正文")
        let other = fixture.desired("alpha", slug: "guide", levels: [.codex: .disabled])
        let blocked = try reconciler.reconcile(desiredSkills: [other], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertEqual(blocked.conflicts.map(\.reason), [.foreignManagedIdentity])
        XCTAssertEqual(try fixture.snapshot(existing), before)
        let recovered = try reconciler.reconcile(desiredSkills: [disabled], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertTrue(recovered.conflicts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: existing.path))
    }

    func testS7UnattributedCopyCannotBePreviewedOrOverwritten() throws {
        let fixture = try Self.fixture(for: self)
        let copy = fixture.target(.codex, "guide")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.upstream("guide"), to: copy)
        let before = try fixture.snapshot(copy)
        let attributed = fixture.entry("guide")
        let unattributed = SkillDirectoryEntry(
            id: attributed.id, displayName: attributed.displayName, canonicalPath: copy.path, installations: []
        )

        XCTAssertThrowsError(try reconciler.previewTakeover(entry: unattributed, existingClaims: [], homeDirectory: fixture.home))
        let report = try reconciler.reconcile(desiredSkills: [fixture.desired("guide")], indexModes: [:], homeDirectory: fixture.home)
        XCTAssertEqual(report.conflicts.map(\.reason), [.unmanagedTargetExists])
        XCTAssertEqual(try fixture.snapshot(copy), before)
    }

    func testTakeoverRevalidatesLinksAndHonorsExistingClaims() throws {
        let fixture = try Self.fixture(for: self)
        try fixture.writeSkill("other", description: "其他技能", body: "其他正文")
        let shared = fixture.home.appendingPathComponent(".agents/skills/guide")
        let personal = fixture.target(.codex, "guide")
        try fixture.link(fixture.upstream("guide"), at: shared)
        try fixture.link(fixture.upstream("guide"), at: personal)
        let entry = fixture.entry("guide", links: [shared, personal])
        let preview = try reconciler.previewTakeover(
            entry: entry, existingClaims: [
                VisibilityClaim(skillSourceKey: entry.id.sourceKey.registryValue, repositoryRelativePath: entry.id.repositoryRelativePath,
                                host: .claude, exposureLevel: .manualOnly)
            ], homeDirectory: fixture.home
        )
        XCTAssertEqual(preview.targetLevelsByHost[.claude], .manualOnly)
        for link in [shared, personal] {
            try FileManager.default.removeItem(at: link)
            try fixture.link(fixture.upstream("other"), at: link)
        }

        let report = try reconciler.executeTakeover(
            preview: preview, desiredSkills: [fixture.desired("guide", levels: preview.targetLevelsByHost)], indexModes: [:], homeDirectory: fixture.home
        )
        XCTAssertEqual(report.conflicts.map(\.reason), [.unmanagedTargetExists])
        XCTAssertEqual(report.conflicts.map(\.targetPath), [personal.path])
        for link in [shared, personal] {
            XCTAssertEqual(try fixture.linkTarget(link), fixture.upstream("other").path)
        }
    }

    func testAliasedVerifiedRootAndEscapingSlugCannotWriteUpstream() throws {
        let fixture = try Self.fixture(for: self)
        try fixture.link(fixture.checkout, at: fixture.target(.codex, "unused").deletingLastPathComponent())
        let before = try fixture.snapshot(fixture.checkout)
        let desired = fixture.desired("guide", levels: [.codex: .indexed])
        let badSlug = fixture.desired("guide", slug: "../guide", levels: [.pi: .indexed])
        let report = try reconciler.reconcile(desiredSkills: [desired, badSlug], indexModes: [:], homeDirectory: fixture.home)

        XCTAssertEqual(report.conflicts.map(\.reason), [.unmanagedTargetExists, .invalidSlug])
        XCTAssertEqual(report.writeOperationsCount, 0)
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), before)
    }

    private func assertIsolated(_ fixture: Fixture, host: AgentHost) throws {
        let skill = try fixture.text(fixture.target(host, "guide/SKILL.md"))
        XCTAssertEqual(skill.components(separatedBy: "disable-model-invocation").count, 2)
        XCTAssertTrue(skill.contains("disable-model-invocation: true"))
        XCTAssertEqual(try fixture.text(fixture.target(host, "guide/agents/openai.yaml")), "policy:\n  allow_implicit_invocation: false\n")
    }

    static func fixture(for test: XCTestCase) throws -> Fixture {
        let root = ProcessInfo.processInfo.environment["REEFWARD_ISSUE91_TEST_HOME"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("tmp")
        } ?? FileManager.default.temporaryDirectory
        let dir = root.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        test.addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let fixture = Fixture(dir: dir)
        try FileManager.default.createDirectory(at: fixture.checkout, withIntermediateDirectories: false)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "--quiet"]
        git.currentDirectoryURL = fixture.checkout
        try git.run()
        git.waitUntilExit()
        XCTAssertEqual(git.terminationStatus, 0)
        try fixture.writeSkill("guide", description: "检索指南", body: "原始正文")
        try fixture.write("上游资源", at: fixture.upstream("guide/resources/reference.txt"))
        try fixture.write("上游辅助文件", at: fixture.upstream("guide/agents/helper.txt"))
        try fixture.write("policy:\n  allow_implicit_invocation: false\n", at: fixture.upstream("guide/agents/OPENAI.YAML"))
        return fixture
    }

    struct Fixture {
        static let hosts: [AgentHost] = [.claude, .codex, .pi, .antigravity]

        let dir: URL
        var home: URL { dir.appendingPathComponent("home") }
        var checkout: URL { dir.appendingPathComponent("checkout") }

        func upstream(_ path: String) -> URL {
            checkout.appendingPathComponent(path)
        }

        func target(_ host: AgentHost, _ path: String) -> URL {
            let roots: [AgentHost: String] = [.claude: ".claude/skills", .codex: ".codex/skills", .pi: ".pi/agent/skills", .antigravity: ".gemini/config/skills"]
            return home.appendingPathComponent(roots[host]!).appendingPathComponent(path)
        }

        func desired(
            _ skill: String, slug: String? = nil,
            levels: [AgentHost: ExposureLevel] = [.claude: .indexed, .codex: .indexed, .pi: .indexed, .antigravity: .indexed],
            confirmedSharedLinks: [ManagedSkillRecord.ConfirmedSharedLink] = []
        ) -> DesiredManagedSkill {
            DesiredManagedSkill(
                identity: SkillIdentity(sourceKey: .localPath(checkout.path), repositoryRelativePath: skill),
                upstreamCheckoutCanonicalPath: checkout.path, upstreamSkillCanonicalPath: upstream(skill).path,
                directorySlug: slug ?? skill, levelsByHost: levels,
                actualSourceKey: .localPath(checkout.path), confirmedSharedLinks: confirmedSharedLinks
            )
        }

        func entry(_ skill: String, links: [URL] = [], projectLink: URL? = nil) -> SkillDirectoryEntry {
            let installations = (links + [projectLink].compactMap { $0 }).map { link in
                SkillInstallation(
                    asFoundPath: link.path, canonicalPath: upstream(skill).path,
                    hosts: HostProfiles.hosts(for: link.path, scope: link == projectLink ? .project : .personal, homeDirectory: home),
                    scope: link == projectLink ? .project : .personal, projectionType: .symlink, sourceMapping: nil
                )
            }
            return SkillDirectoryEntry(id: desired(skill).identity, displayName: skill, canonicalPath: upstream(skill).path, installations: installations)
        }

        func writeSkill(_ skill: String, description: String, body: String) throws {
            try write("---\nname: \(skill)\ndescription: \(description)\ndisable-model-invocation: false\n---\n\(body)\n", at: upstream("\(skill)/SKILL.md"))
        }

        func write(_ text: String, at path: URL) throws {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: path, atomically: true, encoding: .utf8)
        }

        func text(_ path: URL) throws -> String { try String(contentsOf: path, encoding: .utf8) }

        func link(_ upstream: URL, at path: URL) throws {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: upstream.path)
        }

        func linkTarget(_ path: URL) throws -> String {
            try FileManager.default.destinationOfSymbolicLink(atPath: path.path)
        }

        func snapshot(_ root: URL) throws -> [String: String] {
            let fm = FileManager.default
            var records: [String: String] = [:]
            for child in try fm.contentsOfDirectory(atPath: root.path) {
                let path = root.appendingPathComponent(child)
                switch try fm.attributesOfItem(atPath: path.path)[.type] as? FileAttributeType {
                case .typeSymbolicLink:
                    records[child] = "link:\(try linkTarget(path))"
                case .typeDirectory:
                    records[child] = "directory"
                    for (name, value) in try snapshot(path) { records["\(child)/\(name)"] = value }
                default:
                    records[child] = SHA256.hash(data: try Data(contentsOf: path)).description
                }
            }
            return records
        }
    }
}
