import os
import SwiftUI
import XCTest
@testable import Reefward

final class MagpiePreviewTests: XCTestCase {
    typealias ID = MagpieImport.RecordID

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reefward-97-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [CheckedContinuation<MagpieImport.Facts, Error>] = []

        var count: Int { lock.withLock { waiting.count } }

        func wait() async throws -> MagpieImport.Facts {
            try await withCheckedThrowingContinuation { continuation in lock.withLock { waiting.append(continuation) } }
        }

        func release(_ result: Result<MagpieImport.Facts, Error>) {
            let first = lock.withLock { waiting.removeFirst() }
            first.resume(with: result)
        }
    }

    @MainActor
    private func makeModel(
        _ reader: any MagpieReading = MagpiePreviewFixtures.Reader { MagpiePreviewTests.facts },
        previewMagpieScope: (@MainActor () async -> MagpieImport.Scope)? = nil
    ) -> AppModel {
        let home = tmp.appendingPathComponent("home")
        try? FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        return AppModel(
            personalRoots: [],
            homeDirectory: home,
            persistence: Persistence(directoryURL: tmp.appendingPathComponent("data")),
            magpieReader: reader,
            previewMagpieScope: previewMagpieScope,
            originalVerdict: { Self.verdicts[$0.recordID] ?? .missing }
        )
    }

    @MainActor
    func preview(_ model: AppModel, file: StaticString = #filePath, line: UInt = #line) throws -> MigrationPreview {
        guard case .preview(let preview) = model.magpieMigration else {
            XCTFail("未进入预览：\(model.magpieMigration)", file: file, line: line)
            throw CancellationError()
        }
        return preview
    }


    @MainActor
    func testGroupsVerifiedOriginalsAndKeepsPerHostFacts() async throws {
        let model = makeModel()
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        let preview = try preview(model)

        XCTAssertEqual(preview.groups.map(\.id), [
            .source(Self.notesKey.displayString), .source(Self.toolsKey.displayString), .pending,
        ])
        XCTAssertEqual(preview.groups.last?.recordIDs, [Self.legacy, Self.sample], "未核实记录逐项列出，不按名称合并")
        XCTAssertEqual(preview.folded, [.pending])
        XCTAssertEqual(preview.detectedHosts, [.codex])

        XCTAssertEqual(preview.suggestion(Self.alpha, .codex), .ordinary(.indexed))
        XCTAssertNil(preview.suggestion(Self.alpha, .claude), "版本候选不赋权")
        XCTAssertEqual(preview.rows[Self.alpha]?.marks[.claude], HostMark.none)
        XCTAssertEqual(preview.suggestion(Self.beta, .codex), .ambiguous(.manualOnly))
        XCTAssertEqual(preview.suggestion(Self.gamma, .claude), .manualOnly)
        XCTAssertEqual(preview.suggestion(Self.gamma, .codex), .manualOnly)
        XCTAssertEqual(preview.suggestion(Self.delta, .codex), .ambiguous(.manualOnly))

        let shared = try XCTUnwrap(preview.rows[Self.sample])
        XCTAssertEqual(shared.marks[.codex], .enabled)
        XCTAssertEqual(shared.marks[.pi], .readerOnly, "共读者逐宿主保留")
        XCTAssertNil(shared.base[.pi], "共读者不赋权")
        XCTAssertEqual(shared.tag, .outsideScope)
        XCTAssertNotNil(shared.recovery?.range(of: "扫描范围"))
        XCTAssertNil(shared.claims, "无法对应已接管身份时已有主张为 Unknown")
        XCTAssertEqual(preview.rows[Self.legacy]?.tag, .legacyOnly)
    }


    func testExistingManualClaimLocksAndKeepsOtherHostsIsolated() throws {
        let epsilon = ID(rawValue: "epsilon")
        let off = MagpieImport.HostFact(
            reach: .profile, legacyHostNames: [], listed: .known(true), enabled: .known(false),
            authority: .known(.magpie), control: .agentList, evidence: [Self.reason("名单停用")]
        )
        let reader = MagpieImport.HostFact(
            reach: .profile, legacyHostNames: [], listed: .known(false), enabled: .known(true),
            authority: .known(.magpie), control: .readerOnly, evidence: [Self.reason("共读")]
        )
        let facts = MagpieImport.Facts(
            records: [Self.record(epsilon, [Self.rule(.routed), Self.rule(.implicitDisabled, host: nil)])],
            entries: [Self.entry(epsilon, [.codex: Self.enabled(), .claude: Self.enabled(), .pi: reader, .antigravity: off])],
            gaps: []
        )
        var preview = MigrationPreview(
            root: MagpiePreviewFixtures.root, facts: facts, detectedHosts: [],
            original: { _ in Self.anchor(Self.toolsKey, "epsilon") },
            claims: { _ in [.codex: .manualOnly, .antigravity: .manualOnly] }
        )
        let row = try XCTUnwrap(preview.rows[epsilon])
        XCTAssertEqual(row.base[.codex], .manualOnly, "已有明确仅手动主张锁定")
        XCTAssertEqual(row.residue, [.codex], "路由残留保留提示")
        XCTAssertTrue(row.hasConflict, "锁定但有路由残留可被冲突筛选命中")
        XCTAssertEqual(row.base[.claude], .ambiguous(.manualOnly), "其他宿主不受该主张影响")
        XCTAssertNil(row.base[.pi], "共读者不赋权")
        XCTAssertEqual(row.base[.antigravity], .inactive, "原先关闭项保持停用")

        preview.apply(.filter("", MigrationFilter(host: nil, status: .conflict)))
        XCTAssertTrue(preview.isVisible(epsilon))
        preview.apply(.select([epsilon]))
        XCTAssertEqual(preview.adjustmentTargets.map(\.host), [.claude], "锁定宿主不进入批调")
        preview.apply(.suggest(epsilon, .codex, .direct))
        XCTAssertEqual(preview.suggestion(epsilon, .codex), .manualOnly)

        XCTAssertEqual(HostMark.combine([.enabled, .none]), .partial, "已启用与未出现混合为部分")
        XCTAssertEqual(HostMark.combine([.readerOnly, .none]), .readerOnly, "只有共读仍提示共读")
        XCTAssertEqual(HostMark.combine([.enabled, .readerOnly]), .partial)
        XCTAssertEqual(HostMark.combine([.none, .none]), .none)
    }


    @MainActor
    func testAdjustmentsTouchOnlySelectedVisibleAmbiguousTargets() async throws {
        let model = makeModel()
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        XCTAssertFalse(try preview(model).isPicking, "默认浏览不显示勾选框")

        await model.previewMagpie(.suggest(Self.beta, .codex, .indexed))
        var state = try preview(model)
        XCTAssertTrue(state.isPicking)
        XCTAssertEqual(state.selection, [Self.beta], "行内改档直接选中该项")
        XCTAssertEqual(state.suggestion(Self.beta, .codex), .ambiguous(.indexed))
        XCTAssertEqual(state.suggestion(Self.delta, .codex), .ambiguous(.manualOnly), "未选项不跟改")

        await model.previewMagpie(.suggest(Self.delta, .codex, .direct))
        XCTAssertEqual(try preview(model).selection, [Self.beta], "批调模式关闭行内改档入口")
        XCTAssertEqual(try preview(model).suggestion(Self.delta, .codex), .ambiguous(.manualOnly))
        await model.previewMagpie(.suggest(Self.gamma, .codex, .direct))
        XCTAssertEqual(try preview(model).suggestion(Self.gamma, .codex), .manualOnly, "明确仅手动锁定")
        XCTAssertFalse(try preview(model).selection.contains(Self.gamma))

        await model.previewMagpie(.select([Self.beta, Self.delta, Self.gamma]))
        let notes = MigrationGroup.ID.source(Self.notesKey.displayString)
        await model.previewMagpie(.fold([notes]))
        state = try preview(model)
        XCTAssertEqual(state.hiddenSelectionCount, 2)
        XCTAssertEqual(state.adjustmentTargets, [AdjustmentTarget(host: .codex, recordIDs: [Self.beta], level: .indexed)])
        await model.previewMagpie(.adjust(.codex, .direct))
        state = try preview(model)
        XCTAssertEqual(state.suggestion(Self.beta, .codex), .ambiguous(.direct))
        XCTAssertEqual(state.suggestion(Self.delta, .codex), .ambiguous(.manualOnly), "折叠项不跟改")

        await model.previewMagpie(.filter("delta", MigrationFilter()))
        state = try preview(model)
        XCTAssertTrue(state.folded.isEmpty, "筛选展开命中组")
        XCTAssertEqual(state.hiddenSelectionCount, 2, "beta 与 gamma 被筛掉")
        await model.previewMagpie(.adjust(.codex, .indexed))
        state = try preview(model)
        XCTAssertEqual(state.suggestion(Self.delta, .codex), .ambiguous(.indexed))
        XCTAssertEqual(state.suggestion(Self.beta, .codex), .ambiguous(.direct), "筛掉项不跟改")

        await model.previewMagpie(.select([Self.delta]))
        XCTAssertEqual(try preview(model).suggestion(Self.beta, .codex), .ambiguous(.manualOnly), "取消勾选撤销调整")

        await model.previewMagpie(.picking(false))
        state = try preview(model)
        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertEqual(state.suggestion(Self.delta, .codex), .ambiguous(.manualOnly), "退出选择清除全部调整")
    }


    @MainActor
    func testCancelWhileOpeningScopeDropsTheOpen() async throws {
        let readCount = OSAllocatedUnfairLock(initialState: 0)
        let (scopeEntries, scopeEntered) = AsyncStream<CheckedContinuation<MagpieImport.Scope, Never>>.makeStream()
        let reader = MagpiePreviewFixtures.Reader {
            readCount.withLock { $0 += 1 }
            return Self.facts
        }
        let model = makeModel(reader, previewMagpieScope: {
            await withCheckedContinuation { continuation in
                scopeEntered.yield(continuation)
            }
        })
        let opening = Task { await model.previewMagpie(.open(MagpiePreviewFixtures.root)) }
        var entries = scopeEntries.makeAsyncIterator()
        let entry = await entries.next()
        let scope = try XCTUnwrap(entry)
        switch model.magpieMigration {
        case .reading: break
        default: XCTFail("等待范围时应处于读取状态")
        }
        await model.previewMagpie(.cancel)
        switch model.magpieMigration {
        case .library: break
        default: XCTFail("范围仍挂起时取消应立即回库")
        }
        scope.resume(returning: MagpiePreviewFixtures.scope)
        await opening.value
        XCTAssertEqual(readCount.withLock { $0 }, 0, "取范围时取消的请求不得进入读取器")
        guard case .library = model.magpieMigration else { return XCTFail("取范围时取消应留在库") }
    }

    @MainActor
    func testEmptyFailureCancelAndRecheckDropLateResults() async throws {
        let empty = makeModel(MagpiePreviewFixtures.Reader { .init(records: [], entries: [], gaps: []) })
        await empty.previewMagpie(.open(MagpiePreviewFixtures.root))
        XCTAssertTrue(try preview(empty).rows.isEmpty)
        XCTAssertTrue(try preview(empty).gaps.isEmpty, "有效空库")

        let gapsOnly = makeModel(MagpiePreviewFixtures.Reader {
            .init(records: [], entries: [], gaps: [.init(.unreadable, detail: "记录不可读")])
        })
        await gapsOnly.previewMagpie(.open(MagpiePreviewFixtures.root))
        XCTAssertFalse(try preview(gapsOnly).gaps.isEmpty, "全部不可读不视为空库")

        let broken = makeModel(MagpiePreviewFixtures.Reader { throw MagpieImport.ReadProblem.missingManifest })
        await broken.previewMagpie(.open(MagpiePreviewFixtures.root))
        guard case .failed(.missingManifest) = broken.magpieMigration else { return XCTFail("应显示读取错误") }

        let gate = Gate()
        let model = makeModel(MagpiePreviewFixtures.Reader { try await gate.wait() })
        let opening = Task { await model.previewMagpie(.open(MagpiePreviewFixtures.root)) }
        while gate.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        await model.previewMagpie(.cancel)
        gate.release(.success(Self.facts))
        await opening.value
        guard case .library = model.magpieMigration else { return XCTFail("取消后的迟到结果不得重开预览") }

        let reopening = Task { await model.previewMagpie(.open(MagpiePreviewFixtures.root)) }
        while gate.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        gate.release(.success(Self.facts))
        await reopening.value
        await model.previewMagpie(.suggest(Self.beta, .codex, .indexed))

        let first = Task { await model.previewMagpie(.recheck) }
        while gate.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let replacement = MagpiePreviewFixtures.root.deletingLastPathComponent().appendingPathComponent("replacement")
        let second = Task { await model.previewMagpie(.open(replacement)) }
        while gate.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        gate.release(.failure(MagpieImport.ReadProblem.invalidManifest))
        await first.value
        guard case .reading = model.magpieMigration else { return XCTFail("被新库读取取代的重核结果不得发布") }
        gate.release(.success(Self.facts))
        await second.value
        let state = try preview(model)
        XCTAssertEqual(state.root, replacement)
        XCTAssertTrue(state.selection.isEmpty)
        XCTAssertEqual(state.suggestion(Self.beta, .codex), .ambiguous(.manualOnly), "重核清除调整")
    }


    @MainActor
    func testMainWindowPreviewJourney() async throws {
        let model = makeModel()
        let native = NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }

        _ = try await native.element("添加来源", in: native.host)
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await native.element("预览 Magpie 迁移", in: native.sheet)
        let panel = try XCTUnwrap(native.sheet)
        XCTAssertNil(native.find("选择 beta", in: panel), "默认浏览无勾选框")
        _ = try await native.element("beta 在 Codex 的建议：仅手动", in: native.sheet)
        _ = try await native.element("beta · Codex：已列名并启用", in: native.sheet)
        XCTAssertNil(native.find("Claude Code：未见相关记录", in: panel), "不渲染无关宿主空列")
        add(try native.attachment("overview", panel))

        await model.previewMagpie(.suggest(Self.beta, .codex, .indexed))
        _ = try await native.element("选择 beta", in: native.sheet)
        _ = try await native.element("Codex · 1 项", in: native.sheet)
        XCTAssertNil(native.find("beta 在 Codex 的建议：按需搜索", in: panel))
        _ = try await native.element("Codex：按需搜索", in: native.sheet)
        add(try native.attachment("single-adjust-selects", panel))

        await model.previewMagpie(.select([Self.beta, Self.delta]))
        await model.previewMagpie(.fold([.source(Self.notesKey.displayString)]))
        _ = try await native.element("其中 1 项被筛掉或折叠，不会跟着调整", in: native.sheet)
        _ = try await native.element("选择team/tools中当前可见的 2 项", in: native.sheet)
        XCTAssertNil(native.find("选择原件待核实中当前可见的 2 项", in: panel), "待核实组只能逐条选择")
        add(try native.attachment("batch-hidden-selection", panel))

        await model.previewMagpie(.select([]))
        let barGone = try await native.gone("退出选择", in: native.sheet)
        XCTAssertTrue(barGone, "无选中行时收起批调栏")
        await model.previewMagpie(.picking(false))
        await model.previewMagpie(.fold([]))
        await model.previewMagpie(.filter("不存在的名字", MigrationFilter()))
        let showAll = try await native.element("显示全部", in: native.sheet)
        add(try native.attachment("filter-empty", panel))
        XCTAssertEqual((showAll as AnyObject).accessibilityPerformPress?(), true)
        while try preview(model).isFiltering { try await Task.sleep(for: .milliseconds(25)) }

        await model.previewMagpie(.filter("", MigrationFilter(host: nil, status: .unverified)))
        let shared = try await native.element("sample，范围外，超出扫描范围 · 尚未读取原件", in: native.sheet)
        XCTAssertEqual((shared as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("关闭详情", in: native.sheet)
        _ = try await native.element("仅共读（不赋权，不参与调整）", in: native.sheet)
        XCTAssertNil(native.find("不在此宿主的目标中", in: panel), "Pi 有实体共读入口，技能详情不得写成已排除")
        add(try native.attachment("shared-detail", panel))

        try await native.closePreview()
        guard case .library = model.magpieMigration else { return XCTFail("关闭后应回到库") }
    }

    @MainActor
    func testComboEmptyRuleOnlyHostLocksAndEmptyLibraryRepick() async throws {
        let relic = ID(rawValue: "relic")
        let omega = ID(rawValue: "omega")
        let facts = MagpieImport.Facts(
            records: Self.facts.records + [
                Self.record(relic, [Self.rule(.direct)]),
                Self.record(omega, [Self.rule(.explicitManualOnly), Self.rule(.implicitDisabled, host: .pi)]),
            ],
            entries: Self.facts.entries + [Self.entry(omega, [.codex: Self.enabled(), .pi: Self.enabled()])],
            gaps: []
        )
        let model = makeModel(MagpiePreviewFixtures.Reader { facts })
        let native = NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }
        _ = try await native.element("添加来源", in: native.host)
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await native.element("预览 Magpie 迁移", in: native.sheet)
        let panel = try XCTUnwrap(native.sheet)
        await model.previewMagpie(.fold([]))

        _ = try await native.element("omega，已锁定仅手动，原件缺失，原件已不存在。找回原件后重新核实。", in: native.sheet)
        _ = try await native.element("gamma，已锁定仅手动，仅手动，明确要求手动调用，已锁定。", in: native.sheet)
        _ = try await native.element("beta，规则冲突，Codex 的旧规则互相矛盾，默认仅手动。", in: native.sheet)
        add(try native.attachment("locks-and-underline", panel))

        await model.previewMagpie(.filter("", MigrationFilter(host: .claude, status: .unverified)))
        _ = try await native.element("Claude Code + 原件待核实：当前组合没有匹配项。", in: native.sheet)
        XCTAssertNil(native.find("所有原件均已核实。", in: panel), "宿主组合为空不得得出全库已核实")
        _ = try await native.element("显示全部", in: native.sheet)
        add(try native.attachment("combo-empty", panel))
        await model.previewMagpie(.filter("", MigrationFilter(host: nil, status: .unverified)))
        _ = try await native.element("relic，原件缺失，原件已不存在。找回原件后重新核实。", in: native.sheet)

        await model.previewMagpie(.filter("", MigrationFilter(host: .codex)))
        let state = try preview(model)
        XCTAssertTrue(state.isVisible(relic), "仅有旧规则的宿主可筛选")
        let row = try XCTUnwrap(state.rows[relic])
        XCTAssertNil(row.base[.codex], "无实体入口不授予调整资格")
        let evidence = card(MagpiePreview.HostEvidence(row: row, host: .codex, preview: state))
        defer { evidence.window?.orderOut(nil) }
        _ = try await native.element("未知（仅有旧规则，没有已确认入口，不参与调整）", in: evidence)
        for cell in ["首轮曝光", "索引发现", "显式调用"] { _ = try await native.element(cell, in: evidence) }
        _ = try await native.element("未知（没有已确认入口，也没有会话证据）", in: evidence)
        XCTAssertNil(native.find("不在此宿主的目标中", in: evidence), "不得暗示已排除该宿主")
        add(try native.attachment("rule-only-host-unknown", evidence))
        let relicName = try await native.element("relic，原件缺失，原件已不存在。找回原件后重新核实。", in: native.sheet)
        XCTAssertEqual((relicName as AnyObject).accessibilityPerformPress?(), true)
        let closeRelic = try await native.element("关闭详情", in: native.sheet)
        _ = try await native.element("未知（仅有旧规则，没有已确认入口，不参与调整）", in: native.sheet)
        XCTAssertNil(native.find("不在此宿主的目标中", in: panel), "技能详情不得暗示已排除该宿主")
        add(try native.attachment("rule-only-detail", panel))
        XCTAssertEqual((closeRelic as AnyObject).accessibilityPerformPress?(), true)

        await model.previewMagpie(.filter("", MigrationFilter(host: .pi)))
        let piState = try preview(model)
        let shared = try XCTUnwrap(piState.rows[Self.sample])
        XCTAssertEqual(shared.marks[.pi], .readerOnly)
        XCTAssertNil(shared.base[.pi], "共读者不赋权")
        let pending = try XCTUnwrap(piState.groups.first { $0.id == .pending })
        let readerCards = [
            ("reader-host-row", card(MagpiePreview.HostEvidence(row: shared, host: .pi, preview: piState))),
            ("reader-host-group", card(MagpiePreview.GroupHostEvidence(host: .pi, members: piState.shownRows(in: pending), preview: piState))),
        ]
        defer { for (_, view) in readerCards { view.window?.orderOut(nil) } }
        for (name, view) in readerCards {
            _ = try await native.element("仅共读（不赋权，不参与调整）", in: view)
            XCTAssertNil(native.find("未知（仅有旧规则，没有已确认入口，不参与调整）", in: view), "\(name) 有实体共读入口")
            XCTAssertNil(native.find("没有该宿主的已确认入口。", in: view), "\(name) 有实体共读入口")
            add(try native.attachment(name, view))
        }
        try await native.closePreview()

        let empty = makeModel(MagpiePreviewFixtures.Reader { .init(records: [], entries: [], gaps: []) })
        let emptyWindow = NativePreviewWindow(model: empty)
        defer { emptyWindow.window.orderOut(nil) }
        _ = try await emptyWindow.element("添加来源", in: emptyWindow.host)
        await empty.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await emptyWindow.element("库里没有 Skill", in: emptyWindow.sheet)
        _ = try await emptyWindow.element("另选目录", in: emptyWindow.sheet)
        add(try emptyWindow.attachment("empty-library-repick", XCTUnwrap(emptyWindow.sheet)))
        let other = MagpiePreviewFixtures.root.deletingLastPathComponent().appendingPathComponent("other")
        await empty.previewMagpie(.open(other))
        XCTAssertEqual(try preview(empty).root, other, "另选目录按新库重开")
    }

    @MainActor
    func testRuleOnlyFactsStayUnknownAndKeepReaderAcrossDetailAndCards() async throws {
        let trace = ID(rawValue: "trace")
        let listedOnly = MagpieImport.HostFact(
            reach: .ruleOnly, legacyHostNames: ["legacy"], listed: .known(true), enabled: .unknown(Self.reason("无实体入口")),
            authority: .known(.magpie), control: .agentList, evidence: [Self.reason("旧名单列出")]
        )
        let readerURL = URL(fileURLWithPath: "/reefward-97/personal/shared/trace")
        let reader = MagpieImport.Entry(
            location: .init(scope: .personal, projectRoots: [], asFoundURL: readerURL, kind: .link, position: nil),
            target: .known(readerURL), linkDestination: nil, sharedConstraint: .independent,
            hostsByRecord: [trace: [.pi: .init(
                reach: .profile, legacyHostNames: [], listed: .known(false), enabled: .unknown(Self.reason("共读不赋权")),
                authority: .unknown(Self.reason("共读不赋权")), control: .readerOnly, evidence: [Self.reason("共读目录")]
            )]]
        )
        let facts = MagpieImport.Facts(
            records: [Self.record(trace, [])],
            entries: [Self.entry(trace, [.claude: Self.enabled(), .codex: listedOnly, .pi: listedOnly]), reader],
            gaps: []
        )
        let model = makeModel(MagpiePreviewFixtures.Reader { facts })
        let native = NativePreviewWindow(model: model)
        defer { native.window.orderOut(nil) }
        _ = try await native.element("添加来源", in: native.host)
        await model.previewMagpie(.open(MagpiePreviewFixtures.root))
        _ = try await native.element("预览 Magpie 迁移", in: native.sheet)
        let panel = try XCTUnwrap(native.sheet)
        let state = try preview(model)
        let row = try XCTUnwrap(state.rows[trace])
        XCTAssertNil(row.base[.codex], "旧名单线索不授予调整资格")
        XCTAssertNil(row.base[.pi], "共读者不赋权")
        let pending = try XCTUnwrap(state.groups.first { $0.id == .pending })
        let cards: [(String, AgentHost, String, NSView)] = [
            ("rule-only-fact-row", .codex, "未知（仅有旧规则，没有已确认入口，不参与调整）",
             card(MagpiePreview.HostEvidence(row: row, host: .codex, preview: state))),
            ("rule-only-fact-group", .codex, "未知（仅有旧规则，没有已确认入口，不参与调整）",
             card(MagpiePreview.GroupHostEvidence(host: .codex, members: state.shownRows(in: pending), preview: state))),
            ("reader-with-rule-row", .pi, "仅共读（不赋权，不参与调整）",
             card(MagpiePreview.HostEvidence(row: row, host: .pi, preview: state))),
            ("reader-with-rule-group", .pi, "仅共读（不赋权，不参与调整）",
             card(MagpiePreview.GroupHostEvidence(host: .pi, members: state.shownRows(in: pending), preview: state))),
        ]
        defer { for card in cards { card.3.window?.orderOut(nil) } }
        for (name, host, text, view) in cards {
            _ = try await native.element(text, in: view)
            XCTAssertNil(native.find("不在此宿主的目标中", in: view), "\(name) 不得暗示已排除 \(host.displayName)")
            add(try native.attachment(name, view))
        }

        let name = try await native.element("trace，原件缺失，原件已不存在。找回原件后重新核实。", in: native.sheet)
        XCTAssertEqual((name as AnyObject).accessibilityPerformPress?(), true)
        _ = try await native.element("关闭详情", in: native.sheet)
        _ = try await native.element("未知（仅有旧规则，没有已确认入口，不参与调整）", in: native.sheet)
        _ = try await native.element("仅共读（不赋权，不参与调整）", in: native.sheet)
        XCTAssertNil(native.find("不在此宿主的目标中", in: panel), "技能详情与宿主卡片同一说明")
        add(try native.attachment("rule-only-fact-detail", panel))
        try await native.closePreview()
    }
}
