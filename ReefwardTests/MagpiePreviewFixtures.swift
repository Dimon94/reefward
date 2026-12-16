import SwiftUI
import XCTest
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
        homeDirectory: URL(fileURLWithPath: "/reefward-lib05-fixture/personal", isDirectory: true),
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
                homeDirectory: home,
                personalRoots: HostProfiles.personalSkillRoots(homeDirectory: home)
                    .map { URL(fileURLWithPath: $0, isDirectory: true) },
                projectRoots: projects.map { root.appendingPathComponent($0) },
                discoveredCheckouts: discoveredCheckouts,
                sourceMappings: mappings, managedRecords: managed
            ))
        }
        func inventory() throws -> [String: EntryState] {
            try Self.inventory(at: root)
        }

        static func inventory(at root: URL) throws -> [String: EntryState] {
            let fm = FileManager.default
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

extension MagpiePreviewTests {
    static let alpha = ID(rawValue: "alpha")
    static let beta = ID(rawValue: "beta")
    static let gamma = ID(rawValue: "gamma")
    static let delta = ID(rawValue: "delta")
    static let legacy = ID(rawValue: "legacy")
    static let sample = MagpiePreviewFixtures.recordID

    static let toolsKey = SkillSourceKey.remoteURL("example.com/team/tools")
    static let notesKey = SkillSourceKey.remoteURL("example.com/team/notes")

    static func anchor(_ key: SkillSourceKey, _ name: String) -> Original {
        .verified(.git(sourceKey: key, checkout: URL(fileURLWithPath: "/reefward-97/checkouts/\(name)"), relativePath: name))
    }

    static let verdicts: [ID: Original] = [
        alpha: anchor(toolsKey, "alpha"),
        beta: anchor(toolsKey, "beta"),
        gamma: anchor(notesKey, "gamma"),
        delta: anchor(notesKey, "delta"),
        legacy: .legacyOnly,
        sample: .unknown(MagpiePreviewFixtures.outsideScope),
    ]

    static func reason(_ text: String) -> MagpieImport.Reason { .init(.observed, detail: text) }

    static func rule(
        _ effect: MagpieImport.RuleEvidence.Effect, _ origin: MagpieImport.RuleEvidence.Origin = .library,
        host: AgentHost? = .codex
    ) -> MagpieImport.RuleEvidence {
        .init(origin: origin, effect: effect, host: host, legacyHostName: host?.rawValue, projectRoot: nil, evidence: reason("合成规则"))
    }

    static func record(_ id: ID, _ rules: [MagpieImport.RuleEvidence]) -> MagpieImport.Record {
        .init(
            id: id, name: id.rawValue, sourceHint: nil, historicalLocations: [],
            originalEvidence: .init(recordID: id, legacyCopy: .known(true), candidates: [], gaps: []), rules: rules
        )
    }

    static func enabled(_ control: MagpieImport.Control = .agentList) -> MagpieImport.HostFact {
        .init(reach: .profile, legacyHostNames: [], listed: .known(true), enabled: .known(true),
              authority: .known(.magpie), control: control, evidence: [reason("名单启用")])
    }

    static let candidate = MagpieImport.HostFact(
        reach: .versionCandidate("v2"), legacyHostNames: [], listed: .known(true), enabled: .known(true),
        authority: .known(.magpie), control: .agentList, evidence: [reason("历史版本")]
    )

    static func entry(_ id: ID, _ hosts: [AgentHost: MagpieImport.HostFact]) -> MagpieImport.Entry {
        let url = URL(fileURLWithPath: "/reefward-97/personal/skills/\(id.rawValue)")
        return .init(
            location: .init(scope: .personal, projectRoots: [], asFoundURL: url, kind: .link, position: nil),
            target: .known(url), linkDestination: nil, sharedConstraint: .independent, hostsByRecord: [id: hosts]
        )
    }

    static let facts: MagpieImport.Facts = {
        let base = MagpiePreviewFixtures.facts
        return MagpieImport.Facts(
            records: base.records + [
                record(alpha, []),
                record(beta, [rule(.implicitDisabled)]),
                record(gamma, [rule(.explicitManualOnly, .original, host: nil)]),
                record(delta, [rule(.direct), rule(.routed)]),
                record(legacy, []),
            ],
            entries: base.entries + [
                entry(alpha, [.codex: enabled(), .claude: candidate]),
                entry(beta, [.codex: enabled()]),
                entry(gamma, [.codex: enabled(), .claude: enabled()]),
                entry(delta, [.codex: enabled()]),
                entry(legacy, [.codex: enabled()]),
            ],
            gaps: []
        )
    }()

    @MainActor
    func card(_ content: some View) -> NSView {
        let view = NSHostingView(rootView: ScrollView { content.padding() }
            .frame(width: 380, height: 560)
            .background(Color(nsColor: .windowBackgroundColor)))
        view.frame = NSRect(x: 0, y: 0, width: 380, height: 560)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        return view
    }

    @MainActor
    final class NativePreviewWindow {
        let host: NSView
        let window: NSWindow
        var sheet: NSView? { window.attachedSheet?.contentView }

        init(model: AppModel) {
            let host = NSHostingView(rootView: ContentView(model: model).frame(width: 1100, height: 720))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
            host.sizingOptions = []
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            self.host = host
            self.window = window
        }

        func closePreview() async throws {
            let button = try await element("关闭", in: sheet)
            XCTAssertEqual((button as AnyObject).accessibilityPerformPress?(), true)
            let deadline = ContinuousClock.now + .seconds(8)
            while sheet != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertNil(sheet)
        }

        func find(_ label: String, in root: NSObject) -> NSObject? {
            let values = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { key in
                root.responds(to: NSSelectorFromString(key)) ? root.value(forKey: key) as? String : nil
            }
            if values.contains(label) { return root }
            let count = root.accessibilityArrayAttributeCount(.children)
            for case let child as NSObject in root.accessibilityArrayAttributeValues(.children, index: 0, maxCount: count) {
                if let match = find(label, in: child) { return match }
            }
            return nil
        }

        func element(_ label: String, in root: @autoclosure () -> NSObject?) async throws -> NSObject {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if let root = root(), let match = find(label, in: root) { return match }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw NSError(domain: "MagpiePreview", code: 1, userInfo: [NSLocalizedDescriptionKey: "未出现「\(label)」"])
        }

        func gone(_ label: String, in root: @autoclosure () -> NSObject?) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                if let root = root(), find(label, in: root) == nil { return true }
                try await Task.sleep(for: .milliseconds(25))
            }
            return false
        }

        func attachment(_ name: String, _ view: NSView) throws -> XCTAttachment {
            view.display()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                           uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            return attachment
        }
    }
}
