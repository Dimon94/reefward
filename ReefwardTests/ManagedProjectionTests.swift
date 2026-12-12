import CryptoKit
import Darwin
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
        XCTAssertEqual(blocked.conflicts.map(\.reason), [.foreignManagedIdentity, .indexUnavailable(.invalidData(.catalog))])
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

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB09Disk() async throws {
        let fixture = try makeFixture()
        let fm = FileManager.default
        let reconciler = FileSystemProjectionReconciler()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let alphaSource = fixture.checkout.appendingPathComponent("alpha")
        let resource = alphaSource.appendingPathComponent("guide.txt")
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha-old")
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let outside = fixture.directory.appendingPathComponent("workspace/.agents/skills/project-copy")
        let modes: [AgentHost: SkillIndexMode] = [.codex: .catalog, .antigravity: .cliTop5]
        let alphaLevels: [AgentHost: ExposureLevel] = [.codex: .indexed, .antigravity: .indexed]
        let betaLevels: [AgentHost: ExposureLevel] = [.codex: .indexed, .antigravity: .indexed]
        func desired(_ identity: SkillIdentity, _ levels: [AgentHost: ExposureLevel],
                     links: [ManagedSkillRecord.ConfirmedSharedLink] = [], available: Bool = true) -> DesiredManagedSkill {
            DesiredManagedSkill(
                identity: identity, upstreamCheckoutCanonicalPath: fixture.checkout.path,
                upstreamSkillCanonicalPath: fixture.checkout.appendingPathComponent(identity.repositoryRelativePath).path,
                directorySlug: identity.repositoryRelativePath, levelsByHost: levels,
                actualSourceKey: available ? identity.sourceKey : nil, confirmedSharedLinks: links
            )
        }
        func record(_ skill: DesiredManagedSkill) -> ManagedSkillRecord {
            ManagedSkillRecord(skillSourceKey: skill.identity.sourceKey.registryValue,
                               repositoryRelativePath: skill.identity.repositoryRelativePath,
                               upstreamCheckoutCanonicalPath: skill.upstreamCheckoutCanonicalPath,
                               directorySlug: skill.directorySlug, confirmedSharedLinks: skill.confirmedSharedLinks)
        }
        func claims(_ skill: DesiredManagedSkill) -> [VisibilityClaim] {
            skill.levelsByHost.sorted { $0.key < $1.key }.map {
                VisibilityClaim(skillSourceKey: skill.identity.sourceKey.registryValue,
                                repositoryRelativePath: skill.identity.repositoryRelativePath, host: $0.key, exposureLevel: $0.value)
            }
        }
        func plan(_ intent: ExitIntent, _ selected: Set<AgentHost>, _ skills: [DesiredManagedSkill],
                  extra: [EntryImpact] = [], coverageOverride: [AgentHost: ProjectionInspection.IndexCoverage] = [:]) throws -> WithdrawalPlan {
            let inspections = try Dictionary(uniqueKeysWithValues: AgentHost.allCases.map { host in
                (host, try reconciler.inspectEntries(for: host, desired: skills, requested: modes[host, default: .catalog],
                                                     homeDirectory: fixture.home))
            })
            let scope = WithdrawalScope(
                record: record(skills[0]), intent: intent, claims: claims(skills[0]), selected: selected,
                affected: inspections.values.flatMap(\.entries) + extra,
                coverage: inspections.mapValues(\.indexCoverage).merging(coverageOverride) { _, override in override }
            )
            return try reconciler.planWithdrawal(in: scope, desired: skills, modes: modes, homeDirectory: fixture.home)
        }
        func blocked(_ plan: WithdrawalPlan, at path: URL) -> Bool {
            plan.hosts.values.joined().contains {
                if case .blocked(let actual, _) = $0 { return actual == path.path }
                return false
            }
        }
        func apply(_ plan: WithdrawalPlan, count: Int) throws {
            let report = try reconciler.withdraw(plan, homeDirectory: fixture.home)
            let outcomes = report.hosts.values.joined()
            XCTAssertFalse(outcomes.contains { if case .failed = $0 { true } else { false } }, "\(report)")
            XCTAssertEqual(outcomes.filter { if case .withdrawn = $0 { true } else { false } }.count, count)
        }
        func reader(_ path: URL, target: URL?, reach: HostReach, host: AgentHost, link: Bool = true) -> EntryImpact {
            EntryImpact(kind: .installation(link ? .symlink : .copy), asFoundPath: path.path, canonicalTarget: target?.path,
                        scope: .project, projectRoot: outside.deletingLastPathComponent().path, identity: alpha,
                        checkout: fixture.checkout.path, hostImpacts: [
                            HostImpact(host: host, reach: reach, reachEvidence: [], authority: .unknown("隔离样本"), authorityEvidence: [])
                        ], pathEvidence: [], recovery: nil)
        }

        try fixture.write("原件资源", at: resource)
        try fixture.write("用户规则\r\n保留末行\n", at: rule)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: rule.path)
        let note = Data("LIB09 metadata".utf8)
        let xattr = "com.reefward.lib09"
        XCTAssertEqual(note.withUnsafeBytes { setxattr(rule.path, xattr, $0.baseAddress, $0.count, 0, 0) }, 0)
        let originalRule = try Data(contentsOf: rule)
        let active = desired(alpha, alphaLevels)
        let other = desired(beta, betaLevels)
        XCTAssertTrue(try reconciler.reconcile(desiredSkills: [active, other], indexModes: modes, homeDirectory: fixture.home).conflicts.isEmpty)
        let codexA = fixture.projection(.codex, "alpha")
        let antiA = fixture.projection(.antigravity, "alpha")
        let codexB = fixture.projection(.codex, "beta")
        let antiB = fixture.projection(.antigravity, "beta")
        let stalePlan = try plan(.disable(.codex), [.codex], [active, other])
        let aBody = codexA.appendingPathComponent("SKILL.md")
        let originalBody = try Data(contentsOf: aBody)
        let aMarker = codexA.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let originalMarker = try Data(contentsOf: aMarker)
        try fixture.writeSkill("alpha", body: "保留我的本地改动", at: aBody)
        let changed = try invocationTree(fixture.home)
        let drift = try reconciler.withdraw(stalePlan, homeDirectory: fixture.home)
        XCTAssertTrue(drift.hosts[.codex, default: []].contains { if case .failed = $0 { true } else { false } })
        XCTAssertEqual(try invocationTree(fixture.home), changed)
        XCTAssertTrue(try blocked(plan(.disable(.codex), [.codex], [active, other]), at: aBody))
        try await seedDiskRegistry(fixture, records: [record(active), record(other)], claims: claims(active) + claims(other), modes: modes)
        let startup = fixture.model()
        await startup.start()
        XCTAssertEqual(try invocationTree(fixture.home), changed)
        let aInactive = desired(alpha, [.codex: .disabled, .antigravity: .indexed])
        let disabledSync = try reconciler.reconcile(desiredSkills: [aInactive, other], indexModes: modes, homeDirectory: fixture.home)
        XCTAssertTrue(disabledSync.conflicts.contains { $0.reason == .projectionBodyModified && $0.targetPath == aBody.path })
        XCTAssertEqual(try invocationTree(fixture.home), changed)

        var legacy = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: originalMarker)
        XCTAssertEqual(legacy.generatedBodySHA256, SHA256.hash(data: originalBody).map { String(format: "%02x", $0) }.joined())
        legacy.generatedBodySHA256 = nil
        let oldMarker = try JSONEncoder().encode(legacy)
        try oldMarker.write(to: aMarker)
        let noBaseline = try reconciler.reconcile(desiredSkills: [active, other], indexModes: modes, homeDirectory: fixture.home)
        XCTAssertTrue(noBaseline.conflicts.contains { $0.reason == .projectionBodyUnverified })
        try originalBody.write(to: aBody)
        XCTAssertEqual(try reconciler.reconcile(desiredSkills: [active, other], indexModes: modes, homeDirectory: fixture.home).writeOperationsCount, 0)
        XCTAssertEqual(try Data(contentsOf: aMarker), oldMarker)
        try originalMarker.write(to: aMarker)
        try fixture.writeSkill("alpha", description: "新上游描述", body: "新上游正文", at: alphaSource.appendingPathComponent("SKILL.md"))
        await startup.rescan()
        XCTAssertTrue(try fixture.text(aBody).contains("新上游正文"))
        let regeneratedBody = try Data(contentsOf: aBody)
        let regeneratedMarker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: aMarker))
        XCTAssertEqual(regeneratedMarker.generatedBodySHA256, SHA256.hash(data: regeneratedBody).map { String(format: "%02x", $0) }.joined())

        let member = codexA.appendingPathComponent("guide.txt")
        try fm.removeItem(at: member)
        try fixture.link(fixture.checkout.appendingPathComponent("beta"), at: member)
        XCTAssertTrue(try blocked(plan(.disable(.codex), [.codex], [active, other]), at: member))
        try fm.removeItem(at: member)
        try fixture.link(resource, at: member)
        let alias = outside.deletingLastPathComponent().appendingPathComponent("candidate")
        try fixture.link(codexA, at: alias)
        let candidate = reader(alias, target: codexA, reach: .candidate(runtime: "fixture", version: "1"), host: .pi)
        XCTAssertTrue(try blocked(plan(.disable(.codex), [.codex], [active, other], extra: [candidate]), at: alias))
        XCTAssertEqual(try fixture.linkTarget(alias), codexA.path)
        try fm.removeItem(at: alias)

        try fixture.link(alphaSource, at: shared)
        try fixture.writeSkill("project-copy", at: outside.appendingPathComponent("SKILL.md"))
        let independent = reader(outside, target: outside, reach: .confirmed, host: .codex, link: false)
        let disk = ProjectionDisk(home: fixture.home)
        let confirmation = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: alphaSource.path))
        let taking = desired(alpha, alphaLevels, links: [confirmation])
        let competingIdentity = SkillIdentity(sourceKey: .remoteURL("example.invalid/competing"), repositoryRelativePath: "alpha")
        let competing = desired(competingIdentity, [:], links: [confirmation])
        XCTAssertTrue(try blocked(plan(.disable(.codex), [.codex], [taking, other, competing]), at: shared))
        let ruleWithBoth = try Data(contentsOf: rule)
        try fixture.writeSkill("beta", body: "本地保留正文", at: codexB.appendingPathComponent("SKILL.md"))
        try fixture.writeSkill("beta", body: "本地保留正文", at: antiB.appendingPathComponent("SKILL.md"))
        let antiBytes = try invocationTree(antiA)
        let oldCatalog = try fixture.text(fixture.index(.codex, "catalog.tsv"))
        let single = try plan(.disable(.codex), [.codex], [taking, other], extra: [independent])
        XCTAssertEqual(single.endHandoffs, [confirmation])
        XCTAssertTrue(single.hosts[.codex, default: []].contains { if case .retain(let entry, _) = $0 { entry == independent } else { false } })
        try apply(single, count: 2)
        let codexRows = try fixture.text(fixture.index(.codex, "catalog.tsv"))
        XCTAssertEqual(codexRows, oldCatalog.split(separator: "\n").filter { !$0.hasSuffix(aBody.path) }.joined(separator: "\n") + "\n")
        XCTAssertFalse(fixture.exists(codexA))
        XCTAssertTrue(try fixture.text(antiA.appendingPathComponent("SKILL.md")).contains("新上游正文"))
        XCTAssertEqual(try invocationTree(antiA), antiBytes)
        XCTAssertEqual(try disk.sharedLink(at: shared.path, pointingTo: alphaSource.path), confirmation)
        XCTAssertTrue(fixture.exists(outside.appendingPathComponent("SKILL.md")))

        let retainedOnly = desired(alpha, [.codex: .disabled, .antigravity: .indexed], links: [confirmation])
        let fullPlan = try plan(.disableAll, [.antigravity], [retainedOnly, other])
        XCTAssertEqual(fullPlan.endHandoffs, [confirmation])
        try apply(fullPlan, count: 2)
        XCTAssertEqual(try Data(contentsOf: rule), ruleWithBoth)
        let antiIndex = fixture.index(.antigravity, "index.json")
        let query = Process()
        query.executableURL = fixture.index(.antigravity, "search")
        query.currentDirectoryURL = antiIndex.deletingLastPathComponent()
        query.arguments = ["beta"]
        let stdout = Pipe()
        query.standardOutput = stdout
        try query.run()
        let found = stdout.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        XCTAssertEqual(query.terminationStatus, 0)
        XCTAssertEqual(String(decoding: found, as: UTF8.self), antiB.appendingPathComponent("SKILL.md").path + "\n")
        XCTAssertTrue(try fixture.text(antiB.appendingPathComponent("SKILL.md")).contains("本地保留正文"))

        let secondBody = antiB.appendingPathComponent("SKILL.md")
        let markdown = try SkillMarkdown(at: fixture.checkout.appendingPathComponent("beta/SKILL.md"))
        try markdown.rendered(setting: "disable-model-invocation", to: "true").write(to: secondBody)
        try fixture.write(String(decoding: ruleWithBoth, as: UTF8.self).replacingOccurrences(of: "需要为当前任务", with: "独立改动"), at: rule)
        XCTAssertTrue(try blocked(plan(.release, Set(betaLevels.keys), [other]), at: rule))
        try ruleWithBoth.write(to: rule)
        let last = try plan(.release, Set(betaLevels.keys), [other])
        XCTAssertTrue(blocked(last, at: codexB.appendingPathComponent("SKILL.md")))
        XCTAssertTrue(last.hosts[.antigravity, default: []].contains { if case .withdraw(let entry) = $0 { entry.kind == .ruleSegment } else { false } })
        try apply(plan(.disable(.antigravity), [.antigravity], [other]), count: 3)
        XCTAssertEqual(try Data(contentsOf: rule), originalRule)
        XCTAssertEqual(try fm.attributesOfItem(atPath: rule.path)[.posixPermissions] as? Int, 0o640)
        var readNote = Data(count: note.count)
        XCTAssertEqual(readNote.withUnsafeMutableBytes { getxattr(rule.path, xattr, $0.baseAddress, $0.count, 0, 0) }, note.count)
        XCTAssertEqual(readNote, note)
        XCTAssertFalse(fixture.exists(antiIndex))
        XCTAssertEqual(try fixture.text(resource), "原件资源")

        let parked = fixture.directory.appendingPathComponent("parked-checkout")
        try fm.moveItem(at: fixture.checkout, to: parked)
        let allOff = desired(alpha, [.codex: .disabled, .antigravity: .disabled], available: false)
        let offlineOthers = desired(beta, [.codex: .indexed], available: false)
        let unread: ProjectionInspection.IndexCoverage = .unknown(.inspectionFailed("隔离读障"))
        let none = try plan(.release, Set(allOff.levelsByHost.keys), [allOff, offlineOthers])
        let beforePure = try invocationTree(fixture.home)
        try await seedDiskRegistry(fixture, records: [record(allOff), record(offlineOthers)],
                                   claims: claims(allOff) + claims(offlineOthers), modes: modes)
        let offlineStartup = fixture.model()
        await offlineStartup.start()
        XCTAssertEqual(try invocationTree(fixture.home), beforePure)
        XCTAssertEqual(offlineStartup.readModel.managedSkill(for: alpha)?.upstreamSkillCanonicalPath, alphaSource.path)
        XCTAssertTrue(try blocked(plan(.release, Set(allOff.levelsByHost.keys), [allOff, offlineOthers],
                                       coverageOverride: [.antigravity: unread]), at: antiIndex.deletingLastPathComponent()))
        let offlineCatalog = fixture.index(.codex, "catalog.tsv")
        let savedCatalog = try Data(contentsOf: offlineCatalog)
        try fixture.write("不完整的索引", at: offlineCatalog)
        XCTAssertTrue(try blocked(plan(.release, Set(allOff.levelsByHost.keys), [allOff, offlineOthers]),
                                  at: offlineCatalog.deletingLastPathComponent()))
        try savedCatalog.write(to: offlineCatalog)
        let pure = try plan(.release, Set(allOff.levelsByHost.keys), [allOff, offlineOthers])
        let intact = try invocationTree(fixture.home)
        try apply(pure, count: 0)
        XCTAssertEqual(try invocationTree(fixture.home), intact)
        XCTAssertTrue(none.hosts[.antigravity, default: []].contains(.absent(antiIndex.deletingLastPathComponent().path)))
        XCTAssertEqual(try fixture.linkTarget(shared), alphaSource.path)
        XCTAssertTrue(try blocked(plan(.release, Set(allOff.levelsByHost.keys), [
            desired(alpha, allOff.levelsByHost, links: [confirmation], available: false), offlineOthers
        ]), at: shared))
        XCTAssertTrue(try blocked(plan(.release, [], [desired(alpha, [:], available: false)]), at: alphaSource))
        XCTAssertTrue(try blocked(plan(.release, [.codex], [desired(alpha, [.codex: .indexed], available: false)]), at: alphaSource))
        try fixture.writeSkill("alpha", at: antiA.appendingPathComponent("SKILL.md"))
        XCTAssertTrue(try blocked(plan(.release, Set(allOff.levelsByHost.keys), [allOff, offlineOthers]), at: antiA))
        try fm.removeItem(at: antiA)
        try fm.moveItem(at: parked, to: fixture.checkout)
        try fm.removeItem(at: shared)
        try fixture.link(alphaSource, at: shared)
        let replacement = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: alphaSource.path))
        XCTAssertNotEqual(replacement, confirmation)
        XCTAssertTrue(try plan(.disable(.codex), [.codex], [
            desired(alpha, [.codex: .disabled], links: [confirmation]), offlineOthers
        ]).endHandoffs.isEmpty)

        let gamma = fixture.localIdentity("gamma")
        let partial = desired(gamma, [.codex: .manualOnly, .pi: .indexed])
        let piConsumer = desired(beta, [.codex: .indexed, .pi: .indexed])
        let gammaPi = fixture.projection(.pi, "gamma")
        let piIndex = fixture.index(.pi, "catalog.tsv").deletingLastPathComponent()
        XCTAssertTrue(try reconciler.reconcile(desiredSkills: [partial, piConsumer], indexModes: modes, homeDirectory: fixture.home).conflicts
            .filter { $0.skillIdentity == gamma }.isEmpty)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: piIndex.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piIndex.path) }
        let partialPlan = try plan(.release, [.codex, .pi], [partial, piConsumer])
        let partialReport = try reconciler.withdraw(partialPlan, homeDirectory: fixture.home)
        XCTAssertTrue(partialReport.hosts[.codex, default: []].contains { if case .withdrawn = $0 { true } else { false } })
        XCTAssertTrue(partialReport.hosts[.pi, default: []].contains { if case .failed = $0 { true } else { false } })
        XCTAssertTrue(partialReport.hosts[.pi, default: []].contains { if case .notExecuted = $0 { true } else { false } })
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "gamma")))
        XCTAssertTrue(fixture.exists(gammaPi.appendingPathComponent("SKILL.md")))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piIndex.path)
        let retry = try plan(.release, [.codex, .pi], [partial, piConsumer])
        XCTAssertTrue(retry.hosts[.codex, default: []].contains(.absent(fixture.projection(.codex, "gamma").path)))
        let pending = retry.hosts[.pi, default: []].filter { if case .withdraw = $0 { true } else { false } }
        XCTAssertEqual(pending.count, 2)
        try apply(retry, count: 2)

        let untouched = desired(alpha, [.codex: .indexed], links: [replacement])
        XCTAssertTrue(try reconciler.reconcile(desiredSkills: [untouched, other], indexModes: modes, homeDirectory: fixture.home).conflicts
            .filter { $0.skillIdentity == alpha }.isEmpty)
        XCTAssertNil(try disk.sharedLink(at: shared.path, pointingTo: alphaSource.path))
        let readback = "静态表仅余 Beta；CLI 实际命中 Beta/SKILL.md；其两处手改保留。规则段外字节、0640、扩展属性相同。"
            + "旧链匹配、竞争及替换分别处理；独立项目入口与原件资源保留。失联确证无待撤物 0 写，未读、残留及待交接阻断。"
            + "Codex 完成后 Pi 拒写，投影仍在；重查仅 Pi 的 \(pending.count) 项。启动和重扫分别保留手改、传播上游并更新摘要。"
        recordLIB09Readback(readback)
        print("LIB09 磁盘读回：\(readback)")
    }

    @MainActor
    private func seedDiskRegistry(
        _ fixture: Fixture, records: [ManagedSkillRecord], claims: [VisibilityClaim], modes: [AgentHost: SkillIndexMode]
    ) async throws {
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        var document = RegistryDocument(schemaVersion: 3, projectScanRoots: [], sourceMappings: [:],
                                        checkoutObservations: [:], managedSkills: records, visibilityClaims: claims)
        document.indexModes = modes
        try await persistence.saveRegistry(document)
    }
}
