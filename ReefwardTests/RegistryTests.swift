import XCTest
@testable import Reefward

final class RegistryTests: XCTestCase {
    private enum TestWriteFailure: Error {
        case beforeReplace
    }

    private var temporaryDirectory: URL!
    private var dataDirectory: URL!
    private var homeDirectory: URL!
    private var personalRoot: URL!
    private let fileManager = FileManager.default

    override func setUp() {
        super.setUp()
        temporaryDirectory = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        dataDirectory = temporaryDirectory.appendingPathComponent("data")
        homeDirectory = temporaryDirectory.appendingPathComponent("home")
        personalRoot = temporaryDirectory.appendingPathComponent("agent/skills")
        try! fileManager.createDirectory(at: homeDirectory, withIntermediateDirectories: true)
        try! fileManager.createDirectory(at: personalRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fileManager.removeItem(at: temporaryDirectory)
        super.tearDown()
    }

    func testGuardrailsRejectFourForbiddenSelectionsWithChineseReasons() async throws {
        let persistence = Persistence(directoryURL: dataDirectory)
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await registry.load()

        let cases: [(URL, ProjectScanRootError)] = [
            (URL(fileURLWithPath: "/"), .fileSystemRoot),
            (homeDirectory, .homeDirectory),
            (personalRoot, .personalSkillRoot),
            (personalRoot.deletingLastPathComponent(), .personalSkillRootAncestor),
        ]

        for (url, expectedError) in cases {
            do {
                try await registry.addProjectScanRoot(url)
                XCTFail("\(url.path) 应被拒绝")
            } catch let error as ProjectScanRootError {
                XCTAssertEqual(error, expectedError)
                XCTAssertFalse(error.reason.isEmpty)
                XCTAssertTrue(error.reason.contains("请选择") || error.reason.contains("自动扫描"))
            }
        }
        let roots = await registry.projectScanRoots()
        XCTAssertTrue(roots.isEmpty)
    }

    func testGuardrailsRejectAsFoundAncestorOfSymlinkedPersonalRoot() async throws {
        let realPersonalRoot = try makeDirectory("real-personal-root")
        let asFoundParent = try makeDirectory("agent-host")
        let linkedPersonalRoot = asFoundParent.appendingPathComponent("skills")
        try fileManager.createSymbolicLink(
            at: linkedPersonalRoot,
            withDestinationURL: realPersonalRoot
        )
        let persistence = Persistence(directoryURL: dataDirectory)
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [linkedPersonalRoot.path]
        )
        _ = await registry.load()

        do {
            try await registry.addProjectScanRoot(asFoundParent)
            XCTFail("Personal Skill Root 的 as-found 祖先必须被拒绝")
        } catch let error as ProjectScanRootError {
            XCTAssertEqual(error, .personalSkillRootAncestor)
        }

        let aliasParent = temporaryDirectory.appendingPathComponent("agent-host-alias")
        try fileManager.createSymbolicLink(at: aliasParent, withDestinationURL: asFoundParent)
        do {
            try await registry.addProjectScanRoot(aliasParent)
            XCTFail("Personal Skill Root 的别名祖先必须被拒绝")
        } catch let error as ProjectScanRootError {
            XCTAssertEqual(error, .personalSkillRootAncestor)
        }
        let roots = await registry.projectScanRoots()
        XCTAssertTrue(roots.isEmpty)

        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [
                ProjectScanRootRecord(
                    canonicalPath: asFoundParent.path,
                    asFoundPath: asFoundParent.path
                ),
            ],
            sourceMappings: [:],
            checkoutObservations: [:],
            visibilityClaims: []
        ))
        let reloaded = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [linkedPersonalRoot.path]
        )
        _ = await reloaded.load()
        let reloadedRoots = await reloaded.projectScanRoots()
        XCTAssertFalse(try XCTUnwrap(reloadedRoots.first).passesGuardrails)
    }

    func testAddPersistsOrderAcrossReload() async throws {
        let first = try makeDirectory("projects-first")
        let second = try makeDirectory("projects-second")
        let registry = makeRegistry()
        _ = await registry.load()

        try await registry.addProjectScanRoot(first)
        try await registry.addProjectScanRoot(second)

        let reloaded = makeRegistry()
        _ = await reloaded.load()
        let roots = await reloaded.projectScanRoots()
        XCTAssertEqual(roots.map(\.asFoundPath), [first.path, second.path])
    }

    func testSourceMappingCreateDeletePersistsAndAuditsOnlyChanges() async throws {
        let persistence = Persistence(directoryURL: dataDirectory)
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await registry.load()
        let installationPath = "/installations/example"
        let target = SourceMappingRecord(
            skillSourceKey: "github.com/Owner/repo",
            repositoryRelativePath: "skills/example"
        )

        let created = try await registry.createSourceMapping(
            installationCanonicalPath: installationPath,
            target: target
        )
        XCTAssertTrue(created)
        let duplicate = try await registry.createSourceMapping(
            installationCanonicalPath: installationPath,
            target: target
        )
        XCTAssertFalse(duplicate)

        let reloaded = AppRegistry(
            persistence: Persistence(directoryURL: dataDirectory),
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await reloaded.load()
        let reloadedMappings = await reloaded.sourceMappings()
        XCTAssertEqual(reloadedMappings[installationPath], target)

        let deleted = try await reloaded.deleteSourceMapping(
            installationCanonicalPath: installationPath
        )
        XCTAssertTrue(deleted)
        let missing = try await reloaded.deleteSourceMapping(
            installationCanonicalPath: installationPath
        )
        XCTAssertFalse(missing)

        let audit = await Persistence(directoryURL: dataDirectory).loadAuditEvidence()
        XCTAssertEqual(audit.records.map(\.outcome), [.created, .deleted])
        XCTAssertEqual(audit.records.map(\.installationCanonicalPath), [installationPath, installationPath])
    }

    func testAuditWriteFailureDoesNotRollBackCreatedMapping() async throws {
        let persistence = Persistence(directoryURL: dataDirectory)
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await registry.load()
        try fileManager.createDirectory(
            at: dataDirectory.appendingPathComponent("audit-history.json"),
            withIntermediateDirectories: true
        )
        let target = SourceMappingRecord(
            skillSourceKey: "github.com/Owner/repo",
            repositoryRelativePath: "skills/example"
        )

        let created = try await registry.createSourceMapping(
            installationCanonicalPath: "/installations/example",
            target: target
        )

        XCTAssertTrue(created)
        let mappings = await registry.sourceMappings()
        XCTAssertEqual(mappings["/installations/example"], target)
    }

    func testUnavailableRootIsRetainedAndAutomaticallyRevives() async throws {
        let root = try makeDirectory("movable")
        let registry = makeRegistry()
        _ = await registry.load()
        try await registry.addProjectScanRoot(root)

        try fileManager.removeItem(at: root)
        let unavailableRoots = await registry.projectScanRoots()
        let unavailable = try XCTUnwrap(unavailableRoots.first)
        XCTAssertFalse(unavailable.isAvailable)
        XCTAssertEqual(unavailable.unavailableReason, "目录不可用。请恢复登记的原件后重查。")

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let revivedRoots = await registry.projectScanRoots()
        let revived = try XCTUnwrap(revivedRoots.first)
        XCTAssertTrue(revived.isAvailable)
        XCTAssertNil(revived.unavailableReason)
    }

    func testRemovePreservesMappingsObservationsAndUserDirectory() async throws {
        let root = try makeDirectory("kept-on-disk")
        let persistence = Persistence(directoryURL: dataDirectory)
        _ = await persistence.loadRegistry()
        let observation = CheckoutObservation(
            result: .failure,
            completedAt: Date(timeIntervalSince1970: 1_700_000_000),
            remoteTipSHA: nil,
            identityDigest: CheckoutIdentityDigest(
                checkoutCanonicalPath: "/checkout",
                gitCommonDirIdentifier: "git-common",
                normalizedRemoteURL: "example.com/repo",
                branchName: "main",
                upstreamRefName: "origin/main"
            )
        )
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: RegistryDocument.currentSchemaVersion,
            projectScanRoots: [ProjectScanRootRecord(canonicalPath: root.path, asFoundPath: root.path)],
            sourceMappings: [
                "/installation": SourceMappingRecord(
                    skillSourceKey: "example.com/repo",
                    repositoryRelativePath: "skills/example"
                ),
            ],
            checkoutObservations: ["/checkout": observation],
            managedSkills: [ManagedSkillRecord(
                skillSourceKey: "example.com/repo",
                repositoryRelativePath: "skills/example",
                upstreamCheckoutCanonicalPath: "/checkout",
                directorySlug: "example"
            )],
            visibilityClaims: [VisibilityClaim(
                skillSourceKey: "example.com/repo",
                repositoryRelativePath: "skills/example",
                host: .pi,
                exposureLevel: .manualOnly
            )]
        ))
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await registry.load()

        try await registry.removeProjectScanRoot(canonicalPath: root.path)

        guard case .ready(let document) = await Persistence(directoryURL: dataDirectory).loadRegistry() else {
            return XCTFail("删除后 Registry 应可重新载入")
        }
        XCTAssertTrue(document.projectScanRoots.isEmpty)
        XCTAssertEqual(document.sourceMappings.count, 1)
        XCTAssertEqual(document.checkoutObservations.count, 1)
        XCTAssertEqual(document.visibilityClaims.count, 1)
        XCTAssertEqual(document.managedSkills.map(\.upstreamCheckoutCanonicalPath), ["/checkout"])
        XCTAssertTrue(fileManager.fileExists(atPath: root.path))
    }

    func testWriteFailureKeepsDiskAndProjectionAtLastGood() async throws {
        let first = try makeDirectory("first")
        let second = try makeDirectory("second")
        let initial = makeRegistry()
        _ = await initial.load()
        try await initial.addProjectScanRoot(first)

        let interrupted = AppRegistry(
            persistence: Persistence(directoryURL: dataDirectory) {
                throw TestWriteFailure.beforeReplace
            },
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
        _ = await interrupted.load()

        do {
            try await interrupted.addProjectScanRoot(second)
            XCTFail("写失败必须让动作失败")
        } catch let error as ProjectScanRootError {
            guard case .persistence(.writeFailed) = error else {
                return XCTFail("错误类型不符：\(error)")
            }
            XCTAssertTrue(error.reason.contains("磁盘空间"))
        }

        let roots = await interrupted.projectScanRoots()
        XCTAssertEqual(roots.map(\.canonicalPath), [first.path])
        guard case .ready(let reloaded) = await Persistence(directoryURL: dataDirectory).loadRegistry() else {
            return XCTFail("last-good 应保持可载入")
        }
        XCTAssertEqual(reloaded.projectScanRoots.map(\.canonicalPath), [first.path])
    }

    func testConcurrentAddsDoNotLoseClaims() async throws {
        let roots = try (0..<20).map { try makeDirectory("concurrent-\($0)") }
        let registry = makeRegistry()
        _ = await registry.load()

        let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for root in roots {
                group.addTask {
                    do {
                        try await registry.addProjectScanRoot(root)
                        return true
                    } catch {
                        return false
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }

        XCTAssertTrue(results.allSatisfy { $0 })
        let savedRoots = await registry.projectScanRoots()
        XCTAssertEqual(Set(savedRoots.map(\.canonicalPath)), Set(roots.map(\.path)))
    }

    func testLoadedForbiddenRootIsUnavailable() async throws {
        let container = try makeDirectory("project-container")
        let nestedPersonalRoot = container.appendingPathComponent("personal/skills")
        try fileManager.createDirectory(at: nestedPersonalRoot, withIntermediateDirectories: true)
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
        let registry = AppRegistry(
            persistence: persistence,
            homeDirectory: homeDirectory,
            personalRoots: [nestedPersonalRoot.path]
        )
        _ = await registry.load()

        let projectedRoots = await registry.projectScanRoots()
        let root = try XCTUnwrap(projectedRoots.first)
        XCTAssertFalse(root.isAvailable)
        XCTAssertTrue(try XCTUnwrap(root.unavailableReason).contains("祖先目录"))
    }

    private func makeRegistry() -> AppRegistry {
        AppRegistry(
            persistence: Persistence(directoryURL: dataDirectory),
            homeDirectory: homeDirectory,
            personalRoots: [personalRoot.path]
        )
    }

    private func makeDirectory(_ name: String) throws -> URL {
        let url = temporaryDirectory.appendingPathComponent(name)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB09Registry() async throws {
        var readback: [String] = []
        for disableAll in [false, true] {
            let fixture = try makeFixture()
            let dataDirectory = fixture.registry.deletingLastPathComponent()
            let alpha = fixture.checkout.appendingPathComponent("alpha")
            let beta = fixture.checkout.appendingPathComponent("beta")
            let shared = fixture.home.appendingPathComponent(".agents/skills/shared")
            let retained = fixture.home.appendingPathComponent(".claude/skills/retained")
            let replacement = shared.deletingLastPathComponent().appendingPathComponent("replacement")
            let disk = ProjectionDisk(home: fixture.home)
            try fixture.link(beta, at: shared)
            let stale = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: beta.path))
            try fixture.link(alpha, at: replacement)
            try FileManager.default.removeItem(at: shared)
            try FileManager.default.moveItem(at: replacement, to: shared)
            try fixture.link(alpha, at: retained)
            let ending = try XCTUnwrap(disk.sharedLink(at: shared.path, pointingTo: alpha.path))
            let remaining = try XCTUnwrap(disk.sharedLink(at: retained.path, pointingTo: alpha.path))
            XCTAssertNotEqual(ending, stale)

            let project = fixture.directory.appendingPathComponent("project")
            let copy = project.appendingPathComponent("alpha-copy")
            try fixture.writeSkill("alpha-copy", at: copy.appendingPathComponent("SKILL.md"))
            let roots = disableAll ? [] : [project]
            let mappings: [String: SourceMappingRecord] = disableAll ? [:] : [
                copy.path: .init(skillSourceKey: fixture.checkout.path, repositoryRelativePath: "alpha"),
            ]
            try await seedInvocationRegistry(
                fixture, levels: [
                    fixture.localIdentity("alpha"): [.codex: .indexed, .antigravity: .indexed, .pi: .disabled],
                    fixture.localIdentity("beta"): [.codex: .indexed, .antigravity: .indexed],
                ], roots: roots, checkout: fixture.checkout, sourceMappings: mappings
            )
            let registry = lib09Registry(for: fixture)
            _ = await registry.load()
            let observation = CheckoutObservation(
                result: .failure, completedAt: Date(timeIntervalSince1970: 1_700_000_000), remoteTipSHA: nil,
                identityDigest: .init(checkoutCanonicalPath: fixture.checkout.path, gitCommonDirIdentifier: "fixture",
                                      normalizedRemoteURL: "example.com/fixture", branchName: "main",
                                      upstreamRefName: "origin/main")
            )
            try await registry.recordCheckoutObservation(observation)
            try await registry.setIndexMode(.cliTop5, for: .antigravity)
            try await registry.setIndexMode(.cliTop5, for: .codex)
            try await registry.setIndexMode(.catalog, for: .codex)
            let record = ManagedSkillRecord(
                skillSourceKey: fixture.checkout.path, repositoryRelativePath: "alpha",
                upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "alpha",
                confirmedSharedLinks: [ending, remaining]
            )
            let other = ManagedSkillRecord(
                skillSourceKey: fixture.checkout.path, repositoryRelativePath: "beta",
                upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "beta",
                confirmedSharedLinks: [stale]
            )
            try await registry.upsertManagedSkill(record, initialClaims: [])
            try await registry.upsertManagedSkill(other, initialClaims: [])
            let original = try await lib09Reopen(fixture)
            let homeBefore = try invocationTree(fixture.home)
            let projectBefore = try invocationTree(project)
            let upstreamBefore = try invocationTree(fixture.checkout)
            let oldClaims = original.visibilityClaims.filter { $0.repositoryRelativePath == "alpha" }
            let otherClaims = original.visibilityClaims.filter { $0.repositoryRelativePath == "beta" }
            let selected: Set<AgentHost> = disableAll ? [.codex, .antigravity] : [.codex]
            let change = ManagementChange.disable(selected, ending: [ending])
            if !disableAll {
                readback.append(try await checkLIB09RejectedWrites(
                    fixture, registry: registry, original: original, record: record, claims: oldClaims,
                    stale: stale, change: change
                ))
            }

            try await registry.commitExit(for: record, claims: Array(oldClaims.reversed()), change: change)
            let disabled = try await lib09Reopen(fixture)
            let retainedRecord = ManagedSkillRecord(
                skillSourceKey: fixture.checkout.path, repositoryRelativePath: "alpha",
                upstreamCheckoutCanonicalPath: fixture.checkout.path, directorySlug: "alpha",
                confirmedSharedLinks: [remaining]
            )
            let disabledClaims = [
                lib09Claim(.codex, .disabled, previous: .indexed, for: record),
                lib09Claim(.antigravity, disableAll ? .disabled : .indexed, previous: disableAll ? .indexed : nil, for: record),
                lib09Claim(.pi, .disabled, for: record),
            ]
            var expected = original
            expected.managedSkills = original.managedSkills.map { $0 == record ? retainedRecord : $0 }
            XCTAssertEqual(Set(disabled.visibilityClaims), Set(disabledClaims + otherClaims))
            expected.visibilityClaims = disabled.visibilityClaims
            XCTAssertEqual(disabled, expected)
            XCTAssertEqual(disabled.indexModes, [.codex: .catalog, .antigravity: .cliTop5])
            XCTAssertEqual(try disk.sharedLink(at: shared.path, pointingTo: alpha.path), ending)
            let authorizationCounts = disabled.managedSkills.sorted { $0.directorySlug < $1.directorySlug }
                .map { $0.confirmedSharedLinks?.count ?? 0 }
            readback.append(
                "\(disableAll ? "全停" : "单停")重开：\(lib09ClaimReadback(disabled))；"
                + "接管=\(disabled.managedSkills.count)，Alpha/Beta 授权数=\(authorizationCounts)"
            )

            if disableAll {
                try await registry.commitExit(for: retainedRecord, claims: disabledClaims, change: .release)
            } else {
                try await registry.commitExit(
                    for: retainedRecord, claims: disabledClaims, change: .disable([.antigravity], ending: [])
                )
                let paused = try await lib09Reopen(fixture)
                let pausedClaims = [
                    lib09Claim(.codex, .disabled, previous: .indexed, for: record),
                    lib09Claim(.antigravity, .disabled, previous: .indexed, for: record),
                    lib09Claim(.pi, .disabled, for: record),
                ]
                XCTAssertEqual(Set(paused.visibilityClaims), Set(pausedClaims + otherClaims))
                expected.visibilityClaims = paused.visibilityClaims
                XCTAssertEqual(paused, expected)
                let reopened = lib09Registry(for: fixture)
                _ = await reopened.load()
                let enabled = lib09Claim(.codex, .defaultManaged, for: record)
                try await reopened.setVisibilityClaims([enabled])
                let reenabled = try await lib09Reopen(fixture)
                let enabledClaims = [enabled] + Array(pausedClaims.dropFirst())
                XCTAssertEqual(Set(reenabled.visibilityClaims), Set(enabledClaims + otherClaims))
                XCTAssertEqual(enabled.exposureLevel, .indexed)
                expected.visibilityClaims = reenabled.visibilityClaims
                XCTAssertEqual(reenabled, expected)
                readback.append("停最后一处及仅重新启用 Codex：\(lib09ClaimReadback(paused)) → \(lib09ClaimReadback(reenabled))")

                let externalBytes = try Data(contentsOf: fixture.registry)
                do {
                    try await registry.commitExit(for: retainedRecord, claims: pausedClaims, change: .release)
                    XCTFail("另一实例更新登记后，旧实例不能覆盖磁盘。")
                } catch let error as PersistenceError {
                    XCTAssertEqual(error, .externallyModified(.init(kind: .externallyModified, evidenceURL: fixture.registry)))
                }
                let heldClaims = await registry.visibilityClaims()
                let heldRecords = await registry.managedSkills()
                XCTAssertEqual(heldClaims, paused.visibilityClaims)
                XCTAssertEqual(heldRecords, paused.managedSkills)
                XCTAssertEqual(try Data(contentsOf: fixture.registry), externalBytes)
                readback.append("外部漂移：内存保持原全停，磁盘保持另一实例写入的仅 Codex 按需")

                try await reopened.commitExit(for: retainedRecord, claims: enabledClaims, change: .release)
                let fm = FileManager.default
                try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fixture.registry.path)
                let unreadable = await Persistence(directoryURL: dataDirectory).loadRegistry()
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.registry.path)
                XCTAssertEqual(unreadable, .restricted(.init(kind: .corrupt, evidenceURL: fixture.registry)))
                readback.append("解除落盘后暂不可读：返回受限恢复，恢复读取后复验")
            }

            let released = try await lib09Reopen(fixture)
            expected.managedSkills = [other]
            expected.visibilityClaims = otherClaims
            XCTAssertEqual(released, expected)
            XCTAssertEqual(try invocationTree(fixture.home), homeBefore)
            XCTAssertEqual(try invocationTree(project), projectBefore)
            XCTAssertEqual(try invocationTree(fixture.checkout), upstreamBefore)
            readback.append(
                "\(disableAll ? "全停后解除" : "启用时解除")重开：\(lib09ClaimReadback(released))；"
                + "登记=\(released.managedSkills.map(\.directorySlug))，根/映射/观察=\(released.projectScanRoots.count)/"
                + "\(released.sourceMappings.count)/\(released.checkoutObservations.count)，隔离宿主、原件及项目内容相同"
            )
        }
        readback.append(try await checkLIB09RegistrationOnlyRelease())
        recordLIB09Readback(readback.joined(separator: "\n"))
    }

    @MainActor
    private func checkLIB09RegistrationOnlyRelease() async throws -> String {
        let fixture = try makeFixture()
        let link = fixture.home.appendingPathComponent(".agents/skills/independent")
        let alpha = fixture.checkout.appendingPathComponent("alpha")
        try fixture.link(alpha, at: link)
        try await seedInvocationRegistry(
            fixture, levels: [fixture.localIdentity("alpha"): [.codex: .disabled]],
            roots: [], checkout: fixture.checkout
        )
        let moved = fixture.directory.appendingPathComponent("moved-checkout")
        try FileManager.default.moveItem(at: fixture.checkout, to: moved)
        XCTAssertFalse(fixture.exists(fixture.checkout))
        let homeBefore = try invocationTree(fixture.home)
        let upstreamBefore = try invocationTree(moved)
        let registry = lib09Registry(for: fixture)
        guard case .ready(let original) = await registry.load() else {
            XCTFail("失联夹具登记应可载入。")
            return "失联夹具登记无法载入"
        }
        let record = try XCTUnwrap(original.managedSkills.first)
        try await registry.commitExit(for: record, claims: original.visibilityClaims, change: .release)
        let released = try await lib09Reopen(fixture)
        XCTAssertEqual(released, .empty)
        XCTAssertEqual(try invocationTree(fixture.home), homeBefore)
        XCTAssertEqual(try fixture.linkTarget(link), alpha.path)
        XCTAssertEqual(try invocationTree(moved), upstreamBefore)
        return "调用方已准许仅去登记的失联夹具：重开登记=\(released.managedSkills.count)，主张=\(released.visibilityClaims.count)，隔离宿主和原件内容相同，独立断链保留"
    }

    @MainActor
    private func checkLIB09RejectedWrites(
        _ fixture: Fixture, registry: AppRegistry, original: RegistryDocument, record: ManagedSkillRecord,
        claims: [VisibilityClaim], stale: ManagedSkillRecord.ConfirmedSharedLink, change: ManagementChange
    ) async throws -> String {
        let baseline = try Data(contentsOf: fixture.registry)
        let differentAnchor = ManagedSkillRecord(
            skillSourceKey: record.skillSourceKey, repositoryRelativePath: record.repositoryRelativePath,
            upstreamCheckoutCanonicalPath: fixture.directory.appendingPathComponent("other-checkout").path,
            directorySlug: record.directorySlug, confirmedSharedLinks: record.confirmedSharedLinks
        )
        let outdated = claims.map {
            $0.host == .antigravity ? lib09Claim(.antigravity, .manualOnly, for: record) : $0
        }
        let rejections: [(ManagedSkillRecord, [VisibilityClaim], ManagementChange)] = [
            (differentAnchor, claims, .release),
            (record, claims.filter { $0.host != .antigravity }, change),
            (record, original.visibilityClaims, .release),
            (record, outdated, change),
            (record, claims, .disable([.claude], ending: [])),
            (record, claims, .disable([.codex], ending: [stale])),
        ]
        for (expected, snapshot, change) in rejections {
            do {
                try await registry.commitExit(for: expected, claims: snapshot, change: change)
                XCTFail("锚点、旧档位或授权与登记不符时必须拒绝保存。")
            } catch is ManagementExitError {
                XCTAssertEqual(try Data(contentsOf: fixture.registry), baseline)
            }
        }

        let denied = lib09Registry(for: fixture, persistence: Persistence(
            directoryURL: fixture.registry.deletingLastPathComponent(),
            beforeAtomicReplace: { throw CocoaError(.fileWriteNoPermission) }
        ))
        _ = await denied.load()
        do {
            try await denied.commitExit(for: record, claims: claims, change: change)
            XCTFail("拒写时停用与结束授权均不能成功。")
        } catch let error as PersistenceError {
            XCTAssertEqual(error, .writeFailed(.init(kind: .writeFailed, evidenceURL: fixture.registry)))
        }
        let heldClaims = await denied.visibilityClaims()
        let heldRecords = await denied.managedSkills()
        XCTAssertEqual(heldClaims, original.visibilityClaims)
        XCTAssertEqual(heldRecords, original.managedSkills)
        XCTAssertEqual(try Data(contentsOf: fixture.registry), baseline)
        let reopened = try await lib09Reopen(fixture)
        XCTAssertEqual(reopened, original)
        return "锚点/主张/未设档/替换链错配均拒绝；原子替换前拒写：磁盘字节相同，内存和重开均保留原主张及两条 Alpha 授权"
    }

    private func lib09Registry(for fixture: Fixture, persistence: Persistence? = nil) -> AppRegistry {
        AppRegistry(
            persistence: persistence ?? Persistence(directoryURL: fixture.registry.deletingLastPathComponent()),
            homeDirectory: fixture.home, personalRoots: HostProfiles.personalSkillRoots(homeDirectory: fixture.home)
        )
    }

    @MainActor
    private func lib09Reopen(_ fixture: Fixture) async throws -> RegistryDocument {
        let result = await lib09Registry(for: fixture).load()
        let document: RegistryDocument?
        if case .ready(let reopened) = result { document = reopened } else { document = nil }
        return try XCTUnwrap(document, "隔离登记应可重开。")
    }

    private func lib09Claim(_ host: AgentHost, _ level: ExposureLevel, previous: ExposureLevel? = nil, for record: ManagedSkillRecord) -> VisibilityClaim {
        VisibilityClaim(skillSourceKey: record.skillSourceKey, repositoryRelativePath: record.repositoryRelativePath,
                        host: host, exposureLevel: level, previousLevel: previous)
    }

    private func lib09ClaimReadback(_ document: RegistryDocument) -> String {
        document.visibilityClaims.map {
            "\($0.repositoryRelativePath)/\($0.host.rawValue)=\($0.exposureLevel.rawValue)"
        }.sorted().joined(separator: "，")
    }
}
