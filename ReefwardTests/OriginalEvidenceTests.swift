import XCTest
@testable import Reefward

final class OriginalEvidenceTests: XCTestCase {
    private let checkout = URL(fileURLWithPath: "/reefward-lib05-fixture/projects/first", isDirectory: true)
    private let siblingCheckout = URL(fileURLWithPath: "/reefward-lib05-fixture/projects/second", isDirectory: true)
    private let sourceKey = SkillSourceKey.remoteURL("github.com/fixture/skills")
    private let relativePath = "skills/sample"

    func testSameLegacyRecordSeparatesExternalOriginalLegacyCopyMissingAndCheckoutConflict() {
        let first = gitAnchor(at: checkout)
        let second = gitAnchor(at: siblingCheckout)
        let link = candidate(first, reference: .known(.libraryLink(target: skill(at: checkout))))
        let mapping = MagpieImport.OriginalCandidate.Reference.sourceMapping(target: .init(
            sourceKey: sourceKey, repositoryRelativePath: relativePath
        ))

        XCTAssertEqual(SkillDirectory.original(for: evidence(candidates: [link, link])), .verified(first))
        XCTAssertEqual(SkillDirectory.original(for: evidence(legacyCopy: .known(true))), .legacyOnly)
        XCTAssertEqual(SkillDirectory.original(for: evidence()), .missing)
        XCTAssertEqual(
            SkillDirectory.original(for: evidence(legacyCopy: .known(true), candidates: [candidate(first, reference: .known(mapping))])),
            .verified(first)
        )
        assertConflict(
            evidence: evidence(legacyCopy: .known(true), candidates: [
                candidate(first, reference: .known(mapping)), candidate(second, reference: .known(mapping))
            ]),
            locations: [skill(at: checkout), skill(at: siblingCheckout)]
        )
    }

    func testCurrentReferenceMustMatchPhysicalLinkTargetOrMappedIdentity() {
        let first = gitAnchor(at: checkout)
        assertConflict(evidence: evidence(candidates: [
            candidate(first, reference: .known(.libraryLink(target: skill(at: siblingCheckout))))
        ]), locations: [skill(at: checkout), skill(at: siblingCheckout)])

        let wrongMappings = [
            SkillIdentity(sourceKey: .remoteURL("github.com/fixture/other"), repositoryRelativePath: relativePath),
            SkillIdentity(sourceKey: sourceKey, repositoryRelativePath: "skills/other")
        ]
        for target in wrongMappings {
            assertConflict(evidence: evidence(candidates: [
                candidate(first, reference: .known(.sourceMapping(target: target)))
            ]), locations: [skill(at: checkout)])
        }
    }

    func testRepositoryRootSkillLinkRetainsItsCheckout() {
        let checkout = NSURL(fileURLWithPath: self.checkout.path, isDirectory: true) as URL
        let root = SourceAnchor.git(sourceKey: sourceKey, checkout: checkout, relativePath: "")
        let link = candidate(root, reference: .known(.libraryLink(target: checkout)))
        XCTAssertEqual(SkillDirectory.original(for: evidence(candidates: [link])), .verified(root))
        assertConflict(evidence: evidence(candidates: [
            candidate(root, reference: .known(.libraryLink(target: siblingCheckout)))
        ]), locations: [checkout, siblingCheckout])
    }

    func testHistoryAndPartialReadsRemainUnknownWithTheirReasons() {
        let history = MagpieImport.Reason(.insufficientEvidence, detail: "只有导入历史和失配标记")
        let unreadable = MagpieImport.Reason(.unreadable, detail: "无法读取原件正文", locations: [skill(at: checkout)])
        let incomplete = MagpieImport.Reason(.incomplete, detail: "原件所在范围只完成部分扫描")
        let pending = MagpieImport.Reason(.missing, detail: "旧记录提示缺失，尚未核对目标")
        let first = gitAnchor(at: checkout)
        let reference = MagpieImport.OriginalCandidate.Reference.libraryLink(target: skill(at: checkout))

        XCTAssertEqual(SkillDirectory.original(for: evidence(candidates: [
            candidate(first, reference: .unknown(history))
        ])), .unknown(history))
        XCTAssertEqual(SkillDirectory.original(for: evidence(legacyCopy: .unknown(unreadable))), .unknown(unreadable))
        XCTAssertEqual(SkillDirectory.original(for: evidence(candidates: [
            candidate(first, reference: .known(reference), bodyMatches: .unknown(unreadable))
        ])), .unknown(unreadable))
        XCTAssertEqual(SkillDirectory.original(for: evidence(legacyCopy: .known(true), candidates: [
            candidate(first, reference: .known(reference))
        ], gaps: [incomplete])), .unknown(incomplete))
        XCTAssertEqual(SkillDirectory.original(for: evidence(gaps: [pending])), .unknown(pending))
    }

