import XCTest
@testable import Reefward

extension ControlPlaneE2ETests {
    @MainActor
    func testLIB09Contract() async throws {
        let fixture = try makeFixture()
        let identity = fixture.localIdentity("alpha")
        let occupant = fixture.projection(.codex, "alpha")
        try fixture.writeSkill("user-owned", at: occupant.appendingPathComponent("SKILL.md"))
        try await seedInvocationRegistry(fixture, levels: [identity: [.codex: .manualOnly]], roots: [], checkout: fixture.checkout)
        let dataDirectory = fixture.registry.deletingLastPathComponent()
        let registry = AppRegistry(
            persistence: Persistence(directoryURL: dataDirectory), homeDirectory: fixture.home,
            personalRoots: HostProfiles.personalSkillRoots(homeDirectory: fixture.home)
        )
        guard case .ready(let document) = await registry.load() else {
            return XCTFail("隔离登记未就绪。")
        }
        let record = try XCTUnwrap(document.managedSkills.first)
        let model = fixture.model()
        await model.start()
        await model.inspectInvocationSurface()
        let inventory = model.readModel.entryInventory
        let entry = try XCTUnwrap(inventory.entries.first { $0.asFoundPath == occupant.path })
        XCTAssertEqual(entry.canonicalTarget, occupant.path)
        XCTAssertFalse(document.visibilityClaims.contains { $0.host == .pi })
        let before = try invocationTree(fixture.directory)

        await model.previewExit(.disable(.pi), for: identity)
        await model.recheckExit()
        await model.confirmExit()
        guard case .attention(let report) = model.exitPhase else {
            return XCTFail("未设档的宿主必须报告阻断。")
        }
        XCTAssertEqual(report.identity, identity)
        XCTAssertEqual(report.intent, .disable(.pi))
        XCTAssertEqual(report.registration, .unchanged)
        model.cancelExit()
        await model.confirmExit()
        XCTAssertNil(model.exitPhase)

        let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
        let scope = WithdrawalScope(
            record: record, intent: .disable(.codex), claims: document.visibilityClaims, selected: [.codex],
            affected: [entry], coverage: inventory.indexes.mapValues(\.coverage)
        )
        let desired = DesiredManagedSkill(
            identity: identity, upstreamCheckoutCanonicalPath: fixture.checkout.path,
            upstreamSkillCanonicalPath: fixture.checkout.appendingPathComponent("alpha").path,
            directorySlug: record.directorySlug, levelsByHost: [.codex: .manualOnly], actualSourceKey: identity.sourceKey,
            confirmedSharedLinks: []
        )
        let plan: WithdrawalPlan
        do {
            plan = try reconciler.planWithdrawal(
                in: scope, desired: [desired], modes: document.indexModes, homeDirectory: fixture.home
            )
            XCTAssertTrue(plan.hosts[.codex, default: []].contains {
                if case .blocked = $0 { return true }
                return false
            }, "用户目录占位必须阻断撤回计划。")
        } catch {
            plan = WithdrawalPlan(scope: scope, endHandoffs: [], hosts: [
                .codex: [.blocked(path: entry.asFoundPath, recovery: error.localizedDescription)],
            ])
        }
        let withdrawal: String
        do {
            let result = try reconciler.withdraw(plan, homeDirectory: fixture.home)
            let outcomes = result.hosts[.codex, default: []]
            XCTAssertFalse(outcomes.contains {
                if case .withdrawn = $0 { return true }
                return false
            }, "受阻计划不能报告已撤回。")
            let failures = outcomes.compactMap { outcome -> String? in
                guard case .failed(_, let recovery) = outcome else { return nil }
                return recovery
            }
            withdrawal = try XCTUnwrap(failures.first, "受阻计划必须报告写入失败。")
        } catch {
            withdrawal = error.localizedDescription
        }

        let commitError: String
        do {
            try await registry.commitExit(for: record, claims: [], change: .disable([.codex], ending: []))
            return XCTFail("旧主张与当前登记不符时必须拒绝保存。")
        } catch {
            commitError = error.localizedDescription
        }

        let records = await registry.managedSkills()
        let claims = await registry.visibilityClaims()
        XCTAssertEqual(records, document.managedSkills)
        XCTAssertEqual(claims, document.visibilityClaims)
        await model.inspectInvocationSurface()
        let after = model.readModel.entryInventory
        XCTAssertEqual(after.outcome, inventory.outcome)
        XCTAssertEqual(after.entries, inventory.entries)
        XCTAssertEqual(after.originals, inventory.originals)
        XCTAssertEqual(after.issues, inventory.issues)
        XCTAssertEqual(after.conflicts, inventory.conflicts)
        XCTAssertEqual(after.entryIssuesByHost, inventory.entryIssuesByHost)
        XCTAssertEqual(after.indexes.mapValues(\.actualMode), inventory.indexes.mapValues(\.actualMode))
        XCTAssertEqual(after.indexes.mapValues(\.coverage), inventory.indexes.mapValues(\.coverage))
        let unchanged = try invocationTree(fixture.directory) == before
        XCTAssertTrue(unchanged, "隔离夹具及登记必须零写。")
        recordLIB09Readback(
            "Pi：\(report.registration)；撤回：\(withdrawal)；登记：\(commitError)；档位：\(claims.map(\.exposureLevel))；"
            + "入口数：\(inventory.entries.count) → \(after.entries.count)；隔离树相同：\(unchanged)"
        )
    }
}
