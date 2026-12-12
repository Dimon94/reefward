import Foundation
import XCTest
@testable import Reefward

extension ManagedProjectionTests {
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
}
