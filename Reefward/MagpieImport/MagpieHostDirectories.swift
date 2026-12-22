import Foundation

extension MagpieImportReader {
    struct HostSkillDirectories {
        enum Verdict {
            case reads
            case doesNotRead
            case unconfirmed
        }

        let displayName: String
        let reads: Set<String>
        let unconfirmed: Set<String>
        let isComplete: Bool

        static let evidence: [String: Self] = [
            "copilot": Self(displayName: "Copilot CLI",
                            reads: [".copilot/skills", ".agents/skills"],
                            unconfirmed: [".claude/skills"], isComplete: true),
            "craft-agents": Self(displayName: "Craft Agents",
                                 reads: [".agents/skills", ".claude/skills"],
                                 unconfirmed: [], isComplete: true),
            "hermes": Self(displayName: "Hermes Agent",
                           reads: [".hermes/skills"],
                           unconfirmed: [".agents/skills"], isComplete: true),
            "droid": Self(displayName: "Droid",
                          reads: [".factory/skills", ".agents/skills", ".agent/skills"],
                          unconfirmed: [], isComplete: true),
            "opencode": Self(displayName: "OpenCode",
                             reads: [".config/opencode/skills", ".claude/skills", ".agents/skills"],
                             unconfirmed: [], isComplete: true),
            "grok": Self(displayName: "Grok Build",
                         reads: [".grok/skills", ".agents/skills", ".claude/skills", ".codex/skills"],
                         unconfirmed: [], isComplete: false),
            "alma": Self(displayName: "Alma",
                         reads: [".config/alma/skills", ".agents/skills", ".claude/skills", ".codex/skills"],
                         unconfirmed: [], isComplete: false),
            "cursor": Self(displayName: "Cursor",
                           reads: [], unconfirmed: [], isComplete: false)
        ]

        static func displayName(_ id: String) -> String {
            evidence[id]?.displayName ?? id
        }

        static func verdict(_ id: String, directory: String?) -> Verdict {
            guard let row = evidence[id], let directory else { return .unconfirmed }
            if row.reads.contains(directory) { return .reads }
            if row.unconfirmed.contains(directory) || !row.isComplete { return .unconfirmed }
            return .doesNotRead
        }
    }
}
