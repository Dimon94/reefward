import AppKit
import CryptoKit
import Foundation
import SwiftUI
import XCTest
@testable import Reefward

final class ProjectSkillsE2ETests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUpWithError() throws {
        temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("reefward-project-skills-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryRoot {
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
    }

    @MainActor
    func testS1_AutoListsOnlyExistingProjectsWithSkills() async throws {
        let home = try makeIsolatedHome("s1-home")
        let withSkills = try makeProjectDir("proj-with-skills", skills: [
            (".agents/skills/alpha", "alpha", "Alpha project skill"),
        ])
        let withoutSkills = try makeProjectDir("proj-empty", skills: [])
        let deletedPath = temporaryRoot.appendingPathComponent("proj-deleted").path

        try writeClaudeProjects(home: home, paths: [withSkills.path, deletedPath])
        try writeCodexConfig(home: home, projectPaths: [withoutSkills.path])

        let model = makeAppModel(home: home)
        await model.start()

        let titles = model.readModel.projectSkillGroups.map(\.title)
        XCTAssertEqual(titles, ["proj-with-skills"])
        XCTAssertEqual(model.readModel.projectSkillGroups.first?.skills.map(\.displayName), ["alpha"])
        XCTAssertTrue(model.readModel.projectRecordWarnings.isEmpty)
    }

    @MainActor
    func testS2_DeduplicatesMainRepoAndWorktreesIntoSingleProject() async throws {
        let home = try makeIsolatedHome("s2-home")
        let repo = try makeGitRepo("shared-repo", skills: [
            (".agents/skills/repo-skill", "repo-skill", "Repo skill"),
        ])
        let wt1 = temporaryRoot.appendingPathComponent("shared-repo-wt1")
        let wt2 = temporaryRoot.appendingPathComponent("shared-repo-wt2")
        try runGit(["worktree", "add", "-b", "wt-one", wt1.path], at: repo)
        try runGit(["worktree", "add", "-b", "wt-two", wt2.path], at: repo)

        try writeClaudeProjects(home: home, paths: [wt1.path, repo.path])
        try writeCodexConfig(home: home, projectPaths: [wt2.path])

        let model = makeAppModel(home: home)
        await model.start()

        XCTAssertEqual(model.readModel.projectSkillGroups.count, 1)
        XCTAssertEqual(model.readModel.projectSkillGroups.first?.title, "shared-repo")
    }

    @MainActor
    func testS2_KeepsSubdirectoryProjectsOfOneRepositoryWhileMergingTheirWorktrees() async throws {
        let home = try makeIsolatedHome("s2-mono-home")
        let repo = try makeGitRepo("mono", skills: [
            (".agents/skills/root-skill", "root-skill", "Root skill"),
            ("packages/web/.agents/skills/web-skill", "web-skill", "Web skill"),
        ])
        let worktree = temporaryRoot.appendingPathComponent("mono-wt")
        try runGit(["worktree", "add", "-b", "wt-mono", worktree.path], at: repo)
        try writeClaudeProjects(home: home, paths: [
            worktree.appendingPathComponent("packages/web").path,
            repo.path,
            repo.appendingPathComponent("packages/web").path,
        ])

        let model = makeAppModel(home: home)
        await model.start()

        let groups = model.readModel.projectSkillGroups
        XCTAssertEqual(Set(groups.map(\.rootPath)), Set([
            Discovery.resolveCanonical(repo.path),
            Discovery.resolveCanonical(repo.appendingPathComponent("packages/web").path),
        ]))
        XCTAssertEqual(groups.flatMap(\.skills).map(\.displayName).sorted(), ["root-skill", "web-skill"])
    }

