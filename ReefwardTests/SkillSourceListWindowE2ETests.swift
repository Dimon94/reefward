import AppKit
import SwiftUI
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSourceListFirstChangeTakesOverWithoutPanel() async throws {
        let fixture = try makeFixture()
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        try fixture.link(original.deletingLastPathComponent(), at: fixture.projection(.claude, "alpha"))
        let (model, driver) = try await openSourceList(fixture, installed: ["claude", "codex"])
        defer { driver.close() }
        let bytes = try Data(contentsOf: original)

        try await driver.setLevel("仅手动", from: "常驻自动")
        try await driver.waitFor("改档生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: fixture.localIdentity("alpha")) != nil ? () : nil
        }

        let managed = try XCTUnwrap(model.readModel.managedSkill(for: fixture.localIdentity("alpha")))
        XCTAssertEqual(managed.levelsByHost, [.claude: .manualOnly])
        XCTAssertEqual(managed.conflicts, [])
        XCTAssertNil(driver.window.attachedSheet)
        XCTAssertNil(driver.find { $0 == "继续" })
        XCTAssertTrue(try fixture.text(fixture.projection(.claude, "alpha").appendingPathComponent("SKILL.md"))
            .contains("disable-model-invocation: true"))
        XCTAssertThrowsError(try fixture.linkTarget(fixture.projection(.claude, "alpha")))
        XCTAssertFalse(fixture.exists(fixture.index(.claude, "SKILL.md")))
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")
    }

    @MainActor
    func testSourceListAsksOnceBeforeChangingSharedEntry() async throws {
        let fixture = try makeFixture()
        let shared = fixture.home.appendingPathComponent(".agents/skills/alpha")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        let (model, driver) = try await openSourceList(fixture, installed: ["codex"])
        defer { driver.close() }
        let link = try fixture.linkTarget(shared)

        try await driver.setLevel("仅手动", from: "常驻自动")
        try await driver.press("取消")
        XCTAssertFalse(fixture.exists(fixture.registry))
        XCTAssertFalse(fixture.exists(fixture.projection(.codex, "alpha")))
        try await driver.waitFor("档位不变") { driver.find { $0.hasSuffix("，常驻自动") } }

        try await driver.setLevel("仅手动", from: "常驻自动")
        try await driver.press("继续")
        try await driver.waitFor("同意后生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: fixture.localIdentity("alpha")) != nil ? () : nil
        }
        XCTAssertEqual(model.readModel.managedSkill(for: fixture.localIdentity("alpha"))?.levelsByHost, [.codex: .manualOnly])
        XCTAssertTrue(fixture.exists(fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md")))
        XCTAssertFalse(fixture.exists(fixture.projection(.pi, "alpha")))
        XCTAssertEqual(try fixture.linkTarget(shared), link)

        try await driver.setLevel("按需搜索", from: "仅手动")
        try await driver.waitFor("再次改档不询问") {
            model.activeRun == nil &&
                model.readModel.managedSkill(for: fixture.localIdentity("alpha"))?.levelsByHost == [.codex: .indexed] ? () : nil
        }
        XCTAssertNil(driver.find { $0 == "继续" })
        XCTAssertNil(model.pendingExposureChange)
        XCTAssertTrue(fixture.exists(fixture.index(.codex, "SKILL.md")))
    }

    @MainActor
    func testSourceListHostToggleRestoresPreviousLevel() async throws {
        let fixture = try makeFixture()
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: fixture.projection(.claude, "alpha"))
        let (model, driver) = try await openSourceList(fixture, installed: ["claude"])
        defer { driver.close() }
        let alpha = fixture.localIdentity("alpha")
        let entry = fixture.projection(.claude, "alpha").appendingPathComponent("SKILL.md")

        try await driver.press { $0.hasSuffix("，Claude Code") }
        try await driver.waitFor("停用生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost == [.claude: .disabled] ? () : nil
        }
        XCTAssertFalse(fixture.exists(entry))
        try await driver.press { $0.hasSuffix("，Claude Code") }
        try await driver.waitFor("恢复原档") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost == [.claude: .direct] ? () : nil
        }
        XCTAssertTrue(fixture.exists(entry))
        XCTAssertTrue(fixture.exists(fixture.checkout.appendingPathComponent("alpha/SKILL.md")))
    }

    @MainActor
    func testSourceListRemoveKeepsBlockedSkillAndUndoRestoresLevel() async throws {
        let fixture = try makeFixture()
        for skill in ["alpha", "beta"] {
            try fixture.link(fixture.checkout.appendingPathComponent(skill), at: fixture.projection(.claude, skill))
        }
        let (model, driver) = try await openSourceList(fixture, installed: ["claude"])
        defer { driver.close() }
        let (alpha, beta) = (fixture.localIdentity("alpha"), fixture.localIdentity("beta"))
        try await driver.setLevel("仅手动", from: "常驻自动")
        try await driver.waitFor("组内一致") {
            model.activeRun == nil && [alpha, beta].allSatisfy {
                model.readModel.managedSkill(for: $0)?.levelsByHost == [.claude: .manualOnly]
            } ? () : nil
        }
        let residue = fixture.projection(.pi, "beta")
        try FileManager.default.createDirectory(at: residue.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.projection(.claude, "beta"), to: residue)

        try await driver.press { $0.hasPrefix("展开 ") }
        try await driver.press { $0.hasPrefix("移除 ") }
        _ = try await driver.element("没有移除。", exact: false)
        XCTAssertNil(model.readModel.managedSkill(for: alpha))
        XCTAssertFalse(fixture.exists(fixture.projection(.claude, "alpha")))
        XCTAssertEqual(model.readModel.managedSkill(for: beta)?.levelsByHost, [.claude: .manualOnly])
        XCTAssertTrue(fixture.exists(fixture.projection(.claude, "beta").appendingPathComponent("SKILL.md")))
        XCTAssertTrue(fixture.exists(fixture.checkout.appendingPathComponent("alpha/SKILL.md")))

        try await driver.press("撤销")
        try await driver.waitFor("撤销后恢复原档") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost == [.claude: .manualOnly] ? () : nil
        }
        XCTAssertTrue(try fixture.text(fixture.projection(.claude, "alpha").appendingPathComponent("SKILL.md"))
            .contains("disable-model-invocation: true"))
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], at: fixture.checkout), "")
    }

    @MainActor
    private func openSourceList(
        _ fixture: Fixture, installed commands: [String]
    ) async throws -> (AppModel, SkillSurfaceWindowDriver) {
        for command in commands { try fixture.install(command) }
        let model = fixture.model()
        await model.start()
        let driver = SkillSurfaceWindowDriver(rootView: SkillSourceList(model: model))
        _ = try await driver.waitFor("技能行") { driver.find { $0.hasSuffix("，常驻自动") } }
        return (model, driver)
    }
}

