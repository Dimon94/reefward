import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationInventoryS1S2S3KeepsScopeAndDistinctCheckouts() async throws {
        let fixture = try makeFixture()
        let fm = FileManager.default
        let projects = fixture.directory.appendingPathComponent("projects")
        let project = projects.appendingPathComponent("project")
        let nested = project.appendingPathComponent(".agents")
        let copy = nested.appendingPathComponent("skills/alpha")
        let claudeCopy = project.appendingPathComponent(".claude/skills/alpha")
        let sibling = projects.appendingPathComponent("sibling")
        let siblingCopy = sibling.appendingPathComponent(".agents/skills/alpha")
        let secondary = fixture.directory.appendingPathComponent("other-checkout")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fixture.git(["init", "-b", "main"], at: project)
        try fixture.writeSkill("alpha", description: "项目异源副本", at: copy.appendingPathComponent("SKILL.md"))
        try fixture.writeSkill("alpha", at: claudeCopy.appendingPathComponent("SKILL.md"))
        try fixture.commit("Project skills", at: project)
        try fixture.writeSkill("alpha", at: siblingCopy.appendingPathComponent("SKILL.md"))
        let remote = "https://example.invalid/fixtures/library.git"
        try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
        try fixture.git(["clone", "--local", fixture.checkout.path, secondary.path], at: fixture.directory)
        try fixture.git(["remote", "set-url", "origin", remote], at: secondary)
        let source = try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote))
        let alpha = SkillIdentity(sourceKey: source, repositoryRelativePath: "alpha")
        let beta = SkillIdentity(sourceKey: source, repositoryRelativePath: "beta")
        let gamma = SkillIdentity(sourceKey: source, repositoryRelativePath: "gamma")
        try await seedInvocationRegistry(
            fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
            roots: [projects, project, nested, fixture.checkout], checkout: fixture.checkout
        )
        let fallback = fixture.home.appendingPathComponent(".codex/skills/no-name/SKILL.md")
        let model = fixture.model()
        await model.start()
        let shared = [fixture.home.appendingPathComponent(".agents/skills/one"),
                      fixture.home.appendingPathComponent(".agents/skills/two")]
        let upstream = fixture.checkout.appendingPathComponent("alpha")
        let otherUpstream = secondary.appendingPathComponent("alpha")
        let third = fixture.home.appendingPathComponent(".pi/agent/skills/from-second")
        for path in shared { try fixture.link(upstream, at: path) }
        try fixture.link(otherUpstream, at: third)
        try fixture.link(upstream, at: fixture.projection(.claude, "alpha"))
        try fixture.write("---\ndescription: 未核实名称\n---\n# 文档\n", at: fallback)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let result = model.readModel
        let inventory = result.entryInventory
        XCTAssertEqual(inventory.outcome, .complete)
        for path in shared {
            let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == path.path })
            XCTAssertEqual(entry.canonicalTarget, upstream.path)
            XCTAssertEqual(entry.checkout, fixture.checkout.path)
            XCTAssertEqual(entry.identity, alpha)
            XCTAssertEqual(Set(entry.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)), [.codex, .pi, .antigravity])
            XCTAssertTrue(entry.hostImpacts.allSatisfy { if case .unknown = $0.authority { true } else { false } })
        }
        let second = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == third.path })
        XCTAssertEqual(second.identity, alpha)
        XCTAssertEqual(second.canonicalTarget, otherUpstream.path)
        XCTAssertEqual(second.checkout, secondary.path)
        XCTAssertEqual(Set(inventory.originals.filter { $0.identity == alpha }.map(\.checkout)), [fixture.checkout.path, secondary.path])

        let overlap = inventory.entries.filter { $0.asFoundPath == copy.path }
        XCTAssertEqual(overlap.count, 1)
        let projectEntry = try XCTUnwrap(overlap.first)
        let projectIdentity = try XCTUnwrap(projectEntry.identity)
        XCTAssertNotEqual(projectIdentity.sourceKey, source)
        XCTAssertEqual(Set(projectEntry.hostImpacts.filter { $0.reach == .confirmed }.map(\.host)), [.codex, .antigravity])
        XCTAssertEqual(projectEntry.hostImpacts.filter { $0.host == .pi }.map(\.reach), [.candidate(runtime: "Pi", version: "1.9.1")])
        let codex = try XCTUnwrap(projectEntry.hostImpacts.first { $0.host == .codex })
        XCTAssertEqual(Set(codex.reachEvidence.map(\.location)), [projects.path, project.path, nested.path])
        XCTAssertFalse(result.matches(.init(source: .source(projectIdentity.sourceKey), host: .pi, status: .installed))
            .contains(.skill(projectIdentity)))
        XCTAssertTrue(result.matches(.init(source: .source(projectIdentity.sourceKey), host: .pi, status: .unclaimed))
            .contains(.skill(projectIdentity)))
        XCTAssertTrue(result.matches(.init(query: "项目异源", source: .source(projectIdentity.sourceKey), host: .codex,
                                           status: .installed, workspace: "")).isEmpty)
        XCTAssertEqual(result.matches(.init(query: "Original description", source: .source(source), host: .codex,
                                            status: .exposure(.manualOnly))), [.skill(alpha)])
        XCTAssertTrue(result.matches(.init(source: .source(source), host: .pi, status: .exposure(.manualOnly))).isEmpty)
        XCTAssertTrue(result.matches(.init(source: .source(source), host: .pi, status: .exposure(.disabled))).isEmpty)
        XCTAssertTrue(result.matches(.init(source: .source(source), host: .pi, status: .unclaimed)).contains(.skill(alpha)))
        XCTAssertTrue(result.matches(.init(source: .source(source), status: .sourceOnly)).contains(.skill(gamma)))
        XCTAssertNotNil(model.readSkillFile(named: "SKILL.md", for: .skill(gamma)))
        let unknown = try XCTUnwrap(result.matches(.init(query: "未核实名称", source: .unattributed)).first)
        let scopes = [AgentHost.codex: "$alpha", .claude: "/alpha", .pi: "/skill:alpha", .antigravity: "/alpha"]
        for (host, command) in scopes {
            let scope = SurfaceScope(host: host, version: "fixture", workspace: project.path, mode: .catalog)
            let report = result.surface(for: .skill(alpha), in: scope, observations: [])
            XCTAssertEqual(report.nativeCommand, command)
            XCTAssertTrue([report.firstRequest, report.indexDiscovery, report.nativeCall].allSatisfy(isUnknown))
        }
        let personal = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let projectScope = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: .catalog)
        for host in [AgentHost.codex, .pi, .antigravity] {
            XCTAssertTrue(result.matches(.init(host: host, status: .residueOrConflict)).contains(.skill(alpha)),
                          "仅手动的共享旧入口应命中 \(host.displayName) 残留筛选")
        }
        XCTAssertEqual(result.surface(for: unknown, in: personal, observations: []).nativeCommand, "$<name>")
        XCTAssertTrue(result.surface(for: .skill(projectIdentity), in: personal, observations: []).impacts.isEmpty)
        XCTAssertEqual(result.surface(for: .skill(projectIdentity), in: projectScope, observations: []).impacts.first?.asFoundPath, copy.path)
        XCTAssertTrue(result.invocationWorkspaces.contains(project.path))
        XCTAssertTrue(result.invocationWorkspaces.contains(sibling.path))
        let codexConflict = try XCTUnwrap(result.surface(for: .skill(alpha), in: projectScope, observations: []).nameConflicts.first)
        XCTAssertEqual(codexConflict.diagnostic.kind, .ambiguous)
        XCTAssertTrue(codexConflict.paths.contains(copy.path))
        XCTAssertFalse(codexConflict.paths.contains(siblingCopy.path))
        let claudeScope = SurfaceScope(host: .claude, version: nil, workspace: project.path, mode: nil)
        let claudeConflict = try XCTUnwrap(result.surface(for: .skill(alpha), in: claudeScope, observations: []).nameConflicts.first)
        XCTAssertEqual(claudeConflict.diagnostic.kind, .shadowed)
        XCTAssertTrue(claudeConflict.paths.contains(claudeCopy.path))
        XCTAssertEqual(result.surface(for: .skill(alpha), in: personal, observations: []).indexMembership, .notIncluded(.catalog))
        XCTAssertEqual(result.surface(for: .skill(beta), in: personal, observations: []).indexMembership,
                       .included(.catalog, paths: [fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path]))
        let collision = try XCTUnwrap(result.nameCollision(for: alpha))
        XCTAssertTrue(collision.diagnosticTexts.contains { $0.contains("Claude Code") && $0.contains("遮蔽") })
        XCTAssertTrue(collision.diagnosticTexts.contains { $0.contains("Codex") && $0.contains("歧义") })
        XCTAssertEqual(result.entryInventory.entries, inventory.entries)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        reportInvocationEntries(inventory.entries, paths: shared + [copy, third], root: fixture.directory)
        print("ISSUE91 S2/S3 磁盘读回：共享入口 2 × 3 宿主；项目重叠根 3，唯一入口 1；父目录下的工作区独立，Claude Code 遮蔽、Codex 歧义按所选范围保留路径；前后文件、链接及 Git 索引一致。")
    }

    @MainActor
    func testReadOnlyInvocationDoesNotFollowAnUnregisteredMarkerCheckout() async throws {
        let fixture = try makeFixture()
        let target = fixture.projection(.codex, "unregistered")
        let inspector = InvocationGitInspector()
        let model = AppModel(homeDirectory: fixture.home,
                             persistence: Persistence(directoryURL: fixture.registry.deletingLastPathComponent()),
                             gitInspector: inspector)
        await model.start()
        let identity = fixture.localIdentity("alpha")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: "alpha",
                                            upstreamCheckoutCanonicalPath: fixture.checkout.path)
        try fixture.writeSkill("unregistered", description: "仅标记提供的来源", at: target.appendingPathComponent("SKILL.md"))
        try JSONEncoder().encode(marker).write(to: target.appendingPathComponent(ManagedOwnershipMarker.fileName))
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let visited = await inspector.visited
        XCTAssertTrue(visited.isEmpty, "未登记且不在扫描根的标记目标不能触发 Git 检查")
        XCTAssertFalse(model.readModel.entryInventory.originals.contains { $0.identity == identity })
        let entry = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == target.path })
        XCTAssertEqual(entry.canonicalTarget, target.path)
        XCTAssertNil(entry.identity)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        print("LIB03 R5：未登记的根外标记不触发 Git；只返回个人根内所见入口，夹具零写。")
    }

    @MainActor
    func testInvocationInventoryKeepsActualOccupantsAndEveryRegistration() async throws {
        let fixture = try makeFixture()
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        let other = fixture.directory.appendingPathComponent("other")
        try fixture.writeSkill("beta", at: other.appendingPathComponent("beta/SKILL.md"))
        try fixture.git(["init", "-b", "main"], at: other)
        try fixture.commit("Other source", at: other)
        let beta = SkillIdentity(sourceKey: .localPath(other.path), repositoryRelativePath: "beta")
        let slugs = ["alpha": "slot", "beta": "slot", "gamma": "unmarked"]
        let records = ["beta", "alpha", "gamma"].map { name in
            ManagedSkillRecord(skillSourceKey: (name == "beta" ? beta : fixture.localIdentity(name)).sourceKey.registryValue,
                               repositoryRelativePath: name, upstreamCheckoutCanonicalPath: name == "beta" ? other.path : fixture.checkout.path,
                               directorySlug: slugs[name]!)
        }
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: 3, projectScanRoots: [], sourceMappings: [:], checkoutObservations: [:], managedSkills: records,
            visibilityClaims: records.map {
                VisibilityClaim(skillSourceKey: $0.skillSourceKey, repositoryRelativePath: $0.repositoryRelativePath,
                                host: .codex, exposureLevel: .manualOnly)
            }
        ))
        let slot = fixture.projection(.codex, "slot")
        let unmarked = fixture.projection(.codex, "unmarked")
        let marker = ManagedOwnershipMarker(schemaVersion: 1, kind: .skillProjection, host: .codex,
                                            skillSourceKey: beta.sourceKey.registryValue, repositoryRelativePath: "beta",
                                            upstreamCheckoutCanonicalPath: other.path)
        try fixture.writeSkill("beta", at: slot.appendingPathComponent("SKILL.md"))
        try JSONEncoder().encode(marker).write(to: slot.appendingPathComponent(ManagedOwnershipMarker.fileName))
        try fixture.writeSkill("foreign-copy", at: unmarked.appendingPathComponent("SKILL.md"))

        let model = fixture.model(persistence: persistence)
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let scope = SurfaceScope(host: .codex, version: nil, workspace: "", mode: nil)
        func report(_ name: String) -> SurfaceReport {
            model.readModel.surface(for: .skill(name == "beta" ? beta : fixture.localIdentity(name)), in: scope, observations: [])
        }
        let occupant = try XCTUnwrap(model.readModel.entryInventory.entries.first { $0.asFoundPath == slot.path })
        XCTAssertEqual(occupant.identity, beta, "同路径的后一个登记不能覆盖实际身份")
        XCTAssertEqual(occupant.checkout, other.path)
        XCTAssertEqual(Set(occupant.registrations.map(\.checkout)), [other.path, fixture.checkout.path])
        XCTAssertEqual(occupant.hostImpacts.first { $0.host == .codex }?.authority, .verified(.reefward))
        XCTAssertEqual(report("alpha").installation, .notFound)
        XCTAssertEqual(report("beta").installation, .present)
        XCTAssertTrue(report("alpha").impacts.contains { $0.asFoundPath == slot.path })
        XCTAssertEqual(report("gamma").installation, .notFound)
        let copy = try XCTUnwrap(model.readModel.matches(.init(query: "foreign-copy", status: .installed)).first)
        XCTAssertEqual(model.readModel.surface(for: copy, in: scope, observations: []).installation, .present)
        XCTAssertEqual(model.readModel.matches(.init(host: .codex, status: .installed)).count, 2)
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains {
            $0.skillIdentity == fixture.localIdentity("alpha") && $0.reason == .foreignManagedIdentity
        })
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        let body = slot.appendingPathComponent("SKILL.md")
        try FileManager.default.removeItem(at: body)
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"),
                         at: fixture.home.appendingPathComponent(".agents/skills/alpha-independent"))
        let missing = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        XCTAssertNil(model.readModel.entryInventory.entries.first { $0.asFoundPath == slot.path }?.canonicalTarget)
        XCTAssertNotEqual(report("beta").installation, .present)
        XCTAssertEqual(report("alpha").installation, .present, "另一个有效独立入口仍能证明 A 已安装")
        XCTAssertEqual(try invocationTree(fixture.directory), missing)
        print("LIB03 S8：实际异源 B 已安装；A 仅有冲突登记；无标记副本独立安装；删正文后目标为空；A 独立入口仍有效；盘点零写。")
    }

    @MainActor
    func testInvocationInventoryS4S5S8RetainsFaultsAndOtherConsumersWithoutReconciliation() async throws {
        let fixture = try makeFixture()
        let fm = FileManager.default
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        let gamma = fixture.localIdentity("gamma")
        try await seedInvocationRegistry(fixture, levels: [
            alpha: [.codex: .manualOnly, .antigravity: .disabled],
            beta: [.codex: .indexed, .claude: .direct, .antigravity: .indexed],
            gamma: [.antigravity: .indexed]
        ], roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let shared = fixture.home.appendingPathComponent(".agents/skills/retained")
        let broken = fixture.home.appendingPathComponent(".agents/skills/broken")
        let noMarker = fixture.projection(.pi, "alpha")
        let peg = fixture.home.appendingPathComponent(".pi/agent/extensions/pagugu-visibility/index.ts")
        let unverifiedPi = fixture.home.appendingPathComponent(".pi/agent/extensions/reefward-visibility/index.ts")
        let config = fixture.home.appendingPathComponent(".codex/config.toml")
        let rule = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
        let marker = fixture.projection(.codex, "alpha").appendingPathComponent(ManagedOwnershipMarker.fileName)
        let missing = fixture.projection(.claude, "beta")
        let index = fixture.index(.codex, "catalog.tsv")
        let missingOriginal = fixture.checkout.appendingPathComponent("gamma/SKILL.md")
        let changed = fixture.projection(.antigravity, "beta").appendingPathComponent("SKILL.md")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shared)
        try fixture.link(fixture.checkout.appendingPathComponent("not-present"), at: broken)
        try fixture.writeSkill("alpha", at: noMarker.appendingPathComponent("SKILL.md"))
        try fixture.write("export const PAGUGU_PI_EXTENSION_VERSION = '1';", at: peg)
        try fixture.write("export const otherVersion = '1';", at: unverifiedPi)
        try fixture.write("[[skills.config]]\nenabled = false\n", at: config)
        let originalRule = try fixture.text(rule)
        try fixture.write(originalRule.replacingOccurrences(of: "需要为当前任务", with: "旧规则：需要为当前任务"), at: rule)
        let originalMarker = try Data(contentsOf: marker)
        try JSONEncoder().encode(ManagedOwnershipMarker(
            schemaVersion: 1, kind: .skillProjection, host: .codex,
            skillSourceKey: "remote:example.invalid/fixtures/other", repositoryRelativePath: "alpha",
            upstreamCheckoutCanonicalPath: fixture.checkout.path
        )).write(to: marker)
        let malformed = fixture.projection(.codex, "malformed").appendingPathComponent(ManagedOwnershipMarker.fileName)
        try fixture.write("{", at: malformed)
        try fm.removeItem(at: missing)
        let indexBytes = try Data(contentsOf: index)
        try fixture.write("不完整的索引", at: index)
        try fixture.writeSkill("beta", body: "用户改动", at: changed)
        try fm.removeItem(at: missingOriginal)
        let tracked = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: tracked.path)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let result = model.readModel
        let inventory = result.entryInventory
        let retained = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == shared.path })
        XCTAssertEqual(retained.identity, alpha)
        XCTAssertEqual(Set(retained.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertTrue(result.matches(.init(host: .antigravity, status: .residueOrConflict)).contains(.skill(alpha)))
        func authority(at path: URL, host: AgentHost) throws -> Authority {
            let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == path.path })
            return try XCTUnwrap(entry.hostImpacts.first { $0.host == host }).authority
        }
        XCTAssertEqual(try authority(at: peg, host: .pi), .verified(.external("Pagugu")))
        XCTAssertTrue(isUnknownAuthority(try authority(at: unverifiedPi, host: .pi)))
        XCTAssertTrue(isUnknownAuthority(try authority(at: noMarker, host: .pi)))
        XCTAssertTrue(isUnknownAuthority(try authority(at: config, host: .codex)))
        XCTAssertEqual(try authority(at: fixture.projection(.codex, "beta"), host: .codex), .verified(.reefward))
        if case .conflict = try authority(at: fixture.projection(.codex, "alpha"), host: .codex) {} else {
            XCTFail("异源标记应呈现冲突")
        }
        let brokenEntry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == broken.path })
        XCTAssertNil(brokenEntry.canonicalTarget)
        XCTAssertNotNil(brokenEntry.recovery)
        XCTAssertEqual(Set(brokenEntry.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertTrue(brokenEntry.pathEvidence.contains { $0.detail.contains("not-present") })
        let ruleEntry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == rule.path })
        if case .conflict = ruleEntry.hostImpacts.first?.authority {} else { XCTFail("应保留规则段冲突") }
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.location == changed.path })
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.location == fixture.projection(.antigravity, "gamma").appendingPathComponent("SKILL.md").path })
        XCTAssertTrue(ruleEntry.pathEvidence.contains { $0.detail.contains("行") })
        XCTAssertTrue(inventory.entries.contains {
            if case .indexRow(let path) = $0.kind { return path == changed.path && $0.pathEvidence.contains { $0.detail.contains("行") } }
            return false
        })
        XCTAssertTrue(inventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == missing.path })
        XCTAssertTrue(inventory.conflicts.contains { $0.reason == .projectionModified && $0.targetPath == changed.path })
        let anchor = try XCTUnwrap(inventory.originals.first { $0.identity == gamma })
        XCTAssertTrue(anchor.isRegistered)
        XCTAssertFalse(anchor.isAvailable)
        XCTAssertEqual(anchor.checkout, fixture.checkout.path)
        XCTAssertEqual(anchor.path, missingOriginal.deletingLastPathComponent().path)
        XCTAssertNotNil(anchor.recovery)
        let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let report = result.surface(for: .skill(beta), in: scope, observations: [])
        guard case .unknown(let diskReason, let recovery) = report.indexMembership else {
            return XCTFail("损坏的索引必须保持 Unknown")
        }
        XCTAssertFalse(diskReason.isEmpty)
        XCTAssertFalse(recovery.isEmpty)
        XCTAssertTrue(isUnknown(report.indexDiscovery))
        XCTAssertTrue(inventory.entries.filter { $0.kind == .legacyHint }.allSatisfy { $0.identity == nil })
        XCTAssertEqual(result.entryInventory.entries, inventory.entries)
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.entryInventory.issues, inventory.issues)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
        try fm.removeItem(at: broken)
        try fm.removeItem(at: malformed.deletingLastPathComponent())
        try originalMarker.write(to: marker)
        try indexBytes.write(to: index)
        let repaired = try invocationTree(fixture.directory)
        let cancelled = Task { @MainActor in await model.inspectInvocationSurface() }
        cancelled.cancel()
        await cancelled.value
        XCTAssertEqual(model.readModel.entryInventory.issues, inventory.issues)
        XCTAssertEqual(try invocationTree(fixture.directory), repaired)
        await model.inspectInvocationSurface()
        XCTAssertFalse(model.readModel.entryInventory.issues.contains { $0.path == broken.path || $0.path == malformed.path })
        XCTAssertFalse(model.readModel.entryInventory.conflicts.contains { $0.reason == .foreignManagedIdentity })
        XCTAssertTrue(model.readModel.entryInventory.conflicts.contains { $0.reason == .projectionMissing && $0.targetPath == missing.path })
        XCTAssertEqual(try invocationTree(fixture.directory), repaired)
        reportInvocationEntries(
            inventory.entries,
            paths: [shared, broken, peg, unverifiedPi, noMarker, config, rule, missing,
                    fixture.projection(.codex, "alpha"), fixture.projection(.codex, "beta"),
                    fixture.projection(.antigravity, "beta")],
            root: fixture.directory
        )
        print("ISSUE91 S5/S8 磁盘读回：Reefward 标记已核实；Pagugu 独占旧扩展有证；无标记和旧配置 Unknown；异源标记、修改投影与规则为冲突；缺投影和失联原件保留登记锚点；规则保留 2 条当前消费者；失败重查和恢复重查未写入。")
    }

    @MainActor
    func testInvocationInventoryS1SourceOnlyDoesNotCreateHostRoots() async throws {
        if let testHome = ProcessInfo.processInfo.environment["REEFWARD_ISSUE91_TEST_HOME"] {
            let testHome = URL(fileURLWithPath: testHome).resolvingSymlinksInPath().path
            XCTAssertEqual(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path, testHome)
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            XCTAssertTrue(support.first?.resolvingSymlinksInPath().path.hasPrefix(testHome + "/") == true)
            print("ISSUE91 测试宿主 Home 与 Application Support 已重定向。")
        }
        let fixture = try makeFixture()
        try await seedInvocationRegistry(fixture, levels: [:], roots: [fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.matches(.init(query: "Original description", status: .sourceOnly)).count, 3)
        XCTAssertFalse(fixture.exists(fixture.home))
        XCTAssertEqual(try invocationTree(fixture.directory), before)

        let shallow = fixture.checkout.appendingPathComponent("b-wrapper")
        try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: shallow.appendingPathComponent("alpha"))
        let deep = (1...9).reduce(fixture.checkout) { path, level in path.appendingPathComponent("z-\(level)") }
        let alias = deep.appendingPathComponent("alias")
        try fixture.link(shallow, at: alias)
        let aliased = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        XCTAssertEqual(model.readModel.scanOutcome, .complete)
        XCTAssertEqual(model.readModel.entryInventory.outcome, .partial)
        XCTAssertTrue(model.readModel.entryInventory.issues.contains { $0.path == alias.appendingPathComponent("alpha").path })
        XCTAssertTrue(model.canStartCheckRun)
        XCTAssertTrue(model.canStartUpdateRun)
        XCTAssertEqual(try invocationTree(fixture.directory), aliased)
        print("LIB03 别名：深度缺口只影响入口盘点，内容扫描完整，检查和更新入口保持可用。")
    }

    @MainActor
    func testInvocationInventoryS6KeepsThreeQualifiedObservationsIndependent() async throws {
        let fixture = try makeFixture()
        try fixture.writeSkill("alpha", at: fixture.checkout.appendingPathComponent("beta/SKILL.md"))
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        await model.inspectInvocationSurface()
        let node = SkillDirectoryNode.skill(alpha)
        let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let path = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md").path
        let wrongPath = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        let now = Date()
        func evidence(_ alias: String, _ proof: EvidenceRef.Proof?, target: String? = nil,
                      validUntil: Date? = nil) -> EvidenceRef {
            EvidenceRef(sessionAlias: alias, observedAt: now, location: "fixture://\(alias)", matchedTarget: target,
                        basis: "合成观测", proof: proof, validUntil: validUntil)
        }
        func observation(_ dimension: SurfaceObservation.Dimension, _ result: Observation,
                         in selection: SurfaceScope? = nil, level: ExposureLevel = .manualOnly) -> SurfaceObservation {
            .init(target: .path(path), scope: selection ?? scope, level: level, dimension: dimension, result: result)
        }
        let first = evidence("first", .firstRequestExcludedWithControl)
        let index = evidence("query", .indexExcludedWithControl)
        let native = evidence("native", .nativeResourceRead, target: path)
        let base = [observation(.firstRequest, .no(first)), observation(.indexDiscovery, .no(index)),
                    observation(.nativeCall, .yes(native))]
        func report(_ observations: [SurfaceObservation], in selection: SurfaceScope? = nil) -> SurfaceReport {
            model.readModel.surface(for: node, in: selection ?? scope, observations: observations)
        }
        let baseline = report(base)
        XCTAssertEqual(baseline.claim, .manualOnly)
        XCTAssertEqual(baseline.firstRequest, .no(first))
        XCTAssertEqual(baseline.indexDiscovery, .no(index))
        XCTAssertEqual(baseline.nativeCall, .yes(native))
        XCTAssertEqual(baseline.indexMembership, .notIncluded(.catalog))
        XCTAssertTrue(baseline.deviations.isEmpty)
        let exposure = evidence("first", .firstRequestIndexedListExposed, target: path)
        let exposed = report([observation(.firstRequest, .yes(exposure)), base[1], base[2]])
        XCTAssertEqual(exposed.firstRequest, .yes(exposure))
        XCTAssertEqual(exposed.indexDiscovery, .no(index))
        XCTAssertEqual(exposed.nativeCall, .yes(native))
        XCTAssertEqual(exposed.deviations, [.firstRequest])
        let truncated = report([base[0], observation(.indexDiscovery, .no(evidence("query", nil))), base[2]])
        XCTAssertEqual(truncated.firstRequest, .no(first))
        XCTAssertTrue(isUnknown(truncated.indexDiscovery))
        XCTAssertEqual(truncated.nativeCall, .yes(native))
        let wrong = evidence("native", .nativeDifferentResourceRead, target: wrongPath)
        let misrouted = report([base[0], base[1], observation(.nativeCall, .no(wrong))])
        XCTAssertEqual(misrouted.firstRequest, .no(first))
        XCTAssertEqual(misrouted.indexDiscovery, .no(index))
        XCTAssertEqual(misrouted.nativeCall, .no(wrong))
        XCTAssertEqual(misrouted.deviations, [.nativeCall])
        let conflict = report(base + [observation(.firstRequest, .yes(exposure))])
        XCTAssertTrue(isUnknown(conflict.firstRequest))
        XCTAssertEqual(conflict.indexDiscovery, .no(index))
        let expired = evidence("query", .indexCompleteMiss, validUntil: now.addingTimeInterval(-1))
        XCTAssertTrue(isUnknown(report([base[0], observation(.indexDiscovery, .no(expired)), base[2]]).indexDiscovery))
        let reused = report([base[0], observation(.indexDiscovery, .no(evidence("first", .indexCompleteMiss))), base[2]])
        XCTAssertTrue(isUnknown(reused.firstRequest))
        XCTAssertTrue(isUnknown(reused.indexDiscovery))
        XCTAssertEqual(reused.nativeCall, .yes(native))
        XCTAssertTrue(isUnknown(report([observation(.firstRequest, .no(first), level: .indexed)]).firstRequest))
        for mismatch in [
            SurfaceScope(host: .pi, version: "fixture", workspace: "", mode: .catalog),
            SurfaceScope(host: .codex, version: "other", workspace: "", mode: .catalog),
            SurfaceScope(host: .codex, version: nil, workspace: "", mode: .catalog),
            SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .cliTop5),
            SurfaceScope(host: .codex, version: "fixture", workspace: fixture.checkout.path, mode: .catalog)
        ] {
            let unmatched = report(base, in: mismatch)
            XCTAssertTrue([unmatched.firstRequest, unmatched.indexDiscovery, unmatched.nativeCall].allSatisfy(isUnknown))
        }
        print("ISSUE91 S6 合成轨迹：否／否／是；平铺、检索缺证和点名错目标各改变一格；冲突、过期、会话复用及范围错配保持 Unknown。")
    }

    @MainActor
    func seedInvocationRegistry(
        _ fixture: Fixture, levels: [SkillIdentity: [AgentHost: ExposureLevel]], roots: [URL], checkout: URL,
        sourceMappings: [String: SourceMappingRecord] = [:]
    ) async throws {
        let persistence = Persistence(directoryURL: fixture.registry.deletingLastPathComponent())
        _ = await persistence.loadRegistry()
        try await persistence.saveRegistry(RegistryDocument(
            schemaVersion: 3, projectScanRoots: roots.map { .init(canonicalPath: $0.path, asFoundPath: $0.path) },
            sourceMappings: sourceMappings, checkoutObservations: [:], managedSkills: levels.keys.map { identity in
                ManagedSkillRecord(skillSourceKey: identity.sourceKey.registryValue,
                                   repositoryRelativePath: identity.repositoryRelativePath,
                                   upstreamCheckoutCanonicalPath: checkout.path, directorySlug: identity.repositoryRelativePath)
            }, visibilityClaims: levels.flatMap { identity, hosts in
                hosts.map { host, level in
                    VisibilityClaim(skillSourceKey: identity.sourceKey.registryValue, repositoryRelativePath: identity.repositoryRelativePath,
                                    host: host, exposureLevel: level)
                }
            }
        ))
    }

    enum TreeItem: Equatable {
        case directory
        case link(String)
        case file(Data, UInt64, Date)
    }

    func invocationTree(_ root: URL) throws -> [String: TreeItem] {
        let fm = FileManager.default
        let urls = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
        var entries: [String: TreeItem] = [:]
        for case let url as URL in urls {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let relative = String(url.path.dropFirst(root.path.count + 1))
            if values.isSymbolicLink == true {
                entries[relative] = .link(try fm.destinationOfSymbolicLink(atPath: url.path))
                urls.skipDescendants()
            } else if values.isDirectory == true {
                entries[relative] = .directory
            } else {
                let attributes = try fm.attributesOfItem(atPath: url.path)
                entries[relative] = .file(try Data(contentsOf: url),
                                          try XCTUnwrap(attributes[.systemFileNumber] as? UInt64),
                                          try XCTUnwrap(attributes[.modificationDate] as? Date))
            }
        }
        return entries
    }

    private func isUnknown(_ value: Observation) -> Bool {
        if case .unknown = value { return true }
        return false
    }

    private func isUnknownAuthority(_ value: Authority) -> Bool {
        if case .unknown = value { return true }
        return false
    }

    private func reportInvocationEntries(_ entries: [EntryImpact], paths: [URL], root: URL) {
        let selected = Set(paths.map(\.path))
        func relative(_ path: String?) -> String {
            guard let path, path.hasPrefix(root.path + "/") else { return "—" }
            return String(path.dropFirst(root.path.count + 1))
        }
        for entry in entries where selected.contains(entry.asFoundPath) {
            let hosts = entry.hostImpacts.map { impact in
                let reach = switch impact.reach {
                case .confirmed: "已核实"
                case .candidate(let runtime, let version): "候选 \(runtime) \(version)"
                }
                let authority = switch impact.authority {
                case .verified(.reefward): "Reefward"
                case .verified(.external(let source)): source
                case .verified(.user): "用户"
                case .unknown: "Unknown"
                case .conflict: "冲突"
                }
                return "\(impact.host.displayName)=\(reach)/\(authority)"
            }.joined(separator: "；")
            let target = relative(entry.canonicalTarget)
            let checkout = relative(entry.checkout)
            print("ISSUE91 ENTRY \(relative(entry.asFoundPath)) → \(target) | 检出 \(checkout) | \(hosts)")
        }
    }
}

actor InvocationGitInspector: GitInspecting {
    private let git = GitClient()
    private var pauseNext = false
    private var pending: CheckedContinuation<Void, Never>?
    private var pauseObserver: CheckedContinuation<Void, Never>?
    private(set) var visited: [String] = []
    private(set) var wasCancelled = false

    var isPaused: Bool { pending != nil }

    func pauseNextInspection() { pauseNext = true }

    func waitForPause() async {
        if pending != nil { return }
        await withCheckedContinuation { pauseObserver = $0 }
    }

    func resumeInspection() {
        pending?.resume()
        pending = nil
    }

    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        visited.append(checkoutPath)
        if pauseNext {
            pauseNext = false
            await withCheckedContinuation {
                pending = $0
                pauseObserver?.resume()
                pauseObserver = nil
            }
            wasCancelled = Task.isCancelled
        }
        return await git.inspectCheckout(at: checkoutPath, scope: scope)
    }
}
