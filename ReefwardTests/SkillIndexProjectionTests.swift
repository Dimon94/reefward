import Foundation
import XCTest
@testable import Reefward

final class SkillIndexProjectionTests: XCTestCase {
    private typealias Fixture = ManagedProjectionTests.Fixture
    private let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
    private let cli: [AgentHost: SkillIndexMode] = [.codex: .cliTop5]
    private let fm = FileManager.default

    func testS1CatalogUsesDiskCountAndTextBudgetsAt50And51() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let desired = try installNumbered(0..<51, in: fixture)
        for count in [50, 51] {
            _ = try reconcile(Array(desired.prefix(count)), in: fixture)
            let directory = index(.codex, in: fixture)
            let catalog = try fixture.text(directory.appendingPathComponent("catalog.tsv"))
            let entry = try fixture.text(directory.appendingPathComponent("SKILL.md"))
            let health = try inspect(.catalog, in: fixture)
            XCTAssertEqual(health.actualMode, .catalog)
            XCTAssertEqual(health.state, .ready)
            XCTAssertEqual(health.cliStatus, .notNeeded)
            XCTAssertEqual(health.indexedCount, count)
            XCTAssertEqual(catalog.split(whereSeparator: \.isNewline).count, count + 1)
            XCTAssertEqual(health.l1EstimatedTokens, 12)
            let body = entry.components(separatedBy: "\n---\n")[1]
            XCTAssertEqual(health.l2EstimatedTokens, Int(ceil(Double(body.count + catalog.count) / 4)))
        }
    }

    func testS2TakeoverAndReconcileCarryModeThrough20To100To50AndRollback() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let numbered = try installNumbered(0..<99, in: fixture)
        let guide = fixture.desired("guide")
        let twenty = [guide] + Array(numbered.prefix(19))
        let preview = try reconciler.previewTakeover(entry: fixture.entry("guide"), existingClaims: [], homeDirectory: fixture.home)
        let takeover = try reconciler.executeTakeover(
            preview: preview, desiredSkills: twenty, indexModes: cli, homeDirectory: fixture.home
        )
        XCTAssertTrue(takeover.conflicts.isEmpty)
        XCTAssertEqual(takeover.indexedCountByHost, [.codex: 20, .claude: 1, .pi: 1, .antigravity: 1])
        let directory = index(.codex, in: fixture)
        let entryURL = directory.appendingPathComponent("SKILL.md")
        let initialEntry = try fixture.text(entryURL)
        let otherIndex = try fixture.snapshot(index(.pi, in: fixture))
        try fixture.write("共享", at: fixture.home.appendingPathComponent(".agents/skills/marker"))
        let before = try fixture.snapshot(fixture.checkout)

        XCTAssertEqual(try reconcile([guide] + numbered, modes: cli, in: fixture).indexedCountByHost[.codex], 100)
        XCTAssertEqual(try fixture.text(entryURL), initialEntry)
        let fifty = [guide] + Array(numbered.prefix(49)) + (49..<99).map {
            fixture.desired("item-\($0)", levels: [.codex: .disabled])
        }
        let restarted = FileSystemProjectionReconciler()
        XCTAssertEqual(try restarted.reconcile(
            desiredSkills: fifty, indexModes: cli, homeDirectory: fixture.home
        ).indexedCountByHost[.codex], 50)
        XCTAssertEqual(try fixture.text(entryURL), initialEntry)
        XCTAssertEqual(try inspect(.cliTop5, in: fixture).cliStatus, .available)
        XCTAssertEqual(try reconcile(fifty, modes: cli, in: fixture).writeOperationsCount, 0)

        let pendingRollback = try inspect(.catalog, in: fixture)
        XCTAssertEqual(pendingRollback.actualMode, .cliTop5)
        XCTAssertEqual(pendingRollback.state, .unavailable(.modeMismatch))
        XCTAssertEqual(pendingRollback.cliStatus, .available)
        XCTAssertTrue(try reconcile(fifty, in: fixture).conflicts.isEmpty)
        let restoredEntry = try fixture.text(entryURL)
        XCTAssertEqual(restoredEntry.components(separatedBy: "\n---\n").first,
                       initialEntry.components(separatedBy: "\n---\n").first)
        XCTAssertTrue(restoredEntry.contains("catalog.tsv"))
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: directory.path)), ["SKILL.md", ".reefward-managed.json", "catalog.tsv"])
        XCTAssertEqual(try fixture.text(directory.appendingPathComponent("catalog.tsv")).split(separator: "\n").count, 51)
        XCTAssertEqual(try reconcile(fifty, in: fixture).writeOperationsCount, 0)
        XCTAssertEqual(try fixture.snapshot(index(.pi, in: fixture)), otherIndex)
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), before)
        XCTAssertEqual(try fixture.text(fixture.home.appendingPathComponent(".agents/skills/marker")), "共享")
    }

    func testS3GeneratedEntryRunsPackagedSearchOnOwnedHostRowsOnly() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let matches = [
            ("z-exact", "probe", ""), ("a-name", "probe alpha", ""), ("z-name", "probe zeta", ""),
            ("a-description", "one", "about probe"), ("b-description", "two", "about probe"),
            ("c-description", "three", "about probe"), ("d-description", "four", "about probe"),
        ]
        var desired = try installNumbered(0..<93, in: fixture)
        for (slug, name, description) in matches {
            try fixture.write("---\nname: \(name)\ndescription: about \(description.isEmpty ? "skills" : description)\n---\n正文\n",
                              at: fixture.upstream("\(slug)/SKILL.md"))
            desired.append(fixture.desired(slug, levels: [.codex: .indexed]))
        }
        let excluded: [(String, [AgentHost: ExposureLevel])] = [
            ("manual-only", [.codex: .manualOnly]), ("disabled-only", [.codex: .disabled]),
            ("automatic-only", [.codex: .direct]), ("other-host-only", [.pi: .indexed]),
        ]
        for (slug, levels) in excluded {
            try fixture.writeSkill(slug, description: "排除验证", body: "正文")
            desired.append(fixture.desired(slug, levels: levels))
        }
        XCTAssertTrue(try reconcile(desired, modes: cli, in: fixture).conflicts.isEmpty)
        let directory = index(.codex, in: fixture)
        let rows = try JSONDecoder().decode([SkillIndexRow].self, from: Data(contentsOf: directory.appendingPathComponent("index.json")))
        XCTAssertEqual(Set(rows.map(\.skill_md_path)), Set(desired.filter { $0.levelsByHost[.codex] == .indexed }.map {
            fixture.target(.codex, "\($0.directorySlug)/SKILL.md").path
        }))
        XCTAssertEqual(rows.count, 100)
        let entry = try fixture.text(directory.appendingPathComponent("SKILL.md"))
        let body = entry.components(separatedBy: "\n---\n")[1]
        let paths = ["a-description", "b-description", "c-description", "d-description", "z-exact"].map {
            fixture.target(.codex, "\($0)/SKILL.md").path
        }
        let maxOutput = paths.joined(separator: "\n") + "\n"
        let health = try inspect(.cliTop5, in: fixture)
        XCTAssertEqual(health.indexedCount, 100)
        XCTAssertEqual(health.l2EstimatedTokens, Int(ceil(Double(body.count + maxOutput.count) / 4)))
        let before = try fixture.snapshot(fixture.home)
        let result = try search("PROBE", at: directory)
        let expected = ["z-exact", "a-name", "z-name", "a-description", "b-description"].map {
            fixture.target(.codex, "\($0)/SKILL.md").path
        }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, expected.joined(separator: "\n") + "\n")
        XCTAssertEqual(result.stderr, "")
        for path in expected {
            XCTAssertTrue(try fixture.text(URL(fileURLWithPath: path)).contains("正文"))
        }
        for keyword in ["manual-only", "disabled-only", "automatic-only", "other-host-only"] {
            let empty = try search(keyword, at: directory)
            XCTAssertEqual(empty.status, 0, keyword)
            XCTAssertEqual(empty.stdout, "", keyword)
            XCTAssertEqual(empty.stderr, "", keyword)
        }
        XCTAssertEqual(try fixture.snapshot(fixture.home), before)
        let evidence = XCTAttachment(string: result.stdout)
        evidence.name = "#81 S3 真实元技能入口 stdout"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testReconcileExcludesUnrepresentablePathWithoutLosingOtherRows() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let slug = "line\nbreak"
        try fixture.writeSkill(slug, description: "无效路径", body: "正文")
        let invalid = fixture.desired(slug, levels: [.codex: .indexed])
        let guide = fixture.desired("guide", levels: [.codex: .indexed])
        let guidePath = fixture.target(.codex, "guide/SKILL.md")
        let conflict = HostProjectionConflict(
            skillIdentity: invalid.identity, host: .codex, targetPath: fixture.target(.codex, slug).path,
            reason: .invalidIndexPath
        )
        let directory = index(.codex, in: fixture)
        let upstream = try fixture.snapshot(fixture.checkout)

        let catalog = try reconcile([invalid, guide], in: fixture)
        XCTAssertEqual(catalog.conflicts, [conflict])
        XCTAssertEqual(catalog.indexedCountByHost[.codex], 1)
        let rows = try fixture.text(directory.appendingPathComponent("catalog.tsv")).split(separator: "\n")
        XCTAssertEqual(rows.dropFirst().map(String.init), ["guide\t检索指南\t" + guidePath.path])

        let generated = try reconcile([invalid, guide], modes: cli, in: fixture)
        XCTAssertEqual(generated.conflicts, [conflict])
        XCTAssertEqual(generated.indexedCountByHost[.codex], 1)
        let result = try search("guide", at: directory)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, guidePath.path + "\n")
        XCTAssertEqual(result.stderr, "")
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), upstream)
    }

    func testS4ReadOnlyFaultsAndRepairOrExplicitRollback() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let copy = try copyApp(in: fixture)
        let disk = FileSystemProjectionReconciler(bundle: copy.bundle)
        let desired = [fixture.desired("guide", levels: [.codex: .indexed])]
        let directory = index(.codex, in: fixture)
        _ = try disk.reconcile(desiredSkills: desired, indexModes: cli, homeDirectory: fixture.home)
        let helperBytes = try Data(contentsOf: copy.helper)
        let ready = try disk.inspectIndex(for: .codex, requested: .cliTop5, expectsIndex: true, homeDirectory: fixture.home)

        let issues: [SkillIndexIssue] = [.searchLinkMissing, .searchLinkMismatch, .helperNotExecutable, .invalidData(.cliTop5)]
        for issue in issues {
            switch issue {
            case .searchLinkMissing:
                try fm.removeItem(at: directory.appendingPathComponent("search"))
            case .searchLinkMismatch:
                let link = directory.appendingPathComponent("search")
                try fm.removeItem(at: link)
                try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/bin/true")
            case .helperNotExecutable:
                try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copy.helper.path)
            default:
                try Data("[".utf8).write(to: directory.appendingPathComponent("index.json"))
                let broken = try search("guide", at: directory)
                XCTAssertEqual(broken.status, 1)
                XCTAssertEqual(broken.stdout, "")
                XCTAssertTrue(broken.stderr.contains("index.json"))
            }
            let before = try fixture.snapshot(fixture.home)
            let health = try disk.inspectIndex(for: .codex, requested: .cliTop5, expectsIndex: true, homeDirectory: fixture.home)
            XCTAssertEqual(health.actualMode, .cliTop5)
            XCTAssertEqual(health.state, .unavailable(issue))
            XCTAssertEqual(health.cliStatus, .unavailable)
            XCTAssertEqual(health.indexedCount, issue == .invalidData(.cliTop5) ? nil : 1)
            XCTAssertNotNil(ready.l1EstimatedTokens)
            XCTAssertNotNil(ready.l2EstimatedTokens)
            XCTAssertEqual(health.l1EstimatedTokens, ready.l1EstimatedTokens)
            let unknownL2 = issue == .invalidData(.cliTop5) || issue == .searchLinkMissing
            XCTAssertEqual(health.l2EstimatedTokens, unknownL2 ? nil : ready.l2EstimatedTokens)
            XCTAssertFalse(issue.recoverySuggestion.isEmpty)
            XCTAssertEqual(try fixture.snapshot(fixture.home), before)
            XCTAssertEqual(try Data(contentsOf: copy.helper), helperBytes)
            let entries = try disk.inspectEntries(for: .codex, desired: desired, requested: .cliTop5, homeDirectory: fixture.home)
            XCTAssertEqual(entries.indexCoverage, issue == .invalidData(.cliTop5) ? .unknown(issue) : .verified)
            let path = fixture.target(.codex, "guide/SKILL.md").path
            XCTAssertEqual(entries.entries.contains { $0.kind == .indexRow(path) }, issue != .invalidData(.cliTop5))
            XCTAssertEqual(try fixture.snapshot(fixture.home), before)

            if issue == .helperNotExecutable {
                XCTAssertFalse(fm.isExecutableFile(atPath: copy.helper.path))
                let failedRepair = try disk.reconcile(desiredSkills: desired, indexModes: cli, homeDirectory: fixture.home)
                XCTAssertEqual(failedRepair.conflicts.map(\.reason), [.indexUnavailable(.helperNotExecutable)])
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy.helper.path)
            }
            XCTAssertTrue(try disk.reconcile(desiredSkills: desired, indexModes: cli, homeDirectory: fixture.home).conflicts.isEmpty)
            XCTAssertEqual(
                try disk.inspectIndex(for: .codex, requested: .cliTop5, expectsIndex: true, homeDirectory: fixture.home), ready
            )
            XCTAssertEqual(try search("guide", at: directory).stdout, fixture.target(.codex, "guide/SKILL.md").path + "\n")
        }
        try fm.removeItem(at: directory.appendingPathComponent("search"))
        XCTAssertTrue(try disk.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home).conflicts.isEmpty)
        XCTAssertEqual(
            try disk.inspectIndex(for: .codex, requested: .catalog, expectsIndex: true, homeDirectory: fixture.home).state, .ready
        )
        XCTAssertTrue(try fixture.text(directory.appendingPathComponent("catalog.tsv")).contains("guide\t检索指南\t"))
    }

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
        let check = { (issue: SkillIndexIssue?) in
            let before = try fixture.snapshot(fixture.dir)
            let inspection = try self.reconciler.inspectEntries(for: .codex, desired: desired, requested: .catalog,
                                                                homeDirectory: fixture.home)
            XCTAssertEqual(inspection.indexCoverage, issue.map { .unknown($0) } ?? .verified)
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
        }

        try fixture.write("无效标记", at: marker)
        try check(.unmanagedTarget)
        let foreign = originalMarker.replacingOccurrences(of: "\"codex\"", with: "\"pi\"")
        XCTAssertNotEqual(foreign, originalMarker)
        try fixture.write(foreign, at: marker)
        try check(.foreignTarget)
        try fixture.write(originalMarker, at: marker)
        try fixture.write(originalData + "不完整的行\n", at: data)
        try check(.invalidData(.catalog))
        try fm.removeItem(at: data)
        try fm.createDirectory(at: data, withIntermediateDirectories: false)
        try check(.invalidData(.catalog))
        let moved = fixture.dir.appendingPathComponent("moved-index")
        try fm.moveItem(at: index, to: moved)
        try check(.missingDirectory)

        try fm.moveItem(at: moved, to: index)
        try fm.removeItem(at: data)
        try fixture.write(originalData, at: data)
        try check(nil)
    }

    func testS5MissingHelperAndForeignRollbackTargetReportActualFailure() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let copy = try copyApp(in: fixture)
        let disk = FileSystemProjectionReconciler(bundle: copy.bundle)
        let desired = [fixture.desired("guide", levels: [.codex: .indexed, .pi: .indexed])]
        let directory = index(.codex, in: fixture)
        _ = try disk.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home)
        let parked = fixture.dir.appendingPathComponent("parked-helper")
        try fm.moveItem(at: copy.helper, to: parked)
        for _ in 0..<2 {
            let report = try disk.reconcile(desiredSkills: desired, indexModes: cli, homeDirectory: fixture.home)
            XCTAssertEqual(report.conflicts.map(\.reason), [.indexUnavailable(.helperMissing)])
            XCTAssertEqual(try disk.inspectIndex(for: .codex, requested: .cliTop5, expectsIndex: true, homeDirectory: fixture.home).state,
                           .unavailable(.helperMissing))
        }
        try fm.moveItem(at: parked, to: copy.helper)
        XCTAssertTrue(try disk.reconcile(desiredSkills: desired, indexModes: cli, homeDirectory: fixture.home).conflicts.isEmpty)
        XCTAssertEqual(try search("guide", at: directory).stdout, fixture.target(.codex, "guide/SKILL.md").path + "\n")

        try fm.removeItem(at: directory)
        try fm.copyItem(at: index(.pi, in: fixture), to: directory)
        let foreign = try fixture.snapshot(directory)
        let rollback = try disk.reconcile(desiredSkills: desired, indexModes: [:], homeDirectory: fixture.home)
        XCTAssertEqual(rollback.conflicts.map(\.reason), [.foreignManagedIdentity])
        XCTAssertEqual(rollback.writeOperationsCount, 0)
        let health = try disk.inspectIndex(for: .codex, requested: .catalog, expectsIndex: true, homeDirectory: fixture.home)
        XCTAssertEqual(health.requestedMode, .catalog)
        XCTAssertNil(health.actualMode)
        XCTAssertNil(health.indexedCount)
        XCTAssertEqual(health.state, .unavailable(.foreignTarget))
        XCTAssertEqual(try fixture.snapshot(directory), foreign)
    }

    func testS6PreservesOnlyOwnedRowsWithCurrentIndexedClaimsWhenSourceChanges() throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        try fixture.writeSkill("second", description: "第二项", body: "正文")
        let desired = ["guide", "second"].map { fixture.desired($0, levels: [.codex: .indexed]) }
        XCTAssertTrue(try reconcile(desired, in: fixture).conflicts.isEmpty)
        let projection = fixture.target(.codex, "guide")
        let original = try fixture.snapshot(projection)
        try fixture.writeSkill("guide", description: "异源描述", body: "异源正文")

        func blocked(_ skill: DesiredManagedSkill, level: ExposureLevel) -> DesiredManagedSkill {
            DesiredManagedSkill(
                identity: skill.identity, upstreamCheckoutCanonicalPath: skill.upstreamCheckoutCanonicalPath,
                upstreamSkillCanonicalPath: skill.upstreamSkillCanonicalPath, directorySlug: skill.directorySlug,
                levelsByHost: [.codex: level], actualSourceKey: nil, confirmedSharedLinks: skill.confirmedSharedLinks
            )
        }

        let second = desired[1]
        let report = try reconcile([blocked(desired[0], level: .indexed), second], modes: cli, in: fixture)
        XCTAssertEqual(report.conflicts.map(\.reason), [.upstreamSourceMismatch])
        let directory = index(.codex, in: fixture)
        XCTAssertEqual(try search("检索指南", at: directory).stdout, projection.appendingPathComponent("SKILL.md").path + "\n")
        XCTAssertEqual(try search("异源描述", at: directory).stdout, "")
        XCTAssertEqual(try fixture.snapshot(projection), original)

        let nonOwned = fixture.target(.codex, "second")
        try fm.removeItem(at: nonOwned.appendingPathComponent(".reefward-managed.json"))
        let nonOwnedBefore = try fixture.snapshot(nonOwned)
        let indexBefore = try fixture.snapshot(directory)
        let removed = try reconcile([blocked(desired[0], level: .manualOnly), blocked(second, level: .indexed)], modes: cli, in: fixture)
        XCTAssertEqual(removed.conflicts.map(\.reason), [
            .upstreamSourceMismatch, .upstreamSourceMismatch, .indexUnavailable(.invalidData(.cliTop5))
        ])
        XCTAssertEqual(removed.indexedCountByHost[.codex], 0)
        XCTAssertEqual(try fixture.snapshot(directory), indexBefore)
        XCTAssertEqual(try fixture.snapshot(projection), original)
        XCTAssertEqual(try fixture.snapshot(nonOwned), nonOwnedBefore)
    }

    @MainActor
    func testS6LastItemRemovalAndSafeFastForwardRecompileInSelectedMode() async throws {
        let fixture = try ManagedProjectionTests.fixture(for: self)
        let desired = fixture.desired("guide", levels: [.codex: .indexed, .antigravity: .indexed])
        let excluded = [".agents/skills"].map { root in fixture.home.appendingPathComponent(root) }
        for root in excluded { try fixture.write("其他宿主内容", at: root.appendingPathComponent("marker")) }
        let protected = try excluded.map { try fixture.snapshot($0) }
        let directory = index(.codex, in: fixture)
        _ = try reconcile([desired], modes: cli, in: fixture)

        let manual = fixture.desired("guide", levels: [.codex: .manualOnly, .antigravity: .manualOnly])
        XCTAssertEqual(try reconcile([manual], modes: cli, in: fixture).indexedCountByHost[.codex], 0)
        XCTAssertFalse(fm.fileExists(atPath: directory.path))
        let empty = try inspect(.cliTop5, expectsIndex: false, in: fixture)
        XCTAssertEqual(empty.state, .notGenerated)
        XCTAssertNil(empty.actualMode)
        XCTAssertEqual(empty.indexedCount, 0)
        XCTAssertEqual(empty.l1EstimatedTokens, 0)
        XCTAssertEqual(empty.l2EstimatedTokens, 0)
        let emptyAntigravity = try reconciler.inspectIndex(
            for: .antigravity, requested: .cliTop5, expectsIndex: false, homeDirectory: fixture.home
        )
        XCTAssertEqual(emptyAntigravity.state, .notGenerated)
        _ = try reconcile([desired], modes: cli, in: fixture)
        XCTAssertEqual(try search("检索指南", at: directory).stdout, fixture.target(.codex, "guide/SKILL.md").path + "\n")

        try git(["add", "guide"], at: fixture.checkout)
        try git(["commit", "-m", "Initial"], at: fixture.checkout)
        let peer = fixture.dir.appendingPathComponent("peer")
        try git(["clone", fixture.checkout.path, peer.path], at: fixture.dir)
        try fixture.write("---\nname: guide\ndescription: updated-keyword\n---\n更新后正文\n", at: peer.appendingPathComponent("guide/SKILL.md"))
        try git(["commit", "-am", "Update guide"], at: peer)
        let target = try git(["rev-parse", "HEAD"], at: peer)
        try git(["fetch", peer.path, "HEAD"], at: fixture.checkout)
        try await GitClient().fastForward(to: target, at: fixture.checkout.path)
        let sourceBefore = try fixture.snapshot(fixture.checkout)
        XCTAssertTrue(try reconcile([desired], modes: cli, in: fixture).conflicts.isEmpty)
        let updated = try search("updated-keyword", at: directory)
        XCTAssertEqual(updated.status, 0)
        XCTAssertEqual(updated.stdout, fixture.target(.codex, "guide/SKILL.md").path + "\n")
        XCTAssertTrue(try fixture.text(fixture.target(.codex, "guide/SKILL.md")).contains("更新后正文"))
        XCTAssertEqual(try fixture.snapshot(fixture.checkout), sourceBefore)
        XCTAssertEqual(try excluded.map { try fixture.snapshot($0) }, protected)
    }

    private func index(_ host: AgentHost, in fixture: Fixture) -> URL {
        fixture.target(host, "reefward-skill-index")
    }

    private func installNumbered(_ numbers: Range<Int>, in fixture: Fixture) throws -> [DesiredManagedSkill] {
        try numbers.map {
            let slug = "item-\($0)"
            try fixture.writeSkill(slug, description: "不相关的\($0)", body: "正文")
            return fixture.desired(slug, levels: [.codex: .indexed])
        }
    }

    private func reconcile(_ desired: [DesiredManagedSkill], modes: [AgentHost: SkillIndexMode] = [:], in fixture: Fixture) throws -> ReconciliationReport {
        try reconciler.reconcile(desiredSkills: desired, indexModes: modes, homeDirectory: fixture.home)
    }

    private func inspect(_ mode: SkillIndexMode, expectsIndex: Bool = true, in fixture: Fixture) throws -> SkillIndexHealth {
        try reconciler.inspectIndex(for: .codex, requested: mode, expectsIndex: expectsIndex, homeDirectory: fixture.home)
    }

    private func copyApp(in fixture: Fixture) throws -> (bundle: Bundle, helper: URL) {
        let copy = fixture.dir.appendingPathComponent("Reefward.app")
        try fm.copyItem(at: Bundle.main.bundleURL, to: copy)
        let bundle = try XCTUnwrap(Bundle(url: copy))
        let helper = try XCTUnwrap(bundle.url(forAuxiliaryExecutable: "reefward-skill-search"))
        return (bundle, helper)
    }

    private func search(_ keyword: String, at directory: URL) throws -> (status: Int32, stdout: String, stderr: String) {
        let entry = try String(contentsOf: directory.appendingPathComponent("SKILL.md"), encoding: .utf8)
        XCTAssertTrue(entry.contains("`./search '关键词'`"))
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.currentDirectoryURL = directory
        process.executableURL = directory.appendingPathComponent("search")
        process.arguments = [keyword]
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self))
    }

    @discardableResult
    private func git(_ arguments: [String], at directory: URL) throws -> String {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid"] + arguments
        process.currentDirectoryURL = directory
        process.standardOutput = stdout
        try process.run()
        let result = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(arguments)")
        return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
