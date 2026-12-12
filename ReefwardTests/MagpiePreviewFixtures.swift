import Foundation
@testable import Reefward

enum MagpiePreviewFixtures {
    struct Reader: MagpieReading {
        let response: @Sendable () async throws -> MagpieImport.Facts

        func read(root: URL, scope: MagpieImport.Scope) async throws -> MagpieImport.Facts {
            try await response()
        }
    }

    static let root = URL(fileURLWithPath: "/reefward-lib05-fixture/legacy", isDirectory: true)
    static let personalRoot = URL(fileURLWithPath: "/reefward-lib05-fixture/personal/.agents/skills", isDirectory: true)
    static let sharedEntry = personalRoot.appendingPathComponent("sample", isDirectory: true)
    static let recordID = MagpieImport.RecordID(rawValue: "sample-record")
    static let scope = MagpieImport.Scope(
        personalRoots: [personalRoot], projectRoots: [], registeredOriginals: [],
        sourceMappings: [:], managedRecords: []
    )

    static let outsideScope = MagpieImport.Reason(
        .outsideScope, detail: "原件超出已选范围"
    )
    static let noAssignment = MagpieImport.Reason(
        .insufficientEvidence, detail: "共享入口可读，未见该宿主的分发指派"
    )
    static let sharedPath = MagpieImport.Reason(
        .observed, detail: "Codex 与 Pi 共用入口", locations: [sharedEntry]
    )

    static let facts = MagpieImport.Facts(
        records: [
            .init(
                id: recordID,
                name: "sample",
                sourceHint: nil,
                historicalLocations: [],
                originalEvidence: .init(
                    recordID: recordID, legacyCopy: .known(true), candidates: [], gaps: [outsideScope]
                ),
                rules: [
                    .init(
                        origin: .library, effect: .direct, host: .codex, legacyHostName: "codex",
                        projectRoot: nil, evidence: .init(.observed, detail: "旧规则声明直接分发")
                    ),
                    .init(
                        origin: .entry, effect: .routed, host: .codex, legacyHostName: "codex",
                        projectRoot: nil, evidence: .init(.observed, detail: "入口仍有路由证据")
                    )
                ]
            )
        ],
        entries: [
            .init(
                recordIDs: [recordID],
                location: .init(scope: .personal, projectRoots: [], asFoundURL: sharedEntry, kind: .link, position: nil),
                target: .known(root.appendingPathComponent("library/skills/sample", isDirectory: true)),
                linkDestination: nil,
                sharedConstraint: .coupled(sharedPath),
                byHost: [
                    .codex: .init(
                        reach: .profile, legacyHostNames: ["codex"], listed: .known(true), enabled: .known(true),
                        authority: .known(.magpie), control: .agentList,
                        evidence: [.init(.observed, detail: "名单与所选库的链接吻合", locations: [sharedEntry])]
                    ),
                    .pi: .init(
                        reach: .profile, legacyHostNames: [], listed: .known(false), enabled: .unknown(noAssignment),
                        authority: .unknown(noAssignment), control: .readerOnly, evidence: [noAssignment]
                    )
                ]
            )
        ],
        gaps: []
    )

    static let reader = Reader { facts }
}
