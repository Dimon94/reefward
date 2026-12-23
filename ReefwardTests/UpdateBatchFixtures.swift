import AppKit
import XCTest
@testable import Reefward

struct UpdateBatchFixture {
    struct Repository {
        let local: URL
        let peer: URL
        let remote: URL
        let initial: String
        let skills: [String]
    }

    struct Row: Equatable {
        let name: String
        let description: String
        let path: String
    }

    let disk: ControlPlaneE2ETests.Fixture
    var persistence: Persistence { Persistence(directoryURL: disk.registry.deletingLastPathComponent()) }

    func repository(_ name: String, skills: [String]? = nil) throws -> Repository {
        let skills = skills ?? [name]
        let remote = disk.directory.appendingPathComponent(name + ".git")
        let local = disk.directory.appendingPathComponent(name)
        let peer = disk.directory.appendingPathComponent(name + "-peer")
        try disk.git(["init", "--bare", "-b", "main", remote.path], at: disk.directory)
        try disk.git(["clone", remoteURL(remote), local.path], at: disk.directory)
        for skill in skills {
            try disk.writeSkill(skill, at: local.appendingPathComponent("\(skill)/SKILL.md"))
        }
        try disk.commit("Initial skills", at: local)
        try disk.git(["push", "-u", "origin", "main"], at: local)
        try disk.git(["clone", remoteURL(remote), peer.path], at: disk.directory)
        let repo = Repository(local: local, peer: peer, remote: remote, initial: try sha(local), skills: skills)
        for skill in skills { try expose(repo, skill: skill, as: skill) }
        return repo
    }

    func clone(_ repo: Repository, as name: String) throws -> Repository {
        let local = disk.directory.appendingPathComponent(name)
        try disk.git(["clone", remoteURL(repo.remote), local.path], at: disk.directory)
        return Repository(local: local, peer: repo.peer, remote: repo.remote, initial: try sha(local), skills: repo.skills)
    }

    func expose(_ repo: Repository, skill: String, as name: String) throws {
        try disk.link(repo.local.appendingPathComponent(skill), at: disk.home.appendingPathComponent(".claude/skills/\(name)"))
    }

    func advance(_ repo: Repository, revision: String, skills: [String]? = nil) throws -> String {
        for skill in skills ?? repo.skills {
            try disk.writeSkill(skill, description: revision, body: "Body \(revision)", at: repo.peer.appendingPathComponent("\(skill)/SKILL.md"))
        }
        try disk.commit(revision, at: repo.peer)
        try disk.git(["push", "origin", "main"], at: repo.peer)
        return try sha(repo.peer)
    }

    func head(_ repo: Repository) throws -> String { try sha(repo.local) }

    func tracking(_ repo: Repository) throws -> String {
        try disk.git(["rev-parse", "origin/main"], at: repo.local)
    }

    func body(_ skill: String) -> URL { disk.projection(.codex, skill).appendingPathComponent("SKILL.md") }
    func marker(_ skill: String) -> URL { disk.projection(.codex, skill).appendingPathComponent(ManagedOwnershipMarker.fileName) }

    func rows(_ file: URL, mode: SkillIndexMode) throws -> [Row] {
        try SkillIndexArtifact(bytes: Data(contentsOf: file), mode: mode).rows.map {
            Row(name: $0.name, description: $0.description, path: $0.skill_md_path)
        }
    }

    func installPreviousIndexEntry(_ mode: SkillIndexMode) throws -> Data {
        let body = switch mode {
        case .catalog:
            "打开同目录的 catalog.tsv，按名称和描述查找适合当前任务的技能。\n找到后读取 skill_md_path 指向的 SKILL.md，按其中的说明操作。"
        case .cliTop5:
            "在本 SKILL.md 所在的索引目录执行 `./search '关键词'`。使用一个非空关键词，程序最多返回五条技能路径，每行一条。\n读取返回路径指向的 SKILL.md，按其中的说明操作。"
        }
        let previous = "---\nname: reefward-skill-index\ndescription: 在当前宿主按需查找由 Reefward 管理的技能。\n---\n" + body
        try disk.write(previous, at: disk.index(.codex, "SKILL.md"))
        return Data(previous.utf8)
    }

