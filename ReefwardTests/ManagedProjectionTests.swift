import CryptoKit
import Foundation
import XCTest
@testable import Reefward

final class ManagedProjectionTests: XCTestCase {
    private let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
    private let index = "reefward-skill-index"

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

    func testInspectEntriesS8KeepsRegistrationAndSeparatesCurrentProjectionFailures() throws {
        let fixture = try Self.fixture(for: self)
        let fm = FileManager.default
        let host = AgentHost.codex
        let names = ["missing", "edited", "foreign", "unmarked", "offline", "drift", "unverified", "anchor", "healthy"]
        for name in names { try fixture.writeSkill(name, description: name, body: "上游正文") }
        let desired = names.map {
            fixture.desired($0, levels: [host: ["foreign", "healthy"].contains($0) ? .indexed : .manualOnly])
        }
        XCTAssertTrue(try reconciler.reconcile(
            desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home
        ).conflicts.isEmpty)

        let missingBody = fixture.target(host, "missing/SKILL.md")
        let editedBody = fixture.target(host, "edited/SKILL.md")
        try fm.removeItem(at: missingBody)
        try fixture.write("用户正文", at: editedBody)
        try fm.removeItem(at: fixture.target(host, "unmarked/.reefward-managed.json"))
        try fm.removeItem(at: fixture.upstream("offline"))
        for (name, field, value) in [
            ("foreign", "repositoryRelativePath", "another-skill"),
            ("anchor", "upstreamCheckoutCanonicalPath", fixture.dir.appendingPathComponent("another-checkout").path)
        ] {
            let marker = fixture.target(host, "\(name)/.reefward-managed.json")
            let original = try JSONSerialization.jsonObject(with: Data(contentsOf: marker))
            var fields = try XCTUnwrap(original as? [String: Any])
            fields[field] = value
            try JSONSerialization.data(withJSONObject: fields).write(to: marker)
        }
        let sourceDrift = desired.map { skill in
            guard ["drift", "unverified"].contains(skill.directorySlug) else { return skill }
            return DesiredManagedSkill(
                identity: skill.identity, upstreamCheckoutCanonicalPath: skill.upstreamCheckoutCanonicalPath,
                upstreamSkillCanonicalPath: skill.upstreamSkillCanonicalPath, directorySlug: skill.directorySlug,
                levelsByHost: skill.levelsByHost,
                actualSourceKey: skill.directorySlug == "drift" ? .localPath(fixture.dir.path) : nil, confirmedSharedLinks: []
            )
        }
        let before = try fixture.snapshot(fixture.dir)
        let inspection = try reconciler.inspectEntries(for: host, desired: sourceDrift, requested: .catalog,
                                                       homeDirectory: fixture.home)

        let installations = inspection.entries.filter {
            if case .installation = $0.kind { return true }
            return false
        }
        let entries = Dictionary(uniqueKeysWithValues: installations.map { ($0.asFoundPath, $0) })
        let missing = try XCTUnwrap(entries[fixture.target(host, "missing").path])
        XCTAssertNil(missing.canonicalTarget)
        XCTAssertNil(missing.identity)
        XCTAssertEqual(missing.registrations.first?.identity, desired.first?.identity)
        XCTAssertEqual(missing.registrations.first?.checkout, fixture.checkout.path)
        XCTAssertTrue(missing.pathEvidence.contains { $0.location == missingBody.path })
        XCTAssertEqual(entries[fixture.target(host, "edited").path]?.canonicalTarget, fixture.target(host, "edited").path)
        XCTAssertTrue(entries[fixture.target(host, "edited").path]?.pathEvidence.contains { $0.location == editedBody.path } == true)
        let expectedIssues: [String: HostProjectionConflict.Reason] = [
            "missing": .projectionMissing, "edited": .projectionModified, "foreign": .foreignManagedIdentity,
            "unmarked": .unmanagedTargetExists, "offline": .upstreamMissing, "drift": .upstreamSourceMismatch,
            "unverified": .upstreamSourceUnverified, "anchor": .projectionCheckoutMismatch
        ]
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: inspection.conflicts.map { ($0.skillIdentity.repositoryRelativePath, $0.reason) }),
                       expectedIssues)
        for name in expectedIssues.keys {
            let entry = try XCTUnwrap(entries[fixture.target(host, name).path])
            XCTAssertEqual(entry.registrations.first?.checkout, fixture.checkout.path)
            XCTAssertNotNil(entry.recovery)
            let authority = try XCTUnwrap(entry.hostImpacts.first?.authority)
            switch (name, authority) {
            case ("missing", .unknown), ("unmarked", .unknown), ("offline", .unknown), ("unverified", .unknown),
                 ("edited", .conflict), ("foreign", .conflict), ("drift", .conflict), ("anchor", .conflict):
                break
            default:
                XCTFail("\(name) 的分发归属为 \(authority)")
            }
        }
        XCTAssertEqual(entries[fixture.target(host, "healthy").path]?.hostImpacts.first?.authority, .verified(.reefward))
        XCTAssertEqual(inspection.indexCoverage, .verified)
        let foreignRow = try XCTUnwrap(inspection.entries.first { $0.kind == .indexRow(fixture.target(host, "foreign/SKILL.md").path) })
        guard case .conflict = foreignRow.hostImpacts.first?.authority else {
            return XCTFail("索引归属不能替异源目标确认分发归属")
        }
        XCTAssertTrue(foreignRow.hostImpacts.first?.authorityEvidence.contains {
            $0.location == fixture.target(host, "reefward-skill-index/.reefward-managed.json").path
        } == true)
        XCTAssertEqual(try fixture.snapshot(fixture.dir), before)
    }

    func testInspectEntriesS5KeepsDisabledResidueAndOtherRuleConsumers() throws {
        let fixture = try Self.fixture(for: self)
        let host = AgentHost.antigravity
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        try fixture.write("个人规则\n", at: rule)
        try fixture.writeSkill("other", description: "另一个按需项", body: "正文")
        let shared = fixture.home.appendingPathComponent(".agents/skills/guide")
        try fixture.link(fixture.upstream("guide"), at: shared)
        let preview = try reconciler.previewTakeover(entry: fixture.entry("guide", links: [shared]),
                                                     existingClaims: [], homeDirectory: fixture.home)
        let initial = [fixture.desired("guide", levels: [host: .indexed]), fixture.desired("other", levels: [host: .indexed])]
        XCTAssertTrue(try reconciler.reconcile(
            desiredSkills: initial, indexModes: [:], homeDirectory: fixture.home
        ).conflicts.isEmpty)
        let desired = [
            fixture.desired("guide", levels: [host: .disabled], confirmedSharedLinks: preview.confirmedSharedLinks),
            initial[1]
        ]
        let before = try fixture.snapshot(fixture.dir)
        let initialCheck = try reconciler.inspectEntries(for: host, desired: desired, requested: .catalog,
                                                         homeDirectory: fixture.home)
        let intactRule = try XCTUnwrap(initialCheck.entries.first { $0.kind == .ruleSegment })
        XCTAssertEqual(intactRule.hostImpacts.first?.authority, .verified(.reefward))
        XCTAssertTrue(intactRule.pathEvidence.contains { $0.location == rule.path && $0.detail.contains("段外") })
        XCTAssertEqual(try fixture.snapshot(fixture.dir), before)

        let original = try fixture.text(rule)
        try fixture.write(original.replacingOccurrences(of: "再按索引查找。", with: "改为手工检索。"), at: rule)
        let changed = try fixture.snapshot(fixture.dir)
        let inspection = try reconciler.inspectEntries(for: host, desired: desired, requested: .catalog,
                                                       homeDirectory: fixture.home)
        let disabled = try XCTUnwrap(inspection.entries.first { $0.asFoundPath == fixture.target(host, "guide").path })
        XCTAssertEqual(disabled.hostImpacts.first?.authority, .verified(.reefward))
        XCTAssertTrue(inspection.conflicts.contains { $0.targetPath == disabled.asFoundPath && $0.reason == .projectionRetained })
        let legacy = try XCTUnwrap(inspection.entries.first { $0.asFoundPath == shared.path })
        XCTAssertEqual(legacy.canonicalTarget, fixture.upstream("guide").path)
        XCTAssertEqual(Set(legacy.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        for impact in legacy.hostImpacts {
            guard case .unknown = impact.authority else { return XCTFail("旧链的分发方缺证") }
        }
        let segment = try XCTUnwrap(inspection.entries.first { $0.kind == .ruleSegment })
        guard case .conflict = segment.hostImpacts.first?.authority else { return XCTFail("规则段改动须报告冲突") }
        XCTAssertTrue(inspection.conflicts.contains { $0.targetPath == rule.path && $0.reason == .discoveryRuleConflict })
        let rowPaths = [fixture.target(host, "guide/SKILL.md").path, fixture.target(host, "other/SKILL.md").path]
        for path in rowPaths {
            XCTAssertTrue(segment.pathEvidence.contains { $0.location == path })
            let row = try XCTUnwrap(inspection.entries.first { $0.kind == .indexRow(path) })
            XCTAssertEqual(row.hostImpacts.first?.authority, .verified(.reefward))
            XCTAssertEqual(row.canonicalTarget, path)
        }
        XCTAssertEqual(try fixture.snapshot(fixture.dir), changed)

        let instruction = try XCTUnwrap(original.split(whereSeparator: \.isNewline).first { $0.contains("先读取") })
        try fixture.write("个人规则\n\(instruction)\n", at: rule)
        let unmarked = try fixture.snapshot(fixture.dir)
        let unmarkedCheck = try reconciler.inspectEntries(for: host, desired: desired, requested: .catalog,
                                                          homeDirectory: fixture.home)
        let unmarkedRule = try XCTUnwrap(unmarkedCheck.entries.first { $0.kind == .ruleSegment })
        guard case .unknown = unmarkedRule.hostImpacts.first?.authority else {
            return XCTFail("同样的指引缺少受管标记时，归属应保留未知")
        }
        XCTAssertTrue(unmarkedRule.pathEvidence.contains { $0.location == rowPaths[1] })
        XCTAssertEqual(try fixture.snapshot(fixture.dir), unmarked)
    }

    private func assertIsolated(_ fixture: Fixture, host: AgentHost) throws {
        let skill = try fixture.text(fixture.target(host, "guide/SKILL.md"))
        XCTAssertEqual(skill.components(separatedBy: "disable-model-invocation").count, 2)
        XCTAssertTrue(skill.contains("disable-model-invocation: true"))
        XCTAssertEqual(try fixture.text(fixture.target(host, "guide/agents/openai.yaml")), "policy:\n  allow_implicit_invocation: false\n")
    }

    static func fixture(for test: XCTestCase) throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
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
                    hosts: HostProfiles.hosts(for: link.path, scope: link == projectLink ? .project : .personal),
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
