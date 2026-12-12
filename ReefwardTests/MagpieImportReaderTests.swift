import Foundation
import XCTest
@testable import Reefward

@MainActor
final class MagpieImportReaderTests: XCTestCase {
    func testOriginalsRetainRecordAndPhysicalEntryIdentity() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.skill("sources/one/reed")
        try fixture.skill("sources/two/reed")
        try fixture.link("old/library/skills/reed-one", "sources/one/reed")
        try fixture.link("old/library/skills/reed-two", "sources/two/reed")
        try fixture.skill("old/library/skills/stock")
        try fixture.link("old/library/skills/gone", "sources/one/gone")
        try fixture.link("home/.agents/skills/reed-one", "old/library/skills/reed-one")
        try fixture.link("home/.codex/skills/reed-one", "old/library/skills/reed-one")
        try fixture.manifest([
            "skills": [
                ["name": "reed-one", "called": "reed", "agents": ["codex"],
                 "source": ["kind": "folder", "dir": fixture.path("sources/one/reed")]],
                ["name": "reed-two", "called": "reed",
                 "source": ["kind": "folder", "dir": fixture.path("sources/two/reed")]],
                ["name": "stock"], ["name": "gone"]
            ],
            "sharedSkills": true
        ])
        let before = try fixture.inventory()
        let facts = try await fixture.read(projects: ["sources"])
        let first = facts.records[0], second = facts.records[1]
        XCTAssertEqual(facts.records.map(\.name), ["reed", "reed", "stock", "gone"])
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
        XCTAssertEqual(facts.records[3].originalEvidence.gaps.map(\.kind), [.missing])
        XCTAssertEqual(facts.records[3].originalEvidence.gaps.first?.locations.map(\.path),
                       [fixture.path("old/library/skills/gone"), fixture.path("sources/one/gone")])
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
        XCTAssertEqual(copy.byHost[.codex]?.control, .unknown)
        XCTAssertTrue(copy.byHost[.codex]?.evidence.contains { $0.kind == .conflict } == true)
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
        for name in ["reed", "local-off", "route", "copy"] { try fixture.skill("old/library/skills/\(name)") }
        try fixture.skill("project/original", flags: "disable-model-invocation: true\nuser-invocable: true\n")
        try fixture.link("old/library/skills/locked", "project/original")
        try fixture.link("home/.agents/skills/reed", "old/library/skills/reed")
        try fixture.link("project/.agents/skills/local-off", "old/library/skills/local-off")
        try fixture.link("project/.agents/skills/reed", "old/library/skills/reed")
        try fixture.link("home/.claude/skills/old-router", "old/skill-router/123456789abc")
        try fixture.link("old/skill-router/123456789abc/.skills/route", "old/library/skills/route")
        try fixture.skill("old/skill-router/123456789abc")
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
                        "source": ["kind": "folder", "dir": fixture.path("project/original")]]],
            "sharedSkills": true, "skillRouter": true, "skillRouterName": "new-router",
            "skillHow": ["codex": "copy"],
            "applied": ["claude": ["router": true, "routerCommands": [
                ["name": "route", "path": fixture.path("home/.claude/commands/route.md"), "hash": "old"]
            ]]],
            "projects": [["dir": fixture.path("project"), "skills": ["local-off": ["codex"], "reed": ["codex"]],
                          "placed": [".agents/skills/local-off"]]]
        ])
        let facts = try await fixture.read(projects: ["project"])
        let personal = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("home/.agents/skills/reed") })
        XCTAssertEqual(personal.byHost[.codex]?.authority, .known(.magpie))
        XCTAssertEqual(personal.byHost[.codex]?.enabled, .known(true))
        XCTAssertEqual(personal.byHost[.codex]?.control, .agentList)
        for host in [AgentHost.pi, .antigravity] {
            XCTAssertEqual(personal.byHost[host]?.listed, .known(false))
            XCTAssertEqual(personal.byHost[host]?.control, .readerOnly)
            guard case .unknown = personal.byHost[host]?.authority else { return XCTFail("共读者归属未知") }
        }
        guard case .coupled = personal.sharedConstraint else { return XCTFail("共享入口应保持联动") }
        let project = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("project/.agents/skills/local-off") })
        XCTAssertEqual(project.byHost[.codex]?.enabled, .known(true))
        XCTAssertEqual(project.byHost[.codex]?.control, .projectList)
        XCTAssertEqual(project.byHost[.antigravity]?.control, .readerOnly)
        XCTAssertEqual(project.byHost[.pi]?.reach, .versionCandidate("Pi 1.9.1"))
        XCTAssertEqual(project.byHost[.pi]?.control, .unknown)
        let unplaced = try XCTUnwrap(facts.entries.first { $0.location.asFoundURL.path == fixture.path("project/.agents/skills/reed") })
        XCTAssertEqual(unplaced.byHost[.codex]?.control, .unknown)
        let copy = try XCTUnwrap(facts.entries.first { $0.location.kind == .copy })
        XCTAssertEqual(copy.byHost[.codex]?.authority, .known(.magpie))
        try fixture.write("home/.codex/skills/copy/user-edit.txt", "User edit")
        let edited = try await fixture.read(projects: ["project"])
        let protected = try XCTUnwrap(edited.entries.first { $0.location.kind == .copy })
        XCTAssertEqual(protected.byHost[.codex]?.control, .unknown)
        XCTAssertTrue(protected.byHost[.codex]?.evidence.contains { $0.kind == .conflict } == true)
        let route = facts.records[2]
        XCTAssertEqual(Set(facts.entries.filter { $0.recordIDs.contains(route.id) }.map { $0.location.kind }),
                       [.routerMember, .namedEntry, .command])
        XCTAssertTrue(route.rules.contains { $0.effect == .direct })
        XCTAssertTrue(route.rules.contains { $0.effect == .routed })
        XCTAssertFalse(route.rules.contains { $0.effect == .explicitManualOnly })
        XCTAssertTrue(facts.records[4].rules.contains { $0.effect == .explicitManualOnly })
    }

    func testGitLinkAndMappingReportEachMatchIndependently() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for checkout in ["one", "two"] {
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
        try fixture.write("sources/two/skills/reed/SKILL.md", "Edited body")
        let facts = try await fixture.read(projects: ["sources"], mappings: [
            fixture.path("old/library/skills/mapped"): mapping
        ])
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
        XCTAssertEqual(candidates.map(\.bodyMatches), [.known(true), .known(false)])
        for candidate in candidates {
            guard case .known(.sourceMapping(let identity)) = candidate.reference else {
                return XCTFail("来源映射与物理候选须同时保留")
            }
            XCTAssertEqual(identity.repositoryRelativePath, relative)
            XCTAssertEqual(candidate.sourceMatches, .known(true))
            XCTAssertEqual(candidate.relativePathMatches, .known(true))
        }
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

    private struct Fixture: Sendable {
        let root: URL = {
            let path = FileManager.default.temporaryDirectory.path
            let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
            return URL(fileURLWithPath: physical, isDirectory: true).appendingPathComponent(UUID().uuidString)
        }()
        var fm: FileManager { .default }

        init() throws { try fm.createDirectory(at: root, withIntermediateDirectories: false) }
        func remove() { try? fm.removeItem(at: root) }
        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }
        func write(_ relative: String, _ text: String) throws { try write(relative, Data(text.utf8)) }
        private func write(_ relative: String, _ data: Data) throws {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func skill(_ relative: String, flags: String = "") throws {
            try write(relative + "/SKILL.md", "---\nname: reed\ndescription: Synthetic\n\(flags)---\n\nExample body\n")
        }
        func link(_ relative: String, _ target: String) throws {
            try fm.createDirectory(at: root.appendingPathComponent(relative).deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: path(relative), withDestinationPath: path(target))
        }
        func manifest(_ document: [String: Any]) throws {
            try write("old/library.json", JSONSerialization.data(withJSONObject: document))
        }
        func read(projects: [String] = [], mappings: [String: SourceMappingRecord] = [:],
                  observe: @escaping @Sendable (URL) -> Void = { _ in }) async throws -> MagpieImport.Facts {
            try await MagpieImportReader(observe: observe).read(root: root.appendingPathComponent("old"), scope: .init(
                personalRoots: [".agents/skills", ".codex/skills", ".claude"].map { root.appendingPathComponent("home/" + $0) },
                projectRoots: projects.map { root.appendingPathComponent($0) },
                registeredOriginals: [], sourceMappings: mappings, managedRecords: []
            ))
        }
        func inventory() throws -> [String: Data] {
            let paths = try fm.subpathsOfDirectory(atPath: root.path)
            var result = [String: Data]()
            for relative in paths {
                let url = root.appendingPathComponent(relative)
                let attrs = try fm.attributesOfItem(atPath: url.path)
                switch attrs[.type] as? FileAttributeType {
                case .typeRegular: result[relative] = try Data(contentsOf: url)
                case .typeSymbolicLink: result[relative] = Data(try fm.destinationOfSymbolicLink(atPath: url.path).utf8)
                default: result[relative] = Data()
                }
            }
            return result
        }
    }
}
