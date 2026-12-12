import XCTest
@testable import Reefward

final class MagpieImportContractTests: XCTestCase {
    @MainActor
    func testSharedEntryRetainsHostFactsAndUnknownOriginal() async throws {
        let reader: any MagpieReading = MagpiePreviewFixtures.reader
        let facts = try await reader.read(root: MagpiePreviewFixtures.root, scope: MagpiePreviewFixtures.scope)
        let record = try XCTUnwrap(facts.records.first)
        let entry = try XCTUnwrap(facts.entries.first)
        XCTAssertEqual(facts.records.count, 1)
        XCTAssertEqual(facts.entries.count, 1)
        XCTAssertEqual(entry.recordIDs, [record.id])
        XCTAssertEqual(record.originalEvidence.recordID, record.id)
        XCTAssertEqual(entry.location.asFoundURL, MagpiePreviewFixtures.sharedEntry)
        let hosts = try XCTUnwrap(entry.hostsByRecord[record.id])
        XCTAssertEqual(Set(hosts.keys), [.codex, .pi])

        let codex = try XCTUnwrap(hosts[.codex])
        XCTAssertEqual(codex.reach, .profile)
        XCTAssertEqual(codex.listed, .known(true))
        XCTAssertEqual(codex.enabled, .known(true))
        XCTAssertEqual(codex.authority, .known(.magpie))
        XCTAssertEqual(codex.control, .agentList)

        let pi = try XCTUnwrap(hosts[.pi])
        XCTAssertEqual(pi.reach, .profile)
        XCTAssertEqual(pi.listed, .known(false))
        XCTAssertEqual(pi.enabled, .unknown(MagpiePreviewFixtures.noAssignment))
        XCTAssertEqual(pi.authority, .unknown(MagpiePreviewFixtures.noAssignment))
        XCTAssertEqual(pi.control, .readerOnly)
        XCTAssertEqual(entry.sharedConstraint, .coupled(MagpiePreviewFixtures.sharedPath))
        XCTAssertEqual(record.rules.map(\.effect), [.direct, .routed])

        guard case .unknown = SkillDirectory.original(for: record.originalEvidence) else {
            return XCTFail("范围外的原件证据应保持 Unknown")
        }
    }
}