extension ControlPlaneE2ETests.Fixture {
    func install(_ command: String) throws {
        let url = home.appendingPathComponent(".local/bin/\(command)")
        try write("#!/bin/sh\n", at: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}

extension UpdateBatchE2ETests {
    func testSourceListUpdateAllAdvancesOnlySafeSource() async throws {
        let fixture = try makeFixture()
        let ready = try fixture.repository("a-ready")
        let dirty = try fixture.repository("b-dirty")
        let fork = try fixture.repository("c-fork")
        let target = try fixture.advance(ready, revision: "V2")
        for repo in [dirty, fork] { _ = try fixture.advance(repo, revision: "V2") }
        try fixture.disk.write("keep", at: dirty.local.appendingPathComponent("scratch.txt"))
        try fixture.disk.write("local", at: fork.local.appendingPathComponent("fork.txt"))
        try fixture.disk.commit("local", at: fork.local)
        let forkHead = try fixture.head(fork)
        await fixture.check([ready, dirty, fork])
        let (model, driver) = try await openSourceList(fixture, git: BatchGitAdapter())
        defer { driver.close() }

        _ = try await driver.element("不会更新：有未提交改动", exact: false)
        _ = try await driver.element("不会更新：本地与上游已分叉", exact: false)
        try await driver.press("全部更新")
        try await driver.waitFor("更新完成") { model.updateBatchResult != nil && model.activeRun == nil ? () : nil }

        XCTAssertNil(driver.window.attachedSheet)
        XCTAssertEqual(try fixture.head(ready), target)
        XCTAssertEqual(try fixture.head(dirty), dirty.initial)
        XCTAssertEqual(try fixture.disk.text(dirty.local.appendingPathComponent("scratch.txt")), "keep")
        XCTAssertEqual(try fixture.head(fork), forkHead)
        try await driver.waitFor("没有可更新来源") { driver.find { $0 == "全部更新" } == nil ? () : nil }
    }

    func testSourceListUpdateSkipsSourcesChangedAfterClick() async throws {
        let fixture = try makeFixture()
        let moved = try fixture.repository("a-moved")
        let edited = try fixture.repository("b-edited")
        let ready = try fixture.repository("c-ready")
        for repo in [moved, edited] { _ = try fixture.advance(repo, revision: "V2") }
        let target = try fixture.advance(ready, revision: "V2")
        await fixture.check([moved, edited, ready])
        let git = BatchGitAdapter()
        let (model, driver) = try await openSourceList(fixture, git: git)
        defer { driver.close() }

        await git.pause(.fetch, at: moved.local.path)
        try await driver.press("全部更新")
        await git.waitForPause()
        _ = try fixture.advance(moved, revision: "V3")
        try fixture.disk.write("keep", at: edited.local.appendingPathComponent("scratch.txt"))
        await git.resume()
        try await driver.waitFor("更新完成") { model.updateBatchResult != nil && model.activeRun == nil ? () : nil }

        XCTAssertEqual(try fixture.head(moved), moved.initial)
        XCTAssertEqual(try fixture.head(edited), edited.initial)
        XCTAssertEqual(try fixture.disk.text(edited.local.appendingPathComponent("scratch.txt")), "keep")
        XCTAssertEqual(try fixture.head(ready), target)
        _ = try await driver.element("没有更新：远端又有新版本", exact: false)
        _ = try await driver.element("没有更新：有未提交改动", exact: false)
    }

    func testSourceListQueuesLevelChangeDuringCheck() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("alpha")
        let git = BatchGitAdapter()
        let (model, driver) = try await openSourceList(fixture, git: git)
        defer { driver.close() }
        let alpha = fixture.identity(repo, model: model)

        await git.pause(.fetch, at: repo.local.path)
        try await driver.press("检查更新")
        await git.waitForPause()
        try await driver.setLevel("仅手动", from: "常驻自动")
        _ = try await driver.waitFor("显示等待") { driver.find { $0.hasSuffix("，等待中") } }
        XCTAssertEqual(model.activeRun, .check)
        XCTAssertNil(model.readModel.managedSkill(for: alpha))
        await git.resume()
        try await driver.waitFor("检查后生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost == [.claude: .manualOnly] ? () : nil
        }
        XCTAssertNotNil(model.checkRunSummary)
        _ = try await driver.waitFor("显示新档位") { driver.find { $0.hasSuffix("，仅手动") } }
    }

    func testMainWindowChecksOnceOnlyAfterADay() async throws {
        let fixture = try makeFixture()
        let repo = try fixture.repository("alpha")
        try fixture.disk.install("claude")
        let first = fixture.model()
        await first.start()
        await first.checkNow()
        XCTAssertNotNil(first.checkRunSummary)
        let checked = Date()

        for (hours, expected) in [(23.0, [String]()), (25.0, [repo.local.path])] {
            let git = BatchGitAdapter()
            let model = fixture.model(git: git, now: { checked.addingTimeInterval(hours * 60 * 60) })
            let driver = SkillSurfaceWindowDriver(model: model)
            _ = try await driver.waitFor("技能行") { driver.find { $0.hasSuffix("，常驻自动") } }
            if !expected.isEmpty {
                try await driver.waitFor("自动检查完成") { model.checkRunSummary != nil && model.activeRun == nil ? () : nil }
            }
            try await Task.sleep(for: .milliseconds(500))
            let opened = await git.fetches
            XCTAssertEqual(opened, expected, "距上次检查 \(hours) 小时")
            driver.close()
            try await Task.sleep(for: .milliseconds(500))
            let closed = await git.fetches
            XCTAssertEqual(closed, expected, "关窗后没有新检查")
        }
    }

    func testMainWindowWithoutDeveloperToolsStillChangesLevel() async throws {
        actor Tools {
            var installed = false
            func install() { installed = true }
        }
        let fixture = try makeFixture()
        let repo = try fixture.repository("alpha")
        try fixture.disk.install("claude")
        let tools = Tools()
        let git = BatchGitAdapter()
        let model = fixture.model(git: git, hasDeveloperTools: { await tools.installed })
        let driver = SkillSurfaceWindowDriver(model: model)
        defer { driver.close() }

        _ = try await driver.element(DeveloperTools.requirement)
        _ = try await driver.element("安装 Apple 命令行工具")
        XCTAssertFalse(model.canStartCheckRun)
        XCTAssertNil(driver.find { $0.contains("不会更新") || $0.contains("没有更新") })
        try await driver.setLevel("仅手动", from: "常驻自动")
        try await driver.waitFor("缺少工具时改档生效") {
            model.activeRun == nil && model.readModel.managedSkill(
                for: fixture.identity(repo, model: model))?.levelsByHost == [.claude: .manualOnly] ? () : nil
        }
        let before = await git.fetches
        XCTAssertEqual(before, [])

        await tools.install()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await driver.waitFor("安装后提示消失并检查一次") {
            driver.find { $0 == DeveloperTools.requirement } == nil && model.checkRunSummary != nil ? () : nil
        }
        let after = await git.fetches
        XCTAssertEqual(after, [repo.local.path])
    }

    private func openSourceList(
        _ fixture: UpdateBatchFixture, git: BatchGitAdapter
    ) async throws -> (AppModel, SkillSurfaceWindowDriver) {
        try fixture.disk.install("claude")
        let model = fixture.model(git: git)
        await model.start()
        let driver = SkillSurfaceWindowDriver(rootView: SkillSourceList(model: model))
        _ = try await driver.waitFor("技能行") { driver.find { $0.hasSuffix("，常驻自动") } }
        return (model, driver)
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testSourceListCachesPublicGitHubAvatarAndSkipsPrivateAndOffline() async throws {
        let disk = try makeFixture()
        try disk.install("claude")

        func makeRepo(_ name: String, remote: String, skill: String) throws -> URL {
            let dir = disk.directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = try disk.git(["init"], at: dir)
            _ = try disk.git(["remote", "add", "origin", remote], at: dir)
            try disk.writeSkill(skill, at: dir.appendingPathComponent("\(skill)/SKILL.md"))
            try disk.link(dir.appendingPathComponent(skill), at: disk.projection(.claude, skill))
            return dir
        }

        _ = try makeRepo("pub", remote: "https://github.com/octocat/public-skills.git", skill: "pub-skill")
        _ = try makeRepo("priv", remote: "git@github.com:secretorg/private-skills.git", skill: "priv-skill")
        _ = try makeRepo("gitlab", remote: "https://gitlab.com/team/other-skills.git", skill: "gl-skill")
        _ = try makeRepo("offline", remote: "https://github.com/offlineorg/offline-skills.git", skill: "off-skill")

        let pngData: Data = {
            let image = NSImage(size: NSSize(width: 8, height: 8))
            image.lockFocus()
            NSColor.systemBlue.setFill()
            NSRect(x: 0, y: 0, width: 8, height: 8).fill()
            image.unlockFocus()
            let tiff = image.tiffRepresentation!
            return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
        }()

        actor RequestLog {
            var owners: [String] = []
            func record(_ owner: String) { owners.append(owner) }
        }
        let log = RequestLog()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        var currentDate = baseDate
        let publicKeys: Set<SkillSourceKey> = [
            .remoteURL("github.com/octocat/public-skills"),
            .remoteURL("github.com/offlineorg/offline-skills")
        ]

        func makeModel() -> AppModel {
            AppModel(
                personalRoots: [disk.home.appendingPathComponent(".claude/skills").path],
                homeDirectory: disk.home,
                persistence: Persistence(directoryURL: disk.directory.appendingPathComponent("support")),
                gitInspector: GitClient(),
                gitExecutor: GitClient(),
                hostSearchPaths: [disk.home.appendingPathComponent("bin")],
                hostApplications: [disk.home.appendingPathComponent("Applications")],
                now: { currentDate },
                hasDeveloperTools: { true },
                fetchAvatar: { owner in
                    await log.record(owner)
                    return owner == "octocat" ? pngData : nil
                },
                isPublicGitHubSource: { publicKeys.contains($0) }
            )
        }

        let firstModel = makeModel()
        let firstDriver = SkillSurfaceWindowDriver(rootView: ContentView(model: firstModel))
        _ = try await firstDriver.waitFor("公开 GitHub 头像加载") {
            firstDriver.find { $0.contains("头像") }
        }
        _ = try await firstDriver.waitFor("断网与非公开首字母") {
            firstDriver.find { $0.contains("首字母") }
        }
        firstDriver.close()

        let firstRequests = await log.owners
        XCTAssertEqual(firstRequests.filter { $0 == "octocat" }.count, 1)
        XCTAssertFalse(firstRequests.contains("secretorg"))
        XCTAssertFalse(firstRequests.contains("team"))

        currentDate = baseDate.addingTimeInterval(3 * 24 * 60 * 60)
        let secondModel = makeModel()
        let secondDriver = SkillSurfaceWindowDriver(rootView: ContentView(model: secondModel))
        _ = try await secondDriver.waitFor("7 天内命中本地缓存显示头像") {
            secondDriver.find { $0.contains("头像") }
        }
        secondDriver.close()

        let secondRequests = await log.owners
        XCTAssertEqual(secondRequests.filter { $0 == "octocat" }.count, 1)
        XCTAssertFalse(secondRequests.contains("secretorg"))
    }

    @MainActor
    func testSourceListS1S4S14S15S16S17S18S19() async throws {
        let previousSchemes = SkillSourceKey.setAllowedSchemesForTesting(["https", "ssh", "file"])
        defer { _ = SkillSourceKey.setAllowedSchemesForTesting(previousSchemes) }
        let fixture = UpdateBatchFixture(disk: try makeFixture())
        let disk = fixture.disk
        try disk.install("claude")
        try disk.install("codex")
        let repo = try fixture.repository("combo", skills: ["alpha", "beta"])
        try disk.link(repo.local.appendingPathComponent("alpha"), at: disk.projection(.codex, "alpha"))

        let model = fixture.model()
        await model.start()
        let alpha = try XCTUnwrap(model.readModel.sources.flatMap(\.skills).first { $0.displayName == "alpha" }?.id)
        let beta = try XCTUnwrap(model.readModel.sources.flatMap(\.skills).first { $0.displayName == "beta" }?.id)
        _ = await model.changeExposure([alpha: [.claude: .direct, .codex: .indexed], beta: [.claude: .manualOnly]], sharedEntryApproved: true)
        _ = await model.setExposureLevel(.manualOnly, for: alpha, host: .pi)
        let sourceTitle = try XCTUnwrap(model.readModel.sourceItem(for: alpha.sourceKey)?.displayName)

        let driver = SkillSurfaceWindowDriver(rootView: ContentView(model: model))
        defer { driver.close() }

        _ = try await driver.waitFor("S1 首屏来源与搜索") {
            driver.find { $0 == "检查更新" } != nil && driver.find { $0 == "添加" } != nil ? () : nil
        }
        XCTAssertNil(driver.find { $0.contains("接管") || $0.contains("检出") || $0.contains("投影") })

        _ = try await driver.waitFor("S14 只显示已安装的两个宿主，隐藏 Pi") {
            let hasClaude = driver.find { $0 == "\(sourceTitle)，Claude Code" } != nil
            let hasCodex = driver.find { $0 == "\(sourceTitle)，Codex" } != nil
            let hasPi = driver.find { $0 == "\(sourceTitle)，Pi" } != nil
            return (hasClaude && hasCodex && !hasPi) ? () : nil
        }
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost[.pi], .manualOnly)

        _ = try await driver.waitFor("S4 来源行混合态") {
            driver.find { $0 == "\(sourceTitle)，各不相同" } != nil ? () : nil
        }
        let codexToggle = try XCTUnwrap(driver.find { $0 == "\(sourceTitle)，Codex" })
        XCTAssertEqual(codexToggle.value(forKey: "accessibilityValue") as? String, "部分启用")

        try await driver.setLevel("按需搜索", from: "各不相同")
        _ = try await driver.waitFor("S4 来源行统一改档生效") {
            model.activeRun == nil
                && model.readModel.managedSkill(for: alpha)?.levelsByHost[.claude] == .indexed
                && model.readModel.managedSkill(for: beta)?.levelsByHost[.claude] == .indexed ? () : nil
        }
        XCTAssertEqual(model.readModel.managedSkill(for: alpha)?.levelsByHost[.pi], .manualOnly)

        try await driver.press("\(sourceTitle)，按需搜索")
        _ = try await driver.element("四种用法怎么选？")
        XCTAssertNil(driver.find { $0.contains("建议") })
        try await driver.press("四种用法怎么选？")
        _ = try await driver.element("四种用法")
        try await driver.press("知道了")

        let customSkill = disk.home.appendingPathComponent(".claude/skills/my-own-skill/SKILL.md")
        try disk.writeSkill("my-own-skill", at: customSkill)
        await model.rescan()
        _ = try await driver.waitFor("S15 个人目录新建技能自动列出") {
            driver.find { $0 == "更多操作 my-own-skill" } != nil ? () : nil
        }

        let projectDir = disk.directory.appendingPathComponent("demo-project")
        let projectSkill = projectDir.appendingPathComponent(".claude/skills/alpha/SKILL.md")
        try disk.writeSkill("alpha", at: projectSkill)
        let projectBytes = try Data(contentsOf: projectSkill)
        await model.addProjectScanRoot(projectDir)
        _ = try await driver.waitFor("S16 项目技能按项目只读分组列出") {
            driver.find { $0.contains("demo-project") && $0.contains("只读") } != nil ? () : nil
        }
        XCTAssertNotNil(model.readModel.managedSkill(for: alpha))
        let rootCanonical = try XCTUnwrap(model.readModel.projectScanRoots.first?.canonicalPath)
        await model.removeProjectScanRoot(canonicalPath: rootCanonical)
        _ = try await driver.waitFor("S16 移除项目文件夹后分组消失") {
            driver.find { $0.contains("demo-project") && $0.contains("只读") } == nil ? () : nil
        }
        XCTAssertEqual(try Data(contentsOf: projectSkill), projectBytes)

        driver.window.setContentSize(NSSize(width: 860, height: 560))
        driver.host.frame = NSRect(x: 0, y: 0, width: 860, height: 560)
        driver.host.layoutSubtreeIfNeeded()
        XCTAssertNotNil(driver.find { $0 == "检查更新" })
        XCTAssertNotNil(driver.find { $0 == "添加" })
    }

    @MainActor
    func testUnifiedAddSourceAcceptsAllFormatsAndPreservesInvalidInput() async throws {
        let disk = try makeFixture()
        try disk.install("claude")
        let localFolder = disk.directory.appendingPathComponent("local-folder-source")
        try disk.writeSkill("local-only-skill", at: localFolder.appendingPathComponent("SKILL.md"))

        let templateRepo = disk.directory.appendingPathComponent("remote-template")
        try FileManager.default.createDirectory(at: templateRepo, withIntermediateDirectories: true)
        _ = try disk.git(["init", "-b", "main"], at: templateRepo)
        try disk.writeSkill("remote-skill", at: templateRepo.appendingPathComponent("remote-skill/SKILL.md"))
        try disk.commit("Add remote skill", at: templateRepo)

        struct StubAddGitExecutor: GitExecuting {
            let template: URL
            func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {}
            func fastForward(to targetSHA: String, at checkoutPath: String) async throws {}
            func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout {
                if address.url.host == "example.invalid" {
                    throw PublicCheckoutError.unreachable
                }
                let name = UUID().uuidString
                let previews = directory.appendingPathComponent("SourcePreviews")
                let sources = directory.appendingPathComponent("Sources")
                let temp = previews.appendingPathComponent(name)
                let staged = try StagedCheckout(temporary: temp, destination: sources.appendingPathComponent(name))
                for item in try FileManager.default.contentsOfDirectory(atPath: template.path) {
                    try FileManager.default.copyItem(
                        at: template.appendingPathComponent(item),
                        to: staged.temporary.appendingPathComponent(item)
                    )
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                process.currentDirectoryURL = staged.temporary
                process.arguments = ["remote", "add", "origin", address.url.absoluteString]
                try process.run()
                process.waitUntilExit()
                return staged
            }
        }

        let supportDir = disk.directory.appendingPathComponent("support")
        let model = AppModel(
            personalRoots: [disk.home.appendingPathComponent(".claude/skills").path],
            homeDirectory: disk.home,
            persistence: Persistence(directoryURL: supportDir),
            gitInspector: GitClient(),
            gitExecutor: StubAddGitExecutor(template: templateRepo),
            hostSearchPaths: [disk.home.appendingPathComponent("bin")],
            hostApplications: [disk.home.appendingPathComponent("Applications")],
            hasDeveloperTools: { true }
        )
        await model.start()

        let driver = SkillSurfaceWindowDriver(rootView: ContentView(model: model))
        defer { driver.close() }
        try await driver.press("添加")
        _ = try await driver.element("预览")

        func findTextField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for sub in view.subviews {
                if let found = findTextField(sub) { return found }
            }
            return nil
        }

        func setInput(_ value: String) async throws -> NSTextField {
            let sheetView = try XCTUnwrap(driver.window.attachedSheet?.contentView)
            let field = try XCTUnwrap(findTextField(sheetView))
            field.window?.makeFirstResponder(field)
            field.stringValue = value
            let note = Notification(name: NSControl.textDidChangeNotification, object: field)
            field.delegate?.controlTextDidChange?(note)
            NotificationCenter.default.post(note)
            try await Task.sleep(for: .milliseconds(80))
            return field
        }

        for validInput in [
            "https://github.com/octocat/hello-skills.git",
            "https://gitlab.com/team/skills.git",
            "octocat/hello-skills"
        ] {
            _ = try await setInput(validInput)
            try await driver.press("预览")
            _ = try await driver.element("选择 remote-skill")
        }

        _ = try await setInput(localFolder.path)
        try await driver.press("预览")
        _ = try await driver.element("选择 local-only-skill")

        let sourcesDir = supportDir.appendingPathComponent("Sources")
        let invalidInput = "not a valid url"
        let invalidField = try await setInput(invalidInput)
        try await driver.press("预览")
        _ = try await driver.element("请输入不含凭据的公开 HTTPS Git 仓库地址", exact: false)
        XCTAssertEqual(invalidField.stringValue, invalidInput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourcesDir.path))

        let unreachableInput = "https://example.invalid/missing/repo.git"
        let unreachableField = try await setInput(unreachableInput)
        try await driver.press("预览")
        _ = try await driver.element("无法匿名读取仓库", exact: false)
        XCTAssertEqual(unreachableField.stringValue, unreachableInput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourcesDir.path))

