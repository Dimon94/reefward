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
        try fixture.writeSkill("alpha", description: "来源不明同名副本", at: siblingCopy.appendingPathComponent("SKILL.md"))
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
        XCTAssertEqual(codexConflict.diagnostic?.kind, .ambiguous)
        XCTAssertTrue(codexConflict.entries.map(\.asFoundPath).contains(copy.path))
        XCTAssertFalse(codexConflict.entries.map(\.asFoundPath).contains(siblingCopy.path))
        let copyFilter = LibraryFilter(query: "来源不明同名副本", source: .unattributed, host: .codex, workspace: sibling.path)
        let unattributed = try XCTUnwrap(result.matches(copyFilter).first)
        let filtered = result.matches(.init(query: copyFilter.query, source: .unattributed,
                                            host: .codex, status: .residueOrConflict, workspace: sibling.path))
        let piFiltered = result.matches(.init(query: copyFilter.query, source: .unattributed,
                                              host: .pi, status: .residueOrConflict, workspace: sibling.path))
        print("LIB03 filter · 来源不明同名副本：Codex \(filtered.count)，Pi \(piFiltered.count)")
        XCTAssertEqual(filtered, [unattributed])
        XCTAssertEqual(piFiltered, [unattributed])
        XCTAssertTrue(result.matches(.init(query: copyFilter.query, source: .unattributed,
                                           host: .pi, status: .installed, workspace: sibling.path)).isEmpty)
        XCTAssertTrue(result.matches(.init(query: copyFilter.query, source: .unattributed,
                                           host: .pi, status: .residueOrConflict, workspace: "")).isEmpty)
        XCTAssertTrue(result.matches(.init(query: copyFilter.query, source: .unattributed,
                                           host: .codex, status: .residueOrConflict, workspace: "")).isEmpty)
        let piProject = SurfaceScope(host: .pi, version: nil, workspace: project.path, mode: nil)
        let piPersonal = SurfaceScope(host: .pi, version: nil, workspace: "", mode: nil)
        let piSibling = SurfaceScope(host: .pi, version: nil, workspace: sibling.path, mode: nil)
        let piCandidate = result.surface(for: unattributed, in: piSibling, observations: [])
        XCTAssertEqual(piCandidate.installation, .notFound)
        let candidateGroup = try XCTUnwrap(piCandidate.nameConflicts.first)
        let candidateEntry = try XCTUnwrap(candidateGroup.entries.first { $0.asFoundPath == siblingCopy.path })
        XCTAssertNil(candidateEntry.identity)
        XCTAssertTrue(candidateEntry.registrations.isEmpty)
        let piImpact = try XCTUnwrap(candidateEntry.hostImpacts.first { $0.host == .pi })
        XCTAssertEqual(piImpact.reach, .candidate(runtime: "Pi", version: "1.9.1"))
        XCTAssertTrue(isUnknownAuthority(piImpact.authority))
        let piPaths = result.surface(for: .skill(alpha), in: piProject, observations: []).nameConflicts.flatMap(\.entries).map(\.asFoundPath)
        print("LIB03 scope · Pi 项目同名区包含异源目标 \(piPaths.contains(copy.path))")
        XCTAssertTrue(piPaths.contains(copy.path))
        let piReport = result.surface(for: .skill(alpha), in: piProject, observations: [])
        let opposing = try XCTUnwrap(piReport.nameConflicts.flatMap(\.entries).first { $0.asFoundPath == copy.path })
        XCTAssertEqual(opposing, projectEntry)
        XCTAssertTrue(opposing.hostImpacts.allSatisfy { isUnknownAuthority($0.authority) && !$0.reachEvidence.isEmpty })
        XCTAssertFalse(piReport.impacts.contains(opposing))
        let piCopy = result.surface(for: .skill(projectIdentity), in: piProject, observations: [])
        XCTAssertEqual(piCopy.installation, .notFound)
        XCTAssertEqual(piCopy.nativeCommand, "/skill:<name>")
        XCTAssertFalse(result.surface(for: .skill(alpha), in: piPersonal, observations: [])
            .nameConflicts.flatMap(\.entries).map(\.asFoundPath).contains(copy.path))
        let claudeScope = SurfaceScope(host: .claude, version: nil, workspace: project.path, mode: nil)
        let claudeConflict = try XCTUnwrap(result.surface(for: .skill(alpha), in: claudeScope, observations: []).nameConflicts.first)
        XCTAssertEqual(claudeConflict.diagnostic?.kind, .shadowed)
        XCTAssertTrue(claudeConflict.entries.map(\.asFoundPath).contains(claudeCopy.path))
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
        let source = LibraryFilter.Source.source(fixture.localIdentity("alpha").sourceKey)
        let originals = model.readModel.matches(.init(query: "Original description", source: source, status: .sourceOnly))
        let unclaimed = model.readModel.matches(.init(query: "Original description", source: source, status: .unclaimed))
        print("LIB03 filter · 无宿主纯原件：仅来源 \(originals.count)，未设档 \(unclaimed.count)")
        XCTAssertEqual(originals.count, 3)
        XCTAssertEqual(unclaimed, originals)
        for host in AgentHost.allCases {
            XCTAssertTrue(model.readModel.matches(.init(source: source, host: host, status: .unclaimed)).isEmpty)
        }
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
    func testInvocationInventoryKeepsCheckAndUpdateAvailableWithBrokenPersonalRoot() async throws {
        let fixture = try makeFixture()
        try await seedInvocationRegistry(fixture, levels: [:], roots: [fixture.checkout], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let sources = model.readModel.sources
        XCTAssertEqual(sources.map(\.id), [fixture.localIdentity("alpha").sourceKey])
        XCTAssertTrue(model.canStartCheckRun)
        XCTAssertTrue(model.canStartUpdateRun)

        let dangling = fixture.home.appendingPathComponent(".agents/skills")
        let missing = fixture.directory.appendingPathComponent("missing")
        try fixture.link(missing, at: dangling)
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let inventory = model.readModel.entryInventory
        let entry = try XCTUnwrap(inventory.unidentifiedGaps.first { $0.asFoundPath == dangling.path })
        let issue = try XCTUnwrap(inventory.issues.first { $0.path == dangling.path })
        print("LIB03 personal root · 内容 \(model.readModel.scanOutcome)，入口 \(inventory.outcome)，检查 \(model.canStartCheckRun)，更新 \(model.canStartUpdateRun)")
        XCTAssertEqual(inventory.outcome, .partial)
        XCTAssertEqual(entry.recovery, issue.reason)
        XCTAssertNil(entry.canonicalTarget)
        XCTAssertTrue(entry.pathEvidence.contains { $0.location == dangling.path && $0.detail.contains(missing.path) })
        XCTAssertTrue(entry.pathEvidence.contains { $0.location == issue.path && $0.detail == issue.reason })
        XCTAssertEqual(Set(entry.hostImpacts.map(\.host)), [.codex, .pi, .antigravity])
        XCTAssertEqual(model.readModel.scanOutcome, .complete)
        XCTAssertEqual(model.readModel.sources, sources)
        XCTAssertTrue(model.canStartCheckRun)
        XCTAssertTrue(model.canStartUpdateRun)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }

    @MainActor
    func testInvocationInventoryKeepsResolvedDirectoryForUnregisteredInvalidMarker() async throws {
        let fixture = try makeFixture()
        let target = fixture.directory.appendingPathComponent("damaged")
        try fixture.writeSkill("damaged", at: target.appendingPathComponent("SKILL.md"))
        try fixture.write("{", at: target.appendingPathComponent(ManagedOwnershipMarker.fileName))
        let alias = fixture.projection(.codex, "invalid-marker")
        let dangling = fixture.projection(.codex, "dangling")
        let noBody = fixture.projection(.codex, "no-body")
        let unmarked = fixture.projection(.codex, "unmarked")
        let fm = FileManager.default
        try fm.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "../../../damaged")
        try fixture.link(fixture.directory.appendingPathComponent("nonexistent"), at: dangling)
        try fm.createDirectory(at: noBody, withIntermediateDirectories: false)
        try fixture.writeSkill("unmarked", at: unmarked.appendingPathComponent("SKILL.md"))
        let model = fixture.model()
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()

        let result = model.readModel
        let inventory = result.entryInventory
        let entry = try XCTUnwrap(inventory.unidentifiedGaps.first { $0.asFoundPath == alias.path })
        let issuePath = alias.appendingPathComponent(ManagedOwnershipMarker.fileName).path
        let issue = try XCTUnwrap(inventory.issues.first { $0.path == issuePath })
        let directoryPreserved = entry.pathEvidence.contains { $0.location == target.path }
        print("LIB03 invalid marker · 相对链接原见路径和标记问题保留，目录依据 \(directoryPreserved)")
        XCTAssertEqual(inventory.outcome, .partial)
        XCTAssertTrue(directoryPreserved)
        XCTAssertNil(entry.identity)
        XCTAssertNil(entry.checkout)
        XCTAssertNil(entry.canonicalTarget)
        XCTAssertTrue(entry.registrations.isEmpty)
        XCTAssertEqual(entry.recovery, issue.reason)
        XCTAssertTrue(entry.pathEvidence.contains { $0.location == alias.path && $0.detail.contains("../../../damaged") })
        XCTAssertTrue(entry.pathEvidence.contains { $0.location == issuePath && $0.detail == issue.reason })
        XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(entry.hostImpacts.first { $0.host == .codex }).authority))
        XCTAssertTrue(result.matches(.init(query: "damaged")).isEmpty)
        let broken = try XCTUnwrap(inventory.unidentifiedGaps.first { $0.asFoundPath == dangling.path })
        XCTAssertNil(broken.canonicalTarget)
        XCTAssertFalse(broken.pathEvidence.contains { $0.location == fixture.directory.appendingPathComponent("nonexistent").path })
        XCTAssertFalse(inventory.entries.contains { $0.asFoundPath == noBody.path })
        let plain = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == unmarked.path })
        XCTAssertEqual(plain.canonicalTarget, unmarked.path)
        XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(plain.hostImpacts.first { $0.host == .codex }).authority))
        XCTAssertEqual(result.matches(.init(query: "unmarked", host: .codex, status: .installed)).count, 1)
        XCTAssertEqual(try invocationTree(fixture.directory), before)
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

    func isUnknown(_ value: Observation) -> Bool {
        if case .unknown = value { return true }
        return false
    }

    func isUnknownAuthority(_ value: Authority) -> Bool {
        if case .unknown = value { return true }
        return false
    }

    func reportInvocationEntries(_ entries: [EntryImpact], paths: [URL], root: URL) {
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
    private var checkoutToPause: String?
    private var pending: CheckedContinuation<Void, Never>?
    private(set) var visited: [String] = []
    private(set) var wasCancelled = false

    var isPaused: Bool { pending != nil }

    func pauseInspection(at path: String) { checkoutToPause = path }

    func resumeInspection() {
        pending?.resume()
        pending = nil
    }

    func inspectCheckout(at checkoutPath: String, scope: GitInspectionScope) async -> CheckoutGitFacts {
        visited.append(checkoutPath)
        if checkoutToPause == checkoutPath {
            checkoutToPause = nil
            await withCheckedContinuation { pending = $0 }
            wasCancelled = Task.isCancelled
        }
        return await git.inspectCheckout(at: checkoutPath, scope: scope)
    }
}
