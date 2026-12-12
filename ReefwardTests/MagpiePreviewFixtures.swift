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
        personalRoots: [personalRoot], projectRoots: [], discoveredCheckouts: [],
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
                location: .init(scope: .personal, projectRoots: [], asFoundURL: sharedEntry, kind: .link, position: nil),
                target: .known(root.appendingPathComponent("library/skills/sample", isDirectory: true)),
                linkDestination: nil,
                sharedConstraint: .coupled(sharedPath),
                hostsByRecord: [recordID: [
                    .codex: .init(
                        reach: .profile, legacyHostNames: ["codex"], listed: .known(true), enabled: .known(true),
                        authority: .known(.magpie), control: .agentList,
                        evidence: [.init(.observed, detail: "名单与所选库的链接吻合", locations: [sharedEntry])]
                    ),
                    .pi: .init(
                        reach: .profile, legacyHostNames: [], listed: .known(false), enabled: .unknown(noAssignment),
                        authority: .unknown(noAssignment), control: .readerOnly, evidence: [noAssignment]
                    )
                ]]
            )
        ],
        gaps: []
    )

    static let reader = Reader { facts }

    struct Disk: Sendable {
        struct EntryState: Equatable {
            let type: FileAttributeType?
            let bytes: Data
            let modified: Date?
            let inode: NSNumber?
        }

        let root: URL = {
            let path = FileManager.default.temporaryDirectory.path
            let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
            return URL(fileURLWithPath: physical, isDirectory: true).appendingPathComponent(UUID().uuidString)
        }()
        var fm: FileManager { .default }
        var home: URL { root.appendingPathComponent("home") }
        var old: URL { root.appendingPathComponent("old") }

        init() throws { try fm.createDirectory(at: root, withIntermediateDirectories: false) }
        func remove() { try? fm.removeItem(at: root) }
        func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }
        func write(_ relative: String, _ text: String) throws { try write(relative, Data(text.utf8)) }
        func write(_ relative: String, _ data: Data) throws {
            let url = root.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func skill(_ relative: String, flags: String = "") throws {
            try write(relative + "/SKILL.md", "---\nname: reed\ndescription: Synthetic\n\(flags)---\n\nExample body\n")
        }
        func link(_ relative: String, _ target: String) throws {
            try fm.createDirectory(at: root.appendingPathComponent(relative).deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: path(relative), withDestinationPath: path(target))
        }
        func manifest(_ document: [String: Any]) throws {
            try write("old/library.json", JSONSerialization.data(withJSONObject: document))
        }
        func read(projects: [String] = [], mappings: [String: SourceMappingRecord] = [:],
                  managed: [ManagedSkillRecord] = [], discoveredCheckouts: Set<String>? = [],
                  observe: @escaping @Sendable (URL) -> Void = { _ in }) async throws -> MagpieImport.Facts {
            try await MagpieImportReader(observe: observe).read(root: old, scope: .init(
                personalRoots: HostProfiles.personalSkillRoots(homeDirectory: home)
                    .map { URL(fileURLWithPath: $0, isDirectory: true) },
                projectRoots: projects.map { root.appendingPathComponent($0) },
                discoveredCheckouts: discoveredCheckouts,
                sourceMappings: mappings, managedRecords: managed
            ))
        }
        func inventory() throws -> [String: EntryState] {
            let paths = try fm.subpathsOfDirectory(atPath: root.path)
            var result = [String: EntryState]()
            for relative in paths {
                let url = root.appendingPathComponent(relative)
                let attrs = try fm.attributesOfItem(atPath: url.path)
                let type = attrs[.type] as? FileAttributeType
                let bytes: Data
                switch type {
                case .typeRegular: bytes = try Data(contentsOf: url)
                case .typeSymbolicLink: bytes = Data(try fm.destinationOfSymbolicLink(atPath: url.path).utf8)
                default: bytes = Data()
                }
                result[relative] = EntryState(type: type, bytes: bytes, modified: attrs[.modificationDate] as? Date,
                                              inode: attrs[.systemFileNumber] as? NSNumber)
            }
            return result
        }
    }
}
