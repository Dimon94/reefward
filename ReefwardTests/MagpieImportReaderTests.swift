import Foundation
import XCTest
@testable import Reefward

@MainActor
final class MagpieImportReaderTests: XCTestCase {
    private typealias Fixture = MagpiePreviewFixtures.Disk

    func testOriginalsRetainRecordAndPhysicalEntryIdentity() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("sources/one/reed")
        try fixture.skill("sources/two/reed")
        try fixture.link("old/library/skills/reed-one", "sources/one/reed")
        try fixture.link("old/library/skills/reed-two", "sources/two/reed")
        try fixture.skill("old/library/skills/stock")
        try fixture.link("old/library/skills/gone", "sources/one/gone")
        try fixture.link("old/library/skills/pending", "sources/one/pending")
        try fixture.write("old/library/skills/partial/README.md", "Synthetic partial copy")
        try fixture.link("old/library/skills/other", "sources/one/other")
        try fixture.link("home/.agents/skills/reed-one", "old/library/skills/reed-one")
        try fixture.link("home/.codex/skills/reed-one", "old/library/skills/reed-one")
        try fixture.manifest([
            "skills": [
                ["name": "reed-one", "called": "reed", "agents": ["codex"],
                 "source": ["kind": "folder", "dir": fixture.path("sources/one/reed")]],
                ["name": "reed-two", "called": "reed",
                 "source": ["kind": "folder", "dir": fixture.path("sources/two/reed")]],
                ["name": "stock"], ["name": "gone"], ["name": "pending", "missing": ["SKILL.md"]],
                ["name": "partial"],
                ["name": "other", "source": ["kind": "folder", "dir": fixture.path("outside/other")]]
            ],
            "sharedSkills": true
        ])
        let before = try fixture.inventory()
        let facts = try await fixture.read(projects: ["sources"])
        let first = facts.records[0], second = facts.records[1]
        XCTAssertEqual(facts.records.map(\.name), ["reed", "reed", "stock", "gone", "pending", "partial", "other"])
        XCTAssertNotEqual(first.id, second.id)
        let one = try XCTUnwrap(first.originalEvidence.candidates.first)
        let two = try XCTUnwrap(second.originalEvidence.candidates.first)
        XCTAssertNotEqual(one.anchor, two.anchor)
        XCTAssertEqual(one.sourceMatches, .known(true))
        XCTAssertEqual(one.relativePathMatches, .known(true))
        XCTAssertEqual(one.bodyMatches, .known(true))
        guard case .known(.libraryLink(let target)) = one.reference else {
            return XCTFail("需要当前库链接")
        }
        XCTAssertEqual(target.path, fixture.path("sources/one/reed"))
        XCTAssertEqual(facts.records[2].originalEvidence.legacyCopy, .known(true))
        XCTAssertEqual(facts.records[3].originalEvidence.legacyCopy, .known(false))
        XCTAssertEqual(SkillDirectory.original(for: facts.records[3].originalEvidence), .missing)
        XCTAssertTrue(facts.records[3].originalEvidence.gaps.isEmpty)
        XCTAssertTrue(facts.records[3].originalEvidence.candidates.isEmpty)
        XCTAssertEqual(facts.records[3].originalEvidence.absence?.kind, .missing)
        XCTAssertEqual(facts.records[3].originalEvidence.absence?.locations.map(\.path),
                       [fixture.path("old/library/skills/gone"), fixture.path("sources/one/gone")])
        guard case .unknown(let pending) = SkillDirectory.original(for: facts.records[4].originalEvidence),
              case .unknown(let partial) = SkillDirectory.original(for: facts.records[5].originalEvidence),
              case .unknown(let other) = SkillDirectory.original(for: facts.records[6].originalEvidence) else {
            return XCTFail("存在缺文件提示、部分文件或未核实来源时仍待核实")
        }
        XCTAssertEqual(pending.kind, .incomplete)
        XCTAssertEqual(partial.kind, .missing)
        XCTAssertEqual(other.kind, .insufficientEvidence)
        XCTAssertEqual(facts.entries.filter { $0.recordIDs.contains(first.id) }.count, 2)
        XCTAssertEqual(before, try fixture.inventory())
    }

    func testBoundaryPreservesLinkTextButNeverReadsExternalTarget() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let seen = ReadLog()
        try fixture.skill("outside/reed")
        try fixture.link("sources/alias", "outside")
        try fixture.link("old/library/skills/reed", "sources/alias/reed")
        try fixture.link("home/.agents/skills/reed", "old/library/skills/reed")
        try fixture.skill("old/library/skills/stock")
        try fixture.skill("home/.codex/skills/stock")
        try fixture.write("home/.codex/skills/stock/.magpie-library", "copied from /another/library/skills/stock\n")
        try fixture.manifest([
            "skills": [
                ["name": "reed", "agents": ["codex"],
                 "source": ["kind": "folder", "dir": fixture.path("outside/reed")],
                 "home": ["dir": fixture.path("outside/historical")]],
                ["name": "stock", "agents": ["codex"]]
            ],
            "projects": [["dir": fixture.path("outside"), "skills": ["reed": ["codex"]],
                          "placed": [".agents/skills/reed"]]],
            "copySkills": true
        ])
        let facts = try await fixture.read(projects: ["sources"], observe: seen.add)
        XCTAssertEqual(facts.records.count, 2)
        let reed = facts.records[0]
        XCTAssertTrue(reed.historicalLocations.contains { $0.path == fixture.path("outside/historical") })
        XCTAssertTrue(reed.originalEvidence.candidates.isEmpty)
        XCTAssertTrue(reed.originalEvidence.gaps.contains { $0.kind == .outsideScope })
        let link = try XCTUnwrap(facts.entries.first { $0.recordIDs.contains(reed.id) })
        XCTAssertEqual(link.linkDestination, fixture.path("old/library/skills/reed"))
        guard case .unknown(let reason) = link.target else { return XCTFail("目标应为 Unknown") }
        XCTAssertEqual(reason.kind, .outsideScope)
        let copy = try XCTUnwrap(facts.entries.first { $0.location.kind == .copy })
        XCTAssertEqual(copy.hostsByRecord[facts.records[1].id]?[.codex]?.control, .unknown)
        XCTAssertTrue(copy.hostsByRecord[facts.records[1].id]?[.codex]?.evidence.contains { $0.kind == .conflict } == true)
        XCTAssertTrue(seen.paths.contains(fixture.path("sources/alias")))
        XCTAssertFalse(seen.paths.contains { $0.hasPrefix(fixture.path("outside")) })

        let expanded = try await fixture.read(projects: ["sources", "outside"])
        XCTAssertEqual(expanded.records[0].originalEvidence.candidates.first?.bodyMatches, .known(true))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.path("outside/reed/SKILL.md"))
        let denied = try await fixture.read(projects: ["sources", "outside"])
        XCTAssertTrue(denied.records[0].originalEvidence.gaps.contains { $0.kind == .unreadable })
        XCTAssertEqual(denied.records[1].originalEvidence.legacyCopy, .known(true))
    }

    func testPersonalAndProjectReadersKeepSeparateAssignmentAndRoutingEvidence() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let seen = ReadLog()
        for name in ["reed", "local-off", "route", "copy"] { try fixture.skill("old/library/skills/\(name)") }
        try fixture.skill("project/original", flags: "disable-model-invocation:  true   # Synthetic note\nuser-invocable:  true\n")
        try fixture.link("old/library/skills/locked", "project/original")
        try fixture.link("home/.agents/skills/reed", "old/library/skills/reed")
        try fixture.link("project/.agents/skills/local-off", "old/library/skills/local-off")
        try fixture.link("project/.agents/skills/reed", "old/library/skills/reed")
        try fixture.link("home/.claude/skills/old-router", "old/skill-router/123456789abc")
        try fixture.link("old/skill-router/123456789abc/.skills/route", "old/library/skills/route")
        try fixture.skill("old/skill-router/123456789abc")
        try fixture.skill("old/library/skills/second-member")
        try fixture.link("old/skill-router/123456789abc/.skills/second-member", "old/library/skills/second-member")
        try fixture.link("home/.claude/skills/route", "old/skill-router/123456789abc-slash/route")
        try fixture.skill("old/skill-router/123456789abc-slash/route", flags: "disable-model-invocation: true\n")
        try fixture.write("home/.claude/commands/route.md", "Synthetic command")
        try fixture.skill("home/.codex/skills/copy")
        try fixture.write("home/.codex/skills/copy/.magpie-library",
                          "copied from \(fixture.path("old/library/skills/copy")) by magpie, and copied again when it changes\n")
        try fixture.manifest([
            "skills": [["name": "reed", "agents": ["codex"]],
                       ["name": "local-off", "agents": ["codex"], "offHere": true],
                       ["name": "route", "agents": ["claude"], "router": "direct"],
                       ["name": "copy", "agents": ["codex"]],
                       ["name": "locked", "agents": ["claude"],
                        "source": ["kind": "folder", "dir": fixture.path("project/original")]],
                       ["name": "second-member", "agents": ["claude"]]],
            "sharedSkills": true, "skillRouter": true, "skillRouterName": "new-router",
            "skillHow": ["codex": "copy"],
            "applied": ["claude": ["router": true, "routerCommands": [
                ["name": "route", "path": fixture.path("home/.claude/commands/route.md"), "hash": "old"]
            ]]],
            "projects": [["dir": fixture.path("project"), "skills": ["local-off": ["codex"], "reed": ["codex"]],
                          "placed": [".agents/skills/local-off"]]]
        ])
        let facts = try await fixture.read(projects: ["project"], observe: seen.add)
        let personal = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("home/.agents/skills/reed") })
        XCTAssertEqual(personal.hostsByRecord[facts.records[0].id]?[.codex]?.authority, .known(.magpie))
        XCTAssertEqual(personal.hostsByRecord[facts.records[0].id]?[.codex]?.enabled, .known(true))
        XCTAssertEqual(personal.hostsByRecord[facts.records[0].id]?[.codex]?.control, .agentList)
        for host in [AgentHost.pi, .antigravity] {
            XCTAssertEqual(personal.hostsByRecord[facts.records[0].id]?[host]?.listed, .known(false))
            XCTAssertEqual(personal.hostsByRecord[facts.records[0].id]?[host]?.control, .readerOnly)
            guard case .unknown = personal.hostsByRecord[facts.records[0].id]?[host]?.authority else { return XCTFail("共读者归属未知") }
        }
        guard case .coupled = personal.sharedConstraint else { return XCTFail("共享入口应保持联动") }
        let project = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("project/.agents/skills/local-off") })
        XCTAssertEqual(project.hostsByRecord[facts.records[1].id]?[.codex]?.enabled, .known(true))
        XCTAssertEqual(project.hostsByRecord[facts.records[1].id]?[.codex]?.control, .projectList)
        XCTAssertEqual(project.hostsByRecord[facts.records[1].id]?[.antigravity]?.control, .readerOnly)
        XCTAssertEqual(project.hostsByRecord[facts.records[1].id]?[.pi]?.reach, .versionCandidate("Pi 1.9.1"))
        XCTAssertEqual(project.hostsByRecord[facts.records[1].id]?[.pi]?.control, .unknown)
        let unplaced = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("project/.agents/skills/reed") })
        XCTAssertEqual(unplaced.hostsByRecord[facts.records[0].id]?[.codex]?.control, .unknown)
        let copy = try XCTUnwrap(facts.entries.first { $0.location.kind == .copy })
        XCTAssertEqual(copy.hostsByRecord[facts.records[3].id]?[.codex]?.authority, .known(.magpie))
        try fixture.write("home/.codex/skills/copy/user-edit.txt", "User edit")
        let edited = try await fixture.read(projects: ["project"])
        let protected = try XCTUnwrap(edited.entries.first { $0.location.kind == .copy })
        XCTAssertEqual(protected.hostsByRecord[facts.records[3].id]?[.codex]?.control, .unknown)
        XCTAssertTrue(protected.hostsByRecord[facts.records[3].id]?[.codex]?.evidence.contains { $0.kind == .conflict } == true)
        let route = facts.records[2]
        XCTAssertEqual(Set(facts.entries.filter { $0.recordIDs.contains(route.id) }.map { $0.location.kind }),
                       [.routerMember, .namedEntry])
        let member = try XCTUnwrap(facts.entries.first { $0.location.kind == .routerMember && $0.recordIDs.contains(route.id) })
        guard case .coupled(let constraint) = member.sharedConstraint else {
            return XCTFail("单宿主聚合路由仍有成员联动")
        }
        XCTAssertTrue(constraint.locations.contains { $0.path.hasSuffix("/.skills/second-member") })
        let commandPath = fixture.path("home/.claude/commands/route.md")
        XCTAssertTrue(route.rules.contains { $0.origin == .history && $0.evidence.locations.map(\.path) == [commandPath] })
        XCTAssertTrue(facts.gaps.contains { $0.kind == .outsideScope && $0.locations.map(\.path) == [commandPath] })
        XCTAssertFalse(seen.paths.contains { $0.hasPrefix(fixture.path("home/.claude/commands")) })
        XCTAssertTrue(route.rules.contains { $0.effect == .direct })
        XCTAssertTrue(route.rules.contains { $0.effect == .routed })
        XCTAssertFalse(route.rules.contains { $0.effect == .explicitManualOnly })
        XCTAssertTrue(facts.records[4].rules.contains { $0.effect == .explicitManualOnly })
    }

    func testGitLinkAndMappingReportEachMatchIndependently() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for checkout in ["one", "team/two", "vendor/ignored"] {
            try fixture.write("sources/\(checkout)/.git/config", "[remote \"origin\"]\n\turl = git@github.com:fixtures/reef.git\n")
            try fixture.skill("sources/\(checkout)/skills/reed")
        }
        try fixture.skill("old/library/skills/mapped")
        try fixture.link("old/library/skills/linked", "sources/one/skills/reed")
        try fixture.manifest(["skills": [
            ["name": "linked", "source": ["kind": "github", "repo": "fixtures/reef", "path": "skills/reed", "ref": "stable"]],
            ["name": "mapped"]
        ]])
        let mapping = SourceMappingRecord(skillSourceKey: "github.com/fixtures/reef", repositoryRelativePath: "skills/reed")
        let mappings = [fixture.path("old/library/skills/mapped"): mapping]
        let discovered = Discovery.scanProjectRoot(fixture.path("sources")).projectCheckouts
        let facts = try await fixture.read(projects: ["sources"], mappings: mappings, discoveredCheckouts: discovered)
        let partial = try await fixture.read(projects: ["sources"], mappings: mappings, discoveredCheckouts: nil)
        guard case .unknown(let gap) = SkillDirectory.original(for: partial.records[1].originalEvidence) else {
            return XCTFail("扫描缺口不能支持唯一原件")
        }
        XCTAssertEqual(gap.kind, .incomplete)
        let linked = try XCTUnwrap(facts.records[0].originalEvidence.candidates.first)
        guard case .git(let key, let checkout, let relative) = linked.anchor else {
            return XCTFail("需要 Git 检出锚点")
        }
        XCTAssertEqual(key.registryValue, "github.com/fixtures/reef")
        XCTAssertEqual(checkout.path, fixture.path("sources/one"))
        XCTAssertEqual(relative, "skills/reed")
        XCTAssertEqual(facts.records[0].sourceHint?.revision, "stable")
        XCTAssertEqual(linked.sourceMatches, .known(true))
        XCTAssertEqual(linked.relativePathMatches, .known(true))
        XCTAssertEqual(linked.bodyMatches, .known(true))
        let candidates = facts.records[1].originalEvidence.candidates
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(candidates.map(\.bodyMatches), [.known(true), .known(true)])
        guard case .conflict = SkillDirectory.original(for: facts.records[1].originalEvidence) else {
            return XCTFail("多个相同检出不可判唯一")
        }
        for candidate in candidates {
            guard case .known(.sourceMapping(let identity)) = candidate.reference else {
                return XCTFail("来源映射与物理候选须同时保留")
            }
            XCTAssertEqual(identity.repositoryRelativePath, relative)
            XCTAssertEqual(candidate.sourceMatches, .known(true))
            XCTAssertEqual(candidate.relativePathMatches, .known(true))
        }
    }

    func testRegisteredOriginalDoesNotAuthorizeSiblingAndKeepsRawLink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let seen = ReadLog()
        try fixture.write("checkout/.git/config", "[remote \"origin\"]\nurl = git@github.com:fixtures/reef.git\n")
        try fixture.skill("checkout/A")
        try fixture.skill("checkout/B")
        try fixture.link("old/library/skills/registered", "checkout/A")
        let raw = "../../../checkout/B"
        try FileManager.default.createSymbolicLink(atPath: fixture.path("old/library/skills/sibling"), withDestinationPath: raw)
        try fixture.manifest(["skills": [
            ["name": "registered", "source": ["kind": "github", "repo": "fixtures/reef", "path": "A"]],
            ["name": "sibling", "source": ["kind": "folder", "dir": fixture.path("checkout/B")]]
        ]])
        let record = ManagedSkillRecord(skillSourceKey: "github.com/fixtures/reef", repositoryRelativePath: "A",
                                        upstreamCheckoutCanonicalPath: fixture.path("checkout"), directorySlug: "registered")
        let facts = try await fixture.read(managed: [record], observe: seen.add)
        guard case .verified(.git) = SkillDirectory.original(for: facts.records[0].originalEvidence) else {
            return XCTFail("登记原件仍可核实 Git 身份")
        }
        XCTAssertFalse(seen.paths.contains { $0.hasPrefix(fixture.path("checkout/B")) })
        guard case .unknown(let reason) = SkillDirectory.original(for: facts.records[1].originalEvidence) else {
            return XCTFail("同检出的未登记原件应保持 Unknown")
        }
        XCTAssertEqual(reason.kind, .outsideScope)
        XCTAssertEqual(reason.locations.map(\.path), [fixture.path("old/library/skills/sibling"), fixture.path("checkout/B")])
        XCTAssertTrue(reason.detail.contains(raw))
    }

    func testOriginalBodyInsideOldLibraryDoesNotProveIndependence() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("old/library/skills/stock")
        try fixture.link("old/library/skills/linked", "sources/checkout/reed")
        try fixture.link("sources/checkout/reed/SKILL.md", "old/library/skills/stock/SKILL.md")
        try fixture.write("sources/checkout/.git/config", "[remote \"origin\"]\nurl = git@github.com:fixtures/reef.git\n")
        try fixture.manifest(["skills": [
            ["name": "linked", "source": ["kind": "folder", "dir": fixture.path("sources/checkout/reed")]],
            ["name": "stock"]
        ]])
        let mapping = SourceMappingRecord(skillSourceKey: "github.com/fixtures/reef", repositoryRelativePath: "reed")
        let facts = try await fixture.read(projects: ["sources"], mappings: [fixture.path("old/library/skills/stock"): mapping],
                                           discoveredCheckouts: Discovery.scanProjectRoot(fixture.path("sources")).projectCheckouts)
        for record in facts.records {
            guard case .unknown(let reason) = SkillDirectory.original(for: record.originalEvidence) else {
                XCTFail("依赖旧库正文的原件仍待核实")
                continue
            }
            XCTAssertTrue(reason.locations.contains { $0.path == fixture.path("old/library/skills/stock/SKILL.md") })
        }
    }

    func testSharedPhysicalEntryDoesNotShareRecordAuthority() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("old/library/skills/owner")
        try fixture.skill("old/library/skills/other")
        try fixture.link("home/.codex/skills/x", "old/library/skills/owner")
        let owner: [String: Any] = ["name": "owner", "called": "x", "agents": ["codex"], "router": "unsupported"]
        let other: [String: Any] = ["name": "other", "called": "x", "agents": [], "router": "unsupported"]
        for records in [[owner, other], [other, owner]] {
            try fixture.manifest(["skills": records + [["name": "rule-only", "agents": ["codex"]]]])
            let facts = try await fixture.read()
            XCTAssertEqual(facts.entries.count, 1)
            XCTAssertEqual(facts.entries.first?.recordIDs.count, 2)
            var preview = MigrationPreview(root: fixture.old, facts: facts, detectedHosts: [],
                                           original: SkillDirectory.original(for:), claims: { _ in nil })
            let ownerID = try XCTUnwrap(facts.records.first { $0.rules.contains { $0.host == .codex } }?.id)
            let otherID = try XCTUnwrap(facts.records.first { $0.id != ownerID && $0.name == "x" }?.id)
            let ruleID = try XCTUnwrap(facts.records.first { $0.name == "rule-only" }?.id)
            preview.apply(.select([ownerID, otherID, ruleID]))
            XCTAssertEqual(preview.adjustmentTargets.map(\.recordIDs), [[ownerID]])
            XCTAssertNil(preview.suggestion(otherID, .codex))
            XCTAssertEqual(preview.rows[otherID]?.hasConflict, true)
            XCTAssertNil(preview.suggestion(ruleID, .codex))
            XCTAssertTrue(preview.rows[ruleID]?.entries.isEmpty == true)
            preview.apply(.filter("", .init(host: .codex)))
            XCTAssertTrue(preview.shownRows(in: try XCTUnwrap(preview.groups.first)).contains { $0.id == ruleID })
        }
    }

    func testManagedProjectionRequiresTheCurrentRecordsOriginal() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for source in ["alpha", "beta"] {
            try fixture.skill("sources/\(source)/x")
            try fixture.link("old/library/skills/\(source)", "sources/\(source)/x")
        }
        let checkout = fixture.path("sources/other")
        let key = "github.com/demo/other"
        try fixture.skill("sources/other/x")
        try fixture.write("sources/other/.git/config", "[remote \"origin\"]\nurl = https://\(key).git\n")
        try fixture.write("home/.codex/skills/x/SKILL.md", "---\nname: x\ndescription: Projection\n---\n\nProjected body\n")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: key, repositoryRelativePath: "x",
                                            upstreamCheckoutCanonicalPath: checkout)
        try fixture.write("home/.codex/skills/x/" + ManagedOwnershipMarker.fileName, JSONEncoder().encode(marker))
        let managed = ManagedSkillRecord(skillSourceKey: key, repositoryRelativePath: "x",
                                         upstreamCheckoutCanonicalPath: checkout, directorySlug: "x")
        let foreign: [[String: Any]] = ["alpha", "beta"].map { source in
            ["name": source, "called": "x", "agents": ["codex"], "router": "unsupported",
             "source": ["kind": "folder", "dir": fixture.path("sources/\(source)/x")]]
        }
        try fixture.manifest(["skills": foreign])
        let facts = try await fixture.read(projects: ["sources"], managed: [managed])
        let entry = try XCTUnwrap(facts.entries.first)
        XCTAssertEqual(facts.entries.count, 1)
        XCTAssertEqual(entry.recordIDs.count, 2)
        var preview = MigrationPreview(root: fixture.old, facts: facts, detectedHosts: [],
                                       original: SkillDirectory.original(for:), claims: { _ in nil })
        preview.apply(.select(entry.recordIDs))
        XCTAssertEqual(preview.adjustmentTargets.map { $0.recordIDs.map(\.rawValue) }, [])
        for row in facts.records {
            let fact = try XCTUnwrap(entry.hostsByRecord[row.id]?[.codex])
            XCTAssertEqual(fact.physicalAuthority, .reefward)
            XCTAssertFalse(fact.hasEnabledDistribution)
            XCTAssertEqual(preview.suggestion(row.id, .codex), .unknown)
            XCTAssertTrue(fact.evidence.contains { $0.kind == .observed && $0.detail.contains("Reefward") })
            guard case .unknown(let reason) = fact.authority,
                  case .unconfirmed = preview.entryImpact(row.id, host: .codex, fact: fact, constraint: entry.sharedConstraint) else {
                return XCTFail("异源记录的当前分发应待核实")
            }
            XCTAssertEqual(reason.kind, .conflict)
        }
        var inline = MigrationPreview(root: fixture.old, facts: facts, detectedHosts: [],
                                      original: SkillDirectory.original(for:), claims: { _ in nil })
        inline.apply(.suggest(facts.records[0].id, .codex, .indexed))
        XCTAssertTrue(inline.selection.isEmpty)

        try fixture.link("old/library/skills/matched", "sources/other/x")
        try fixture.link("old/library/skills/unverified", "sources/other/x")
        try fixture.manifest(["skills": foreign + [
            ["name": "matched", "called": "x", "agents": ["codex"], "router": "unsupported",
             "source": ["kind": "github", "repo": "demo/other", "path": "x"]],
            ["name": "unverified", "called": "x", "agents": ["codex"], "router": "unsupported"]
        ]])
        let mixed = try await fixture.read(projects: ["sources"], managed: [managed])
        let mixedEntry = try XCTUnwrap(mixed.entries.first)
        let matched = mixed.records[2].id
        let unverified = mixed.records[3].id
        let match = try XCTUnwrap(mixedEntry.hostsByRecord[matched]?[.codex])
        let unknown = try XCTUnwrap(mixedEntry.hostsByRecord[unverified]?[.codex])
        XCTAssertEqual(match.authority, .known(.reefward))
        XCTAssertTrue(match.hasEnabledDistribution)
        XCTAssertFalse(unknown.hasEnabledDistribution)
        var mixedPreview = MigrationPreview(root: fixture.old, facts: mixed, detectedHosts: [],
                                            original: SkillDirectory.original(for:), claims: { _ in nil })
        mixedPreview.apply(.select(mixedEntry.recordIDs))
        XCTAssertEqual(mixedPreview.adjustmentTargets.map { $0.recordIDs.map(\.rawValue) }, [[matched.rawValue]])
        XCTAssertEqual(mixedPreview.suggestion(matched, .codex), .ambiguous(.manualOnly))
        XCTAssertEqual(mixedPreview.suggestion(unverified, .codex), .unknown)

        try fixture.skill("sources/other/x", flags: "disable-model-invocation: true\nuser-invocable: true\n")
        try fixture.manifest(["skills": foreign + [
            ["name": "matched", "called": "x", "agents": ["codex"], "router": "unsupported",
             "source": ["kind": "folder", "dir": fixture.path("sources/other/x")]]
        ]])
        let locked = try await fixture.read(projects: ["sources"], managed: [managed])
        let lockedEntry = try XCTUnwrap(locked.entries.first)
        var lockedPreview = MigrationPreview(root: fixture.old, facts: locked, detectedHosts: [],
                                             original: SkillDirectory.original(for:), claims: { _ in nil })
        lockedPreview.apply(.select(lockedEntry.recordIDs))
        XCTAssertTrue(lockedEntry.hostsByRecord[matched]?[.codex]?.hasEnabledDistribution == true)
        XCTAssertEqual(lockedPreview.suggestion(matched, .codex), .manualOnly)
        XCTAssertTrue(lockedPreview.adjustmentTargets.isEmpty)
    }

    func testExternalBodyLinkIsNotAnIndependentLegacyCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let seen = ReadLog()
        try fixture.skill("sources/reverse")
        try fixture.skill("sources/checkout/reed")
        try fixture.write("sources/checkout/.git/config", "[remote \"origin\"]\nurl = git@github.com:fixtures/reef.git\n")
        try fixture.skill("outside/reed")
        try fixture.skill("old/library/skills/stock")
        for slot in ["reverse", "mapped"] {
            try fixture.link("old/library/skills/\(slot)/SKILL.md", "sources/reverse/SKILL.md")
        }
        try fixture.link("old/library/skills/outside/SKILL.md", "outside/reed/SKILL.md")
        try fixture.manifest(["skills": [["name": "reverse"], ["name": "mapped"], ["name": "outside"], ["name": "stock"]]])
        let mapping = SourceMappingRecord(skillSourceKey: "github.com/fixtures/reef", repositoryRelativePath: "reed")
        let facts = try await fixture.read(projects: ["sources"], mappings: [fixture.path("old/library/skills/mapped"): mapping],
                                           discoveredCheckouts: [fixture.path("sources/checkout")], observe: seen.add)
        let originals = facts.records.map { SkillDirectory.original(for: $0.originalEvidence) }
        XCTAssertEqual(facts.records[0].originalEvidence.legacyCopy, .known(false))
        if case .unknown(let reason) = originals[0] {
            XCTAssertEqual(reason.kind, .insufficientEvidence)
            XCTAssertTrue(reason.locations.contains { $0.path == fixture.path("sources/reverse/SKILL.md") })
            XCTAssertTrue(reason.detail.contains("重新核实"))
        } else {
            XCTFail("外部正文依赖应为 Unknown，实际为 \(originals[0])")
        }
        XCTAssertEqual(originals[1], .verified(.git(
            sourceKey: try XCTUnwrap(SkillSourceKey(registryValue: mapping.skillSourceKey)),
            checkout: URL(fileURLWithPath: fixture.path("sources/checkout"), isDirectory: false), relativePath: "reed"
        )))
        XCTAssertEqual(facts.records[1].originalEvidence.legacyBodyDependency?.locations.last?.path,
                       fixture.path("sources/reverse/SKILL.md"))
        if case .unknown(let reason) = originals[2] {
            XCTAssertEqual(reason.kind, .outsideScope)
            XCTAssertEqual(reason.locations.last?.path, fixture.path("outside/reed/SKILL.md"))
        } else {
            XCTFail("范围外正文应保持 Unknown")
        }
        XCTAssertFalse(seen.paths.contains { $0.hasPrefix(fixture.path("outside")) })
        XCTAssertEqual(originals[3], .legacyOnly)
    }

    func testManifestDistinguishesEmptyMissingUnreadableAndPartial() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        await expect(.missingManifest, fixture)
        try fixture.write("old/library.json", "{")
        await expect(.invalidManifest, fixture)
        try fixture.manifest(["skills": []])
        let empty = try await fixture.read()
        XCTAssertTrue(empty.records.isEmpty)
        XCTAssertTrue(empty.gaps.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fixture.path("old/library.json"))
        await expect(.unreadableManifest, fixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.path("old/library.json"))
        try fixture.manifest(["skills": [
            NSNull(), ["name": "../exit"], ["name": "stock", "agents": ["codex", "unsupported"]],
            ["name": "stock", "router": "unexpected"], ["name": "pending", "pending": true]
        ]])
        let facts = try await fixture.read()
        XCTAssertEqual(facts.records.map(\.name), ["stock", "stock", "pending"])
        XCTAssertEqual(Set(facts.records.map(\.id)).count, 3)
        XCTAssertTrue(facts.gaps.contains { $0.kind == .conflict })
        XCTAssertTrue(facts.gaps.contains { $0.kind == .unsupported })
        XCTAssertTrue(facts.gaps.contains { $0.kind == .incomplete })
        XCTAssertTrue(facts.entries.isEmpty)
        XCTAssertTrue(facts.records[0].rules.contains { $0.legacyHostName == "codex" })
        XCTAssertTrue(facts.records[2].originalEvidence.gaps.contains { $0.kind == .incomplete })
    }

    func testUnsupportedHostsNeedDirectoryEvidenceForIndependence() async throws {
        struct Row {
            let folder: String
            let agents: [String]
            let expectation: String
            let names: [String]
        }
        let rows: [Row] = [
            Row(folder: ".codex/skills", agents: ["codex", "copilot"], expectation: "independent", names: []),
            Row(folder: ".codex/skills", agents: ["codex", "copilot", "craft-agents", "hermes", "droid", "opencode"],
                expectation: "independent", names: []),
            Row(folder: ".codex/skills", agents: ["codex", "alma"], expectation: "coupled", names: ["Alma"]),
            Row(folder: ".codex/skills", agents: ["codex", "cursor"], expectation: "unknown", names: ["Cursor"]),
            Row(folder: ".codex/skills", agents: ["codex", "kimi"], expectation: "unknown", names: ["kimi"]),
            Row(folder: ".codex/skills", agents: ["codex", "alma", "cursor"], expectation: "coupled", names: ["Alma", "Cursor"]),
            Row(folder: ".claude/skills", agents: ["claude", "hermes"], expectation: "independent", names: []),
            Row(folder: ".claude/skills", agents: ["claude", "opencode"], expectation: "coupled", names: ["OpenCode"]),
            Row(folder: ".claude/skills", agents: ["claude", "craft-agents"], expectation: "coupled", names: ["Craft Agents"]),
            Row(folder: ".claude/skills", agents: ["claude", "copilot"], expectation: "unknown", names: ["Copilot CLI"]),
            Row(folder: ".agents/skills", agents: ["codex"], expectation: "coupled", names: ["Codex", "Pi"])
        ]
        for row in rows {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/reed")
            try fixture.link("home/\(row.folder)/reed", "old/library/skills/reed")
            try fixture.manifest(["skills": [["name": "reed", "agents": row.agents]], "sharedSkills": true])
            let facts = try await fixture.read()
            let entry = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("home/\(row.folder)/reed") },
                                      "\(row.folder) \(row.agents) 未产生入口")
            let detail: String
            switch entry.sharedConstraint {
            case .independent: detail = ""
            case .coupled(let reason), .unknown(let reason): detail = reason.detail
            }
            switch row.expectation {
            case "independent":
                XCTAssertEqual(entry.sharedConstraint, .independent, "\(row.folder) \(row.agents)：\(detail)")
            case "coupled":
                guard case .coupled = entry.sharedConstraint else {
                    XCTFail("\(row.folder) \(row.agents) 应保持联动，实际 \(entry.sharedConstraint)")
                    continue
                }
            default:
                guard case .unknown = entry.sharedConstraint else {
                    XCTFail("\(row.folder) \(row.agents) 应未核实，实际 \(entry.sharedConstraint)")
                    continue
                }
            }
            for name in row.names {
                XCTAssertTrue(detail.contains(name), "\(row.folder) \(row.agents) 的说明未点名 \(name)：\(detail)")
            }
        }

        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/reed")
            try fixture.link("home/.agents/skills/reed", "old/library/skills/reed")
            let codex = fixture.root.appendingPathComponent("home/.codex", isDirectory: true)
            try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: codex.appendingPathComponent("skills").path,
                                                       withDestinationPath: fixture.path("home/.agents/skills"))
            try fixture.manifest(["skills": [["name": "reed", "agents": ["codex", "copilot"]]]])
            let facts = try await fixture.read()
            let entry = try XCTUnwrap(facts.entries.first {
                $0.location.asFoundURL.path == fixture.path("home/.codex/skills/reed")
            }, "软链接文件夹未产生 .codex 入口")
            XCTAssertNotEqual(entry.sharedConstraint, .independent, "软链接入口文件夹不能判独立")
        }

        for symlinked in [".copilot/skills", ".agents/skills"] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/reed")
            try fixture.link("home/.codex/skills/reed", "old/library/skills/reed")
            let parent = fixture.root.appendingPathComponent("home/\(symlinked)").deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: fixture.path("home/\(symlinked)"),
                                                       withDestinationPath: fixture.path("home/.codex/skills"))
            try fixture.manifest(["skills": [["name": "reed", "agents": ["codex", "copilot"]]]])
            let facts = try await fixture.read()
            let entry = try XCTUnwrap(facts.entries.first {
                $0.location.asFoundURL.path == fixture.path("home/.codex/skills/reed")
            }, "\(symlinked) 场景未产生 .codex 入口")
            guard case .unknown(let reason) = entry.sharedConstraint else {
                XCTFail("\(symlinked) 软链接到入口目录时 .codex 入口应未核实，实际 \(entry.sharedConstraint)")
                continue
            }
            XCTAssertTrue(reason.detail.contains("Copilot CLI"), reason.detail)
        }

        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/reed")
            try fixture.link("home/.codex/skills/reed", "old/library/skills/reed")
            try FileManager.default.createDirectory(atPath: fixture.path("home/.copilot/skills"),
                                                    withIntermediateDirectories: true)
            try fixture.manifest(["skills": [["name": "reed", "agents": ["codex", "copilot"]]]])
            let facts = try await fixture.read()
            let entry = try XCTUnwrap(facts.entries.first {
                $0.location.asFoundURL.path == fixture.path("home/.codex/skills/reed")
            }, "真实目录场景未产生 .codex 入口")
            XCTAssertEqual(entry.sharedConstraint, .independent,
                           "Copilot 默认目录为真实目录且非链接时应判独立：\(entry.sharedConstraint)")
        }

        do {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/owner")
            try fixture.skill("old/library/skills/other")
            try fixture.link("home/.codex/skills/x", "old/library/skills/owner")
            let owner: [String: Any] = ["name": "owner", "called": "x", "agents": ["codex"], "router": "unsupported"]
            let other: [String: Any] = ["name": "other", "called": "x", "agents": ["cursor"], "router": "unsupported"]
            for records in [[owner, other], [other, owner]] {
                try fixture.manifest(["skills": records])
                let facts = try await fixture.read()
                let entry = try XCTUnwrap(facts.entries.first)
                guard case .unknown(let reason) = entry.sharedConstraint else {
                    XCTFail("共享入口含未核实宿主时应待核实，实际 \(entry.sharedConstraint)")
                    continue
                }
                XCTAssertTrue(reason.detail.contains("Cursor"), reason.detail)
            }
        }
    }

    func testUnsupportedHostLinksThroughEntryStayUnconfirmed() async throws {
        func sharedConstraint(agents: [String] = ["codex", "copilot"],
                              setup: (Fixture) throws -> Void) async throws -> MagpieImport.Constraint {
            let fixture = try Fixture()
            defer { fixture.remove() }
            try fixture.skill("old/library/skills/reed")
            try fixture.link("home/.codex/skills/reed", "old/library/skills/reed")
            try setup(fixture)
            try fixture.manifest(["skills": [["name": "reed", "agents": agents]]])
            let facts = try await fixture.read()
            let entry = try XCTUnwrap(facts.entries.first {
                $0.location.asFoundURL.path == fixture.path("home/.codex/skills/reed")
            }, "未产生 .codex 入口")
            return entry.sharedConstraint
        }
        func expectUnconfirmed(_ label: String, agents: [String] = ["codex", "copilot"], host: String,
                               setup: (Fixture) throws -> Void) async throws {
            let constraint = try await sharedConstraint(agents: agents, setup: setup)
            guard case .unknown(let reason) = constraint else {
                return XCTFail("\(label) 应未核实，实际 \(constraint)")
            }
            XCTAssertTrue(reason.detail.contains(host), "\(label) 的说明未点名 \(host)：\(reason.detail)")
        }

        try await expectUnconfirmed("(a)", host: "Copilot CLI") { fixture in
            try fixture.link("home/.copilot/skills/reed", "home/.codex/skills/reed")
        }
        try await expectUnconfirmed("(b)", host: "Copilot CLI") { fixture in
            try fixture.link("home/.copilot/skills/all", "home/.codex/skills")
        }
        try await expectUnconfirmed("(c)", host: "Copilot CLI") { fixture in
            try fixture.link("home/alias", "home/.codex/skills")
            try fixture.link("home/.copilot/skills/reed", "home/alias/reed")
        }
        try await expectUnconfirmed("(d)", host: "Copilot CLI") { fixture in
            try fixture.link("home/.copilot/skills/reed/SKILL.md", "home/.codex/skills/reed/SKILL.md")
        }
        try await expectUnconfirmed("(e)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            try fixture.link("home/.hermes/skills/group/reed", "home/.codex/skills/reed")
        }
        try await expectUnconfirmed("(f)", host: "Copilot CLI") { fixture in
            try fixture.link("home/.agents/skills/reed", "home/.codex/skills/reed")
        }
        try await expectUnconfirmed("(g)", host: "Copilot CLI") { fixture in
            let fm = FileManager.default
            try fm.createDirectory(atPath: fixture.path("home/.copilot/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.copilot/skills/reed"),
                                      withDestinationPath: fixture.path("home/.CODEX/skills/reed"))
        }
        try await expectUnconfirmed("(l)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            try fixture.skill("home/.hermes/skills/pack")
            try fixture.link("home/.hermes/skills/pack/reed", "home/.codex/skills/reed")
        }
        try await expectUnconfirmed("(m)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            try fixture.skill("home/.hermes/skills/pack")
            try fixture.link("home/.hermes/skills/pack/all", "home/.codex/skills")
        }
        try await expectUnconfirmed("(n)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            try fixture.skill("outside/pack")
            try fixture.link("outside/pack/reed", "home/.codex/skills/reed")
            try fixture.link("home/.hermes/skills/pack", "outside/pack")
        }
        try await expectUnconfirmed("(o)", host: "Copilot CLI") { fixture in
            let fm = FileManager.default
            let entry = MagpieImportReader.ScopedDisk.path(fixture.path("home/.codex/skills/reed"))
            try fm.createDirectory(atPath: fixture.path("home/.copilot/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.copilot/skills/reed"),
                                      withDestinationPath: "/System/Volumes/Data" + entry)
            XCTAssertTrue(fm.fileExists(atPath: fixture.path("home/.copilot/skills/reed/SKILL.md")), "(o) 别名链接应可达")
        }
        let rootVolume = ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])
            .map { "/Volumes/" + $0 }
            .first { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0)) == "/" } ?? "/Volumes/Macintosh HD"
        try await expectUnconfirmed("(r)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            let fm = FileManager.default
            let entry = MagpieImportReader.ScopedDisk.path(fixture.path("home/.codex/skills/reed"))
            try fm.createDirectory(atPath: fixture.path("home/.hermes/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.hermes/skills/x"),
                                      withDestinationPath: rootVolume + entry)
            XCTAssertTrue(fm.fileExists(atPath: fixture.path("home/.hermes/skills/x/SKILL.md")), "(r) 根卷别名链接应可达")
        }
        try await expectUnconfirmed("(s)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            let fm = FileManager.default
            let entry = MagpieImportReader.ScopedDisk.path(fixture.path("home/.codex/skills/reed"))
            try fm.createSymbolicLink(atPath: fixture.path("root-alias"), withDestinationPath: "/")
            try fm.createDirectory(atPath: fixture.path("home/.hermes/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.hermes/skills/x"),
                                      withDestinationPath: fixture.path("root-alias") + entry)
            XCTAssertTrue(fm.fileExists(atPath: fixture.path("home/.hermes/skills/x/SKILL.md")), "(s) 自建根链接应可达")
        }
        try await expectUnconfirmed("(t)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            let fm = FileManager.default
            let entryDir = MagpieImportReader.ScopedDisk.path(fixture.path("home/.codex/skills"))
            try fm.createDirectory(atPath: fixture.path("home/.hermes/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.hermes/skills/x"),
                                      withDestinationPath: rootVolume + entryDir)
            XCTAssertTrue(fm.fileExists(atPath: fixture.path("home/.hermes/skills/x/reed/SKILL.md")), "(t) 根卷入口目录链接应可达")
        }
        try await expectUnconfirmed("(u)", agents: ["codex", "hermes"], host: "Hermes Agent") { fixture in
            let fm = FileManager.default
            let home = MagpieImportReader.ScopedDisk.path(fixture.path("home"))
            try fm.createDirectory(atPath: fixture.path("home/.hermes/skills"), withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: fixture.path("home/.hermes/skills/x"),
                                      withDestinationPath: rootVolume + home)
            XCTAssertTrue(fm.fileExists(atPath: fixture.path("home/.hermes/skills/x/.codex/skills/reed/SKILL.md")),
                          "(u) 根卷 Home 链接应可达")
        }

        let direct = try await sharedConstraint { fixture in
            try fixture.link("home/.copilot/skills/reed", "old/library/skills/reed")
        }
        XCTAssertEqual(direct, .independent, "(h) 直达原件的链接不计入：\(direct)")
        let chained = try await sharedConstraint { fixture in
            try fixture.link("home/.copilot/skills/reed", "old/library/skills/reed")
            try FileManager.default.removeItem(atPath: fixture.path("old/library/skills/reed"))
            try fixture.skill("outside/reed")
            try fixture.link("old/library/skills/reed", "outside/reed")
        }
        XCTAssertEqual(chained, .independent, "(i) 经库位直达范围外原件的链接不计入：\(chained)")
        let sibling = try await sharedConstraint { fixture in
            try fixture.skill("old/library/skills/other")
            try fixture.link("home/.codex/skills/other", "old/library/skills/other")
            try fixture.link("home/.copilot/skills/other", "home/.codex/skills/other")
        }
        XCTAssertEqual(sibling, .independent, "(j) 只到达同目录其他入口时不影响 reed：\(sibling)")
        let noise = try await sharedConstraint { fixture in
            try fixture.link("home/.copilot/skills/dangling", "home/.copilot/skills/absent")
            try fixture.write("home/.copilot/skills/plain.txt", "Synthetic noise")
        }
        XCTAssertEqual(noise, .independent, "(k) 悬空链接与纯文件不影响裁决：\(noise)")
        let unrelated = try await sharedConstraint { fixture in
            try fixture.write("outside/docs/plain.txt", "Synthetic noise")
            try fixture.link("home/.copilot/skills/docs", "outside/docs")
        }
        XCTAssertEqual(unrelated, .independent, "(p) 无关的链接目录不影响裁决：\(unrelated)")
        let cycle = try await sharedConstraint { fixture in
            try fixture.skill("home/.copilot/skills/pack")
            try fixture.link("home/.copilot/skills/pack/up", "home/.copilot/skills")
        }
        XCTAssertEqual(cycle, .independent, "(q) 不经过入口的成环链接不影响裁决：\(cycle)")
    }

    private func expect(_ problem: MagpieImport.ReadProblem, _ fixture: Fixture) async {
        do {
            _ = try await fixture.read()
            XCTFail("预期读取失败")
        } catch {
            XCTAssertEqual(error as? MagpieImport.ReadProblem, problem)
        }
    }

    private final class ReadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func add(_ url: URL) { lock.withLock { storage.append(url.path) } }
        var paths: [String] { lock.withLock { storage } }
    }
}