    @MainActor
    func testS3AndS4_PiFourTiersAndCodexTwoTiersPreserveDirtyGitProjectAndIsolateOthers() async throws {
        let home = try makeIsolatedHome("s3-s4-home")
        try makePersonalSkill(home: home, relative: ".codex/skills/shared-name", name: "shared-name", desc: "PERSONAL_SHARED")
        try makePersonalSkill(home: home, relative: ".pi/agent/skills/shared-name", name: "shared-name", desc: "PERSONAL_SHARED")

        let projA = try makeGitRepo("projA", skills: [
            (".agents/skills/proj-only", "proj-only", "PROJA_ONLY_DESC"),
            (".agents/skills/shared-name", "shared-name", "PROJA_SHARED_DESC"),
        ])
        let projB = try makeGitRepo("projB", skills: [
            (".agents/skills/proj-only", "proj-only", "PROJB_ONLY_DESC"),
            (".agents/skills/shared-name", "shared-name", "PROJB_SHARED_DESC"),
        ])

        try "dirty modification\n".write(to: projA.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "untracked note\n".write(to: projA.appendingPathComponent("scratch.txt"), atomically: true, encoding: .utf8)
        let beforeHashes = try directoryFileHashes(projA)
        let beforeGitStatus = try gitStatusPorcelain(at: projA)
        XCTAssertFalse(beforeGitStatus.isEmpty)

        try writeCodexConfig(
            home: home,
            projectPaths: [projA.path, projB.path],
            extraTail: """

            # user comment preserved
            [[skills.config]]
            path = "\(Discovery.resolveCanonical(projB.path))/.agents/skills/shared-name/SKILL.md"
            enabled = false

            """
        )
        let userCodexConfig = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        let pi = try PiReadback(home: home, scratch: temporaryRoot)
        defer { pi?.stop() }
        if pi == nil { print("S3 真实 Pi 读回未执行：本机没有 pi") }

        let model = makeAppModel(home: home)
        await model.start()

        let groupA = try XCTUnwrap(model.readModel.projectSkillGroups.first { $0.title == "projA" })
        let projOnlyA = try XCTUnwrap(groupA.skills.first { $0.displayName == "proj-only" })
        let sharedA = try XCTUnwrap(groupA.skills.first { $0.displayName == "shared-name" })

        for level: ExposureLevel in [.indexed, .manualOnly, .disabled, .direct] {
            let err = await model.setProjectExposure(skillCanonicalPaths: [projOnlyA.canonicalPath], hosts: [.pi], level: level)
            XCTAssertNil(err, "Pi level \(level) failed: \(err ?? "")")
            let refreshed = try XCTUnwrap(model.readModel.projectSkillGroups.first { $0.title == "projA" }?
                .skills.first { $0.displayName == "proj-only" })
            XCTAssertEqual(refreshed.level(for: .pi), level)

            if level == .indexed {
                let cfgData = try Data(contentsOf: home.appendingPathComponent(".pi/agent/reefward-project-skills.json"))
                let cfgText = String(decoding: cfgData, as: UTF8.self)
                XCTAssertTrue(cfgText.contains("\"indexed\""))
                XCTAssertTrue(cfgText.contains("reefward-project-index"))
            }
            XCTAssertEqual(
                try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8),
                userCodexConfig, "改 Pi 档位不得改动用户自己写的 Codex 配置"
            )

            guard let pi else { continue }
            let prompt = try pi.request(in: projA, "hello")
            XCTAssertEqual(prompt.contains("PROJA_ONLY_DESC"), level == .direct, "Pi \(level) 直接可见")
            XCTAssertEqual(prompt.contains("reefward-project-index"), level == .indexed, "Pi \(level) 项目索引")
            XCTAssertTrue(prompt.contains("PROJA_SHARED_DESC"), "Pi \(level) 同项目其他技能不变")
            let explicit = try pi.request(in: projA, "/skill:proj-only run")
            XCTAssertEqual(explicit.contains("BODY_OF_PROJA_ONLY_DESC"), level != .disabled, "Pi \(level) 点名")
            XCTAssertEqual(explicit.isEmpty, level == .disabled, "Pi \(level) 停用后点名不发请求")
            let other = try pi.request(in: projB, "hello")
            XCTAssertTrue(other.contains("PROJB_ONLY_DESC"), "Pi \(level) 不影响其他项目")
            XCTAssertFalse(other.contains("reefward-project-index"), "Pi \(level) 索引不串到其他项目")
            let personal = try pi.request(in: home, "hello")
            XCTAssertTrue(personal.contains("PERSONAL_SHARED"), "Pi \(level) 不影响个人技能")
            print("S3 真实 Pi \(level.rawValue) 读回完成")
        }

        let codexErr1 = await model.setProjectExposure(skillCanonicalPaths: [projOnlyA.canonicalPath], hosts: [.codex], level: .disabled)
        XCTAssertNil(codexErr1)
        let codexErr2 = await model.setProjectExposure(skillCanonicalPaths: [sharedA.canonicalPath], hosts: [.codex], level: .disabled)
        XCTAssertNil(codexErr2)

        let codexConfigAfterDisable = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        XCTAssertTrue(codexConfigAfterDisable.contains("# user comment preserved"))
        XCTAssertTrue(codexConfigAfterDisable.contains(projOnlyA.skillMarkdownPath))
        XCTAssertTrue(codexConfigAfterDisable.contains("enabled = false"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml.reefward-project-backup").path))

        if let codexBin = resolveExecutable("codex") {
            let projAPrompt = try runProcess(codexBin, args: ["debug", "prompt-input"], cwd: projA, env: [
                "HOME": home.path,
                "CODEX_HOME": home.appendingPathComponent(".codex").path,
            ])
            XCTAssertFalse(projAPrompt.contains("proj-only"), "Disabled projA skill must not appear in Codex prompt-input")
            XCTAssertTrue(projAPrompt.contains("shared-name"), "Personal shared-name must remain visible in Codex")

            let projBPrompt = try runProcess(codexBin, args: ["debug", "prompt-input"], cwd: projB, env: [
                "HOME": home.path,
                "CODEX_HOME": home.appendingPathComponent(".codex").path,
            ])
            XCTAssertTrue(projBPrompt.contains("proj-only"), "projB skill must remain unaffected by projA disable")
        }

        let codexRestoreErr = await model.setProjectExposure(skillCanonicalPaths: [projOnlyA.canonicalPath], hosts: [.codex], level: .direct)
        XCTAssertNil(codexRestoreErr)
        let codexConfigAfterRestore = try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8)
        XCTAssertFalse(codexConfigAfterRestore.contains(projOnlyA.skillMarkdownPath))
        XCTAssertTrue(
            codexConfigAfterRestore.contains("\(Discovery.resolveCanonical(projB.path))/.agents/skills/shared-name/SKILL.md"),
            "用户自己写的停用项必须保留"
        )
        if let codexBin = resolveExecutable("codex") {
            let restored = try runProcess(codexBin, args: ["debug", "prompt-input"], cwd: projA, env: [
                "HOME": home.path,
                "CODEX_HOME": home.appendingPathComponent(".codex").path,
            ])
            XCTAssertTrue(restored.contains("proj-only"), "恢复后 Codex 重新可见")
        }

        let invalidConfig = Data([0x23, 0xFF, 0xFE, 0x0A])
        try invalidConfig.write(to: home.appendingPathComponent(".codex/config.toml"))
        let invalidError = await model.setProjectExposure(skillCanonicalPaths: [projOnlyA.canonicalPath], hosts: [.codex], level: .disabled)
        XCTAssertNotNil(invalidError)
        XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent(".codex/config.toml")), invalidConfig)

