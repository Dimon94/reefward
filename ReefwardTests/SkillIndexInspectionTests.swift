import Foundation
import XCTest
@testable import Reefward

extension SkillIndexProjectionTests {
    func testInspectEntriesS2ReadsBothModesByFullPathWithSameNameAndNoSearch() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let copy = try copyApp(in: fixture)
        let invoked = fixture.home.appendingPathComponent("helper-invoked")
        try fixture.write("#!/bin/sh\ntouch '\(invoked.path)'\n", at: copy.helper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.helper.path)
        let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler(bundle: copy.bundle)
        try fixture.write("---\nname: guide\ndescription: 同名对照\n---\n正文\n", at: fixture.upstream("other/SKILL.md"))
        try fixture.writeSkill("collision", description: "另一个登记抢占相同路径", body: "正文")
        let desired = [
            fixture.desired("guide", levels: [.codex: .manualOnly]),
            fixture.desired("other", levels: [.codex: .indexed])
        ]
        let manualPath = fixture.target(.codex, "guide/SKILL.md").path
        let indexedPath = fixture.target(.codex, "other/SKILL.md").path
        let collision = fixture.desired("collision", slug: "other", levels: [.codex: .manualOnly])
        let shared = fixture.home.appendingPathComponent(".agents/skills/guide")
        try fixture.link(fixture.upstream("guide"), at: shared)
        for mode in SkillIndexMode.allCases {
            XCTAssertTrue(try reconciler.reconcile(
                desiredSkills: desired, indexModes: [.codex: mode], homeDirectory: fixture.home
            ).conflicts.isEmpty)
            let before = try fixture.snapshot(fixture.home)
            let inspection = try reconciler.inspectEntries(for: .codex, desired: desired + [collision], requested: mode,
                                                           homeDirectory: fixture.home)
            XCTAssertEqual(inspection.health.actualMode, mode)
            XCTAssertEqual(inspection.health.state, .ready)
            XCTAssertEqual(inspection.indexCoverage, .verified)
            let rows = inspection.entries.filter { $0.kind == .indexRow(indexedPath) }
            XCTAssertEqual(rows.map(\.canonicalTarget), [indexedPath])
            XCTAssertEqual(rows.first?.identity, desired[1].identity)
            XCTAssertEqual(rows.first?.hostImpacts.first?.authority, .verified(.reefward))
            XCTAssertTrue(inspection.conflicts.contains {
                $0.skillIdentity == collision.identity && $0.reason == .foreignManagedIdentity
            })
            XCTAssertFalse(inspection.entries.contains { $0.kind == .indexRow(manualPath) })
            XCTAssertEqual(try fixture.linkTarget(shared), fixture.upstream("guide").path)
            XCTAssertFalse(fm.fileExists(atPath: invoked.path))
            XCTAssertEqual(try fixture.snapshot(fixture.home), before)
        }
    }

    func testInspectEntriesS4AndS6KeepNormalFactsAndClearIndexFaultsOnRecheck() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let guide = fixture.desired("guide", levels: [.codex: .indexed])
        try fixture.writeSkill("other", description: "正常投影", body: "正文")
        let other = fixture.desired("other", levels: [.codex: .manualOnly])
        let desired = [guide, other]
        XCTAssertTrue(try reconcile(desired, in: fixture).conflicts.isEmpty)
        let index = index(.codex, in: fixture)
        let marker = index.appendingPathComponent(".reefward-managed.json")
        let data = index.appendingPathComponent("catalog.tsv")
        let originalMarker = try fixture.text(marker)
        let originalData = try fixture.text(data)
        let otherPath = fixture.target(.codex, "other").path
        let check = { (issue: SkillIndexIssue?, path: URL?) in
            let before = try fixture.snapshot(fixture.dir)
            let inspection = try self.reconciler.inspectEntries(for: .codex, desired: desired, requested: .catalog,
                                                                homeDirectory: fixture.home)
            XCTAssertEqual(inspection.indexCoverage, issue.map { .unknown($0, path: path?.path) } ?? .verified)
            XCTAssertEqual(inspection.health.state, issue.map { .unavailable($0) } ?? .ready)
            let rows = inspection.entries.filter {
                if case .indexRow = $0.kind { return true }
                return false
            }
            XCTAssertEqual(rows.map(\.kind), issue == nil ? [.indexRow(fixture.target(.codex, "guide/SKILL.md").path)] : [])
            XCTAssertEqual(inspection.entries.first { $0.asFoundPath == otherPath }?.hostImpacts.first?.authority,
                           .verified(.reefward))
            if let issue {
                XCTAssertTrue(inspection.conflicts.contains { $0.targetPath == index.path && $0.reason == .indexUnavailable(issue) })
                XCTAssertFalse(issue.recoverySuggestion.isEmpty)
            } else {
                XCTAssertTrue(inspection.conflicts.isEmpty)
            }
            XCTAssertEqual(try fixture.snapshot(fixture.dir), before)
            print("LIB03 disk control · \(inspection.indexCoverage) · 健康度 \(inspection.health.state) · \(rows.count) 行 · 盘点零写")
        }

        try fixture.write("无效标记", at: marker)
        try check(.unmanagedTarget, index)
        try fm.removeItem(at: marker)
        try check(.unmanagedTarget, index)
        let foreign = originalMarker.replacingOccurrences(of: "\"codex\"", with: "\"pi\"")
        XCTAssertNotEqual(foreign, originalMarker)
        try fixture.write(foreign, at: marker)
        try check(.foreignTarget, index)
        try fixture.write(originalMarker, at: marker)
        try fixture.write(originalData + "不完整的行\n", at: data)
        try check(.invalidData(.catalog), data)
        try fm.removeItem(at: data)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
        try check(.invalidData(.catalog), data)
        let moved = fixture.dir.appendingPathComponent("moved-index")
        try fm.moveItem(at: index, to: moved)
        try check(.missingDirectory, index)

        try fm.moveItem(at: moved, to: index)
        try fm.removeItem(at: data)
        try fixture.write(originalData, at: data)
        try check(nil, nil)
        let neutral = try reconciler.inspectEntries(for: .antigravity, desired: desired, requested: .catalog,
                                                    homeDirectory: fixture.home)
        XCTAssertEqual(neutral.indexCoverage, .notGenerated)
        XCTAssertEqual(neutral.health.state, .notGenerated)
        XCTAssertTrue(neutral.conflicts.isEmpty)
    }
}