        let client = GitClient()
        XCTAssertEqual(client.timeoutSeconds, 3)
        XCTAssertEqual(client.networkTimeoutSeconds, 30)
    }

    @MainActor
    func testSourceListDisabledButtonsIgnoreReturnAndSpaceUntilEnabled() async throws {
        let previousSchemes = SkillSourceKey.setAllowedSchemesForTesting(["https", "ssh", "file"])
        defer { _ = SkillSourceKey.setAllowedSchemesForTesting(previousSchemes) }
        let fixture = UpdateBatchFixture(disk: try makeFixture())
        let disk = fixture.disk
        try disk.install("claude")
        let repo = try fixture.repository("kb-repo", skills: ["alpha"])
        let git = BatchGitAdapter()
        let model = fixture.model(git: git)
        await model.start()
        let alpha = try XCTUnwrap(model.readModel.sources.flatMap(\.skills).first { $0.displayName == "alpha" }?.id)
        _ = await model.changeExposure([alpha: [.claude: .indexed]], sharedEntryApproved: true)
        let sourceTitle = try XCTUnwrap(model.readModel.sourceItem(for: alpha.sourceKey)?.displayName)

        let driver = SkillSurfaceWindowDriver(rootView: ContentView(model: model))
        defer { driver.close() }
        try await driver.press("展开 \(sourceTitle)")
        _ = try await driver.element("移除 \(sourceTitle)")

        func sendKey(_ characters: String, keyCode: UInt16) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: driver.window.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                ))
                driver.window.sendEvent(event)
            }
        }

        func focusButton(_ label: String) async throws -> NSObject {
            let control = try await driver.waitFor("启用 \(label)") { () -> NSObject? in
                guard let candidate = driver.find({ $0 == label }),
                      (candidate as AnyObject).isAccessibilityEnabled?() == true else { return nil }
                return candidate
            }
            (control as AnyObject).setAccessibilityFocused?(true)
            _ = try await driver.waitFor("聚焦 \(label)") {
                (control as AnyObject).isAccessibilityFocused?() == true ? () : nil
            }
            return control
        }

        _ = try await focusButton("移除 \(sourceTitle)")

        await git.pause(.fetch, at: repo.local.path)
        let checkTask = Task { await model.checkNow() }
        await git.waitForPause()
        XCTAssertEqual(model.activeRun, .check)

        let disabledRemove = try await driver.element("移除 \(sourceTitle)")
        XCTAssertEqual((disabledRemove as AnyObject).isAccessibilityEnabled?(), false)
        for (chars, code) in [("\r", UInt16(36)), (" ", UInt16(49))] {
            try sendKey(chars, keyCode: code)
            try await Task.sleep(for: .milliseconds(80))
        }

        await git.resume()
        await checkTask.value
        _ = try await driver.waitFor("检查结束移除重新启用") { () -> NSObject? in
            guard model.activeRun == nil,
                  let button = driver.find({ $0 == "移除 \(sourceTitle)" }),
                  (button as AnyObject).isAccessibilityEnabled?() == true else { return nil }
            return button
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(model.readModel.managedSkill(for: alpha), "禁用期间按 Return/Space 不得排入移除")

        for (chars, code) in [("\r", UInt16(36)), (" ", UInt16(49))] {
            _ = try await focusButton("移除 \(sourceTitle)")
            try sendKey(chars, keyCode: code)
            _ = try await driver.waitFor("启用后按键触发移除") {
                model.activeRun == nil && model.readModel.managedSkill(for: alpha) == nil ? () : nil
            }
            try await driver.press("撤销")
            _ = try await driver.waitFor("撤销恢复受管") {
                model.activeRun == nil && model.readModel.managedSkill(for: alpha) != nil ? () : nil
            }
        }

        _ = try await focusButton("\(sourceTitle)，Claude Code")
        try sendKey("\r", keyCode: 36)
        _ = try await driver.waitFor("宿主按钮 Return 停用生效") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost[.claude] == .disabled ? () : nil
        }
        _ = try await focusButton("\(sourceTitle)，Claude Code")
        try sendKey(" ", keyCode: 49)
        _ = try await driver.waitFor("宿主按钮 Space 启用恢复原档") {
            model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost[.claude] == .indexed ? () : nil
        }

        func sendKeyToPopover(_ characters: String, keyCode: UInt16) throws {
            let targetWindow = driver.window.childWindows?.first(where: \.isVisible) ?? driver.window
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: targetWindow.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                ))
                targetWindow.sendEvent(event)
            }
        }

        for (chars, code) in [("\r", UInt16(36)), (" ", UInt16(49))] {
            _ = try await focusButton("\(sourceTitle)，按需搜索")
            try sendKey("\r", keyCode: 36)
            _ = try await focusButton("停用")
            try sendKeyToPopover(chars, keyCode: code)
            _ = try await driver.waitFor("来源菜单停用按键生效") {
                model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost[.claude] == .disabled ? () : nil
            }
            _ = try await focusButton("\(sourceTitle)，Claude Code")
            try sendKey(" ", keyCode: 49)
            _ = try await driver.waitFor("恢复按需搜索") {
                model.activeRun == nil && model.readModel.managedSkill(for: alpha)?.levelsByHost[.claude] == .indexed ? () : nil
            }
        }
    }
}
