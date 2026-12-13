import XCTest
@testable import Reefward

final class NameCollisionTests: XCTestCase {
    func testProfilesDiagnoseNormalizedNameCollisionGroup() throws {
        let candidates = [
            NameCollisionCandidate(
                id: "personal",
                frontmatterName: "  Helper ",
                installationDirectoryName: "personal-directory",
                locations: [
                    HostSkillLocation(host: .claude, scope: .personal),
                    HostSkillLocation(host: .codex, scope: .personal),
                    HostSkillLocation(host: .pi, scope: .personal),
                    HostSkillLocation(host: .antigravity, scope: .personal),
                ]
            ),
            NameCollisionCandidate(
                id: "project",
                frontmatterName: "helper",
                installationDirectoryName: "project-directory",
                locations: [
                    HostSkillLocation(host: .claude, scope: .project),
                    HostSkillLocation(host: .codex, scope: .project),
                    HostSkillLocation(host: .antigravity, scope: .project),
                ]
            ),
            NameCollisionCandidate(
                id: "pi-fallback",
                frontmatterName: nil,
                installationDirectoryName: "HELPER",
                locations: [HostSkillLocation(host: .pi, scope: .personal)]
            ),
            NameCollisionCandidate(
                id: "unique",
                frontmatterName: "unique",
                installationDirectoryName: "unique",
                locations: [HostSkillLocation(host: .claude, scope: .personal)]
            ),
        ]

        let groups = NameCollisionEngine.groups(from: candidates)
        let group = try XCTUnwrap(groups.first)

        XCTAssertEqual(groups.count, 1, "只有两个及以上同名条目才形成同名共存组")
        XCTAssertEqual(group.normalizedName, "helper")
        XCTAssertEqual(group.memberIDs, ["personal", "pi-fallback", "project"])
        XCTAssertEqual(group.diagnostics.map(\.host), [.claude, .codex, .pi, .antigravity])
        XCTAssertEqual(group.diagnostics.map(\.kind), [.shadowed, .ambiguous, .ambiguous, .ambiguous])
        XCTAssertEqual(HostProfiles.all.map { $0.nativeCommand(name: "helper") }, ["/helper", "$helper", "/skill:helper", "/helper"])
        XCTAssertEqual(HostProfiles.all.map { $0.nativeCommand(name: " \n") }, ["/<name>", "$<name>", "/skill:<name>", "/<name>"])
        XCTAssertEqual(
            group.diagnostics.map(\.message),
            [
                "Claude Code：Personal Skill 覆盖同名 Project Skill；Project Skill 被遮蔽。",
                "Codex：多个同名 Skill 歧义共存。",
                "Pi：多个同名 Skill 歧义共存。",
                "Antigravity：多个同名 Skill 歧义共存。",
            ]
        )
    }

    func testVersionProbesOnlyDescribeCandidateReachInTheMatchingScope() {
        let home = URL(fileURLWithPath: "/fixture/home")
        let workspace = "/fixture/project"
        for (profile, root, runtime, version) in [
            (HostProfiles.pi, ".pi/skills", "Pi", "1.9.1"),
            (HostProfiles.codex, ".codex/skills", "Codex", "0.177.0"),
            (HostProfiles.antigravity, ".agent/skills", "Antigravity App", "2.39.0"),
            (HostProfiles.antigravity, "_agents/skills", "Antigravity App", "2.39.0"),
            (HostProfiles.antigravity, "_agent/skills", "Antigravity App", "2.39.0"),
        ] {
            let path = "\(workspace)/\(root)/helper"
            XCTAssertEqual(profile.entryImpact(at: path, scope: .project), [.candidate(runtime: runtime, version: version)])
            XCTAssertFalse(HostProfiles.hosts(for: path, scope: .project).contains(profile.host))
        }
        for root in [".gemini/antigravity-cli/skills", ".gemini/skills"] {
            let path = home.appendingPathComponent(root + "/helper").path
            XCTAssertEqual(HostProfiles.antigravity.entryImpact(at: path, scope: .personal, homeDirectory: home),
                           [.candidate(runtime: "Antigravity CLI", version: "1.5.25")])
            XCTAssertTrue(HostProfiles.antigravity.entryImpact(at: path, scope: .project).isEmpty)
        }
        XCTAssertEqual(HostProfiles.antigravity.entryImpact(at: "\(workspace)/.agents/skills/helper", scope: .project), [
            .confirmed, .candidate(runtime: "Antigravity ACP", version: "1.5.25"),
        ])
        let acpPath = home.appendingPathComponent(".gemini/config/skills/helper").path
        XCTAssertEqual(HostProfiles.antigravity.entryImpact(at: acpPath, scope: .personal, homeDirectory: home), [
            .confirmed, .candidate(runtime: "Antigravity ACP", version: "1.5.25"),
        ])
        XCTAssertTrue(HostProfiles.pi.entryImpact(at: "\(workspace)/.pi/skills-extra/helper", scope: .project).isEmpty)
    }
}
