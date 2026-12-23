import XCTest
@testable import Reefward

// AppModel smoke 测试（ADR-0009 §14 第 6 层：SwiftUI smoke——启动、投影渲染、intent 路由存在）。
// 全部测试用构造注入的临时 Persistence 目录，永不触碰真实 Application Support。
final class AppModelTests: XCTestCase {

    private enum TestWriteFailure: Error {
        case beforeReplace
    }

    private enum TestUnclassifiedResetFailure: Error {
        case failed
    }

    private enum TestGitFailure: Error {
        case fetch
        case fastForward
    }

    private struct UnclassifiedFailingRegistryResetter: RegistryResetting {
        func reset(confirmed _: Bool) async throws -> URL? {
            throw TestUnclassifiedResetFailure.failed
        }
    }

    private struct CancellingRegistryResetter: RegistryResetting {
        func reset(confirmed _: Bool) async throws -> URL? {
            throw CancellationError()
        }
    }

    private var tmp: URL!
    private let fm = FileManager.default

    override func setUp() {
        super.setUp()
        tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: tmp)
        super.tearDown()
    }

    private func writeSkill(at dir: URL, name: String) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let content = "---\nname: \(name)\ndescription: Test\n---\n"
        try content.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
    }

    private func makeWorkTree(at dir: URL) throws {
        try fm.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    }

    @MainActor
    private func makeModel(personalRoots: [String]) -> AppModel {
        AppModel(
            personalRoots: personalRoots,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data"))
        )
    }

    // MARK: - 空 Registry 启动 = 正常态（S1）

    @MainActor
    func testStartWithEmptyRootsProducesEmptyReadModel() async {
        let missing = tmp.appendingPathComponent("nonexistent")
        let model = makeModel(personalRoots: [missing.path])
        XCTAssertFalse(model.registryReady)
        await model.start()

        XCTAssertTrue(model.registryReady)
        XCTAssertTrue(model.readModel.isEmpty)
        XCTAssertTrue(model.readModel.sources.isEmpty)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)
        XCTAssertTrue(model.readModel.issues.isEmpty)
        switch model.readModel.scanOutcome {
        case .complete: break
        case .partial, .failed: XCTFail("Missing root should be normal empty state")
        }
    }

    // MARK: - 扫描后投影包含发现的 Skill

    @MainActor
    func testStartPublishesDiscoveredSkills() async throws {
        let root = tmp.appendingPathComponent("skills")
        try writeSkill(at: root.appendingPathComponent("my-skill"), name: "my-skill")

        let model = makeModel(personalRoots: [root.path])
        await model.start()

        XCTAssertFalse(model.readModel.isEmpty)
        XCTAssertEqual(model.readModel.unattributedInstallations.count, 1, "无工作树的复制投影单列")
        XCTAssertEqual(model.readModel.unattributedInstallations.first?.displayName, "my-skill")
    }

    // MARK: - Variant F：套件仓库分组为来源仓库行

    @MainActor
    func testStartGroupsWorkTreeSkillsIntoSourceRows() async throws {
        let root = tmp.appendingPathComponent("skills")
        let repo = root.appendingPathComponent("suite-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/skill-a"), name: "skill-a")
        try writeSkill(at: repo.appendingPathComponent("skills/skill-b"), name: "skill-b")
        try writeSkill(at: root.appendingPathComponent("plain-copy"), name: "plain-copy")

        let model = makeModel(personalRoots: [root.path])
        await model.start()

        XCTAssertEqual(model.readModel.sources.count, 1)
        let source = try XCTUnwrap(model.readModel.sources.first)
        XCTAssertEqual(source.displayName, "suite-repo")
        XCTAssertEqual(source.skills.count, 2, "仓库行下挂 2 个子 Skill")
        XCTAssertEqual(Set(source.skills.map(\.displayName)), ["skill-a", "skill-b"])
        XCTAssertEqual(model.readModel.unattributedInstallations.count, 1, "无仓库复制投影独立成行")
    }

    // MARK: - 目录节点投影：默认展开，收起隐藏子 Skill 行

    @MainActor
    func testDirectoryNodesReflectCollapseState() async throws {
        let root = tmp.appendingPathComponent("skills")
        let repo = root.appendingPathComponent("suite-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skill-a"), name: "skill-a")

        let model = makeModel(personalRoots: [root.path])
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let skill = try XCTUnwrap(source.skills.first)

        let expanded = model.readModel.directoryNodes(collapsedSources: [])
        XCTAssertEqual(expanded, [.source(source.id), .skill(skill.id)], "默认展开：仓库行 + 子 Skill 行")

        let collapsed = model.readModel.directoryNodes(collapsedSources: [source.id])
        XCTAssertEqual(collapsed, [.source(source.id)], "收起后只剩仓库行")
    }

    func testDirectoryStatusPhraseTable() throws {
        let cases: [(CheckoutGitState, String)] = [
            (.inspectionFailed, "检查失败"),
            (.noRemote, "仅本地"),
            (.detached, "HEAD 已分离"),
            (.noUpstream, "未配置上游"),
            (.upstreamMismatch, "上游来源不一致"),
            (.siblingConflict, "兄弟检出冲突"),
            (.checkUnknown, "尚未检查"),
            (.dirty, "有未提交改动"),
            (.diverged, "本地与上游已分叉"),
            (.aheadOnly, "本地领先"),
            (.updateAvailable, "可更新"),
            (.upToDate, "已是最新"),
        ]

        for (state, expected) in cases {
            let readModel = makeDirectoryReadModel([(name: "source", states: [state])])
            let source = try XCTUnwrap(readModel.sources.first)
            XCTAssertEqual(readModel.directoryStatusPhrase(for: source.id), expected, state.rawValue)
        }

        let readModel = makeDirectoryReadModel([
            (
                name: "mixed",
                states: [.noRemote, .upToDate, .checkUnknown, .updateAvailable, .dirty, .dirty]
            ),
        ])
        let source = try XCTUnwrap(readModel.sources.first)
        XCTAssertEqual(
            readModel.directoryStatusPhrase(for: source.id),
            "2 个有未提交改动 · 1 个可更新 · 1 个尚未检查 · 1 个已是最新 · 1 个仅本地"
        )
        XCTAssertEqual(readModel.checkoutCards(for: source.id).count, 6, "短语计数与详情卡片一一对应")
    }

    func testDirectoryNodesUseFiveQuietPrioritiesAndRefreshWithStates() {
        let cases: [(
            rows: [(name: String, states: [CheckoutGitState])],
            expectedNames: [String]
        )] = [
            (
                rows: [
                    ("local", [.noRemote]),
                    ("settled", [.upToDate]),
                    ("unknown", [.checkUnknown]),
                    ("update", [.updateAvailable]),
                    ("dirty", [.dirty]),
                ],
                expectedNames: ["dirty", "update", "unknown", "settled", "local"]
            ),
            (
                rows: [
                    ("diverged", [.diverged]),
                    ("detached", [.detached]),
                    ("dirty", [.dirty]),
                    ("inspection", [.inspectionFailed]),
                    ("mismatch", [.upstreamMismatch]),
                    ("no-upstream", [.noUpstream]),
                    ("sibling", [.siblingConflict]),
                ],
                expectedNames: [
                    "inspection", "detached", "no-upstream", "mismatch", "sibling", "dirty", "diverged",
                ]
            ),
            (
                rows: [
                    ("mixed-attention", [.upToDate, .dirty]),
                    ("mixed-update", [.noRemote, .updateAvailable]),
                    ("ahead", [.aheadOnly]),
                    ("current", [.upToDate]),
                ],
                expectedNames: ["mixed-attention", "mixed-update", "ahead", "current"]
            ),
            (
                rows: [
                    ("a", [.upToDate]),
                    ("b", [.updateAvailable]),
                ],
                expectedNames: ["b", "a"]
            ),
            (
                rows: [
                    ("a", [.dirty]),
                    ("b", [.updateAvailable]),
                ],
                expectedNames: ["a", "b"]
            ),
        ]

        for testCase in cases {
            let readModel = makeDirectoryReadModel(testCase.rows)
            let names = directoryRootNames(in: readModel)
            XCTAssertEqual(names, testCase.expectedNames)
        }

        let mixedRoots = makeDirectoryReadModel(
            [
                ("update", [.updateAvailable]),
                ("dirty", [.dirty]),
                ("missing-cards", []),
            ],
            unattributedNames: ["copy"],
            invalidMappingPaths: ["/mapped-copy"]
        )
        XCTAssertEqual(
            directoryRootNames(in: mixedRoots),
            ["dirty", "missing-cards", "mapped-copy", "copy", "update"]
        )
    }

    // MARK: - UI Intents：收起/展开与 rescan 路由存在

    @MainActor
    func testToggleSourceCollapsedIntent() async throws {
        let root = tmp.appendingPathComponent("skills")
        let repo = root.appendingPathComponent("suite-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skill-a"), name: "skill-a")

        let model = makeModel(personalRoots: [root.path])
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)

        XCTAssertTrue(model.collapsedSources.isEmpty, "默认全部展开")
        model.toggleSourceCollapsed(source.id)
        XCTAssertEqual(model.collapsedSources, [source.id])
        model.toggleSourceCollapsed(source.id)
        XCTAssertTrue(model.collapsedSources.isEmpty)
    }

    @MainActor
    func testRescanRefreshesReadModel() async throws {
        let root = tmp.appendingPathComponent("skills")
        let model = makeModel(personalRoots: [root.path])
        await model.start()
        XCTAssertTrue(model.readModel.isEmpty)

        // 添加 Skill 后 rescan
        try writeSkill(at: root.appendingPathComponent("new-skill"), name: "new-skill")
        await model.rescan()

        XCTAssertFalse(model.readModel.isEmpty)
        XCTAssertEqual(model.readModel.unattributedInstallations.count, 1)
    }

    // MARK: - SKILL.md 原文 intent（只读展示）

    @MainActor
    func testSkillMarkdownIntentReturnsFileContent() async throws {
        let root = tmp.appendingPathComponent("skills")
        let skillDir = root.appendingPathComponent("my-skill")
        try writeSkill(at: skillDir, name: "my-skill")

        let model = makeModel(personalRoots: [root.path])
        await model.start()
        let item = try XCTUnwrap(model.readModel.unattributedInstallations.first)

        let markdown = model.skillMarkdown(canonicalPath: item.canonicalPath)
        XCTAssertEqual(markdown, "---\nname: my-skill\ndescription: Test\n---\n")
        XCTAssertNil(model.skillMarkdown(canonicalPath: tmp.appendingPathComponent("missing").path))
    }

    // MARK: - 跨 Agent Host 复制安装聚合（#16 修正：内容完全一致 → 一个来源不明条目）

    /// 写入含多文件的复制 Skill（SKILL.md + scripts/run.sh），frontmatter name 与目录名解耦。
    private func writeCopySkill(at dir: URL, frontmatterName: String, runScript: String = "echo hello\n") throws {
        let scripts = dir.appendingPathComponent("scripts")
        try fm.createDirectory(at: scripts, withIntermediateDirectories: true)
        let md = "---\nname: \(frontmatterName)\ndescription: Copy test\n---\n# Body\n"
        try md.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try runScript.write(to: scripts.appendingPathComponent("run.sh"), atomically: true, encoding: .utf8)
    }

    @MainActor
    func testIdenticalCopiesAcrossHostsMergeIntoOneUnattributedEntry() async throws {
        // 同一个实际 Skill 复制安装到 Claude 与 Codex 两个 Personal Skill Root（内容完全一致）
        let claudeSkill = tmp.appendingPathComponent(".claude/skills/helper")
        let codexSkill = tmp.appendingPathComponent(".codex/skills/helper")
        try writeCopySkill(at: claudeSkill, frontmatterName: "helper")
        try writeCopySkill(at: codexSkill, frontmatterName: "helper")

        let model = AppModel(homeDirectory: tmp, persistence: Persistence(directoryURL: tmp.appendingPathComponent("data")))
        await model.start()

        XCTAssertEqual(
            model.readModel.unattributedInstallations.count, 1,
            "内容完全一致的复制安装必须聚合为一个来源不明条目"
        )
        let item = try XCTUnwrap(model.readModel.unattributedInstallations.first)
        XCTAssertEqual(item.displayName, "helper")
        XCTAssertEqual(item.installations.count, 2, "聚合全部 Skill Installation")
        XCTAssertEqual(item.hosts, [.claude, .codex], "两个 Agent Host 槽位都点亮")
        XCTAssertEqual(
            Set(item.installations.map(\.asFoundPath)),
            [claudeSkill.path, codexSkill.path],
            "保留每个 Installation 的 as-found 路径"
        )
        XCTAssertEqual(
            Set(item.installations.map(\.canonicalPath)).count, 2,
            "保留每个 Installation 各自的 canonical path"
        )
    }

    @MainActor
    func testSameNameDifferentContentCopiesStaySeparate() async throws {
        // 同名但内容不同：禁止只按名称合并
        let claudeSkill = tmp.appendingPathComponent(".claude/skills/helper")
        let codexSkill = tmp.appendingPathComponent(".codex/skills/helper")
        try writeCopySkill(at: claudeSkill, frontmatterName: "helper", runScript: "echo a\n")
        try writeCopySkill(at: codexSkill, frontmatterName: "helper", runScript: "echo b\n")

        let model = makeModel(personalRoots: [
            tmp.appendingPathComponent(".claude/skills").path,
            tmp.appendingPathComponent(".codex/skills").path,
        ])
        await model.start()

        XCTAssertEqual(model.readModel.unattributedInstallations.count, 2, "同名不同内容 = 2 个条目")
        XCTAssertEqual(Set(model.readModel.unattributedInstallations.map(\.displayName)), ["helper"])
    }

    @MainActor
    func testUnreadableCopyContentFailsClosedWithoutMerging() async throws {
        // 内容无法完整读取：fail closed——不自动合并、记录 Scan Issue
        let claudeSkill = tmp.appendingPathComponent(".claude/skills/helper")
        let codexSkill = tmp.appendingPathComponent(".codex/skills/helper")
        try writeCopySkill(at: claudeSkill, frontmatterName: "helper")
        try writeCopySkill(at: codexSkill, frontmatterName: "helper")
        let secret = codexSkill.appendingPathComponent("scripts/run.sh")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path) }

        let model = makeModel(personalRoots: [
            tmp.appendingPathComponent(".claude/skills").path,
            tmp.appendingPathComponent(".codex/skills").path,
        ])
        await model.start()

        XCTAssertEqual(model.readModel.unattributedInstallations.count, 2, "读取不完整不合并")
        XCTAssertTrue(
            model.readModel.issues.contains { $0.path == codexSkill.path },
            "记录可恢复 Scan Issue"
        )
        switch model.readModel.scanOutcome {
        case .partial: break
        case .complete, .failed: XCTFail("读取不完整应标记 partial")
        }
    }

    // MARK: - Registry 启动门（#17）

    @MainActor
    func testCorruptRegistryBlocksDiscoveryUntilConfirmedReset() async throws {
        let root = tmp.appendingPathComponent("skills")
        try writeSkill(at: root.appendingPathComponent("blocked"), name: "blocked")
        let dataDirectory = tmp.appendingPathComponent("data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dataDirectory.appendingPathComponent("registry.json"))
        let persistence = Persistence(directoryURL: dataDirectory)
        let model = AppModel(personalRoots: [root.path], persistence: persistence)
        XCTAssertFalse(model.registryReady)

        await model.start()

        XCTAssertFalse(model.registryReady)
        let recovery = try XCTUnwrap(model.registryRecovery)
        XCTAssertEqual(recovery.kind, .corrupt)
        XCTAssertTrue(recovery.evidenceURL.lastPathComponent.hasPrefix("registry.corrupt-"))
        XCTAssertTrue(model.readModel.isEmpty)

        await model.rescan()
        XCTAssertTrue(model.readModel.isEmpty)

        await model.resetRegistry(confirmed: true)
        XCTAssertTrue(model.registryReady)
        XCTAssertNil(model.registryRecovery)
        XCTAssertEqual(model.readModel.unattributedInstallations.first?.displayName, "blocked")
    }

    @MainActor
    func testFutureRegistryPublishesUpgradeRecoveryWithoutOverwritingFile() async throws {
        let dataDirectory = tmp.appendingPathComponent("data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let registryURL = dataDirectory.appendingPathComponent("registry.json")
        let futureData = Data(
            #"{"schemaVersion":4,"projectScanRoots":[],"sourceMappings":{},"checkoutObservations":{},"visibilityClaims":[]}"#.utf8
        )
        try futureData.write(to: registryURL)
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: dataDirectory)
        )

        await model.start()

        XCTAssertEqual(model.registryRecovery?.kind, .unknownFutureVersion)
        XCTAssertEqual(model.registryRecovery?.evidenceURL, registryURL)
        XCTAssertEqual(try Data(contentsOf: registryURL), futureData)
    }

    @MainActor
    func testRequestQuitTerminatesApplicationWithoutEnteringWorkflow() async throws {
        let dataDirectory = tmp.appendingPathComponent("data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dataDirectory.appendingPathComponent("registry.json"))
        var quitCount = 0
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: dataDirectory),
            terminateApplication: { quitCount += 1 }
        )

        await model.start()
        XCTAssertFalse(model.registryReady)
        XCTAssertNotNil(model.registryRecovery)
        XCTAssertTrue(model.readModel.isEmpty)

        model.requestQuit()

        XCTAssertEqual(quitCount, 1, "退出自行修复必须发出应用退出 intent")
        XCTAssertFalse(model.registryReady, "退出不进入工作流")
        XCTAssertNotNil(model.registryRecovery, "退出不重置 Registry 受限恢复态")
        XCTAssertTrue(model.readModel.isEmpty)
    }

    // MARK: - Project Scan Root 管理（#18）

    @MainActor
    func testAddAndRemoveProjectScanRootRefreshesPureSourceSkill() async throws {
        let root = tmp.appendingPathComponent("project-root")
        try writeSkill(at: root.appendingPathComponent("source-only"), name: "source-only")
        let model = makeModel(personalRoots: [])
        await model.start()

        await model.addProjectScanRoot(root)

        XCTAssertNil(model.projectScanRootError)
        XCTAssertEqual(model.readModel.projectScanRoots.map(\.asFoundPath), [root.path])
        XCTAssertTrue(model.readModel.sources.isEmpty, "无工作树不进来源仓库行")
        XCTAssertEqual(model.readModel.unattributedInstallations.map(\.displayName), ["source-only"])
        XCTAssertTrue(
            model.readModel.unattributedInstallations.first?.installations.isEmpty == true,
            "纯来源 Skill 保持零 Installation"
        )

        await model.removeProjectScanRoot(canonicalPath: root.path)

        XCTAssertTrue(model.readModel.projectScanRoots.isEmpty)
        XCTAssertTrue(model.readModel.sources.isEmpty)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: root.path))
    }

    @MainActor
    func testProjectScanRootWriteFailurePublishesRecoveryWithoutMemoryFallback() async throws {
        let root = tmp.appendingPathComponent("project-root")
        try writeSkill(at: root.appendingPathComponent("hidden"), name: "hidden")
        let persistence = Persistence(directoryURL: tmp.appendingPathComponent("data")) {
            throw TestWriteFailure.beforeReplace
        }
        let model = AppModel(personalRoots: [], persistence: persistence)
        await model.start()

        await model.addProjectScanRoot(root)

        XCTAssertEqual(model.projectScanRootError?.reason, "Registry 写入失败。请检查磁盘空间与目录权限后重试。")
        XCTAssertTrue(model.readModel.projectScanRoots.isEmpty)
        XCTAssertTrue(model.readModel.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("data/registry.json").path))
    }

    @MainActor
    func testLoadedForbiddenProjectRootIsNotScanned() async throws {
        let container = tmp.appendingPathComponent("project-container")
        let personalRoot = container.appendingPathComponent("personal/skills")
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)
        try writeSkill(at: container.appendingPathComponent("source-only"), name: "must-not-scan")
        let dataDirectory = tmp.appendingPathComponent("data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [
                ProjectScanRootRecord(canonicalPath: container.path, asFoundPath: container.path),
            ],
            sourceMappings: [:],
            checkoutObservations: [:],
            visibilityClaims: []
        ))
        let model = AppModel(personalRoots: [personalRoot.path], persistence: persistence)

        await model.start()

        XCTAssertTrue(model.readModel.sources.isEmpty)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)
        XCTAssertFalse(try XCTUnwrap(model.readModel.projectScanRoots.first).isAvailable)
    }

    @MainActor
    func testUnavailableProjectRootKeepsScanIncomplete() async throws {
        let personalRoot = tmp.appendingPathComponent("personal/skills")
        try fm.createDirectory(at: personalRoot, withIntermediateDirectories: true)
        let missingProjectRoot = tmp.appendingPathComponent("missing-project-root")
        let dataDirectory = tmp.appendingPathComponent("data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [
                ProjectScanRootRecord(
                    canonicalPath: missingProjectRoot.path,
                    asFoundPath: missingProjectRoot.path
                ),
            ],
            sourceMappings: [:],
            checkoutObservations: [:],
            visibilityClaims: []
        ))
        let model = AppModel(personalRoots: [personalRoot.path], persistence: persistence)

        await model.start()

        XCTAssertEqual(model.readModel.issues.map(\.path), [missingProjectRoot.path])
        if case .partial = model.readModel.scanOutcome {
            // 预期结果
        } else {
            XCTFail("合法但不可用的 Project Scan Root 必须让扫描保持不完整")
        }
        XCTAssertFalse(model.canStartCheckRun)
        XCTAssertTrue(model.checkRunDisabledReason.contains("重新扫描"))
    }

    @MainActor
    func testResetWithoutConfirmationKeepsExistingRecoveryWithoutFallback() async throws {
        let dataDirectory = tmp.appendingPathComponent("data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dataDirectory.appendingPathComponent("registry.json"))
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: dataDirectory)
        )
        await model.start()
        let originalRecovery = try XCTUnwrap(model.registryRecovery)

        await model.resetRegistry(confirmed: false)

        XCTAssertEqual(model.registryRecovery, originalRecovery)
        XCTAssertFalse(model.registryReady)
        XCTAssertNil(model.projectScanRootError)
        XCTAssertTrue(model.readModel.isEmpty)
    }

    @MainActor
    func testResetIntentIgnoresCancellationAndProjectsUnclassifiedFailure() async {
        let failingModel = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("failing-data")),
            registryResetter: UnclassifiedFailingRegistryResetter()
        )
        await failingModel.start()

        await failingModel.resetRegistry(confirmed: true)

        XCTAssertEqual(failingModel.projectScanRootError, .notLoaded)
        XCTAssertTrue(failingModel.registryReady)

        let cancellingModel = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("cancelling-data")),
            registryResetter: CancellingRegistryResetter()
        )
        await cancellingModel.start()

        await cancellingModel.resetRegistry(confirmed: true)

        XCTAssertNil(cancellingModel.projectScanRootError)
        XCTAssertTrue(cancellingModel.registryReady)
    }

    @MainActor
    func testResetWriteFailurePublishesCurrentRecovery() async throws {
        let dataDirectory = tmp.appendingPathComponent("data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: dataDirectory.appendingPathComponent("registry.json"))
        let persistence = Persistence(directoryURL: dataDirectory) {
            throw TestWriteFailure.beforeReplace
        }
        let model = AppModel(personalRoots: [], persistence: persistence)
        await model.start()
        XCTAssertEqual(model.registryRecovery?.kind, .corrupt)

        await model.resetRegistry(confirmed: true)

        XCTAssertEqual(model.registryRecovery?.kind, .writeFailed)
        XCTAssertFalse(model.registryReady)
        XCTAssertTrue(model.readModel.isEmpty)
    }

    // MARK: - Git Fact 与逐检出卡片（#19）

    @MainActor
    func testTwoCheckoutsOfSameRemoteStaySeparateAndUnobservedIsCheckUnknown() async throws {
        let repoA = tmp.appendingPathComponent("repo-a")
        let repoB = tmp.appendingPathComponent("repo-b")
        let copy = tmp.appendingPathComponent(".claude/skills/helper-copy")
        try makeWorkTree(at: repoA)
        try makeWorkTree(at: repoB)
        try writeSkill(at: repoA.appendingPathComponent("skills/helper"), name: "helper")
        try writeSkill(at: repoB.appendingPathComponent("skills/helper"), name: "helper")
        try writeCopySkill(at: copy, frontmatterName: "helper-copy")
        let remoteURL = "https://example.com/team/skills.git"
        let facts = [
            repoA.path: checkoutFacts(path: repoA.path, remoteURL: remoteURL),
            repoB.path: checkoutFacts(
                path: repoB.path,
                remoteURL: remoteURL,
                head: .detached(sha: "bbbb")
            ),
        ]
        let model = AppModel(
            personalRoots: [repoA.path, repoB.path, tmp.appendingPathComponent(".claude/skills").path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data")),
            gitInspector: FakeGitInspector(factsByPath: facts)
        )

        await model.start()

        let source = try XCTUnwrap(model.readModel.sources.first)
        XCTAssertEqual(model.readModel.sources.count, 1, "同一规范化 remote = 一个 Skill Source")
        XCTAssertEqual(source.id, .remoteURL("example.com/team/skills"))
        XCTAssertEqual(Set(source.checkouts.map(\.canonicalPath)), [repoA.path, repoB.path])
        XCTAssertEqual(source.skills.count, 1, "同一 Skill Identity 不因多检出重复")
        let cards = model.readModel.checkoutCards(for: source.id)
        XCTAssertEqual(Set(cards.map(\.id)), [repoA.path, repoB.path])
        XCTAssertEqual(cards.first { $0.id == repoA.path }?.state, .checkUnknown)
        XCTAssertEqual(cards.first { $0.id == repoB.path }?.state, .detached)
        XCTAssertEqual(cards.first { $0.id == repoA.path }?.facts.originRemoteURL, remoteURL)

        let target = try XCTUnwrap(source.skills.first?.id)
        let created = await model.createSourceMapping(
            installationCanonicalPath: copy.path,
            targetIdentity: target
        )
        XCTAssertTrue(created)
        let mappedSource = try XCTUnwrap(model.readModel.sourceItem(for: source.id))
        XCTAssertEqual(Set(mappedSource.checkouts.map(\.canonicalPath)), [repoA.path, repoB.path])
        XCTAssertTrue(mappedSource.skills.first?.installations.contains {
            $0.canonicalPath == copy.path && $0.isManuallyMapped
        } == true)
        let mappedCards = model.readModel.checkoutCards(for: source.id)
        XCTAssertEqual(Set(mappedCards.map(\.id)), [repoA.path, repoB.path])
        XCTAssertEqual(mappedCards.first { $0.id == repoA.path }?.state, .checkUnknown)
        XCTAssertEqual(mappedCards.first { $0.id == repoB.path }?.state, .detached)
    }

    @MainActor
    func testTwoEligibleCheckoutsAreReturnedAsTransientSortedChoices() async throws {
        let repoA = tmp.appendingPathComponent("eligible-a")
        let repoB = tmp.appendingPathComponent("eligible-b")
        try makeWorkTree(at: repoA)
        try makeWorkTree(at: repoB)
        try writeSkill(at: repoA.appendingPathComponent("skills/helper"), name: "helper")
        try writeSkill(at: repoA.appendingPathComponent("skills/only-a"), name: "only-a")
        try writeSkill(at: repoB.appendingPathComponent("skills/helper"), name: "helper")
        let remoteURL = "https://example.com/team/eligible.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/eligible")
        let tip = String(repeating: "e", count: 40)
        let factsByPath = Dictionary(uniqueKeysWithValues: [repoB, repoA].map { repo in
            (
                repo.path,
                updateFacts(
                    path: repo.path,
                    remoteURL: remoteURL,
                    headSHA: String(repeating: repo == repoA ? "a" : "b", count: 40),
                    remoteTipSHA: tip,
                    relativePosition: .behindOnly(1)
                )
            )
        })
        let observations = try Dictionary(uniqueKeysWithValues: factsByPath.map { path, facts in
            (
                path,
                CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: tip,
                    identityDigest: try XCTUnwrap(CheckoutEligibility.identityDigest(
                        facts: facts,
                        sourceKey: sourceKey
                    ))
                )
            )
        })
        let dataDirectory = tmp.appendingPathComponent("eligible-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: observations,
            visibilityClaims: []
        ))
        let model = AppModel(
            personalRoots: [repoB.path, repoA.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: FakeGitInspector(factsByPath: factsByPath)
        )
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let identity = try XCTUnwrap(source.skills.first { $0.displayName == "helper" }?.id)

        XCTAssertEqual(model.eligibleUpdateCheckoutPaths(for: identity), [repoA.path, repoB.path])
        XCTAssertEqual(
            source.skills(atCheckoutCanonicalPath: repoA.path).map(\.displayName),
            ["helper", "only-a"]
        )
        XCTAssertEqual(
            source.skills(atCheckoutCanonicalPath: repoB.path).map(\.displayName),
            ["helper"],
            "确认影响名单必须按所选物理检出生成，不能使用其他 clone 的 Skill 并集"
        )

        let relaunched = AppModel(
            personalRoots: [repoB.path, repoA.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: FakeGitInspector(factsByPath: factsByPath)
        )
        await relaunched.start()
        XCTAssertEqual(
            relaunched.eligibleUpdateCheckoutPaths(for: identity),
            [repoA.path, repoB.path],
            "检出选择只来自当次实时投影，不保存默认目标"
        )
    }

    @MainActor
    func testRestartHidesStaleSuccessfulObservationWithoutDeletingItAndRevivesWhenFactsReturn() async throws {
        let repo = tmp.appendingPathComponent("repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/helper"), name: "helper")
        let remoteURL = "https://example.com/team/skills.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/skills")
        let dataDirectory = tmp.appendingPathComponent("data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = CheckoutIdentityDigest(
            checkoutCanonicalPath: repo.path,
            gitCommonDirIdentifier: repo.path + "/.git",
            normalizedRemoteURL: sourceKey.registryValue,
            branchName: "main",
            upstreamRefName: "origin/main"
        )
        let completedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let observation = CheckoutObservation(
            result: .success,
            completedAt: completedAt,
            remoteTipSHA: "observed-tip",
            identityDigest: digest
        )
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [repo.path: observation],
            visibilityClaims: []
        ))
        let staleFacts = CheckoutGitFacts(
            checkoutPath: repo.path,
            gitCommonDirectory: repo.path + "/.git",
            head: .branch(name: "main", sha: "head"),
            originRemoteURL: remoteURL,
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: remoteURL,
                sha: "moved-tip"
            ),
            dirty: .clean,
            relativePosition: .unknown,
            worktrees: [GitWorktree(path: repo.path, branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
        let staleModel = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: FakeGitInspector(factsByPath: [repo.path: staleFacts])
        )

        await staleModel.start()

        let staleSource = try XCTUnwrap(staleModel.readModel.sources.first)
        let staleCard = try XCTUnwrap(staleModel.readModel.checkoutCards(for: staleSource.id).first)
        XCTAssertEqual(staleCard.state, .checkUnknown)
        XCTAssertNil(staleCard.observation, "无效成功观察必须按从未检查投影，不显示旧观察时间")
        XCTAssertNil(staleModel.checkRunProgress, "重启不得恢复检查中状态")
        guard case .ready(let retained) = await Persistence(directoryURL: dataDirectory).loadRegistry() else {
            return XCTFail("失效观察仍应保留在 Registry")
        }
        XCTAssertEqual(retained.checkoutObservations[repo.path], observation)

        let restoredFacts = CheckoutGitFacts(
            checkoutPath: repo.path,
            gitCommonDirectory: repo.path + "/.git",
            head: .branch(name: "main", sha: "head"),
            originRemoteURL: remoteURL,
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: remoteURL,
                sha: "observed-tip"
            ),
            dirty: .clean,
            relativePosition: .behindOnly(1),
            worktrees: [GitWorktree(path: repo.path, branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
        let revivedModel = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: FakeGitInspector(factsByPath: [repo.path: restoredFacts])
        )

        await revivedModel.start()

        let revivedSource = try XCTUnwrap(revivedModel.readModel.sources.first)
        let revivedCard = try XCTUnwrap(revivedModel.readModel.checkoutCards(for: revivedSource.id).first)
        XCTAssertEqual(revivedCard.state, .updateAvailable)
        XCTAssertEqual(revivedCard.observation?.completedAt, completedAt)
        XCTAssertFalse(revivedCard.isChecking)
    }

    @MainActor
    func testRestartDoesNotRebindFailureObservationAfterIdentityChanges() async throws {
        let repo = tmp.appendingPathComponent("repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/helper"), name: "helper")
        let remoteURL = "https://example.com/team/skills.git"
        let dataDirectory = tmp.appendingPathComponent("data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let observation = CheckoutObservation(
            result: .failure,
            completedAt: Date(timeIntervalSince1970: 1_700_000_000),
            remoteTipSHA: nil,
            identityDigest: CheckoutIdentityDigest(
                checkoutCanonicalPath: repo.path,
                gitCommonDirIdentifier: repo.path + "/.git",
                normalizedRemoteURL: "example.com/team/skills",
                branchName: "main",
                upstreamRefName: "origin/main"
            )
        )
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [repo.path: observation],
            visibilityClaims: []
        ))
        let reboundFacts = checkoutFacts(
            path: repo.path,
            remoteURL: remoteURL,
            head: .branch(name: "other", sha: "head")
        )
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: FakeGitInspector(factsByPath: [repo.path: reboundFacts])
        )

        await model.start()

        let source = try XCTUnwrap(model.readModel.sources.first)
        let card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown)
        XCTAssertNil(card.observation, "旧失败观察不得错绑到 branch/upstream 已变化的检出")
        guard case .ready(let retained) = await Persistence(directoryURL: dataDirectory).loadRegistry() else {
            return XCTFail("身份变化只影响投影，不删除观察槽")
        }
        XCTAssertEqual(retained.checkoutObservations[repo.path], observation)
    }

    @MainActor
    func testCheckNowPublishesFreshObservationAndUpdateAvailableState() async throws {
        let repo = tmp.appendingPathComponent("repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/helper"), name: "helper")
        let remoteURL = "https://example.com/team/skills.git"
        let initial = checkoutFacts(path: repo.path, remoteURL: remoteURL)
        let checked = CheckoutGitFacts(
            checkoutPath: repo.path,
            gitCommonDirectory: repo.path + "/.git",
            head: .branch(name: "main", sha: "head"),
            originRemoteURL: remoteURL,
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: remoteURL,
                sha: "remote-tip"
            ),
            dirty: .clean,
            relativePosition: .behindOnly(1),
            worktrees: [GitWorktree(path: repo.path, branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
        let git = FakeCheckGitClient(initial: initial, checked: checked)
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data")),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        XCTAssertTrue(model.canStartCheckRun)

        await model.checkNow()

        XCTAssertEqual(model.checkRunSummary?.outcome, .complete)
        XCTAssertNil(model.checkRunProgress)
        let source = try XCTUnwrap(model.readModel.sources.first)
        let card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .updateAvailable)
        XCTAssertEqual(card.observation?.remoteTipSHA, "remote-tip")
        XCTAssertNotNil(card.observation?.completedAt)
        let fetchCount = await git.fetchCount
        XCTAssertEqual(fetchCount, 1)

        let relaunchedGit = FakeCheckGitClient(initial: checked, checked: checked)
        let relaunched = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data")),
            gitInspector: relaunchedGit,
            gitExecutor: relaunchedGit
        )
        await relaunched.start()
        let relaunchedSource = try XCTUnwrap(relaunched.readModel.sources.first)
        let relaunchedCard = try XCTUnwrap(relaunched.readModel.checkoutCards(for: relaunchedSource.id).first)
        XCTAssertEqual(relaunchedCard.state, .updateAvailable)
        XCTAssertEqual(relaunchedCard.observation?.remoteTipSHA, "remote-tip")
    }

    @MainActor
    func testCheckRunMutexDisablesBothRunEntrancesUntilTheRunFinishes() async throws {
        let repo = tmp.appendingPathComponent("check-mutex-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        let remoteURL = "https://example.com/team/check-mutex.git"
        let initial = checkoutFacts(path: repo.path, remoteURL: remoteURL)
        let checked = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: String(repeating: "a", count: 40),
            remoteTipSHA: String(repeating: "b", count: 40),
            relativePosition: .behindOnly(1)
        )
        let git = BlockingCheckGitClient(initial: initial, checked: checked)
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("check-mutex-data")),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let selected = try XCTUnwrap(model.readModel.sources.first?.skills.first?.id)
        let checkTask = Task { await model.checkNow() }
        await git.waitUntilFetchStarts()

        XCTAssertEqual(model.activeRun, .check)
        XCTAssertFalse(model.canStartCheckRun)
        XCTAssertFalse(model.canStartUpdateRun)
        XCTAssertTrue(model.checkRunDisabledReason.contains("检查"))
        XCTAssertTrue(model.updateRunDisabledReason.contains("检查"))
        do {
            try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
            XCTFail("Check Run 中不得启动 Update Run")
        } catch let error as UpdateRunContractError {
            XCTAssertEqual(error, .runInProgress)
        }

        await git.finishFetch()
        await checkTask.value
        XCTAssertNil(model.activeRun)
        XCTAssertTrue(model.canStartCheckRun)
        XCTAssertTrue(model.canStartUpdateRun)
    }

    @MainActor
    func testUpdateIntentsExposeTransientCheckoutChoiceConfirmExactPlanAndRefreshToUpToDate() async throws {
        let repo = tmp.appendingPathComponent("update-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        try writeSkill(at: repo.appendingPathComponent("skills/two"), name: "Two")
        let remoteURL = "https://example.com/team/update-skills.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/update-skills")
        let oldHead = String(repeating: "a", count: 40)
        let target = String(repeating: "b", count: 40)
        let localFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: target,
            relativePosition: .unknown
        )
        let checkedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: target,
            relativePosition: .behindOnly(1)
        )
        let updatedLocalFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .unknown
        )
        let updatedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .upToDate
        )
        let dataDirectory = tmp.appendingPathComponent("update-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: localFacts, sourceKey: sourceKey))
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [
                repo.path: CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: target,
                    identityDigest: digest
                ),
            ],
            visibilityClaims: []
        ))
        let git = FakeUpdateGitClient(
            localFacts: localFacts,
            checkedFacts: checkedFacts,
            updatedLocalFacts: updatedLocalFacts,
            updatedFacts: updatedFacts,
            blockFastForward: true
        )
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let selected = try XCTUnwrap(source.skills.first { $0.displayName == "One" }?.id)
        XCTAssertEqual(model.eligibleUpdateCheckoutPaths(for: selected), [repo.path])

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)

        let plan = try XCTUnwrap(model.pendingUpdateBatch?.ready.first?.plan)
        XCTAssertEqual(plan.targetSHA, target)
        XCTAssertEqual(plan.affectedSkills.map(\.displayName), ["One", "Two"])
        XCTAssertNil(model.updateBatchResult?.items.first?.outcome)
        XCTAssertEqual(model.activeRun, .updateAwaitingConfirmation)
        XCTAssertFalse(model.canStartCheckRun)
        XCTAssertFalse(model.canStartUpdateRun)
        XCTAssertTrue(model.checkRunDisabledReason.contains("更新"))
        XCTAssertTrue(model.updateRunDisabledReason.contains("更新"))

        let confirmation = try XCTUnwrap(model.pendingUpdateBatch?.id)
        let confirmTask = Task { try await model.confirmUpdate(confirmation) }
        await git.waitUntilFastForwardStarts()
        XCTAssertEqual(model.activeRun, .updateExecuting)
        XCTAssertNil(model.pendingUpdateBatch, "确认后必须在首次 await 前关闭取消入口")
        await model.cancelUpdate(confirmation)
        XCTAssertEqual(model.activeRun, .updateExecuting, "执行中的更新不得被取消或替换")
        XCTAssertNil(model.updateBatchResult?.items.first?.outcome)
        do {
            try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
            XCTFail("执行中的 Update Run 不得启动第二个 Update Run")
        } catch let error as UpdateRunContractError {
            XCTAssertEqual(error, .runInProgress)
        }
        let inFlightAudit = await Persistence(directoryURL: dataDirectory).loadAuditEvidence()
        XCTAssertEqual(inFlightAudit.records.map(\.updateRunPhase), [.started])
        await git.finishFastForward()
        try await confirmTask.value

        XCTAssertNil(model.pendingUpdateBatch)
        XCTAssertNil(model.activeRun)
        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .success(checkoutPath: repo.path, targetSHA: target))
        XCTAssertNil(model.updateBatchResult?.scanFailure)
        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .upToDate)
        let fastForwardCount = await git.fastForwardCount
        let postUpdateRefreshCount = await git.localInspectionsAfterFastForward
        XCTAssertEqual(fastForwardCount, 1)
        XCTAssertGreaterThanOrEqual(postUpdateRefreshCount, 1, "成功后必须触发完整 Discovery 刷新")
        let audit = await Persistence(directoryURL: dataDirectory).loadAuditEvidence()
        XCTAssertEqual(audit.records.map(\.updateRunID), [plan.runID, plan.runID])
    }

    @MainActor
    func testPrepareUpdateNoopPublishesRecheckedFactsAndInvalidatesOldObservation() async throws {
        let head = String(repeating: "1", count: 40)
        let fixture = try await makeObservedUpdateFixture(
            name: "noop-update",
            headSHA: head,
            observedTipSHA: String(repeating: "2", count: 40),
            preparedTipSHA: head,
            preparedPosition: .upToDate
        )
        let (model, source, selected, checkoutPath) = fixture
        XCTAssertEqual(model.readModel.checkoutCards(for: source.id).first?.state, .updateAvailable)

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .upToDate)
        XCTAssertNil(model.pendingUpdateBatch)
        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .upToDate, "重查 noop 后卡片不得保留入口时刻的可更新状态")
        XCTAssertNil(refreshedCard.observation, "fetch 改变 remote-tracking tip 后旧观察必须按 freshness 失效")
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
    }

    @MainActor
    func testPrepareUpdateFailureInvalidatesEntranceObservation() async throws {
        let fixture = try await makeObservedUpdateFixture(
            name: "failed-prepare",
            headSHA: String(repeating: "3", count: 40),
            observedTipSHA: String(repeating: "4", count: 40),
            preparedTipSHA: String(repeating: "9", count: 40),
            failFetch: true
        )
        let (model, source, selected, checkoutPath) = fixture
        XCTAssertEqual(model.readModel.checkoutCards(for: source.id).first?.state, .updateAvailable)

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .failed(UpdateRunFailure(reason: .fetchFailure)))
        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .checkUnknown)
        XCTAssertNil(refreshedCard.observation)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)

        await model.rescan()
        XCTAssertEqual(model.readModel.checkoutCards(for: source.id).first?.state, .checkUnknown)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
    }

    @MainActor
    func testPrepareUpdateFetchFailureWithUnchangedTipRequiresNewCheckWithoutDeletingObservation() async throws {
        let observedTip = String(repeating: "a", count: 40)
        let fixture = try await makeObservedUpdateFixture(
            name: "failed-prepare-unchanged-tip",
            headSHA: String(repeating: "b", count: 40),
            observedTipSHA: observedTip,
            failFetch: true
        )
        let (model, source, selected, checkoutPath) = fixture
        XCTAssertEqual(model.readModel.checkoutCards(for: source.id).first?.state, .updateAvailable)

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .failed(UpdateRunFailure(reason: .fetchFailure)))
        var card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "fetch 失败后不得继续消费仍 fresh 的入口观察")
        XCTAssertNil(card.observation)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
        guard case .ready(let retained) = await Persistence(
            directoryURL: tmp.appendingPathComponent("failed-prepare-unchanged-tip-data")
        ).loadRegistry() else {
            return XCTFail("Registry 应保持可读")
        }
        XCTAssertEqual(retained.checkoutObservations[checkoutPath]?.remoteTipSHA, observedTip)

        await model.rescan()
        card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "重新扫描不得恢复失败前的可更新状态")
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
    }

    @MainActor
    func testPrepareUpdateBlockedPublishesBlockingStateAndRecovery() async throws {
        let fixture = try await makeObservedUpdateFixture(
            name: "blocked-prepare",
            headSHA: String(repeating: "5", count: 40),
            observedTipSHA: String(repeating: "6", count: 40),
            preparedPosition: .diverged(ahead: 1, behind: 1)
        )
        let (model, source, selected, checkoutPath) = fixture

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)

        let failure = UpdateRunFailure(reason: .preconditionChanged, blockingState: .diverged)
        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .failed(failure))
        XCTAssertEqual(failure.recoveryDirection, CheckoutGitState.diverged.recoveryDirection)
        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .diverged)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
    }

    @MainActor
    func testConfirmUpdateFailureInvalidatesEntranceObservation() async throws {
        let fixture = try await makeObservedUpdateFixture(
            name: "failed-confirm",
            headSHA: String(repeating: "7", count: 40),
            observedTipSHA: String(repeating: "8", count: 40),
            preparedTipSHA: String(repeating: "9", count: 40),
            failFastForward: true
        )
        let (model, source, selected, checkoutPath) = fixture
        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)
        XCTAssertNotNil(model.pendingUpdateBatch)

        try await model.confirmUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .failed(UpdateRunFailure(reason: .commandFailure)))
        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .checkUnknown)
        XCTAssertNil(refreshedCard.observation)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)

        await model.rescan()
        XCTAssertEqual(model.readModel.checkoutCards(for: source.id).first?.state, .checkUnknown)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
    }

    @MainActor
    func testConfirmUpdateFastForwardFailureWithUnchangedTipRequiresNewCheckWithoutDeletingObservation() async throws {
        let observedTip = String(repeating: "c", count: 40)
        let fixture = try await makeObservedUpdateFixture(
            name: "failed-confirm-unchanged-tip",
            headSHA: String(repeating: "d", count: 40),
            observedTipSHA: observedTip,
            failFastForward: true
        )
        let (model, source, selected, checkoutPath) = fixture
        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: checkoutPath)

        try await model.confirmUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .failed(UpdateRunFailure(reason: .commandFailure)))
        var card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "ff-only 失败后不得继续消费仍 fresh 的入口观察")
        XCTAssertNil(card.observation)
        XCTAssertTrue(model.eligibleUpdateCheckoutPaths(for: selected).isEmpty)
        guard case .ready(let retained) = await Persistence(
            directoryURL: tmp.appendingPathComponent("failed-confirm-unchanged-tip-data")
        ).loadRegistry() else {
            return XCTFail("Registry 应保持可读")
        }
        XCTAssertEqual(retained.checkoutObservations[checkoutPath]?.remoteTipSHA, observedTip)

        await model.rescan()
        card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "重新扫描不得恢复失败前的可更新状态")
        await model.checkNow()
        card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .updateAvailable, "新的成功检查才恢复更新判断")
    }

    @MainActor
    func testCancelUpdateIgnoresFreshObservationUntilNewCheckAndWritesCancelledAudit() async throws {
        let repo = tmp.appendingPathComponent("cancel-update-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        let remoteURL = "https://example.com/team/cancel-update.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/cancel-update")
        let oldHead = String(repeating: "1", count: 40)
        let observedTip = String(repeating: "2", count: 40)
        let localFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: observedTip,
            relativePosition: .unknown
        )
        let checkedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: observedTip,
            relativePosition: .behindOnly(1)
        )
        let preparedLocalFacts = localFacts
        let preparedFacts = checkedFacts
        let dataDirectory = tmp.appendingPathComponent("cancel-update-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: localFacts, sourceKey: sourceKey))
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [
                repo.path: CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: observedTip,
                    identityDigest: digest
                ),
            ],
            visibilityClaims: []
        ))
        let git = FakeUpdateGitClient(
            localFacts: localFacts,
            checkedFacts: checkedFacts,
            preparedLocalFacts: preparedLocalFacts,
            preparedFacts: preparedFacts,
            updatedLocalFacts: preparedLocalFacts,
            updatedFacts: preparedFacts
        )
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let selected = try XCTUnwrap(source.skills.first?.id)

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
        let plan = try XCTUnwrap(model.pendingUpdateBatch?.ready.first?.plan)
        XCTAssertEqual(model.activeRun, .updateAwaitingConfirmation)
        let fetchCount = await git.fetchCount
        await model.checkNow()
        let fetchCountAfterBlockedCheck = await git.fetchCount
        XCTAssertEqual(fetchCountAfterBlockedCheck, fetchCount, "Update Run 中不得并发启动 Check Run")
        do {
            try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
            XCTFail("Update Run 之间必须互斥")
        } catch let error as UpdateRunContractError {
            XCTAssertEqual(error, .runInProgress)
        }

        await model.cancelUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        XCTAssertNil(model.pendingUpdateBatch)
        XCTAssertNil(model.activeRun)
        XCTAssertTrue(model.canStartCheckRun)
        XCTAssertTrue(model.canStartUpdateRun)
        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .cancelled(checkoutPath: repo.path))
        XCTAssertTrue(UpdateResult.cancellationConsequence.contains("尚未检查"))
        XCTAssertTrue(UpdateResult.cancellationConsequence.contains("重新检查"))
        var card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "旧观察仍 fresh 时，取消也必须回到尚未检查")
        let auditAfterCancellation = await Persistence(directoryURL: dataDirectory).loadAuditEvidence()
        XCTAssertEqual(auditAfterCancellation.records.count, 1)
        XCTAssertEqual(auditAfterCancellation.records.first?.updateRunID, plan.runID)
        XCTAssertEqual(auditAfterCancellation.records.first?.outcome, .cancelled)

        await model.rescan()
        card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .checkUnknown, "重新扫描不得恢复取消前的可更新状态")
        await model.checkNow()
        card = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(card.state, .updateAvailable, "新的成功检查才恢复更新判断")
    }

    @MainActor
    func testSuccessfulUpdateUsesPostVerifyFactsWhenPrepareFetchMovesPastStoredObservation() async throws {
        let repo = tmp.appendingPathComponent("advanced-tip-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        let remoteURL = "https://example.com/team/advanced-tip.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/advanced-tip")
        let oldHead = String(repeating: "1", count: 40)
        let observedTip = String(repeating: "2", count: 40)
        let target = String(repeating: "3", count: 40)
        let localFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: observedTip,
            relativePosition: .unknown
        )
        let checkedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: observedTip,
            relativePosition: .behindOnly(1)
        )
        let preparedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: target,
            relativePosition: .behindOnly(2)
        )
        let updatedLocalFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .unknown
        )
        let updatedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .upToDate
        )
        let dataDirectory = tmp.appendingPathComponent("advanced-tip-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: localFacts, sourceKey: sourceKey))
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [
                repo.path: CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: observedTip,
                    identityDigest: digest
                ),
            ],
            visibilityClaims: []
        ))
        let git = FakeUpdateGitClient(
            localFacts: localFacts,
            checkedFacts: checkedFacts,
            preparedFacts: preparedFacts,
            updatedLocalFacts: updatedLocalFacts,
            updatedFacts: updatedFacts
        )
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let selected = try XCTUnwrap(source.skills.first?.id)

        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
        XCTAssertEqual(model.pendingUpdateBatch?.ready.first?.plan.targetSHA, target)
        XCTAssertEqual(model.pendingUpdateBatch?.ready.first?.plan.behindCount, 2)
        try await model.confirmUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        let refreshedCard = try XCTUnwrap(model.readModel.checkoutCards(for: source.id).first)
        XCTAssertEqual(refreshedCard.state, .upToDate)
        XCTAssertNil(refreshedCard.observation, "旧观察保持不改写；本次刷新只消费 Update post-verify 一次性事实")
        guard case .ready(let retained) = await Persistence(directoryURL: dataDirectory).loadRegistry() else {
            return XCTFail("Registry 应保持可读")
        }
        XCTAssertEqual(retained.checkoutObservations[repo.path]?.remoteTipSHA, observedTip)
    }

    @MainActor
    func testSuccessfulUpdateKeepsSuccessWhenFullRefreshFailsAndDoesNotRollback() async throws {
        let repo = tmp.appendingPathComponent("refresh-failure-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        let remoteURL = "https://example.com/team/refresh-failure.git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/refresh-failure")
        let oldHead = String(repeating: "c", count: 40)
        let target = String(repeating: "d", count: 40)
        let localFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: target,
            relativePosition: .unknown
        )
        let checkedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: oldHead,
            remoteTipSHA: target,
            relativePosition: .behindOnly(1)
        )
        let updatedLocalFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .unknown
        )
        let updatedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: target,
            remoteTipSHA: target,
            relativePosition: .upToDate
        )
        let dataDirectory = tmp.appendingPathComponent("refresh-failure-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: localFacts, sourceKey: sourceKey))
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [ProjectScanRootRecord(canonicalPath: repo.path, asFoundPath: repo.path)],
            sourceMappings: [:],
            checkoutObservations: [
                repo.path: CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: target,
                    identityDigest: digest
                ),
            ],
            visibilityClaims: []
        ))
        let git = FakeUpdateGitClient(
            localFacts: localFacts,
            checkedFacts: checkedFacts,
            updatedLocalFacts: updatedLocalFacts,
            updatedFacts: updatedFacts,
            removePathOnFastForward: repo
        )
        let model = AppModel(
            personalRoots: [],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let selected = try XCTUnwrap(model.readModel.sources.first?.skills.first?.id)
        try await model.prepareUpdate(skillIdentity: selected, checkoutPath: repo.path)
        try await model.confirmUpdate(try XCTUnwrap(model.pendingUpdateBatch?.id))

        XCTAssertEqual(model.updateBatchResult?.items.first?.outcome, .success(checkoutPath: repo.path, targetSHA: target))
        XCTAssertEqual(model.updateBatchResult?.scanFailure?.outcome, .failed)
        XCTAssertFalse(fm.fileExists(atPath: repo.path), "测试必须真实制造完整扫描刷新失败")
        let fastForwardCount = await git.fastForwardCount
        XCTAssertEqual(fastForwardCount, 1, "刷新失败不得触发任何回滚或第二次 Git 写入")
    }

    private func checkoutFacts(
        path: String,
        remoteURL: String,
        head: GitHead = .branch(name: "main", sha: "aaaa")
    ) -> CheckoutGitFacts {
        CheckoutGitFacts(
            checkoutPath: path,
            gitCommonDirectory: path + "/.git",
            head: head,
            originRemoteURL: remoteURL,
            upstream: head.branchName.map {
                GitUpstream(ref: "origin/\($0)", remoteName: "origin", remoteURL: remoteURL)
            },
            dirty: .clean,
            relativePosition: .unknown,
            worktrees: [GitWorktree(path: path, branch: head.branchName)],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
    }

    private func makeDirectoryReadModel(
        _ rows: [(name: String, states: [CheckoutGitState])],
        unattributedNames: [String] = [],
        invalidMappingPaths: [String] = []
    ) -> SkillReadModel {
        let sources = rows.map { row in
            let key = SkillSourceKey.remoteURL("example.com/\(row.name)")
            return SkillSourceItem(
                id: key,
                displayName: row.name,
                skills: [],
                checkouts: row.states.indices.map {
                    SkillSourceCheckout(canonicalPath: "/\(row.name)/\($0)")
                }
            )
        }
        let cards = Dictionary(uniqueKeysWithValues: zip(sources, rows).map { source, row in
            (
                source.id,
                row.states.enumerated().map { index, state in
                    CheckoutCardReadModel(
                        facts: checkoutFacts(
                            path: "/\(row.name)/\(index)",
                            remoteURL: "https://example.com/\(row.name).git"
                        ),
                        state: state
                    )
                }
            )
        })
        return SkillReadModel(
            sources: sources,
            unattributedInstallations: unattributedNames.map {
                UnattributedInstallationItem(
                    id: $0,
                    displayName: $0,
                    canonicalPath: "/\($0)",
                    installations: []
                )
            },
            invalidMappings: invalidMappingPaths.map {
                SourceMappingProjection(
                    installationCanonicalPath: $0,
                    targetIdentity: SkillIdentity(
                        sourceKey: .localPath("/missing-source"),
                        repositoryRelativePath: "missing-skill"
                    ),
                    validity: .invalid(.sourceNotFound)
                )
            },
            issues: [],
            scanOutcome: .complete,
            checkoutCardsBySource: cards
        )
    }

    private func directoryRootNames(in readModel: SkillReadModel) -> [String] {
        readModel.directoryNodes(collapsedSources: []).compactMap { node in
            switch node {
            case .source(let key):
                return readModel.sourceItem(for: key)?.displayName
            case .unattributedInstallation(let id):
                return readModel.unattributedItem(for: id)?.displayName
            case .invalidMapping(let path):
                return URL(fileURLWithPath: path).lastPathComponent
            case .skill:
                return nil
            }
        }
    }

    private struct FakeGitInspector: GitInspecting {
        let factsByPath: [String: CheckoutGitFacts]

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            factsByPath[checkoutPath] ?? CheckoutGitFacts(
                checkoutPath: checkoutPath,
                gitCommonDirectory: nil,
                head: nil,
                originRemoteURL: nil,
                upstream: nil,
                dirty: .clean,
                relativePosition: .unknown,
                worktrees: [],
                siblingBranchConflict: false,
                inspectionFailure: .notAWorkTree
            )
        }
    }

    @MainActor
    private func makeObservedUpdateFixture(
        name: String,
        headSHA: String,
        observedTipSHA: String,
        preparedTipSHA: String? = nil,
        preparedPosition: GitRelativePosition = .behindOnly(1),
        failFetch: Bool = false,
        failFastForward: Bool = false
    ) async throws -> (
        model: AppModel,
        source: SkillSourceItem,
        selected: SkillIdentity,
        checkoutPath: String
    ) {
        let repo = tmp.appendingPathComponent("\(name)-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/one"), name: "One")
        let remoteURL = "https://example.com/team/\(name).git"
        let sourceKey = SkillSourceKey.remoteURL("example.com/team/\(name)")
        let localFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: headSHA,
            remoteTipSHA: observedTipSHA,
            relativePosition: .unknown
        )
        let checkedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: headSHA,
            remoteTipSHA: observedTipSHA,
            relativePosition: .behindOnly(1)
        )
        let currentTipSHA = preparedTipSHA ?? observedTipSHA
        let preparedLocalFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: headSHA,
            remoteTipSHA: currentTipSHA,
            relativePosition: .unknown
        )
        let preparedFacts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: headSHA,
            remoteTipSHA: currentTipSHA,
            relativePosition: preparedPosition
        )
        let dataDirectory = tmp.appendingPathComponent("\(name)-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(
            facts: localFacts,
            sourceKey: sourceKey
        ))
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: [
                repo.path: CheckoutObservation(
                    result: .success,
                    completedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    remoteTipSHA: observedTipSHA,
                    identityDigest: digest
                ),
            ],
            visibilityClaims: []
        ))
        let git = FakeUpdateGitClient(
            localFacts: localFacts,
            checkedFacts: checkedFacts,
            preparedLocalFacts: preparedLocalFacts,
            preparedFacts: preparedFacts,
            updatedLocalFacts: preparedLocalFacts,
            updatedFacts: preparedFacts,
            failFetch: failFetch,
            failFastForward: failFastForward
        )
        let model = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        let source = try XCTUnwrap(model.readModel.sources.first)
        let selected = try XCTUnwrap(source.skills.first?.id)
        return (model, source, selected, repo.path)
    }

    private func updateFacts(
        path: String,
        remoteURL: String,
        headSHA: String,
        remoteTipSHA: String,
        relativePosition: GitRelativePosition
    ) -> CheckoutGitFacts {
        CheckoutGitFacts(
            checkoutPath: path,
            gitCommonDirectory: path + "/.git",
            head: .branch(name: "main", sha: headSHA),
            originRemoteURL: remoteURL,
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: remoteURL,
                sha: remoteTipSHA
            ),
            dirty: .clean,
            relativePosition: relativePosition,
            worktrees: [GitWorktree(path: path, branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
    }

    private actor FakeUpdateGitClient: GitInspecting, GitExecuting {
        let localFacts: CheckoutGitFacts
        let checkedFacts: CheckoutGitFacts
        let preparedLocalFacts: CheckoutGitFacts
        let preparedFacts: CheckoutGitFacts
        let updatedLocalFacts: CheckoutGitFacts
        let updatedFacts: CheckoutGitFacts
        private(set) var fetchCount = 0
        private(set) var fastForwardCount = 0
        private(set) var localInspectionsAfterFastForward = 0
        let removePathOnFastForward: URL?
        let blockFastForward: Bool
        let failFetch: Bool
        let failFastForward: Bool
        private var fastForwardStarted = false
        private var fastForwardStartWaiter: CheckedContinuation<Void, Never>?
        private var fastForwardFinishWaiter: CheckedContinuation<Void, Never>?

        init(
            localFacts: CheckoutGitFacts,
            checkedFacts: CheckoutGitFacts,
            preparedLocalFacts: CheckoutGitFacts? = nil,
            preparedFacts: CheckoutGitFacts? = nil,
            updatedLocalFacts: CheckoutGitFacts,
            updatedFacts: CheckoutGitFacts,
            removePathOnFastForward: URL? = nil,
            blockFastForward: Bool = false,
            failFetch: Bool = false,
            failFastForward: Bool = false
        ) {
            self.localFacts = localFacts
            self.checkedFacts = checkedFacts
            self.preparedLocalFacts = preparedLocalFacts ?? localFacts
            self.preparedFacts = preparedFacts ?? checkedFacts
            self.updatedLocalFacts = updatedLocalFacts
            self.updatedFacts = updatedFacts
            self.removePathOnFastForward = removePathOnFastForward
            self.blockFastForward = blockFastForward
            self.failFetch = failFetch
            self.failFastForward = failFastForward
        }

        func waitUntilFastForwardStarts() async {
            if fastForwardStarted { return }
            await withCheckedContinuation { fastForwardStartWaiter = $0 }
        }

        func finishFastForward() {
            fastForwardFinishWaiter?.resume()
            fastForwardFinishWaiter = nil
        }

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
            fetchCount += 1
            if failFetch { throw TestGitFailure.fetch }
        }

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
            if failFastForward { throw TestGitFailure.fastForward }
            fastForwardStarted = true
            fastForwardStartWaiter?.resume()
            fastForwardStartWaiter = nil
            if blockFastForward {
                await withCheckedContinuation { fastForwardFinishWaiter = $0 }
            }
            XCTAssertEqual(targetSHA, updatedFacts.head?.sha)
            fastForwardCount += 1
            if let removePathOnFastForward {
                try FileManager.default.removeItem(at: removePathOnFastForward)
            }
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            guard fastForwardCount > 0 else {
                if scope == .localOnly {
                    return fetchCount == 0 ? localFacts : preparedLocalFacts
                }
                return fetchCount == 0 ? checkedFacts : preparedFacts
            }
            if scope == .localOnly { localInspectionsAfterFastForward += 1 }
            return scope == .localOnly ? updatedLocalFacts : updatedFacts
        }
    }

    private actor BlockingCheckGitClient: GitInspecting, GitExecuting {
        let initial: CheckoutGitFacts
        let checked: CheckoutGitFacts
        private var fetchStarted = false
        private var fetchStartWaiter: CheckedContinuation<Void, Never>?
        private var fetchFinishWaiter: CheckedContinuation<Void, Never>?

        init(initial: CheckoutGitFacts, checked: CheckoutGitFacts) {
            self.initial = initial
            self.checked = checked
        }

        func waitUntilFetchStarts() async {
            if fetchStarted { return }
            await withCheckedContinuation { fetchStartWaiter = $0 }
        }

        func finishFetch() {
            fetchFinishWaiter?.resume()
            fetchFinishWaiter = nil
        }

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
            fetchStarted = true
            fetchStartWaiter?.resume()
            fetchStartWaiter = nil
            await withCheckedContinuation { fetchFinishWaiter = $0 }
        }

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
            XCTFail("Check Run fake 不应执行 fast-forward")
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            scope == .localOnly ? initial : checked
        }
    }

    private actor FakeCheckGitClient: GitInspecting, GitExecuting {
        let initial: CheckoutGitFacts
        let checked: CheckoutGitFacts
        private(set) var fetchCount = 0

        init(initial: CheckoutGitFacts, checked: CheckoutGitFacts) {
            self.initial = initial
            self.checked = checked
        }

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
            fetchCount += 1
        }

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
            XCTFail("Check Run fake 不应执行 fast-forward")
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            scope == .localOnly && fetchCount == 0 ? initial : checked
        }
    }

    // MARK: - 人工来源映射（#25）

    @MainActor
    func testCrossHostGroupedMappingsInvalidateReviveAndDeletePerInstallation() async throws {
        let claudeSkill = tmp.appendingPathComponent(".claude/skills/helper")
        let codexSkill = tmp.appendingPathComponent(".codex/skills/helper")
        try writeCopySkill(at: claudeSkill, frontmatterName: "helper")
        try writeCopySkill(at: codexSkill, frontmatterName: "helper")

        let repository = tmp.appendingPathComponent("repository")
        try makeWorkTree(at: repository)
        let source = repository.appendingPathComponent("skills/source")
        try writeSkill(at: source, name: "source")

        let model = makeModel(personalRoots: [
            tmp.appendingPathComponent(".claude/skills").path,
            tmp.appendingPathComponent(".codex/skills").path,
        ])
        await model.start()
        await model.addProjectScanRoot(repository)

        let target = try XCTUnwrap(model.readModel.mappingTargets.first)
        let grouped = try XCTUnwrap(model.readModel.unattributedInstallations.first)
        XCTAssertEqual(grouped.installations.count, 2)
        for path in [claudeSkill.path, codexSkill.path] {
            let created = await model.createSourceMapping(
                installationCanonicalPath: path,
                targetIdentity: target.id
            )
            XCTAssertTrue(created)
        }
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)
        XCTAssertEqual(
            model.readModel.skillEntry(for: target.id)?.installations.filter(\.isManuallyMapped).count,
            2
        )

        try fm.removeItem(at: source.appendingPathComponent("SKILL.md"))
        await model.rescan()
        XCTAssertEqual(model.readModel.invalidMappings.count, 2)
        XCTAssertTrue(model.readModel.invalidMappings.allSatisfy {
            $0.validity == .invalid(.skillNotFound)
        })
        XCTAssertEqual(model.readModel.unattributedInstallations.first?.installations.count, 2)

        try writeSkill(at: source, name: "source")
        await model.rescan()
        XCTAssertTrue(model.readModel.invalidMappings.isEmpty)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)

        await model.removeProjectScanRoot(canonicalPath: repository.path)
        XCTAssertEqual(model.readModel.invalidMappings.count, 2)
        XCTAssertTrue(model.readModel.invalidMappings.allSatisfy {
            $0.validity == .invalid(.sourceNotFound)
        })
        XCTAssertEqual(model.readModel.unattributedInstallations.first?.installations.count, 2)

        await model.addProjectScanRoot(repository)
        XCTAssertTrue(model.readModel.invalidMappings.isEmpty)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)

        let deletedClaude = await model.deleteSourceMapping(installationCanonicalPath: claudeSkill.path)
        XCTAssertTrue(deletedClaude)
        XCTAssertEqual(
            model.readModel.unattributedInstallations.first?.installations.map(\.canonicalPath),
            [claudeSkill.path]
        )
        let deletedCodex = await model.deleteSourceMapping(installationCanonicalPath: codexSkill.path)
        XCTAssertTrue(deletedCodex)
        XCTAssertEqual(model.readModel.unattributedInstallations.first?.installations.count, 2)
        XCTAssertTrue(fm.fileExists(atPath: claudeSkill.path))
        XCTAssertTrue(fm.fileExists(atPath: codexSkill.path))
    }

    @MainActor
    func testSourceMappingMovesCopyIntoSourceAndSurvivesRestart() async throws {
        let personalRoot = tmp.appendingPathComponent("personal/skills")
        let copy = personalRoot.appendingPathComponent("copy-name")
        try writeSkill(at: copy, name: "copy-name")
        let repository = tmp.appendingPathComponent("repository")
        try makeWorkTree(at: repository)
        try writeSkill(at: repository.appendingPathComponent("skills/source-name"), name: "source-name")
        let dataDirectory = tmp.appendingPathComponent("data")
        let model = AppModel(
            personalRoots: [personalRoot.path],
            persistence: Persistence(directoryURL: dataDirectory)
        )
        await model.start()
        await model.addProjectScanRoot(repository)

        let target = try XCTUnwrap(model.readModel.mappingTargets.first)
        let created = await model.createSourceMapping(
            installationCanonicalPath: copy.path,
            targetIdentity: target.id
        )
        XCTAssertTrue(created)
        XCTAssertTrue(model.readModel.unattributedInstallations.isEmpty)

        let restarted = AppModel(
            personalRoots: [personalRoot.path],
            persistence: Persistence(directoryURL: dataDirectory)
        )
        await restarted.start()
        XCTAssertTrue(restarted.readModel.unattributedInstallations.isEmpty)
        XCTAssertTrue(restarted.readModel.skillEntry(for: target.id)?
            .installations.contains(where: { $0.canonicalPath == copy.path && $0.isManuallyMapped }) == true)
    }

    @MainActor
    func testSourceMappingRejectsStaleInstallationAndTargetWithStableReasons() async throws {
        let personalRoot = tmp.appendingPathComponent("personal/skills")
        let copy = personalRoot.appendingPathComponent("copy")
        try writeSkill(at: copy, name: "copy")
        let model = makeModel(personalRoots: [personalRoot.path])
        await model.start()
        let unavailableTarget = SkillIdentity(
            sourceKey: .localPath("/missing/repository"),
            repositoryRelativePath: "skills/missing"
        )

        let missingInstallation = await model.createSourceMapping(
            installationCanonicalPath: "/missing/installation",
            targetIdentity: unavailableTarget
        )
        XCTAssertFalse(missingInstallation)
        XCTAssertEqual(model.sourceMappingError, .installationUnavailable)

        let missingTarget = await model.createSourceMapping(
            installationCanonicalPath: copy.path,
            targetIdentity: unavailableTarget
        )
        XCTAssertFalse(missingTarget)
        XCTAssertEqual(model.sourceMappingError, .targetUnavailable)
    }

    @MainActor
    func testIncompleteScanDoesNotMarkMappingInvalidAndDeleteOnlyRemovesClaim() async throws {
        let personalRoot = tmp.appendingPathComponent("personal/skills")
        let copy = personalRoot.appendingPathComponent("copy")
        try writeSkill(at: copy, name: "copy")
        let repository = tmp.appendingPathComponent("repository")
        try makeWorkTree(at: repository)
        try writeSkill(at: repository.appendingPathComponent("source"), name: "source")
        let model = makeModel(personalRoots: [personalRoot.path])
        await model.start()
        await model.addProjectScanRoot(repository)
        let target = try XCTUnwrap(model.readModel.mappingTargets.first)
        let created = await model.createSourceMapping(
            installationCanonicalPath: copy.path,
            targetIdentity: target.id
        )
        XCTAssertTrue(created)

        try fm.removeItem(at: repository)
        await model.rescan()
        XCTAssertTrue(model.readModel.invalidMappings.isEmpty)
        let unverified = model.readModel.unattributedInstallations
            .flatMap(\.installations)
            .first { $0.canonicalPath == copy.path }
        XCTAssertEqual(unverified?.sourceMapping?.validity, .unverified)

        let deleted = await model.deleteSourceMapping(installationCanonicalPath: copy.path)
        XCTAssertTrue(deleted)
        XCTAssertNil(model.readModel.unattributedInstallations.first?.installations.first?.sourceMapping)
        XCTAssertTrue(fm.fileExists(atPath: copy.path))
    }

    // MARK: - 审计呈现三语义面与破坏性动作收口（#26）

    private func makeAuditUpdatePlan() -> AuditRecord.UpdateRunPlan {
        AuditRecord.UpdateRunPlan(
            skillIdentity: .init(
                skillSourceKey: "github.com/Owner/repo",
                repositoryRelativePath: "skills/example"
            ),
            checkoutCanonicalPath: "/checkouts/repo",
            branchName: "main",
            upstreamRefName: "origin/main",
            currentHeadSHA: String(repeating: "1", count: 40),
            targetSHA: String(repeating: "2", count: 40),
            behindCount: 1,
            affectedSkills: [
                .init(
                    skillSourceKey: "github.com/Owner/repo",
                    repositoryRelativePath: "skills/example"
                ),
            ]
        )
    }

    // 错误实现会失败：started 必须先于 terminal 处理；terminal 必须吞掉同 run 的 started；
    // 孤儿 started 必须呈现「结果未知（已中断）」而不是成功、运行中或消失。
    func testAuditProjectionCollapsesTerminalAndFlagsOrphanStartedAsInterrupted() throws {
        let plan = makeAuditUpdatePlan()
        let started = AuditRecord(
            id: "started",
            recordedAt: Date(timeIntervalSince1970: 100),
            updateRunID: "run-a",
            phase: .started,
            plan: plan
        )
        let terminal = AuditRecord(
            id: "terminal",
            recordedAt: Date(timeIntervalSince1970: 200),
            updateRunID: "run-a",
            phase: .terminal,
            plan: plan,
            outcome: .success
        )
        let orphan = AuditRecord(
            id: "orphan",
            recordedAt: Date(timeIntervalSince1970: 300),
            updateRunID: "run-b",
            phase: .started,
            plan: plan
        )
        let check = AuditRecord(
            id: "check",
            recordedAt: Date(timeIntervalSince1970: 50),
            outcome: .complete,
            checkRunScope: .init(checkableCount: 2, succeededCount: 2, failedCount: 0, skippedCount: 1)
        )
        // 乱序与 started 在 terminal 之后写入都必须折叠正确；同 run 只保留 terminal 项，
        // 位置取 terminal 的 append 位置。
        for records in [[started, terminal, orphan, check], [terminal, started, orphan, check]] {
            let projection = AuditPresentation.project(
                AuditDocument(schemaVersion: 1, records: records)
            )

            XCTAssertFalse(projection.isUnavailable)
            XCTAssertEqual(projection.items.map(\.record.id), ["check", "orphan", "terminal"],
                           "最新（append 顺序）在前；terminal 吞掉同 run 的 started")
            let collapsed = projection.items[2]
            XCTAssertEqual(collapsed.outcome, .record(.success))
            XCTAssertEqual(collapsed.outcomeDisplayName, "成功")
            let orphanItem = projection.items[1]
            XCTAssertEqual(orphanItem.outcome, .interruptedUnknown)
            XCTAssertEqual(orphanItem.outcomeDisplayName, "结果未知（已中断）")
            XCTAssertEqual(orphanItem.failureReasonCode,
                           UpdateRunFailureReason.interruptedUnknown.rawValue)
        }
    }

    func testAuditProjectionFailOpenAndEmptyStates() {
        let corrupt = AuditPresentation.project(nil)
        XCTAssertTrue(corrupt.isUnavailable)
        XCTAssertTrue(corrupt.items.isEmpty)
        XCTAssertEqual(AuditHistoryProjection.unavailableMessage, "历史不可用")

        let empty = AuditPresentation.project(.empty)
        XCTAssertFalse(empty.isUnavailable)
        XCTAssertTrue(empty.items.isEmpty)
    }

    @MainActor
    func testCorruptAuditPublishesHistoryUnavailableWhileRegistryStaysFailClosed() async throws {
        let dataDirectory = tmp.appendingPathComponent("corrupt-audit-data")
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dataDirectory.appendingPathComponent("audit-history.json"))
        try Data("{ also not json".utf8).write(to: dataDirectory.appendingPathComponent("registry.json"))
        let model = AppModel(
            personalRoots: [tmp.appendingPathComponent("missing").path],
            persistence: Persistence(directoryURL: dataDirectory)
        )

        await model.start()

        // Audit fail-open 与 Registry fail closed 的用户可观察对照：
        // 历史不可用，但 Registry 损坏仍阻断全部业务。
        XCTAssertTrue(model.auditHistory.isUnavailable)
        XCTAssertEqual(model.registryRecovery?.kind, .corrupt)
        XCTAssertFalse(model.registryReady)
        XCTAssertTrue(model.readModel.isEmpty)
        XCTAssertFalse(fm.fileExists(
            atPath: dataDirectory.appendingPathComponent("audit-history.json").path
        ), "损坏审计必须被 quarantine 丢弃重建")
    }

    @MainActor
    func testClearAuditHistoryRequiresConfirmationAndLeavesNoTombstone() async throws {
        let dataDirectory = tmp.appendingPathComponent("clear-audit-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        let target = SourceMappingRecord(
            skillSourceKey: "github.com/Owner/repo",
            repositoryRelativePath: "skills/example"
        )
        try await persistence.appendAuditEvidence(AuditRecord(
            id: "legacy",
            recordedAt: Date(timeIntervalSince1970: 1),
            outcome: .created,
            installationCanonicalPath: "/installations/example",
            target: target
        ))
        let model = AppModel(
            personalRoots: [tmp.appendingPathComponent("missing").path],
            persistence: persistence
        )
        await model.start()
        XCTAssertEqual(model.auditHistory.items.count, 1)

        await model.clearAuditHistory(confirmed: false)
        XCTAssertEqual(model.auditHistory.items.count, 1, "未确认不得清空")

        await model.clearAuditHistory(confirmed: true)

        XCTAssertFalse(model.auditHistory.isUnavailable)
        XCTAssertTrue(model.auditHistory.items.isEmpty)
        let reloaded = await Persistence(directoryURL: dataDirectory).loadAuditEvidence()
        XCTAssertTrue(reloaded.records.isEmpty, "清空只删审计集合，不留墓碑")
    }

    @MainActor
    func testMappingAndCheckRunPublishToRecentActivity() async throws {
        let personalRoot = tmp.appendingPathComponent("activity/skills")
        let copy = personalRoot.appendingPathComponent("copy")
        try writeSkill(at: copy, name: "copy")
        let repository = tmp.appendingPathComponent("activity-repository")
        try makeWorkTree(at: repository)
        try writeSkill(at: repository.appendingPathComponent("source"), name: "source")
        let model = AppModel(
            personalRoots: [personalRoot.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("activity-data"))
        )
        await model.start()
        XCTAssertTrue(model.auditHistory.items.isEmpty)
        await model.addProjectScanRoot(repository)

        let target = try XCTUnwrap(model.readModel.mappingTargets.first)
        let created = await model.createSourceMapping(
            installationCanonicalPath: copy.path,
            targetIdentity: target.id
        )
        XCTAssertTrue(created)

        // 写入点在 Registry 模块（落盘时刻）；AppModel 在打开「最近活动」时重读历史。
        await model.checkNow()

        let titles = model.auditHistory.items.map(\.title)
        XCTAssertEqual(titles, ["全量检查", "创建来源映射"], "最新在前（append 顺序反转）")
        let item = try XCTUnwrap(model.auditHistory.items.last)
        XCTAssertEqual(item.outcome, .record(.created))
        XCTAssertEqual(item.outcomeDisplayName, "已创建")
        XCTAssertEqual(item.record.target?.skillSourceKey, target.id.sourceKey.registryValue)
        XCTAssertEqual(item.record.installationCanonicalPath, copy.path)
    }

    @MainActor
    func testCheckNowWithTwentyCheckoutsInspectsEachCheckoutAtMostOnce() async throws {
        var personalRoots: [String] = []
        var initialByPath: [String: CheckoutGitFacts] = [:]
        var checkedByPath: [String: CheckoutGitFacts] = [:]
        for index in 0..<20 {
            let repo = tmp.appendingPathComponent("check-20-\(index)")
            try makeWorkTree(at: repo)
            try writeSkill(at: repo.appendingPathComponent("skills/skill-\(index)"), name: "skill-\(index)")
            personalRoots.append(repo.path)
            let remoteURL = "https://example.com/team/repo-\(index).git"
            initialByPath[repo.path] = checkoutFacts(path: repo.path, remoteURL: remoteURL)
            checkedByPath[repo.path] = updateFacts(
                path: repo.path,
                remoteURL: remoteURL,
                headSHA: String(repeating: "a", count: 40),
                remoteTipSHA: String(repeating: "b", count: 40),
                relativePosition: .behindOnly(1)
            )
        }
        let git = CountingCheckGitClient(initialByPath: initialByPath, checkedByPath: checkedByPath)
        let model = AppModel(
            personalRoots: personalRoots,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("check-20-data")),
            gitInspector: git,
            gitExecutor: git
        )
        await model.start()
        await git.resetInspectionCounts()

        await model.checkNow()

        let totalInspections = await git.totalInspectionCount
        let fetchCount = await git.fetchCount
        XCTAssertLessThanOrEqual(totalInspections, 20)
        XCTAssertEqual(totalInspections, 20)
        XCTAssertEqual(fetchCount, 20)
        XCTAssertEqual(
            model.checkRunSummary,
            CheckRunSummary(outcome: .complete, succeeded: 20, failed: 0, skipped: 0)
        )
        XCTAssertNil(model.checkRunProgress)
        for source in model.readModel.sources {
            for card in model.readModel.checkoutCards(for: source.id) {
                XCTAssertEqual(card.state, .updateAvailable)
                XCTAssertFalse(card.isChecking)
                XCTAssertEqual(card.checkOutcome, .success)
                XCTAssertNotNil(card.observation)
            }
        }
        let firstPath = try XCTUnwrap(personalRoots.first)
        model.setUpdateSelected(true, checkoutPath: firstPath)
        XCTAssertTrue(model.selectedUpdatePaths.contains(firstPath))
        model.clearUpdateSelection()
        XCTAssertTrue(model.selectedUpdatePaths.isEmpty)
        model.selectAllEligibleUpdates()
        XCTAssertEqual(model.selectedUpdatePaths, Set(personalRoots))
        model.setUpdateSelected(false, checkoutPath: firstPath)
        XCTAssertEqual(model.selectedUpdatePaths.count, personalRoots.count - 1)
    }

    @MainActor
    func testSelectAllAndPrepareAllEligibleUpdatesOnlyIncludesUpdatableCheckouts() async throws {
        var personalRoots: [String] = []
        var factsByPath: [String: CheckoutGitFacts] = [:]
        let eligibleIndexes = [0, 2]
        for index in 0..<3 {
            let repo = tmp.appendingPathComponent("bulk-\(index)")
            try makeWorkTree(at: repo)
            try writeSkill(at: repo.appendingPathComponent("skills/skill-\(index)"), name: "skill-\(index)")
            personalRoots.append(repo.path)
            let remoteURL = "https://github.com/acme/bulk-\(index).git"
            let headSHA = String(repeating: "a", count: 40)
            let targetSHA = eligibleIndexes.contains(index) ? String(repeating: "b", count: 40) : headSHA
            factsByPath[repo.path] = updateFacts(
                path: repo.path,
                remoteURL: remoteURL,
                headSHA: headSHA,
                remoteTipSHA: targetSHA,
                relativePosition: eligibleIndexes.contains(index) ? .behindOnly(2) : .upToDate
            )
        }
        let git = CountingCheckGitClient(initialByPath: factsByPath, checkedByPath: factsByPath)
        let model = AppModel(
            personalRoots: personalRoots,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("bulk-data")),
            gitInspector: git,
            gitExecutor: git
        )

        await model.start()
        await model.checkNow()

        let expectedEligible = Set([personalRoots[0], personalRoots[2]])
        XCTAssertEqual(model.eligibleUpdateCheckoutPaths, expectedEligible)

        model.selectAllEligibleUpdates()
        XCTAssertEqual(model.selectedUpdatePaths, expectedEligible)

        try await model.prepareAllEligibleUpdates()
        let batch = try XCTUnwrap(model.pendingUpdateBatch)
        XCTAssertEqual(Set(batch.ready.map(\.id)), expectedEligible)
        XCTAssertTrue(model.selectedUpdatePaths.isEmpty)
    }

    @MainActor
    func testPublishDiscoveryWithFreshObservationsInspectsEachCheckoutOnce() async throws {
        var personalRoots: [String] = []
        var factsByPath: [String: CheckoutGitFacts] = [:]
        var observations: [String: CheckoutObservation] = [:]
        let completedAt = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<5 {
            let repo = tmp.appendingPathComponent("fresh-\(index)")
            try makeWorkTree(at: repo)
            try writeSkill(at: repo.appendingPathComponent("skills/skill-\(index)"), name: "skill-\(index)")
            personalRoots.append(repo.path)
            let remoteURL = "https://example.com/team/fresh-\(index).git"
            let sourceKey = SkillSourceKey.remoteURL("example.com/team/fresh-\(index)")
            let tip = index < 4 ? String(repeating: "c", count: 40) : String(repeating: "d", count: 40)
            let facts = updateFacts(
                path: repo.path,
                remoteURL: remoteURL,
                headSHA: String(repeating: "a", count: 40),
                remoteTipSHA: tip,
                relativePosition: .behindOnly(1)
            )
            factsByPath[repo.path] = facts
            let digest = try XCTUnwrap(CheckoutEligibility.identityDigest(facts: facts, sourceKey: sourceKey))
            observations[repo.path] = CheckoutObservation(
                result: .success,
                completedAt: completedAt,
                remoteTipSHA: String(repeating: "c", count: 40),
                identityDigest: digest
            )
        }
        let dataDirectory = tmp.appendingPathComponent("fresh-data")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [],
            sourceMappings: [:],
            checkoutObservations: observations,
            visibilityClaims: []
        ))
        let git = CountingCheckGitClient(initialByPath: factsByPath, checkedByPath: factsByPath)
        let model = AppModel(
            personalRoots: personalRoots,
            persistence: Persistence(directoryURL: dataDirectory),
            gitInspector: git,
            gitExecutor: git
        )

        await model.start()

        let startCounts = await git.inspectionCountsByPath
        XCTAssertEqual(startCounts.count, 5)
        for (path, count) in startCounts {
            XCTAssertEqual(count, 1, "start() 不得重复检查 \(path)")
        }
        for index in 0..<5 {
            let sourceKey = SkillSourceKey.remoteURL("example.com/team/fresh-\(index)")
            let card = try XCTUnwrap(model.readModel.checkoutCards(for: sourceKey).first)
            if index < 4 {
                XCTAssertEqual(card.state, .updateAvailable)
                XCTAssertEqual(card.observation?.completedAt, completedAt)
            } else {
                XCTAssertEqual(card.state, .checkUnknown)
                XCTAssertNil(card.observation)
            }
        }

        await git.resetInspectionCounts()
        await model.rescan()

        let rescanCounts = await git.inspectionCountsByPath
        XCTAssertEqual(rescanCounts.count, 5)
        for (path, count) in rescanCounts {
            XCTAssertEqual(count, 1, "rescan() 不得重复检查 \(path)")
        }
    }

    @MainActor
    func testPublishDiscoveryRunsBoundedConcurrentInspectionsAndCancelsWhenSuperseded() async throws {
        var personalRoots: [String] = []
        var round1Facts: [String: CheckoutGitFacts] = [:]
        var round2Facts: [String: CheckoutGitFacts] = [:]
        for index in 0..<10 {
            let repo = tmp.appendingPathComponent("bounded-\(index)")
            try makeWorkTree(at: repo)
            try writeSkill(at: repo.appendingPathComponent("skills/skill-\(index)"), name: "skill-\(index)")
            personalRoots.append(repo.path)
            let remoteURL = "https://example.com/team/bounded-\(index).git"
            round1Facts[repo.path] = updateFacts(
                path: repo.path,
                remoteURL: remoteURL,
                headSHA: String(repeating: "1", count: 40),
                remoteTipSHA: String(repeating: "a", count: 40),
                relativePosition: .unknown
            )
            round2Facts[repo.path] = updateFacts(
                path: repo.path,
                remoteURL: remoteURL,
                headSHA: String(repeating: "2", count: 40),
                remoteTipSHA: String(repeating: "b", count: 40),
                relativePosition: .unknown
            )
        }

        let git = ControllableDiscoveryGitClient(factsByPath: round1Facts, inspectDelay: .milliseconds(50))
        let model = AppModel(
            personalRoots: personalRoots,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("bounded-data")),
            gitInspector: git,
            gitExecutor: git
        )

        await model.start()

        let maxInFlight = await git.maxInFlight
        XCTAssertGreaterThanOrEqual(maxInFlight, 2)
        XCTAssertLessThanOrEqual(maxInFlight, 6)
        XCTAssertEqual(model.readModel.sources.count, 10)

        await git.configureForSupersedingTest(gatedPaths: Set(personalRoots), replacementFacts: round2Facts)
        let firstRefresh = Task { @MainActor in
            await model.runDiscoveryRefreshForTesting()
        }
        await git.waitUntilGatedCountReaches(6)

        let secondRefresh = Task { @MainActor in
            await model.runDiscoveryRefreshForTesting()
        }
        let firstPublished = await firstRefresh.value
        let secondPublished = await secondRefresh.value

        XCTAssertFalse(firstPublished)
        XCTAssertTrue(secondPublished)
        let gatedStartedCount = await git.gatedStartedCount
        let cancelledCount = await git.cancelledCount
        XCTAssertEqual(gatedStartedCount, 6)
        XCTAssertGreaterThan(cancelledCount, 0)
        for index in 0..<10 {
            let sourceKey = SkillSourceKey.remoteURL("example.com/team/bounded-\(index)")
            let card = try XCTUnwrap(model.readModel.checkoutCards(for: sourceKey).first)
            XCTAssertEqual(card.facts.head?.sha, String(repeating: "2", count: 40))
        }
    }

    @MainActor
    func testPresentUpdateErrorRoutesInvalidRequestAndRetry() async throws {
        let repo = tmp.appendingPathComponent("retry-routing-repo")
        try makeWorkTree(at: repo)
        try writeSkill(at: repo.appendingPathComponent("skills/demo"), name: "demo")
        let remoteURL = "https://example.com/team/retry-routing.git"
        let facts = updateFacts(
            path: repo.path,
            remoteURL: remoteURL,
            headSHA: String(repeating: "a", count: 40),
            remoteTipSHA: String(repeating: "b", count: 40),
            relativePosition: .behindOnly(1)
        )

        let checkGit = CountingCheckGitClient(initialByPath: [repo.path: facts], checkedByPath: [repo.path: facts])
        let checkModel = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("retry-check-data")),
            gitInspector: checkGit,
            gitExecutor: checkGit,
            feedback: ActionFeedbackCoordinator(announce: { _ in }),
            hasDeveloperTools: { true }
        )
        await checkModel.start()
        XCTAssertTrue(checkModel.canStartCheckRun)
        await checkGit.resetInspectionCounts()

        var checkRetryCount = 0
        checkModel.presentUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .prepare,
            scope: .mainWindow,
            retry: { checkRetryCount += 1 }
        )
        let checkBanner = try XCTUnwrap(checkModel.feedback.banners(in: .mainWindow).first)
        XCTAssertEqual(checkBanner.retryAction?.title, "重新检查")
        checkModel.feedback.performRetry(id: checkBanner.id)
        for _ in 0..<200 {
            if await checkGit.fetchCount == 1 && checkModel.activeRun == nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let checkFetchCount = await checkGit.fetchCount
        XCTAssertEqual(checkFetchCount, 1)
        XCTAssertEqual(checkRetryCount, 0)
        XCTAssertNotNil(checkModel.checkRunSummary)

        let inspectionsBeforeRetry = await checkGit.totalInspectionCount
        checkModel.presentUpdateError(
            UpdateRunContractError.runInProgress,
            action: .prepare,
            scope: .mainWindow,
            retry: { checkRetryCount += 1 }
        )
        let retryBanner = try XCTUnwrap(checkModel.feedback.banners(in: .mainWindow).first)
        XCTAssertEqual(retryBanner.retryAction?.title, "重试")
        checkModel.feedback.performRetry(id: retryBanner.id)
        XCTAssertEqual(checkRetryCount, 1)
        let fetchCountAfterRetry = await checkGit.fetchCount
        let inspectionsAfterRetry = await checkGit.totalInspectionCount
        XCTAssertEqual(fetchCountAfterRetry, 1)
        XCTAssertEqual(inspectionsAfterRetry, inspectionsBeforeRetry)

        let rescanGit = CountingCheckGitClient(initialByPath: [repo.path: facts], checkedByPath: [repo.path: facts])
        let rescanModel = AppModel(
            personalRoots: [repo.path],
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("retry-rescan-data")),
            gitInspector: rescanGit,
            gitExecutor: rescanGit,
            feedback: ActionFeedbackCoordinator(announce: { _ in }),
            hasDeveloperTools: { false }
        )
        await rescanModel.start()
        await rescanModel.refreshDeveloperTools()
        XCTAssertFalse(rescanModel.canStartCheckRun)
        await rescanGit.resetInspectionCounts()

        var rescanRetryCount = 0
        rescanModel.presentUpdateError(
            UpdateRunContractError.invalidRequest,
            action: .confirm,
            scope: .updateConfirmationSheet,
            retry: { rescanRetryCount += 1 }
        )
        let rescanBanner = try XCTUnwrap(rescanModel.feedback.banners(in: .updateConfirmationSheet).first)
        XCTAssertEqual(rescanBanner.retryAction?.title, "重新检查")
        rescanModel.feedback.performRetry(id: rescanBanner.id)
        for _ in 0..<200 {
            if await rescanGit.totalInspectionCount >= 1 && rescanModel.activeRun == nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let rescanFetchCount = await rescanGit.fetchCount
        let rescanInspectionCount = await rescanGit.totalInspectionCount
        XCTAssertEqual(rescanFetchCount, 0)
        XCTAssertEqual(rescanInspectionCount, 1)
        XCTAssertEqual(rescanRetryCount, 0)
    }

    private actor ControllableDiscoveryGitClient: GitInspecting, GitExecuting {
        private var factsByPath: [String: CheckoutGitFacts]
        private var inspectDelay: Duration
        private var gatedPaths: Set<String> = []
        private var replacementFacts: [String: CheckoutGitFacts] = [:]
        private var currentInFlight = 0
        private(set) var maxInFlight = 0
        private(set) var gatedStartedCount = 0
        private(set) var cancelledCount = 0
        private var gateWaiter: CheckedContinuation<Void, Never>?
        private var gateThreshold = 0
        private var activeGateContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]

        init(factsByPath: [String: CheckoutGitFacts], inspectDelay: Duration) {
            self.factsByPath = factsByPath
            self.inspectDelay = inspectDelay
        }

        func configureForSupersedingTest(
            gatedPaths: Set<String>,
            replacementFacts: [String: CheckoutGitFacts]
        ) {
            self.gatedPaths = gatedPaths
            self.replacementFacts = replacementFacts
            self.inspectDelay = .zero
            self.gatedStartedCount = 0
            self.cancelledCount = 0
        }

        func waitUntilGatedCountReaches(_ threshold: Int) async {
            if gatedStartedCount >= threshold {
                gatedPaths = []
                factsByPath = replacementFacts
                return
            }
            gateThreshold = threshold
            await withCheckedContinuation { continuation in
                gateWaiter = continuation
            }
            gatedPaths = []
            factsByPath = replacementFacts
        }

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {}

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
            XCTFail("Discovery fake 不应执行 fast-forward")
        }

        private func cancelGate(id: UUID) {
            if let continuation = activeGateContinuations.removeValue(forKey: id) {
                cancelledCount += 1
                continuation.resume()
            }
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            currentInFlight += 1
            maxInFlight = max(maxInFlight, currentInFlight)
            defer { currentInFlight -= 1 }

            if gatedPaths.contains(checkoutPath) {
                gatedStartedCount += 1
                if gatedStartedCount >= gateThreshold, let waiter = gateWaiter {
                    gateWaiter = nil
                    waiter.resume()
                }
                let gateID = UUID()
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if Task.isCancelled {
                            cancelledCount += 1
                            continuation.resume()
                        } else {
                            activeGateContinuations[gateID] = continuation
                        }
                    }
                } onCancel: {
                    Task { await self.cancelGate(id: gateID) }
                }
                return factsByPath[checkoutPath]!
            }

            if inspectDelay > .zero {
                try? await Task.sleep(for: inspectDelay)
            }
            return factsByPath[checkoutPath]!
        }
    }

    private actor CountingCheckGitClient: GitInspecting, GitExecuting {
        let initialByPath: [String: CheckoutGitFacts]
        let checkedByPath: [String: CheckoutGitFacts]
        private(set) var inspectionCountsByPath: [String: Int] = [:]
        private(set) var fetchCount = 0

        var totalInspectionCount: Int {
            inspectionCountsByPath.values.reduce(0, +)
        }

        init(
            initialByPath: [String: CheckoutGitFacts],
            checkedByPath: [String: CheckoutGitFacts]
        ) {
            self.initialByPath = initialByPath
            self.checkedByPath = checkedByPath
        }

        func resetInspectionCounts() {
            inspectionCountsByPath = [:]
        }

        func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
            fetchCount += 1
        }

        func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
            XCTFail("Check Run fake 不应执行 fast-forward")
        }

        func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
            inspectionCountsByPath[checkoutPath, default: 0] += 1
            if scope == .afterSuccessfulCheck, let checked = checkedByPath[checkoutPath] {
                return checked
            }
            if let initial = initialByPath[checkoutPath] {
                return initial.withRelativePosition(.unknown)
            }
            return CheckoutGitFacts(
                checkoutPath: checkoutPath,
                gitCommonDirectory: nil,
                head: nil,
                originRemoteURL: nil,
                upstream: nil,
                dirty: .clean,
                relativePosition: .unknown,
                worktrees: [],
                siblingBranchConflict: false,
                inspectionFailure: .notAWorkTree
            )
        }
    }
}
