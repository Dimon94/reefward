import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testSkillSurfaceWindowDisclosesUnscannedAntigravityCLIRoutes() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let path = project.appendingPathComponent(".agents/skills/beta")
        let beta = fixture.localIdentity("beta")
        try fixture.link(fixture.checkout.appendingPathComponent("beta"), at: path)
        try await seedInvocationRegistry(fixture, levels: [beta: [.codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        let gap = "Antigravity CLI 1.5.25 · 个人旧路径未检查 · 影响 Unknown"
        let legacyPaths = ["~/.gemini/antigravity-cli/skills", "~/.gemini/skills"]
        let scope = SurfaceScope(host: .antigravity, version: nil, workspace: "", mode: nil)

        try await driver.openSurface("调用面 beta", model: model)
        try await driver.choose("Antigravity", in: "Codex")
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("Antigravity 在项目 project 有已确认入口", exact: false)
        _ = try await driver.element("候选 Antigravity ACP 1.5.25", exact: false)
        _ = try await driver.element("复制路径 \(path.path)")
        XCTAssertNotNil(driver.find { $0 == gap })
        try await driver.press("完整路径、归属与依据")
        try driver.scrollDetail(to: 0.63)
        try await attachSkillSurfaceWindow(driver, named: "05-project-path-evidence")

        try await driver.choose("仅个人范围", in: project.path)
        _ = try await driver.element("Antigravity 在个人范围未发现安装", exact: false)
        try driver.scrollDetail(to: 0)
        let showsGap = driver.find { $0 == gap } != nil
        print("LIB03 scope · Antigravity 个人旧路径未检查 \(showsGap) · 项目影响退出")
        XCTAssertTrue(showsGap)
        for root in legacyPaths { XCTAssertNotNil(driver.find { $0 == root }, root) }
        XCTAssertNotNil(driver.find { $0.contains("请在原工具 Antigravity CLI 核对") })
        XCTAssertNil(driver.find { $0 == "复制路径 \(path.path)" || $0.contains("候选 Antigravity ACP") })
        _ = try await driver.element("入口 2 个 · 个人 2 · 项目 0 · 消费者 Codex", exact: false)
        for field in ["首请求注入", "索引发现", "原生点名"] {
            let row = try await driver.element(field, exact: false)
            XCTAssertTrue(driver.label(of: row).contains(" · Unknown · "), field)
        }
        let report = model.readModel.surface(for: .skill(beta), in: scope, observations: [])
        XCTAssertEqual(report.installation, .notFound)
        XCTAssertEqual(report.impacts.filter(\.isInstallation).map(\.asFoundPath), [fixture.projection(.codex, "beta").path])
        try await attachSkillSurfaceWindow(driver, named: "06-personal-scope")

        try await driver.choose("Codex", in: "Antigravity")
        _ = try await driver.element("Codex 在个人范围有已确认入口", exact: false)
        XCTAssertNil(driver.find { $0 == gap || legacyPaths.contains($0) })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testSkillSurfaceWindowRechecksEditedUnattributedProjectCopyByPath() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("loose-workspace")
        let copy = project.appendingPathComponent(".agents/skills/alpha")
        let body = copy.appendingPathComponent("SKILL.md")
        let description = "来源不明同名副本"
        try fixture.writeSkill("alpha", description: description, at: body)
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [.codex: .indexed]],
                                         roots: [project, fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        let id = try XCTUnwrap(model.readModel.unattributedInstallations.first?.id)
        let installed = "Codex 在项目 loose-workspace 有已确认入口"
        let pathLabel = "复制路径 \(copy.path)"
        try await driver.choose("来源不明", in: "全部来源")
        _ = try await driver.element("匹配 1 个，共 4 个")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element(installed, exact: false)
        _ = try await driver.element(pathLabel)
        _ = try await driver.element("调用面 · alpha")
        _ = try await driver.element("$alpha")
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        try fixture.writeSkill("alpha", description: description, body: "Edited body", at: body)
        let edited = try invocationTree(fixture.directory)
        try await driver.press("重查")
        let newID: String = try await driver.waitFor("正文变更盘点结束") {
            guard model.canInspectInvocationSurface,
                  let current = model.readModel.unattributedInstallations.first, current.id != id else { return nil }
            return current.id
        }
        let headline = try await driver.element("Codex 在项目 loose-workspace", exact: false)
        print("LIB03 recheck · \(id) → \(newID) · \(driver.label(of: headline)) · 原路径按钮 \(driver.find { $0 == pathLabel } != nil)")
        XCTAssertTrue(driver.label(of: headline).contains(installed))
        XCTAssertNotNil(driver.find { $0 == pathLabel })
        XCTAssertEqual(try invocationTree(fixture.directory), edited)

        try fixture.writeSkill("delta", description: description, body: "Edited body", at: body)
        let renamed = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("同路径改名盘点结束") {
            model.canInspectInvocationSurface && model.readModel.unattributedInstallations.first?.displayName == "delta" ? () : nil
        }
        let command = try await driver.element("$delta")
        let title = try XCTUnwrap(driver.find { $0.hasPrefix("调用面 · ") })
        print("LIB03 rename · 原路径 \(copy.path) · 标题 \(driver.label(of: title)) · 命令 \(driver.label(of: command))")
        XCTAssertNotNil(driver.find { $0 == "调用面 · delta" })
        XCTAssertNil(driver.find { $0 == "调用面 · alpha" || $0 == "$alpha" })
        XCTAssertNotNil(driver.find { $0 == pathLabel })
        try await driver.press("复制命令 $delta")
        XCTAssertEqual(driver.pasteboard.string(forType: .string), "$delta")
        try await attachSkillSurfaceWindow(driver, named: "rename-recheck")
        XCTAssertEqual(try invocationTree(fixture.directory), renamed)

        let other = project.appendingPathComponent(".agents/skills/same-name")
        try FileManager.default.removeItem(at: copy)
        try fixture.writeSkill("alpha", description: description, at: other.appendingPathComponent("SKILL.md"))
        let removed = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("原路径确实移除") {
            model.canInspectInvocationSurface && model.readModel.unattributedItem(for: id)?.installations.map(\.asFoundPath) == [other.path] ? () : nil
        }
        _ = try await driver.element("请关闭详情并从列表重新选择技能。")
        XCTAssertNil(driver.find { $0 == pathLabel || $0 == "复制路径 \(other.path)" || $0.contains(installed) })
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), removed)
        print("LIB03 recheck · 原路径已移除，同名同旧指纹副本仍在 · 提示重新选择 · 三次重查零写")
    }

    @MainActor
    func testSkillSurfaceWindowRechecksRemovedCandidateOnlyProjectCopy() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("loose-workspace")
        let copy = project.appendingPathComponent(".pi/skills/alpha")
        let sameName = project.appendingPathComponent(".pi/skills/other-alpha")
        try fixture.writeSkill("alpha", description: "仅 Pi 版本候选", at: copy.appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [.codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let initial = try invocationTree(fixture.directory)
        let item = try XCTUnwrap(model.readModel.unattributedInstallations.first)
        XCTAssertEqual(item.canonicalPath, copy.path)
        XCTAssertTrue(item.installations.isEmpty)

        try await driver.choose("来源不明", in: "全部来源")
        try await driver.choose("Pi", in: "全部宿主")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("调用面 · alpha")
        _ = try await driver.element("Pi 在项目 loose-workspace 未发现安装 · 版本候选待核实", exact: false)
        _ = try await driver.element("Pi（所选） · 候选 Pi 1.9.1", exact: false)
        try await driver.press("复制路径 \(copy.path)")
        XCTAssertEqual(driver.pasteboard.string(forType: .string), copy.path)
        try await attachSkillSurfaceWindow(driver, named: "candidate-only-before")
        XCTAssertEqual(try invocationTree(fixture.directory), initial)

        try FileManager.default.moveItem(at: copy, to: sameName)
        let replaced = try invocationTree(fixture.directory)
        try await driver.press("重查")
        try await driver.waitFor("盘点已换成同名候选") {
            let candidates = model.readModel.unattributedInstallations
            return model.canInspectInvocationSurface && candidates.map(\.canonicalPath) == [sameName.path] ? () : nil
        }
        let reselect = driver.find { $0 == "请关闭详情并从列表重新选择技能。" } != nil
        let staleTitle = driver.find { $0 == "调用面 · alpha" } != nil
        let showsOther = driver.find { $0 == "复制路径 \(sameName.path)" } != nil
        print("LIB03 candidate recheck · 原路径已移除 · 同名候选仍在 · 提示重选 \(reselect) · 旧标题 \(staleTitle) · 替代路径 \(showsOther)")
        XCTAssertTrue(reselect)
        XCTAssertFalse(staleTitle)
        XCTAssertFalse(showsOther)
        XCTAssertNil(driver.find { $0 == "复制路径 \(copy.path)" || $0.contains("Pi（所选） · 候选") })
        try await attachSkillSurfaceWindow(driver, named: "candidate-only-reselect")
        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        XCTAssertEqual(try invocationTree(fixture.directory), replaced)
    }

    @MainActor
    func testSkillSurfaceWindowGuidesReviewOfUnattributedProjectCopy() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("loose-workspace")
        let copy = project.appendingPathComponent(".agents/skills/alpha")
        let old = fixture.home.appendingPathComponent(".agents/skills/old-alpha")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: old)
        try fixture.writeSkill("alpha", description: "来源不明同名副本", at: copy.appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [.codex: .indexed]],
                                         roots: [project, fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        let driver = SkillSurfaceWindowDriver(model: model, animated: false)
        defer { driver.close() }
        try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
        let before = try invocationTree(fixture.directory)
        let review = "请保留副本，回到该项目核对来源和原件。"
        let copyPath = "复制路径 \(copy.path)"

        try await driver.choose("来源不明", in: "全部来源")
        try await driver.choose("Pi", in: "全部宿主")
        try await driver.choose("已安装", in: "全部状态")
        _ = try await driver.element("匹配 0 个，共 4 个")
        try await driver.choose("残留或冲突", in: "全部状态")
        _ = try await driver.element("匹配 1 个，共 4 个")
        try await driver.openSurface("调用面 alpha", model: model)

        try await driver.choose(project.path, in: "仅个人范围")
        let headline = try await driver.element("Pi 在项目 loose-workspace", exact: false)
        let candidate = try await driver.element("Pi（所选） · 候选 Pi 1.9.1", exact: false)
        let candidateLabel = driver.label(of: candidate)
        for host in ["Codex", "Antigravity"] {
            _ = try await driver.element("\(host)（未选消费者） · 已确认可达 · 分发方 Unknown", exact: false)
        }
        _ = try await driver.element("有待核实的同名入口", exact: false)
        _ = try await driver.element("范围内未发现安装", exact: false)
        XCTAssertTrue(driver.label(of: headline).contains("未发现安装 · 版本候选待核实"))
        XCTAssertTrue(candidateLabel.contains("不计安装、不授予写权 · 分发方 Unknown"), candidateLabel)
        try await driver.press(copyPath)
        XCTAssertEqual(driver.pasteboard.string(forType: .string), copy.path)
        for field in ["首请求注入", "索引发现", "原生点名"] {
            let row = try await driver.element(field, exact: false)
            XCTAssertTrue(driver.label(of: row).contains(" · Unknown · "), field)
        }

        let hint = driver.find { $0.contains(review) }
        print("LIB03 R6 项目 · 路径 \(copy.path) · \(candidateLabel) · Codex/Antigravity 已确认 · 三格 Unknown")
        print("LIB03 R6 项目 · \(hint.map(driver.label(of:)) ?? "缺少逐入口复核提示")")
        try await attachSkillSurfaceWindow(driver, named: "pi-copy-project-candidate-summary")
        XCTAssertNotNil(hint, "项目复制入口须提示保留副本，并回该项目核对来源和原件")
        XCTAssertNil(driver.find { $0.hasPrefix("恢复 · ") && $0.contains(review) })

        try await driver.choose("仅个人范围", in: project.path)
        let personal = try await driver.element("Pi 在个人范围", exact: false)
        XCTAssertTrue(driver.label(of: personal).contains("未发现安装"))
        XCTAssertFalse(driver.label(of: personal).contains("候选"))
        XCTAssertNil(driver.find { $0 == copyPath || $0.contains(review) })
        try await attachSkillSurfaceWindow(driver, named: "pi-copy-personal-summary")
        print("LIB03 R6 个人 · 项目复制路径和复核提示同退")

        try await driver.press("关闭")
        try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
        let source = try XCTUnwrap(model.readModel.librarySources.first { $0.key == fixture.localIdentity("alpha").sourceKey })
        try await driver.choose(source.title, in: "全部来源")
        try await driver.choose("Codex", in: "全部宿主")
        try await driver.choose("全部状态", in: "残留或冲突")
        _ = try await driver.element("匹配 2 个，共 4 个")
        try await driver.openSurface("调用面 alpha", model: model)
        try await driver.choose(project.path, in: "仅个人范围")
        _ = try await driver.element("同名入口")
        _ = try await driver.element(copyPath)
        _ = try await driver.element("Codex（所选） · 已确认可达 · 分发方 Unknown", exact: false)
        _ = try await driver.element("Antigravity（未选消费者） · 已确认可达 · 分发方 Unknown", exact: false)
        _ = try await driver.element(review)
        _ = try await driver.element("请核对共享路径的实际目标和全部消费者。", exact: false)
        XCTAssertNil(driver.find { $0 == "请保留此入口，按实际去向核对原件。" })
        try await driver.press("完整路径、归属与依据")
        _ = try await driver.element("Pi 依据 \(copy.path)", exact: false)
        try driver.scrollDetail(to: 1)
        try await attachSkillSurfaceWindow(driver, named: "12-name-conflict-project-codex")

        try await driver.choose("Pi", in: "Codex")
        let opposingCandidate = try await driver.element("Pi（所选） · 候选 Pi 1.9.1", exact: false)
        XCTAssertTrue(driver.label(of: opposingCandidate).contains("不计安装、不授予写权 · 分发方 Unknown"))
        _ = try await driver.element(review)
        try driver.scrollDetail(to: 1)
        try await attachSkillSurfaceWindow(driver, named: "13-name-conflict-project-pi")

        try await driver.choose("仅个人范围", in: project.path)
        _ = try await driver.element("Pi 在个人范围", exact: false)
        XCTAssertNil(driver.find { $0 == copyPath || $0.contains(review) || $0.contains("候选 Pi 1.9.1") })
        _ = try await driver.element("复制路径 \(old.path)")
        _ = try await driver.element("请核对共享路径的实际目标和全部消费者。", exact: false)
        try driver.scrollDetail(to: 1)
        try await attachSkillSurfaceWindow(driver, named: "14-name-conflict-personal-pi")
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 R6 同名入口 · Codex/Pi 切换保留逐入口复核和依据 · 个人只保留共享链接核对 · 盘点前后字节、文件标识、链接目标一致")
    }

    @MainActor
    func testSkillSurfaceWindowRechecksRemovedOrdinaryProjectBody() async throws {
        for isGit in [false, true] {
            let fixture = try makeFixture()
            let project = fixture.directory.appendingPathComponent("project")
            let directory = project.appendingPathComponent("ordinary/alpha")
            let body = directory.appendingPathComponent("SKILL.md")
            let other = fixture.directory.appendingPathComponent("other")
            let sameName = other.appendingPathComponent("alpha/SKILL.md")
            try fixture.writeSkill("alpha", description: "只读普通项目技能", at: body)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            if isGit {
                try fixture.git(["init", "-b", "main"], at: project)
                try fixture.commit("Add ordinary project skill", at: project)
            }
            try await seedInvocationRegistry(fixture, levels: [fixture.localIdentity("beta"): [.codex: .indexed]],
                                             roots: [project, other], checkout: fixture.checkout)
            let model = fixture.model()
            let driver = SkillSurfaceWindowDriver(model: model, animated: false)
            defer { driver.close() }
            try await driver.waitFor("主窗启动结束") { model.canInspectInvocationSurface ? () : nil }
            let source = isGit ? "project" : "来源不明"
            let beta = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
            try writeInvocationIndex([("beta", beta), ("alpha", body.path)], host: .codex, mode: .catalog, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            try await driver.choose(source, in: "全部来源")
            if !isGit {
                await model.inspectInvocationSurface()
                try await driver.choose("Codex", in: "全部宿主")
                _ = try await driver.element("匹配 1 个，共", exact: false)
                _ = try await driver.element("调用面 alpha")
                try await attachSkillSurfaceWindow(driver, named: "ordinary-loose-codex-filter", main: true)
            }
            try await driver.openSurface("调用面 alpha", model: model)
            try await driver.choose(project.path, in: "仅个人范围")
            _ = try await driver.element("调用面 · alpha")
            _ = try await driver.element("Codex 在项目 project 未发现安装", exact: false)
            _ = try await driver.element("已安装 范围内未发现安装")
            let shot = isGit ? "ordinary-git" : "ordinary-loose"
            _ = try await driver.element("磁盘收录 已收录 静态 catalog.tsv")
            try await driver.press("完整路径、归属与依据")
            try await driver.press("复制路径 \(body.path)")
            XCTAssertEqual(driver.pasteboard.string(forType: .string), body.path)
            try await attachSkillSurfaceWindow(driver, named: "\(shot)-before")
            XCTAssertEqual(try invocationTree(fixture.directory), before)

            try FileManager.default.removeItem(at: directory)
            try fixture.writeSkill("alpha", description: "另一项目同名技能", at: sameName)
            let replaced = try invocationTree(fixture.directory)
            try await driver.press("重查")
            try await driver.waitFor("原条目已退出本轮列表") {
                model.canInspectInvocationSurface && model.readModel.matches(.init(query: "只读普通项目技能")).isEmpty ? () : nil
            }
            XCTAssertEqual(model.readModel.matches(.init(query: "另一项目同名技能")).count, 1)
            let reselect = driver.find { $0 == "请关闭详情并从列表重新选择技能。" } != nil
            let staleTitle = driver.find { $0 == "调用面 · alpha" } != nil
            let staleDetails = driver.find { $0.hasPrefix("磁盘收录") || $0 == "复制路径 \(body.path)" } != nil
            print("LIB03 F2 \(shot) · 列表移除 · 提示重选 \(reselect) · 旧标题 \(staleTitle) · 旧详情 \(staleDetails)")
            XCTAssertTrue(reselect)
            XCTAssertFalse(staleTitle)
            XCTAssertFalse(staleDetails)
            try await attachSkillSurfaceWindow(driver, named: "\(shot)-reselect")
            try await driver.press("关闭")
            try await driver.waitFor("关闭调用面") { driver.window.attachedSheet == nil ? () : nil }
            XCTAssertEqual(try invocationTree(fixture.directory), replaced)

            if isGit {
                let menu = try XCTUnwrap(driver.popup(containing: "全部来源"))
                XCTAssertEqual(menu.titleOfSelectedItem, "来源已消失 · project")
                _ = try await driver.element("匹配 0 个，共", exact: false)
                try await attachSkillSurfaceWindow(driver, named: "ordinary-git-source-gone", main: true)
                try await driver.choose("来源不明", in: "全部来源")
                _ = try await driver.element("匹配 1 个，共", exact: false)
                XCTAssertEqual(menu.indexOfItem(withTitle: "来源已消失 · project"), -1)
                try await driver.press("清空筛选")
                try await driver.waitFor("清空筛选") { menu.titleOfSelectedItem == "全部来源" ? () : nil }
                XCTAssertNil(driver.window.attachedSheet)
                print("LIB03 P2 来源消失 · 菜单标明已消失 · 改选后退出 · 清空恢复全部 · 同名项未自动打开")
                try await driver.choose("全部来源", in: "全部来源")
                try await driver.openSurface("调用面 beta", model: model)
                try FileManager.default.removeItem(at: fixture.checkout.appendingPathComponent("beta/SKILL.md"))
                let missingOriginal = try invocationTree(fixture.directory)
                try await driver.press("重查")
                _ = try await driver.element("原件不可读", exact: false)
                _ = try await driver.element("调用面 · beta")
                XCTAssertNil(driver.find { $0 == "请关闭详情并从列表重新选择技能。" })
                XCTAssertEqual(try invocationTree(fixture.directory), missingOriginal)
                print("LIB03 F2 登记原件失联 · 保留标题、登记和原件诊断 · 重查零写")
                try await driver.press("关闭")
            }
        }
    }
}