    func check(_ repos: [Repository]) async {
        let git = GitClient(allowedProtocols: ["https", "ssh", "file"])
        let registry = AppRegistry(persistence: persistence, personalRoots: [])
        _ = await registry.load()
        var targets: [CheckRunTarget] = []
        for repo in repos {
            let facts = await git.inspectCheckout(at: repo.local.path, scope: .localOnly)
            targets.append(CheckRunTarget(sourceKey: SkillSourceKey(checkoutPath: repo.local.path, facts: facts), facts: facts))
        }
        let runner = CheckRunner(gitInspector: git, gitExecutor: git, registry: registry,
                                 audit: AuditEvidence(persistence: persistence))
        for await _ in runner.startCheck(scope: targets) {}
    }

    @MainActor
    func model(
        git: BatchGitAdapter? = nil, now: @escaping () -> Date = Date.init,
        hasDeveloperTools: @escaping @Sendable () async -> Bool = { true }
    ) -> AppModel {
        let client = GitClient(allowedProtocols: ["https", "ssh", "file"])
        return AppModel(homeDirectory: disk.home, persistence: persistence,
                        gitInspector: git as (any GitInspecting)? ?? client,
                        gitExecutor: git as (any GitExecuting)? ?? client,
                        now: now, hasDeveloperTools: hasDeveloperTools)
    }

    @MainActor
    func key(_ repo: Repository, model: AppModel) -> SkillSourceKey {
        model.readModel.sources.first { $0.checkouts.contains { $0.canonicalPath == repo.local.path } }!.id
    }

    @MainActor
    func identity(_ repo: Repository, skill: String? = nil, model: AppModel) -> SkillIdentity {
        SkillIdentity(sourceKey: key(repo, model: model), repositoryRelativePath: skill ?? repo.skills[0])
    }

    @MainActor
    func takeover(
        _ model: AppModel, repo: Repository, skills: [String], host: AgentHost = .codex, level: ExposureLevel = .indexed
    ) async {
        for skill in skills {
            let id = identity(repo, skill: skill, model: model)
            let original = repo.local.appendingPathComponent(skill).path
            model.requestTakeover(for: id, original: original, host: host, initialLevel: level)
            await model.confirmTakeover()
            XCTAssertEqual(model.readModel.managedSkill(for: id)?.upstreamSkillCanonicalPath, original)
            XCTAssertEqual(model.readModel.visibilityClaims(for: id).map(\.host), [host])
        }
    }

    private func sha(_ local: URL) throws -> String { try disk.git(["rev-parse", "HEAD"], at: local) }
    private func remoteURL(_ url: URL) -> String { "file://localhost\(url.path)" }
}

actor BatchGitAdapter: GitInspecting, GitExecuting {
    enum Point: Equatable { case fetch, beforeApply, afterApply, beforeRefresh }
    private let client = GitClient(allowedProtocols: ["https", "ssh", "file"])
    private var next: (point: Point, path: String)?
    private var reached = false
    private var start: CheckedContinuation<Void, Never>?
    private var end: CheckedContinuation<Void, Never>?
    private(set) var fetches: [String] = []
    private(set) var applied: [String] = []

    func pause(_ point: Point, at path: String) {
        next = (point, path)
        reached = false
    }

    func waitForPause() async {
        if reached { return }
        await withCheckedContinuation { start = $0 }
    }

    func resume() {
        end?.resume()
        end = nil
    }

    private func pass(_ point: Point, _ path: String) async {
        guard next?.point == point, next?.path == path else { return }
        next = nil
        reached = true
        start?.resume()
        start = nil
        await withCheckedContinuation { end = $0 }
    }

    func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {
        fetches.append(checkoutPath)
        await pass(.fetch, checkoutPath)
        try await client.fetch(remote: remote, upstreamRef: upstreamRef, at: checkoutPath)
    }

    func fastForward(to targetSHA: String, at checkoutPath: String) async throws {
        applied.append(checkoutPath)
        await pass(.beforeApply, checkoutPath)
        try await client.fastForward(to: targetSHA, at: checkoutPath)
        await pass(.afterApply, checkoutPath)
    }

    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        if scope == .localOnly { await pass(.beforeRefresh, checkoutPath) }
        return await client.inspectCheckout(at: checkoutPath, scope: scope)
    }

    func inspectChanges(
        at checkoutPath: String,
        currentHeadSHA: String,
        targetSHA: String,
        maxCommits: Int
    ) async throws -> GitChangeSummary {
        try await client.inspectChanges(
            at: checkoutPath,
            currentHeadSHA: currentHeadSHA,
            targetSHA: targetSHA,
            maxCommits: maxCommits
        )
    }

    nonisolated func terminateInFlight() { client.terminateInFlight() }
}