    func testScopeReplayRequiresReferenceSourceRelativePathAndBodyToAgree() {
        let skillURL = skill(at: checkout)
        let folder = SourceAnchor.folder(root: checkout, skill: skillURL)
        let reference = MagpieImport.Finding.known(MagpieImport.OriginalCandidate.Reference.libraryLink(target: skillURL))
        let outsideScope = MagpieImport.Reason(.outsideScope, detail: "原件超出已选范围", locations: [skillURL])
        XCTAssertEqual(
            SkillDirectory.original(for: evidence(legacyCopy: .known(true), gaps: [outsideScope])),
            .unknown(outsideScope)
        )
        XCTAssertEqual(
            SkillDirectory.original(for: evidence(candidates: [candidate(folder, reference: reference)])),
            .verified(folder)
        )

        let mismatches = [
            candidate(folder, reference: reference, sourceMatches: .known(false)),
            candidate(folder, reference: reference, relativePathMatches: .known(false)),
            candidate(folder, reference: reference, bodyMatches: .known(false))
        ]
        for mismatch in mismatches {
            assertConflict(evidence: evidence(candidates: [mismatch]), locations: [skillURL])
        }
    }

    func testSameNameAndMatchingBodyDoNotJoinRecordsWithDifferentOriginalsOrHosts() {
        let first = gitAnchor(at: checkout)
        let second = SourceAnchor.git(sourceKey: .remoteURL("github.com/fixture/other"), checkout: siblingCheckout, relativePath: relativePath)
        let firstLink = candidate(first, reference: .known(.libraryLink(target: skill(at: checkout))))
        let secondLink = candidate(second, reference: .known(.libraryLink(target: skill(at: siblingCheckout))))
        let unreadable = MagpieImport.Reason(.unreadable, detail: "原件不可读")
        let originals = [
            evidence(candidates: [firstLink]),
            evidence(id: "same-name-no-host", candidates: [secondLink]),
            evidence(id: "unreadable-no-host", gaps: [unreadable])
        ]
        let facts = MagpieImport.Facts(records: originals.map {
            .init(id: $0.recordID, name: "sample", sourceHint: nil, historicalLocations: [], originalEvidence: $0, rules: [])
        }, entries: MagpiePreviewFixtures.facts.entries, gaps: [])

        XCTAssertEqual(facts.records.map { SkillDirectory.original(for: $0.originalEvidence) }, [
            .verified(first), .verified(second), .unknown(unreadable)
        ])
    }

    private func gitAnchor(at checkout: URL) -> SourceAnchor {
        .git(sourceKey: sourceKey, checkout: checkout, relativePath: relativePath)
    }

    private func skill(at checkout: URL) -> URL {
        checkout.appendingPathComponent(relativePath, isDirectory: true)
    }

    private func evidence(
        id: String = MagpiePreviewFixtures.recordID.rawValue,
        legacyCopy: MagpieImport.Finding<Bool> = .known(false),
        candidates: [MagpieImport.OriginalCandidate] = [],
        gaps: [MagpieImport.Reason] = []
    ) -> MagpieImport.OriginalEvidence {
        .init(recordID: .init(rawValue: id), legacyCopy: legacyCopy, candidates: candidates, gaps: gaps)
    }

    private func candidate(
        _ anchor: SourceAnchor,
        reference: MagpieImport.Finding<MagpieImport.OriginalCandidate.Reference>,
        sourceMatches: MagpieImport.Finding<Bool> = .known(true),
        relativePathMatches: MagpieImport.Finding<Bool> = .known(true),
        bodyMatches: MagpieImport.Finding<Bool> = .known(true)
    ) -> MagpieImport.OriginalCandidate {
        .init(anchor: anchor, reference: reference, sourceMatches: sourceMatches,
              relativePathMatches: relativePathMatches, bodyMatches: bodyMatches)
    }

    private func assertConflict(
        evidence: MagpieImport.OriginalEvidence,
        locations: Set<URL>,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let original = SkillDirectory.original(for: evidence)
        guard case .conflict(let reasons) = original else {
            return XCTFail("预期原件冲突，收到 \(original)", file: file, line: line)
        }
        XCTAssertFalse(reasons.isEmpty, file: file, line: line)
        XCTAssertEqual(Set(reasons.flatMap(\.locations)), locations, file: file, line: line)
    }
}
