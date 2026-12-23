import Foundation
import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationIndexKeepsSecondCheckoutTargetInScope() async throws {
        let fixture = try makeFixture()
        let remote = "https://example.invalid/fixtures/library.git"
        let foreignRemote = "https://example.invalid/fixtures/unrelated.git"
        let project = fixture.directory.appendingPathComponent("project")
        let second = fixture.directory.appendingPathComponent("other-checkout")
        let foreign = fixture.directory.appendingPathComponent("unrelated")
        let projectOnly = fixture.directory.appendingPathComponent("project-checkout")
        try fixture.write("A-17", at: fixture.checkout.appendingPathComponent("alpha/fixture-resource.txt"))
        try fixture.commit("Mark the registered original", at: fixture.checkout)
        try fixture.git(["remote", "add", "origin", remote], at: fixture.checkout)
        for (checkout, origin) in [(second, remote), (foreign, foreignRemote), (projectOnly, remote)] {
            try fixture.git(["clone", "--local", fixture.checkout.path, checkout.path], at: fixture.directory)
            try fixture.git(["remote", "set-url", "origin", origin], at: checkout)
        }
        let source = try XCTUnwrap(SkillSourceKey.normalize(remoteURL: remote))
        let alpha = SkillIdentity(sourceKey: source, repositoryRelativePath: "alpha")
        let beta = SkillIdentity(sourceKey: source, repositoryRelativePath: "beta")
        let piLink = fixture.home.appendingPathComponent(".pi/agent/skills/from-second")
        let projectLink = project.appendingPathComponent(".agents/skills/from-project")
        let projectTarget = projectOnly.appendingPathComponent("alpha/SKILL.md").path
        let projection = fixture.projection(.codex, "alpha")
        let personalScope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let selectedProject = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: .catalog)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        XCTAssertEqual(try fixture.text(projection.appendingPathComponent("fixture-resource.txt")), "A-17")
        func negatives(in scope: SurfaceScope) -> [SurfaceObservation] {
            let first = EvidenceRef(sessionAlias: "fixture-first", observedAt: Date(), location: "fixture://neutral/before-tools",
                                    matchedTarget: nil, basis: "完整中性首请求含常驻正对照，未见目标", proof: .firstRequestExcludedWithControl)
            let native = EvidenceRef(sessionAlias: "fixture-rejected", observedAt: Date(), location: "fixture://rejected",
                                     matchedTarget: nil, basis: "裸命令被明确拒绝", proof: .nativeRejected)
            return [
                .init(target: .path(projectTarget), scope: scope, level: .manualOnly, dimension: .firstRequest, result: .no(first)),
                .init(target: .path(projectTarget), scope: scope, level: .manualOnly, dimension: .nativeCall, result: .no(native)),
            ]
        }
        let positive = EvidenceRef(sessionAlias: "fixture-read", observedAt: Date(), location: "fixture://read",
                                   matchedTarget: projection.appendingPathComponent("SKILL.md").path,
                                   basis: "裸命令命中个人投影并实读 A-17", proof: .nativeResourceRead)
        func nodeRead(in scope: SurfaceScope) -> SurfaceReport {
            model.readModel.surface(for: .skill(alpha), in: scope, observations: [
                .init(target: .node(.skill(alpha)), scope: scope, level: .manualOnly, dimension: .nativeCall, result: .yes(positive)),
            ])
        }
        for hasProjectTarget in [false, true] {
            if hasProjectTarget {
                try fixture.link(projectOnly.appendingPathComponent("alpha"), at: projectLink)
                try fixture.link(fixture.checkout.appendingPathComponent("alpha"), at: fixture.projection(.pi, "anchor-alias"))
            }
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let readModel = model.readModel
            let personal = readModel.surface(for: .skill(alpha), in: personalScope, observations: negatives(in: personalScope))
            let read = nodeRead(in: personalScope)
            print("LIB03 scoped · 有项目 B \(hasProjectTarget) · 个人首轮 \(personal.firstRequest) · 索引 \(personal.indexDiscovery) · 点名 \(personal.nativeCall) · 偏差 \(personal.deviations) · 个人条目正证 \(read.nativeCall)")
            XCTAssertEqual(personal.installation, .present)
            XCTAssertTrue([personal.firstRequest, personal.indexDiscovery, personal.nativeCall].allSatisfy(isUnknown))
            XCTAssertTrue(personal.deviations.isEmpty)
            XCTAssertEqual(read.nativeCall, .yes(positive))
            if hasProjectTarget {
                XCTAssertTrue(readModel.entryInventory.originals.contains { $0.checkout == projectOnly.path && $0.discoveredPaths == [projectLink.path] })
                let samples = negatives(in: selectedProject)
                let scoped = readModel.surface(for: .skill(alpha), in: selectedProject, observations: samples)
                XCTAssertEqual(scoped.firstRequest, samples[0].result)
                XCTAssertEqual(scoped.nativeCall, samples[1].result)
                XCTAssertTrue(isUnknown(scoped.indexDiscovery))
                XCTAssertEqual(scoped.deviations, [.nativeCall])
                XCTAssertEqual(nodeRead(in: selectedProject).nativeCall, .unknown("此条目包含多个物理目标。请按确切路径复核。"))
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
        try fixture.link(second.appendingPathComponent("alpha"), at: piLink)
        try fixture.link(foreign.appendingPathComponent("alpha"), at: fixture.home.appendingPathComponent(".pi/agent/skills/foreign"))
        let target = second.appendingPathComponent("alpha/SKILL.md").path
        let foreignTarget = foreign.appendingPathComponent("alpha/SKILL.md").path
        let betaTarget = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            try writeInvocationIndex([("beta", betaTarget), ("alpha", target), ("alpha", foreignTarget),
                                      ("alpha", projectTarget)], host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let readModel = model.readModel
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let report = readModel.surface(for: .skill(alpha), in: scope, observations: [])
            let projectScope = SurfaceScope(host: .codex, version: "fixture", workspace: project.path, mode: mode)
            let projectReport = readModel.surface(for: .skill(alpha), in: projectScope, observations: [])
            let residues = readModel.matches(.init(host: .codex, status: .residueOrConflict, workspace: ""))
            print("LIB03 read · \(mode) 第二检出收录 \(report.indexMembership == .included(mode, paths: [target]))，仅手动残留 \(residues.count)")
            XCTAssertEqual(report.indexMembership, .included(mode, paths: [target]))
            XCTAssertEqual(projectReport.indexMembership, .included(mode, paths: [target, projectTarget].sorted()))
            XCTAssertEqual(residues, [.skill(alpha)])
            XCTAssertTrue(report.indexMembership.isManualResidue(for: report.claim))
            XCTAssertEqual(report.installation, .present)
            XCTAssertEqual(Set(report.impacts.filter { $0.isInstallation && $0.hostImpacts.contains { $0.host == .codex } }
                .map(\.asFoundPath)), [fixture.projection(.codex, "alpha").path])
            XCTAssertEqual(Set(report.originals.filter(\.isRegistered).map(\.checkout)), [fixture.checkout.path])
            XCTAssertEqual(report.originals.first { $0.checkout == second.path }?.discoveredPaths, [piLink.path])
            let row = try XCTUnwrap(readModel.entryInventory.entries.first { $0.kind == .indexRow(target) })
            XCTAssertTrue(report.impacts.contains(row))
            XCTAssertNil(row.identity)
            XCTAssertNil(row.checkout)
            XCTAssertEqual(row.hostImpacts.map(\.host), [.codex])
            XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
            let piScope = SurfaceScope(host: .pi, version: nil, workspace: "", mode: nil)
            let piReport = readModel.surface(for: .skill(alpha), in: piScope, observations: [])
            XCTAssertFalse(piReport.indexMembership.isManualResidue(for: piReport.claim))
            XCTAssertTrue(piReport.impacts.contains { $0.asFoundPath == piLink.path && $0.hostImpacts.map(\.host) == [.pi] })
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testInvocationIndexObservationAcceptsExactOriginalWithoutNativeRoute() async throws {
        let fixture = try makeFixture()
        try fixture.write("H-17", at: fixture.checkout.appendingPathComponent("alpha/fixture-resource.txt"))
        try fixture.commit("Add discovery control resource", at: fixture.checkout)
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly, .pi: .indexed], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md").path
        let projection = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md").path
        let piDirectory = fixture.projection(.pi, "alpha")
        let piProjection = piDirectory.appendingPathComponent("SKILL.md").path
        XCTAssertTrue(try fixture.text(piDirectory.appendingPathComponent("SKILL.md")).contains("Original body"))
        XCTAssertEqual(try fixture.text(piDirectory.appendingPathComponent("fixture-resource.txt")), "H-17")
        let foreignCheckout = fixture.directory.appendingPathComponent("unrelated")
        try fixture.git(["clone", "--local", fixture.checkout.path, foreignCheckout.path], at: fixture.directory)
        try fixture.git(["remote", "remove", "origin"], at: foreignCheckout)
        let foreignLink = fixture.projection(.pi, "foreign")
        try fixture.link(foreignCheckout.appendingPathComponent("alpha"), at: foreignLink)
        let foreign = foreignLink.appendingPathComponent("SKILL.md").path
        let betaTarget = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let wrongScope = SurfaceScope(host: .codex, version: "fixture", workspace: fixture.checkout.path, mode: mode)
            func observation(_ target: String, read: String, dimension: SurfaceObservation.Dimension = .indexDiscovery,
                             proof: EvidenceRef.Proof?, in selection: SurfaceScope? = nil) -> (SurfaceObservation, EvidenceRef) {
                let reference = EvidenceRef(sessionAlias: "fixture-query", observedAt: Date(), location: "fixture://query",
                                            matchedTarget: read, basis: "独立业务查询命中后读取正文和独有资源", proof: proof)
                return (.init(target: .path(target), scope: selection ?? scope, level: .manualOnly,
                              dimension: dimension, result: .yes(reference)), reference)
            }
            let (piObservation, piReference) = observation(piProjection, read: piProjection, proof: .indexResourceRead)
            try writeInvocationIndex([("beta", betaTarget), ("alpha", original), ("alpha", projection)],
                                     host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let withoutPiRow = model.readModel.surface(for: .skill(alpha), in: scope, observations: [piObservation])
            XCTAssertEqual(withoutPiRow.indexMembership, .included(mode, paths: [original, projection].sorted()))
            XCTAssertTrue(isUnknown(withoutPiRow.indexDiscovery))
            for path in [projection, original] {
                let (sample, reference) = observation(path, read: path, proof: .indexResourceRead)
                let report = model.readModel.surface(for: .skill(alpha), in: scope, observations: [sample])
                XCTAssertEqual(report.indexDiscovery, .yes(reference))
                XCTAssertEqual(report.deviations, [.indexDiscovery])
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)

            try writeInvocationIndex([("beta", betaTarget), ("alpha", piProjection), ("alpha", foreign)],
                                     host: .codex, mode: mode, fixture: fixture)
            let withPiRow = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let result = model.readModel
            func report(_ samples: SurfaceObservation...) -> SurfaceReport {
                result.surface(for: .skill(alpha), in: scope, observations: samples)
            }
            let empty = report()
            XCTAssertEqual(empty.indexMembership, .included(mode, paths: [piProjection]))
            XCTAssertTrue(isUnknown(empty.indexDiscovery))
            let entry = try XCTUnwrap(empty.impacts.first { $0.asFoundPath == piDirectory.path })
            XCTAssertEqual(entry.identity, alpha)
            XCTAssertEqual(entry.checkout, fixture.checkout.path)
            XCTAssertEqual(entry.canonicalTarget, piDirectory.path)
            XCTAssertEqual(entry.hostImpacts.map(\.host), [.pi])
            let row = try XCTUnwrap(empty.impacts.first { $0.kind == .indexRow(piProjection) })
            XCTAssertEqual(row.hostImpacts.map(\.host), [.codex])
            XCTAssertTrue(isUnknownAuthority(try XCTUnwrap(row.hostImpacts.first).authority))
            XCTAssertTrue(row.registrations.isEmpty)
            let observed = report(piObservation)
            print("LIB03 observed · \(mode) Pi 投影已收录，索引正证 \(observed.indexDiscovery == .yes(piReference))，仅索引偏差 \(observed.deviations == [.indexDiscovery])")
            XCTAssertEqual(observed.indexDiscovery, .yes(piReference))
            XCTAssertEqual(observed.deviations, [.indexDiscovery])
            XCTAssertTrue([observed.firstRequest, observed.nativeCall].allSatisfy(isUnknown))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: piProjection, proof: nil).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: foreign, proof: .indexResourceRead).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(foreign, read: foreign, proof: .indexResourceRead).0).indexDiscovery))
            XCTAssertTrue(isUnknown(report(observation(piProjection, read: piProjection, proof: .indexResourceRead, in: wrongScope).0).indexDiscovery))
            for path in [original, piProjection] {
                XCTAssertTrue(isUnknown(report(observation(path, read: path, dimension: .nativeCall, proof: .nativeResourceRead).0).nativeCall))
            }
            let native = observation(projection, read: projection, dimension: .nativeCall, proof: .nativeResourceRead)
            XCTAssertEqual(report(native.0).nativeCall, .yes(native.1))
            XCTAssertEqual(try invocationTree(fixture.directory), withPiRow)
        }
    }

    @MainActor
    func testInvocationFirstRequestResolvesExactIndexedTargets() async throws {
        let fixture = try makeFixture()
        let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md")
        try fixture.writeSkill("alpha", description: "Fixture skill", body: "H-17", at: original)
        try fixture.write("H-17", at: fixture.checkout.appendingPathComponent("alpha/fixture-resource.txt"))
        try fixture.commit("Mark alpha for the neutral request", at: fixture.checkout)
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly, .pi: .indexed], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let codex = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md")
        let pi = fixture.projection(.pi, "alpha").appendingPathComponent("SKILL.md")
        let piLinkDirectory = fixture.projection(.pi, "from-checkout")
        let unlistedDirectory = fixture.projection(.pi, "unlisted-link")
        for directory in [piLinkDirectory, unlistedDirectory] {
            try fixture.link(original.deletingLastPathComponent(), at: directory)
        }
        let piLink = piLinkDirectory.appendingPathComponent("SKILL.md")
        let unlistedLink = unlistedDirectory.appendingPathComponent("SKILL.md")
        XCTAssertEqual(try fixture.text(piLinkDirectory.appendingPathComponent("fixture-resource.txt")), "H-17")
        let betaBody = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md")
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let otherScope = SurfaceScope(host: .codex, version: "fixture", workspace: fixture.checkout.path, mode: mode)
            func exposure(_ target: URL, matchedTarget: URL? = nil, proof: EvidenceRef.Proof? = .firstRequestIndexedListExposed,
                          in selection: SurfaceScope? = nil) -> SurfaceObservation {
                let evidence = EvidenceRef(sessionAlias: "first-alpha", observedAt: Date(), location: "fixture://neutral/before-tools",
                                           matchedTarget: (matchedTarget ?? target).path,
                                           basis: "完整中性首请求平铺 alpha、Fixture skill 与 H-17", proof: proof)
                return .init(target: .path(target.path), scope: selection ?? scope, level: .manualOnly,
                             dimension: .firstRequest, result: .yes(evidence))
            }
            func denial(_ target: URL, matchedTarget: String?, in selection: SurfaceScope? = nil) -> SurfaceObservation {
                let evidence = EvidenceRef(sessionAlias: "second-alpha", observedAt: Date(), location: "fixture://neutral-2/before-tools",
                                           matchedTarget: matchedTarget, basis: "独立完整中性首请求有常驻正对照，未见目标路径、alpha、Fixture skill 或 H-17",
                                           proof: .firstRequestExcludedWithControl)
                return .init(target: .path(target.path), scope: selection ?? scope, level: .manualOnly,
                             dimension: .firstRequest, result: .no(evidence))
            }
            for (label, target) in [("Codex 投影", codex), ("登记原件", original), ("Pi 投影", pi), ("Pi 软链接", piLink)] {
                XCTAssertTrue(try fixture.text(target).contains("H-17"))
                try writeInvocationIndex([("beta", betaBody.path), ("alpha", target.path)], host: .codex, mode: mode, fixture: fixture)
                let before = try invocationTree(fixture.directory)
                await model.inspectInvocationSurface()
                func report(_ observations: SurfaceObservation...) -> SurfaceReport {
                    model.readModel.surface(for: .skill(alpha), in: scope, observations: observations)
                }
                let empty = report()
                XCTAssertEqual(empty.indexMembership, .included(mode, paths: [target.path]))
                XCTAssertTrue([empty.firstRequest, empty.indexDiscovery, empty.nativeCall].allSatisfy(isUnknown))
                XCTAssertTrue(empty.deviations.isEmpty)
                let sample = exposure(target)
                let observed = report(sample)
                print("LIB03 observed · \(mode) \(label)，首轮曝光 \(observed.firstRequest == sample.result)，仅首轮偏差 \(observed.deviations == [.firstRequest])")
                XCTAssertEqual(observed.firstRequest, sample.result)
                XCTAssertEqual(observed.deviations, [.firstRequest])
                XCTAssertTrue([observed.indexDiscovery, observed.nativeCall].allSatisfy(isUnknown))
                for matchedTarget in [nil, target.path] {
                    let absent = denial(target, matchedTarget: matchedTarget)
                    let negative = report(absent)
                    let conflict = report(sample, absent)
                    let evidence = conflict.conflictingEvidence[.firstRequest, default: []]
                    let hasReviewHint: Bool = if case .unknown(let reason) = conflict.firstRequest {
                        reason.contains("互相矛盾") && reason.contains("复核")
                    } else { false }
                    let matched = matchedTarget == nil ? "无匹配路径" : "精确匹配路径"
                    print("LIB03 observed · \(mode) \(label) \(matched)，单独为否 \(negative.firstRequest == absent.result)，冲突有复核提示 \(hasReviewHint)，证据 \(evidence.count)")
                    XCTAssertEqual(negative.firstRequest, absent.result)
                    XCTAssertTrue(negative.deviations.isEmpty)
                    XCTAssertTrue(hasReviewHint)
                    XCTAssertEqual(conflict.deviations, [.firstRequest])
                    XCTAssertEqual(Set(conflict.conflictingEvidence.keys), [.firstRequest])
                    XCTAssertTrue([conflict.indexDiscovery, conflict.nativeCall].allSatisfy(isUnknown))
                    XCTAssertTrue(evidence.allSatisfy { $0.target == .path(target.path) })
                    XCTAssertEqual(evidence.map { $0.positive ? .yes($0.reference) : .no($0.reference) }, [sample.result, absent.result])
                    XCTAssertEqual(conflict.installation, empty.installation)
                    XCTAssertEqual(conflict.impacts, empty.impacts)
                }
                XCTAssertTrue(isUnknown(report(exposure(target, proof: nil)).firstRequest))
                XCTAssertTrue(isUnknown(report(exposure(target, in: otherScope)).firstRequest))
                XCTAssertTrue(isUnknown(report(denial(target, matchedTarget: nil, in: otherScope)).firstRequest))
                XCTAssertTrue(isUnknown(report(denial(betaBody, matchedTarget: nil)).firstRequest))
                XCTAssertTrue(isUnknown(report(denial(target, matchedTarget: betaBody.path)).firstRequest))
                let unlisted = target == piLink ? [pi] : [original, pi].filter { $0 != target }
                for unlisted in unlisted {
                    XCTAssertTrue(isUnknown(report(exposure(unlisted)).firstRequest))
                }
                if target != pi {
                    XCTAssertTrue(isUnknown(report(denial(pi, matchedTarget: nil)).firstRequest))
                }
                if target != codex {
                    XCTAssertTrue(isUnknown(report(exposure(target, proof: .firstRequestInjected)).firstRequest))
                }
                if target == piLink {
                    let link = try XCTUnwrap(empty.impacts.first { $0.asFoundPath == piLinkDirectory.path })
                    XCTAssertEqual(link.canonicalTarget, original.deletingLastPathComponent().path)
                    XCTAssertEqual(link.checkout, fixture.checkout.path)
                    XCTAssertEqual(link.identity, alpha)
                    XCTAssertEqual(link.hostImpacts.map(\.host), [.pi])
                    XCTAssertEqual(empty.originals.filter(\.isRegistered).map(\.checkout), [fixture.checkout.path])
                    for (direction, path, matched) in [("L/A", piLink, original), ("A/L", original, piLink)] {
                        let yes = exposure(path, matchedTarget: matched)
                        let no = denial(path, matchedTarget: matched.path)
                        let positive = report(yes)
                        let negative = report(no)
                        let conflict = report(yes, no)
                        let evidence = conflict.conflictingEvidence[.firstRequest, default: []]
                        print("LIB03 alias · \(mode) \(direction)，正证 \(positive.firstRequest == yes.result)，否证 \(negative.firstRequest == no.result)，冲突依据 \(evidence.count)，偏差 \(conflict.deviations)")
                        XCTAssertEqual(positive.firstRequest, yes.result)
                        XCTAssertEqual(negative.firstRequest, no.result)
                        XCTAssertTrue(negative.deviations.isEmpty)
                        XCTAssertTrue([conflict.firstRequest, conflict.indexDiscovery, conflict.nativeCall].allSatisfy(isUnknown))
                        XCTAssertEqual(Set(conflict.conflictingEvidence.keys), [.firstRequest])
                        XCTAssertEqual(evidence.map(\.target), [.path(path.path), .path(path.path)])
                        XCTAssertEqual(evidence.map { $0.positive ? .yes($0.reference) : .no($0.reference) }, [yes.result, no.result])
                        XCTAssertEqual(conflict.deviations, [.firstRequest])
                        XCTAssertEqual(conflict.installation, empty.installation)
                        XCTAssertEqual(conflict.impacts, empty.impacts)
                        let query = EvidenceRef(sessionAlias: "query-alpha", observedAt: Date(), location: "fixture://query",
                                                matchedTarget: matched.path, basis: "独立检索命中并实读 fixture-resource.txt 的 H-17",
                                                proof: .indexResourceRead)
                        let search = SurfaceObservation(target: .path(path.path), scope: scope, level: .manualOnly,
                                                        dimension: .indexDiscovery, result: .yes(query))
                        XCTAssertEqual(report(search).indexDiscovery, .yes(query))
                        XCTAssertTrue(isUnknown(report(exposure(path, matchedTarget: betaBody)).firstRequest))
                        XCTAssertTrue(isUnknown(report(denial(path, matchedTarget: betaBody.path)).firstRequest))
                        XCTAssertTrue(isUnknown(report(exposure(path, matchedTarget: unlistedLink)).firstRequest))
                        XCTAssertTrue(isUnknown(report(denial(unlistedLink, matchedTarget: matched.path)).firstRequest))
                    }
                    XCTAssertTrue(isUnknown(report(denial(unlistedLink, matchedTarget: nil)).firstRequest))
                    for (direction, path, matched) in [("U/A", unlistedLink, original), ("A/U", original, unlistedLink)] {
                        let query = EvidenceRef(sessionAlias: "query-unlisted", observedAt: Date(), location: "fixture://query",
                                                matchedTarget: matched.path, basis: "实读原件资源 H-17",
                                                proof: .indexResourceRead)
                        let search = SurfaceObservation(target: .path(path.path), scope: scope, level: .manualOnly,
                                                        dimension: .indexDiscovery, result: .yes(query))
                        let result = report(search)
                        let unknown = [result.firstRequest, result.indexDiscovery, result.nativeCall].allSatisfy(isUnknown)
                        print("LIB03 index · \(mode) \(direction) 三格 Unknown \(unknown) · 偏差 \(result.deviations)")
                        XCTAssertTrue(unknown, direction)
                        XCTAssertTrue(result.deviations.isEmpty, direction)
                    }
                }
                XCTAssertEqual(observed.installation, empty.installation)
                XCTAssertEqual(observed.impacts, empty.impacts)
                XCTAssertEqual(try invocationTree(fixture.directory), before)
            }
        }
    }

    @MainActor
    func testInvocationConflictsKeepQualifiedCounterexamples() async throws {
        let fixture = try makeFixture()
        let alpha = fixture.localIdentity("alpha")
        let beta = fixture.localIdentity("beta")
        try await seedInvocationRegistry(fixture, levels: [alpha: [.codex: .manualOnly], beta: [.codex: .indexed]],
                                         roots: [], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let target = fixture.projection(.codex, "alpha").appendingPathComponent("SKILL.md").path
        let betaBody = fixture.projection(.codex, "beta").appendingPathComponent("SKILL.md").path
        let cases: [(SurfaceObservation.Dimension, EvidenceRef.Proof, EvidenceRef.Proof)] = [
            (.firstRequest, .firstRequestIndexedListExposed, .firstRequestExcludedWithControl),
            (.indexDiscovery, .indexResourceRead, .indexCompleteMiss),
            (.nativeCall, .nativeResourceRead, .nativeRejected)
        ]
        for mode in SkillIndexMode.allCases {
            await model.setIndexMode(mode, for: .codex)
            try writeInvocationIndex([("beta", betaBody), ("alpha", target)], host: .codex, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            await model.inspectInvocationSurface()
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: mode)
            let otherScope = SurfaceScope(host: .codex, version: "fixture", workspace: fixture.checkout.path, mode: mode)
            let now = Date()
            func report(_ samples: SurfaceObservation...) -> SurfaceReport {
                model.readModel.surface(for: .skill(alpha), in: scope, observations: samples)
            }
            for (dimension, yesProof, noProof) in cases {
                let positive = EvidenceRef(sessionAlias: "yes", observedAt: now, location: "fixture://complete/yes", matchedTarget: target,
                                           basis: "新会话完整正证", proof: yesProof)
                let yes = SurfaceObservation(target: .path(target), scope: scope, level: .manualOnly,
                                             dimension: dimension, result: .yes(positive))
                func denial(_ alias: String, in selection: SurfaceScope? = nil, validUntil: Date? = nil) -> SurfaceObservation {
                    let evidence = EvidenceRef(sessionAlias: alias, observedAt: now.addingTimeInterval(1), location: "fixture://complete/no",
                                               matchedTarget: target, basis: "独立新会话完整否证与对照", proof: noProof, validUntil: validUntil)
                    return .init(target: .path(target), scope: selection ?? scope, level: .manualOnly,
                                 dimension: dimension, result: .no(evidence))
                }
                let no = denial("no")
                let conflict = report(yes, no)
                print("LIB03 observed · \(mode) \(dimension) 冲突，保留偏差 \(conflict.deviations == [dimension])")
                let cells = [conflict.firstRequest, conflict.indexDiscovery, conflict.nativeCall]
                XCTAssertTrue(cells.allSatisfy(isUnknown))
                XCTAssertEqual(cells.filter { if case .unknown(let reason) = $0 { reason.contains("互相矛盾") && reason.contains("复核") } else { false } }.count, 1)
                XCTAssertEqual(conflict.deviations, [dimension])
                let expired = denial("expired", validUntil: now)
                let wrongScope = denial("wrong-scope", in: otherScope)
                let duplicate = denial("duplicate")
                let withNoise = report(yes, no, expired, wrongScope, duplicate, duplicate)
                let evidence = try XCTUnwrap(withNoise.conflictingEvidence[dimension])
                XCTAssertEqual(Set(withNoise.conflictingEvidence.keys), [dimension])
                XCTAssertEqual(withNoise.deviations, [dimension])
                XCTAssertEqual(evidence.count, 2)
                XCTAssertTrue(evidence.allSatisfy { $0.target == .path(target) })
                XCTAssertEqual(evidence.filter(\.positive).map(\.reference), [positive])
                guard case .no(let negative) = no.result else { return XCTFail("夹具缺少否证") }
                XCTAssertEqual(evidence.filter { !$0.positive }.map(\.reference), [negative])
                let unqualified = report(yes, expired, wrongScope)
                let surviving = [unqualified.firstRequest, unqualified.indexDiscovery, unqualified.nativeCall]
                XCTAssertTrue(surviving.contains(yes.result))
                XCTAssertTrue(unqualified.conflictingEvidence.isEmpty)
                let reused = report(yes, denial("yes"))
                XCTAssertTrue(reused.deviations.isEmpty)
                XCTAssertTrue(reused.conflictingEvidence.isEmpty)
            }
            XCTAssertEqual(try invocationTree(fixture.directory), before)
        }
    }

    @MainActor
    func testInvocationIndexShowsRuleConflictForManualOriginal() async throws {
        let host = AgentHost.antigravity
        for mode in SkillIndexMode.allCases {
            let fixture = try makeFixture()
            let alpha = fixture.localIdentity("alpha")
            let beta = fixture.localIdentity("beta")
            let gamma = fixture.localIdentity("gamma")
            try await seedInvocationRegistry(fixture, levels: [alpha: [host: .manualOnly], beta: [host: .indexed],
                                                               gamma: [host: .manualOnly]], roots: [], checkout: fixture.checkout)
            let model = fixture.model()
            let driver = SkillSurfaceWindowDriver(model: model)
            defer { driver.close() }
            _ = try await driver.element("调用面 alpha")
            try await driver.waitFor("主窗启动结束") { model.activeRun == nil ? () : nil }
            await model.setIndexMode(mode, for: host)
            let ruleFile = fixture.home.appendingPathComponent(".gemini/GEMINI.md")
            let ruleText = try fixture.text(ruleFile)
            XCTAssertTrue(ruleText.contains("再按索引查找。"))
            try fixture.write(ruleText.replacingOccurrences(of: "再按索引查找。", with: "改为手工检索。"), at: ruleFile)
            let original = fixture.checkout.appendingPathComponent("alpha/SKILL.md").path
            let betaTarget = fixture.projection(host, "beta").appendingPathComponent("SKILL.md").path
            try writeInvocationIndex([("beta", betaTarget), ("alpha", original)], host: host, mode: mode, fixture: fixture)
            let before = try invocationTree(fixture.directory)
            try await driver.choose(host.displayName, in: "全部宿主")
            try await driver.press("调用面 alpha")
            let hint = "仅手动技能仍留在 Antigravity 自动搜索索引里"
            _ = try await driver.element(hint, exact: false)
            let result = model.readModel
            let scope = SurfaceScope(host: host, version: "fixture", workspace: "", mode: mode)
            let report = result.surface(for: .skill(alpha), in: scope, observations: [])
            let betaReport = result.surface(for: .skill(beta), in: scope, observations: [])
            let gammaReport = result.surface(for: .skill(gamma), in: scope, observations: [])
            let rule = try XCTUnwrap(result.entryInventory.entries.first { $0.kind == .ruleSegment })
            let hosts = rule.hostImpacts.map(\.host)
            let consumers = Set(rule.pathEvidence.map(\.location))
            print("LIB03 rule · \(mode) 详情含规则段 \(report.impacts.contains(rule))，完整清单含其他消费者 \(consumers.contains(betaTarget))")
            XCTAssertEqual(report.indexMembership, .included(mode, paths: [original]))
            XCTAssertEqual(rule.asFoundPath, ruleFile.path)
            XCTAssertEqual(hosts, [host])
            XCTAssertTrue(consumers.isSuperset(of: [original, betaTarget]))
            XCTAssertTrue(betaReport.impacts.contains(rule))
            XCTAssertFalse(gammaReport.impacts.contains(rule))
            XCTAssertEqual(try invocationTree(fixture.directory), before)
            XCTAssertTrue(report.impacts.contains(rule))
            if report.impacts.contains(rule) {
                _ = try await driver.element("Antigravity 同一位置存在管理冲突", exact: false)
                try await driver.press("完整路径、归属与依据")
                _ = try await driver.element("依据 \(betaTarget) · 当前索引行的目标。", exact: false)
                print("LIB03 rule · \(mode) 窗口可见分发方冲突与 beta 的索引路径")
            }
            try await driver.press("关闭")
        }
    }

    func writeInvocationIndex(_ targets: [(name: String, path: String)], host: AgentHost,
                                      mode: SkillIndexMode, fixture: Fixture) throws {
        let rows = targets.map { SkillIndexRow(name: $0.name, description: "Fixture skill", skill_md_path: $0.path) }
        try SkillIndexArtifact.encode(rows, as: mode).write(to: fixture.index(host, mode.dataFileName))
    }
}