        let afterHashes = try directoryFileHashes(projA)
        let afterGitStatus = try gitStatusPorcelain(at: projA)
        XCTAssertEqual(beforeHashes, afterHashes)
        XCTAssertEqual(beforeGitStatus, afterGitStatus)
    }

    @MainActor
    func testS3_PiExposureIgnoresInvalidCodexConfigAndKeepsHostClaims() async throws {
        let home = try makeIsolatedHome("pi-only-home")
        let project = try makeProjectDir("pi-only", skills: [
            (".agents/skills/single", "single", "SINGLE_DESC"),
            (".agents/skills/shared", "shared", "SHARED_DESC"),
        ])
        try writeClaudeProjects(home: home, paths: [project.path])
        try writeCodexConfig(home: home, projectPaths: [project.path])
        let model = makeAppModel(home: home)
        await model.start()
        let group = try XCTUnwrap(model.readModel.projectSkillGroups.first)
        let single = try XCTUnwrap(group.skills.first { $0.displayName == "single" })
        let shared = try XCTUnwrap(group.skills.first { $0.displayName == "shared" })
        let codexError = await model.setProjectExposure(
            skillCanonicalPaths: [shared.canonicalPath], hosts: [.codex], level: .disabled
        )
        XCTAssertNil(codexError)
        let codexConfig = home.appendingPathComponent(".codex/config.toml")
        let invalidConfig = Data([0x23, 0xFF, 0xFE, 0x0A])
        try invalidConfig.write(to: codexConfig)

        struct PiConfig: Decodable {
            let skills: [String: String]
        }
        let piConfig = home.appendingPathComponent(".pi/agent/reefward-project-skills.json")
        let support = home.appendingPathComponent("Library/Application Support/com.dimon.reefward")
        let piGroupError = await model.setProjectExposure(
            skillCanonicalPaths: group.skills.map(\.canonicalPath), hosts: [.pi], level: .indexed
        )
        XCTAssertNil(piGroupError)
        XCTAssertEqual(try Data(contentsOf: codexConfig), invalidConfig)
        for level: ExposureLevel in [.manualOnly, .direct] {
            let error = await model.setProjectExposure(
                skillCanonicalPaths: [single.canonicalPath], hosts: [.pi], level: level
            )
            XCTAssertNil(error)
            XCTAssertEqual(try Data(contentsOf: codexConfig), invalidConfig)

            let config = try JSONDecoder().decode(PiConfig.self, from: Data(contentsOf: piConfig))
            XCTAssertEqual(config.skills[single.skillMarkdownPath], level == .direct ? nil : level.rawValue)
            XCTAssertEqual(config.skills[shared.skillMarkdownPath], ExposureLevel.indexed.rawValue)
            let persistence = Persistence(directoryURL: support)
            guard case .ready(let document) = await persistence.loadRegistry() else {
                return XCTFail("无法读取项目技能登记")
            }
            let claims = document.projectVisibilityClaims
            XCTAssertEqual(claims.first { $0.host == .pi && $0.canonicalSkillPath == single.canonicalPath }?.exposureLevel,
                           level == .direct ? nil : level)
            XCTAssertEqual(claims.first { $0.host == .pi && $0.canonicalSkillPath == shared.canonicalPath }?.exposureLevel, .indexed)
            XCTAssertEqual(claims.first { $0.host == .codex && $0.canonicalSkillPath == shared.canonicalPath }?.exposureLevel, .disabled)
        }
    }

    @MainActor
    func testS3_CodexRestoreKeepsUserWrittenEntriesAndComments() async throws {
        let home = try makeIsolatedHome("codex-user-entries-home")
        let project = try makeProjectDir("codex-user-entries", skills: [
            (".agents/skills/marked", "marked", "MARKED_DESC"),
            (".agents/skills/plain", "plain", "PLAIN_DESC"),
            (".agents/skills/managed", "managed", "MANAGED_DESC"),
        ])
        let root = Discovery.resolveCanonical(project.path)
        let userEntries = """

        [[skills.config]] # reefward-project-skills
        path = "\(root)/.agents/skills/marked/SKILL.md"
        # 用户写在条目里的说明

        [[skills.config]] # 用户自己的备注
        path = "\(root)/.agents/skills/plain/SKILL.md"
        enabled = true # 用户写在行尾的说明

        # 用户写在下一节前的说明
        [tui]
        notifications = false

        """
        try writeCodexConfig(home: home, projectPaths: [project.path], extraTail: userEntries)
        let configURL = home.appendingPathComponent(".codex/config.toml")
        let original = try String(contentsOf: configURL, encoding: .utf8)

        let model = makeAppModel(home: home)
        await model.start()
        let skills = try XCTUnwrap(model.readModel.projectSkillGroups.first).skills
        let userPaths = skills.filter { $0.displayName != "managed" }.map(\.canonicalPath)
        let managed = try XCTUnwrap(skills.first { $0.displayName == "managed" })
        XCTAssertEqual(userPaths.count, 2)

        let directError = await model.setProjectExposure(skillCanonicalPaths: userPaths, hosts: [.codex], level: .direct)
        XCTAssertNil(directError)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), original, "直接恢复不得删改用户条目")

        let disableError = await model.setProjectExposure(skillCanonicalPaths: skills.map(\.canonicalPath), hosts: [.codex], level: .disabled)
        XCTAssertNil(disableError)
        let disabled = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertEqual(disabled.components(separatedBy: "enabled = false").count - 1, 3)
        try (disabled + "\n# 用户写在受管条目后的说明\n").write(to: configURL, atomically: true, encoding: .utf8)

        let restoreError = await model.setProjectExposure(skillCanonicalPaths: skills.map(\.canonicalPath), hosts: [.codex], level: .direct)
        XCTAssertNil(restoreError)
        let restored = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(restored.contains("enabled = false"))
        XCTAssertFalse(restored.contains(managed.skillMarkdownPath), "Reefward 自己写的条目应移除")
        XCTAssertTrue(restored.hasSuffix("# 用户写在受管条目后的说明\n"))
        for line in original.components(separatedBy: "\n") where !line.isEmpty {
            XCTAssertTrue(restored.contains(line), "用户内容丢失：\(line)")
        }
    }

    @MainActor
    func testS3_ProjectRowSetsWholeGroupThroughTheWindow() async throws {
        let home = try makeIsolatedHome("group-home")
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["claude", "codex", "pi"] {
            let tool = bin.appendingPathComponent(name)
            try "#!/bin/sh\necho 1.0.0\n".write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        let shop = try makeGitRepo("my-shop", skills: [
            (".agents/skills/publish", "publish", "Publish"),
            (".agents/skills/copy", "copy", "Copy"),
            (".claude/skills/refund", "refund", "Refund"),
        ])
        let blog = try makeProjectDir("blog", skills: [(".agents/skills/new-post", "new-post", "New post")])
        try writeClaudeProjects(home: home, paths: [shop.path, blog.path])
        let hashesBefore = try directoryFileHashes(shop)
        let model = AppModel(
            homeDirectory: home,
            persistence: Persistence(directoryURL: home.appendingPathComponent("Library/Application Support/com.dimon.reefward", isDirectory: true)),
            gitInspector: GitClient(), gitExecutor: GitClient(),
            hostSearchPaths: [bin], hostApplications: []
        )
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        func levels(_ host: AgentHost, _ project: String) -> [String: ExposureLevel] {
            let skills = model.readModel.projectSkillGroups.first { $0.title == project }?.skills ?? []
            return Dictionary(uniqueKeysWithValues: skills.filter { $0.hosts.contains(host) }.map { ($0.displayName, $0.level(for: host)) })
        }
        try await driver.waitFor("项目列出") {
            model.activeRun == nil && model.readModel.projectSkillGroups.count == 2 ? () : nil
        }
        try await driver.press("项目")
        try await driver.press("my-shop，常驻自动")
        try await driver.press("按需搜索")
        try await driver.waitFor("整组按需搜索") {
            levels(.pi, "my-shop") == ["publish": .indexed, "copy": .indexed] ? () : nil
        }
        XCTAssertEqual(levels(.codex, "my-shop"), ["publish": .direct, "copy": .direct], "Codex 不支持的档位保持原样")
        _ = try await driver.waitFor("整组各不相同") { driver.find { $0 == "my-shop，各不相同" } }

        try await driver.press("my-shop，Codex")
        try await driver.waitFor("整组停用 Codex") {
            levels(.codex, "my-shop") == ["publish": .disabled, "copy": .disabled] ? () : nil
        }
        XCTAssertEqual(levels(.pi, "my-shop"), ["publish": .indexed, "copy": .indexed])
        XCTAssertEqual(levels(.pi, "blog"), ["new-post": .direct])
        XCTAssertEqual(levels(.codex, "blog"), ["new-post": .direct])
        XCTAssertEqual(try directoryFileHashes(shop), hashesBefore)
        XCTAssertTrue(try String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8).contains("enabled = false"))
        XCTAssertTrue(FileSystemLegacyResidueHandler().inspect(homeDirectory: home).isEmpty, "本功能写入的停用项不算旧版残留")
    }

    @MainActor
    func testS5_SameNamePersonalAndProjectSkillsStaySeparate() async throws {
        let home = try makeIsolatedHome("s5-home")
        try makePersonalSkill(home: home, relative: ".pi/agent/skills/shared-name", name: "shared-name", desc: "PERSONAL_DESC")
        let proj = try makeProjectDir("proj-same-name", skills: [
            (".agents/skills/shared-name", "shared-name", "PROJECT_DESC"),
        ])
        try writeClaudeProjects(home: home, paths: [proj.path])

        let model = makeAppModel(home: home)
        await model.start()

        let personalHit = model.readModel.personalUnattributedInstallations.first { $0.displayName == "shared-name" }
        let projectHit = model.readModel.projectSkillGroups.first?.skills.first { $0.displayName == "shared-name" }
        XCTAssertNotNil(personalHit)
        XCTAssertNotNil(projectHit)

        let err = await model.setProjectExposure(skillCanonicalPaths: [try XCTUnwrap(projectHit).canonicalPath], hosts: [.pi], level: .manualOnly)
        XCTAssertNil(err)
        XCTAssertTrue(model.readModel.managedSkills.isEmpty, "Modifying project skill must not mutate personal managed skills")
        XCTAssertEqual(
            model.readModel.projectSkillGroups.first?.skills.first { $0.displayName == "shared-name" }?.level(for: .pi),
            .manualOnly
        )
    }

    @MainActor
    func testS6_UnsupportedHostsAndLevelsFailClosedWithReasons() async throws {
        let home = try makeIsolatedHome("s6-home")
        let proj = try makeProjectDir("proj-s6", skills: [
            (".claude/skills/alpha", "alpha", "Alpha"),
            (".agents/skills/beta", "beta", "Beta"),
        ])
        try writeClaudeProjects(home: home, paths: [proj.path])

        let model = makeAppModel(home: home)
        await model.start()
        let beta = try XCTUnwrap(model.readModel.projectSkillGroups.first?.skills.first { $0.displayName == "beta" })

        for host: AgentHost in [.claude, .antigravity] {
            let support = HostProfiles.profile(for: host).projectExposureSupport
            XCTAssertFalse(support.isAnySupported)
            XCTAssertNotNil(support.hostUnsupportedReason)
            let err = await model.setProjectExposure(skillCanonicalPaths: [beta.canonicalPath], hosts: [host], level: .disabled)
            XCTAssertNotNil(err)
        }
        for level: ExposureLevel in [.indexed, .manualOnly] {
            let support = HostProfiles.profile(for: .codex).projectExposureSupport
            XCTAssertFalse(support.supports(level))
            XCTAssertNotNil(support.unsupportedReason(for: level))
            let err = await model.setProjectExposure(skillCanonicalPaths: [beta.canonicalPath], hosts: [.codex], level: level)
            XCTAssertNotNil(err)
        }
    }

    @MainActor
    func testS7_CorruptedHostRecordsWarnWhileManualProjectStillWorks() async throws {
        let home = try makeIsolatedHome("s7-home")
        try "{not valid json".write(to: home.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        let manualProj = try makeProjectDir("manual-proj", skills: [
            (".agents/skills/manual-skill", "manual-skill", "Manual project skill"),
        ])

        let model = makeAppModel(home: home)
        await model.start()
        XCTAssertFalse(model.readModel.projectRecordWarnings.isEmpty)

        _ = await model.addProjectScanRoot(manualProj)
        XCTAssertEqual(model.readModel.projectSkillGroups.map(\.title), ["manual-proj"])
        XCTAssertFalse(model.readModel.projectRecordWarnings.isEmpty)
    }

    @MainActor
    func testUnifiedTitleBarSharesSingleRowWithToolbarControls() async throws {
        let home = try makeIsolatedHome("titlebar-home")
        let proj = try makeProjectDir("my-shop", skills: [
            (".agents/skills/publish", "publish", "把网站发布到线上"),
            (".agents/skills/product-copy", "product-copy", "按店铺口吻写商品文案"),
        ])
        try writeClaudeProjects(home: home, paths: [proj.path])

        let model = makeAppModel(home: home)
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        let window = driver.window

        let personalFrame: NSRect = try await driver.waitFor("顶栏个人按钮就绪") {
            guard window.styleMask.contains(.fullSizeContentView),
                  let button = driver.find({ $0 == "个人" }),
                  let frame = (button as AnyObject).accessibilityFrame?(),
                  frame.width > 0, frame.height > 0 else { return nil }
            return window.convertFromScreen(frame)
        }

        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertNotNil(window.toolbar)
        XCTAssertEqual(window.toolbarStyle, .unified)

        let closeButton = try XCTUnwrap(window.standardWindowButton(.closeButton))
        let zoomButton = try XCTUnwrap(window.standardWindowButton(.zoomButton))
        let closeFrame = try XCTUnwrap(closeButton.superview).convert(closeButton.frame, to: nil)
        let zoomFrame = try XCTUnwrap(zoomButton.superview).convert(zoomButton.frame, to: nil)

        XCTAssertLessThanOrEqual(
            abs(closeFrame.midY - personalFrame.midY),
            12,
            "Traffic lights (midY=\(closeFrame.midY)) and toolbar controls (midY=\(personalFrame.midY)) must share one header row"
        )
        XCTAssertGreaterThanOrEqual(
            personalFrame.minX,
            zoomFrame.maxX,
            "Toolbar controls (minX=\(personalFrame.minX)) must not overlap traffic lights (maxX=\(zoomFrame.maxX))"
        )
    }

    func testCodexTomlEscapingRoundTripsSpecialCharactersAndControlChars() throws {
        let specialPath = "/tmp/proj\nline\rret\ttab\"quote\\slash\u{08}\u{0C}\u{01}\u{1F}\u{7F}/.agents/skills/s/SKILL.md"
        let trailingSlashPath = "/tmp/quote\"and\\trailing\\"
        let normalPath = "/tmp/normal-proj/.agents/skills/alpha/SKILL.md"

        let disabled = CodexProjectConfigAdapter.mergeSkillsConfig(
            "",
            desiredBySkillMd: [
                specialPath: .disabled,
                trailingSlashPath: .disabled,
                normalPath: .disabled,
            ]
        )

        let expectedSpecialLine = "path = \"/tmp/proj\\nline\\rret\\ttab\\\"quote\\\\slash\\b\\f\\u0001\\u001F\\u007F/.agents/skills/s/SKILL.md\""
        let expectedTrailingLine = "path = \"/tmp/quote\\\"and\\\\trailing\\\\\""
        let expectedNormalLine = "path = \"/tmp/normal-proj/.agents/skills/alpha/SKILL.md\""
        let lines = disabled.components(separatedBy: "\n")
        XCTAssertTrue(lines.contains(expectedSpecialLine))
        XCTAssertTrue(lines.contains(expectedTrailingLine))
        XCTAssertTrue(lines.contains(expectedNormalLine))
        for line in lines where line.hasPrefix("path = ") {
            XCTAssertFalse(line.unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F })
        }

        let idempotent = CodexProjectConfigAdapter.mergeSkillsConfig(
            disabled,
            desiredBySkillMd: [
                specialPath: .disabled,
                trailingSlashPath: .disabled,
                normalPath: .disabled,
            ]
        )
        XCTAssertEqual(idempotent, disabled)

        let restored = CodexProjectConfigAdapter.mergeSkillsConfig(
            disabled,
            desiredBySkillMd: [
                specialPath: .direct,
                trailingSlashPath: .direct,
                normalPath: .direct,
            ]
        )
        XCTAssertEqual(restored, "")

        let unicodeUserPath = "/tmp/user\"path\\x\u{1B}\u{1F680}/SKILL.md"
        let userConfig = """
        [[skills.config]]
        path = "/tmp/user\\"path\\\\x\\u001B\\U0001F680/SKILL.md" # keep comment
        enabled = true
        """
        let userDisabled = CodexProjectConfigAdapter.mergeSkillsConfig(
            userConfig,
            desiredBySkillMd: [unicodeUserPath: .disabled]
        )
        XCTAssertTrue(userDisabled.contains("enabled = false"))
        XCTAssertTrue(userDisabled.contains("# keep comment"))
        XCTAssertEqual(userDisabled.components(separatedBy: "[[skills.config]]").count - 1, 1)
    }

    func testPiIndexEscapesYamlFrontmatterAndSanitizesTsvSpecialCharacters() async throws {
        let home = try makeIsolatedHome("pi-escape-home")
        let support = home.appendingPathComponent("Library/Application Support/com.dimon.reefward", isDirectory: true)
        let projectRoot = "/tmp/proj\nname\r\t\"quoted\"\\slash\u{07}"
        let skillDir = "\(projectRoot)/.agents/skills/alpha"
        let skillMdPath = "\(skillDir)/SKILL.md"
        let target = ProjectSkillTarget(
            projectRoot: projectRoot,
            canonicalSkillPath: skillDir,
            skillMarkdownPath: skillMdPath,
            name: "alpha\tname\nnext",
            description: "desc\r\nwith\ttab\u{1B}",
            hosts: [.pi]
        )
        let claim = ProjectVisibilityClaim(
            canonicalSkillPath: skillDir,
            host: .pi,
            exposureLevel: .indexed
        )

        let reconciler = FileSystemProjectExposureReconciler()
        let report = try await reconciler.reconcile(
            claims: [claim],
            projectSkills: [target],
            homeDirectory: home,
            supportDirectory: support
        )
        XCTAssertGreaterThan(report.writeOperationsCount, 0)

        let hash = SHA256.hash(data: Data(projectRoot.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let indexDir = support.appendingPathComponent("project-indexes/pi/\(hash)", isDirectory: true)

        let catalog = try String(contentsOf: indexDir.appendingPathComponent("catalog.tsv"), encoding: .utf8)
        let catalogLines = catalog.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(catalogLines.count, 2)
        XCTAssertEqual(catalogLines[0], "name\tdescription\tskill_md_path")
        let columns = catalogLines[1].split(separator: "\t", omittingEmptySubsequences: false)
        XCTAssertEqual(columns.count, 3)
        XCTAssertEqual(String(columns[0]), "alpha name next")
        XCTAssertEqual(String(columns[1]), "desc with tab")
        XCTAssertFalse(String(columns[2]).unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F })

        let skillMd = try String(contentsOf: indexDir.appendingPathComponent("SKILL.md"), encoding: .utf8)
        let mdLines = skillMd.components(separatedBy: "\n")
        XCTAssertEqual(mdLines[0], "---")
        XCTAssertEqual(mdLines[1], "name: reefward-project-index")
        XCTAssertTrue(mdLines[2].hasPrefix("description: \""))
        XCTAssertTrue(mdLines[2].hasSuffix("\""))
        XCTAssertTrue(mdLines[2].contains("\\\"quoted\\\"\\\\slash"))
        XCTAssertFalse(mdLines[2].unicodeScalars.contains { $0.value <= 0x1F || $0.value == 0x7F })
        XCTAssertEqual(mdLines[3], "---")
    }

    private func makeIsolatedHome(_ name: String) throws -> URL {
        let dir = temporaryRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeProjectDir(_ name: String, skills: [(String, String, String)]) throws -> URL {
        let dir = temporaryRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (rel, skillName, desc) in skills {
            let skillDir = dir.appendingPathComponent(rel, isDirectory: true)
            try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
            try "---\nname: \(skillName)\ndescription: \(desc)\n---\n# \(skillName)\nBODY_OF_\(desc)\n"
                .write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        return dir
    }

    private func makeGitRepo(_ name: String, skills: [(String, String, String)]) throws -> URL {
        let dir = try makeProjectDir(name, skills: skills)
        try "initial\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(["init", "-q"], at: dir)
        try runGit(["config", "user.email", "test@reefward.local"], at: dir)
        try runGit(["config", "user.name", "Reefward Test"], at: dir)
        try runGit(["add", "."], at: dir)
        try runGit(["commit", "-q", "-m", "init"], at: dir)
        return dir
    }

    private func makePersonalSkill(home: URL, relative: String, name: String, desc: String) throws {
        let dir = home.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: \(desc)\n---\nPersonal body\n"
            .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    private func writeClaudeProjects(home: URL, paths: [String]) throws {
        var projects: [String: [String: Any]] = [:]
        for p in paths { projects[p] = [:] }
        let data = try JSONSerialization.data(withJSONObject: ["projects": projects], options: [.prettyPrinted])
        try data.write(to: home.appendingPathComponent(".claude.json"))
    }

    private func writeCodexConfig(home: URL, projectPaths: [String], extraTail: String = "") throws {
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let lines = projectPaths.map { "[projects.\"\($0)\"]\ntrust_level = \"trusted\"\n" }.joined(separator: "\n")
        try (lines + extraTail).write(to: codexDir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    }

    @MainActor
    private func makeAppModel(home: URL) -> AppModel {
        let support = home.appendingPathComponent("Library/Application Support/com.dimon.reefward", isDirectory: true)
        return AppModel(
            homeDirectory: home,
            persistence: Persistence(directoryURL: support),
            gitInspector: GitClient(),
            gitExecutor: GitClient(),
            hostSearchPaths: [],
            hostApplications: []
        )
    }

    private func runGit(_ args: [String], at dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
    }

    private func gitStatusPorcelain(at dir: URL) throws -> String {
        try runProcess("/usr/bin/git", args: ["status", "--porcelain"], cwd: dir, env: [:])
    }

    private func directoryFileHashes(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            let rel = url.path.replacingOccurrences(of: root.path + "/", with: "")
            if rel == ".git" || rel.hasPrefix(".git/") { continue }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let data = try Data(contentsOf: url)
            result[rel] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }
}

private var nodeBins: [String] {
    let nodeVersions = "\(NSHomeDirectory())/.nvm/versions/node"
    return ((try? FileManager.default.contentsOfDirectory(atPath: nodeVersions)) ?? [])
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        .map { "\(nodeVersions)/\($0)/bin" }
}

private func resolveExecutable(_ name: String) -> String? {
    let home = NSHomeDirectory()
    return (["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + nodeBins)
        .map { "\($0)/\(name)" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

private func runProcess(_ executable: String, args: [String], cwd: URL, env: [String: String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    p.currentDirectoryURL = cwd
    if !env.isEmpty {
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in env { merged[k] = v }
        p.environment = merged
    }
    let out = Pipe()
    p.standardOutput = out
    p.standardInput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    return String(decoding: data, as: UTF8.self)
}

private final class PiReadback {
    private let binary: String
    private let home: URL
    private let capture: URL
    private let server = Process()

    init?(home: URL, scratch: URL) throws {
        guard let binary = resolveExecutable("pi") else { return nil }
        self.binary = binary
        self.home = home
        capture = scratch.appendingPathComponent("pi-capture.txt")
        let script = """
        import sys
        from http.server import BaseHTTPRequestHandler, HTTPServer
        class H(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                open(sys.argv[1], "ab").write(body)
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"error":{"message":"probe_done","type":"invalid_request_error"}}')
            def log_message(self, *a): pass
        s = HTTPServer(("127.0.0.1", 0), H)
        print(s.server_address[1], flush=True)
        s.serve_forever()
        """
        let out = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-c", script, capture.path]
        server.standardOutput = out
        try server.run()
        let port = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let agent = home.appendingPathComponent(".pi/agent", isDirectory: true)
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        try """
        {"providers":{"mock":{"baseUrl":"http://127.0.0.1:\(port)/v1","api":"openai-completions","apiKey":"MOCK_KEY",
        "models":[{"id":"mock-1","name":"Mock 1","reasoning":false,"input":["text"],
        "cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0},"contextWindow":32000,"maxTokens":4096}]}}}
        """.write(to: agent.appendingPathComponent("models.json"), atomically: true, encoding: .utf8)
        try #"{"defaultProjectTrust":"always","defaultProvider":"mock","defaultModel":"mock-1"}"#
            .write(to: agent.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
    }

    func request(in cwd: URL, _ prompt: String) throws -> String {
        try Data().write(to: capture)
        let binDirectory = URL(fileURLWithPath: binary).deletingLastPathComponent().path
        let searchPaths = nodeBins + [binDirectory, "/usr/bin", "/bin"]
        _ = try runProcess(
            binary, args: ["-p", "--no-session", "--provider", "mock", "--model", "mock-1", prompt],
            cwd: cwd, env: [
                "HOME": home.path,
                "PI_CODING_AGENT_DIR": home.appendingPathComponent(".pi/agent").path,
                "MOCK_KEY": "test-key",
                "PATH": searchPaths.joined(separator: ":"),
            ]
        )
        return String(decoding: try Data(contentsOf: capture), as: UTF8.self)
    }

    func stop() { server.terminate() }
}
