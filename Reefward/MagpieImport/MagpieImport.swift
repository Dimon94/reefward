import Foundation

protocol MagpieReading: Sendable {
    func read(root: URL, scope: MagpieImport.Scope) async throws -> MagpieImport.Facts
}

final class MagpieLibraryAccess: Sendable {
    let root: URL
    private let accessing: Bool

    init(_ root: URL) {
        self.root = root
        accessing = root.startAccessingSecurityScopedResource()
    }

    deinit {
        if accessing { root.stopAccessingSecurityScopedResource() }
    }
}

enum MagpieImport {
    struct Scope: Sendable {
        let homeDirectory: URL
        let personalRoots: [URL]
        let projectRoots: [URL]
        let discoveredCheckouts: Set<String>?
        let sourceMappings: [String: SourceMappingRecord]
        let managedRecords: [ManagedSkillRecord]
    }

    struct RecordID: RawRepresentable, Hashable, Sendable {
        let rawValue: String
    }

    struct Facts: Sendable {
        let records: [Record]
        let entries: [Entry]
        let gaps: [Reason]
    }

    struct Record: Sendable {
        let id: RecordID
        let name: String
        let sourceHint: SourceHint?
        let historicalLocations: [URL]
        let originalEvidence: OriginalEvidence
        let managedFolderOriginal: SourceAnchor?
        let rules: [RuleEvidence]
        let unsupportedReaders: [URL: UnsupportedReaders]

        init(id: RecordID, name: String, sourceHint: SourceHint?, historicalLocations: [URL],
             originalEvidence: OriginalEvidence, managedFolderOriginal: SourceAnchor? = nil, rules: [RuleEvidence],
             unsupportedReaders: [URL: UnsupportedReaders] = [:]) {
            self.id = id
            self.name = name
            self.sourceHint = sourceHint
            self.historicalLocations = historicalLocations
            self.originalEvidence = originalEvidence
            self.managedFolderOriginal = managedFolderOriginal
            self.rules = rules
            self.unsupportedReaders = unsupportedReaders
        }
    }

    struct UnsupportedReaders: Equatable, Sendable {
        var reading: [String] = []
        var unconfirmed: [String] = []
        var unaffected: [String] = []

        var needsApproval: Bool { !reading.isEmpty || !unconfirmed.isEmpty }
    }

    struct SourceHint: Sendable {
        enum Kind: Sendable {
            case folder, github, git
        }

        let kind: Kind
        let location: String
        let relativePath: String?
        let revision: String?
    }

    struct Entry: Sendable {
        let location: Location
        let target: Finding<URL>
        let linkDestination: String?
        let sharedConstraint: Constraint
        let hostsByRecord: [RecordID: [AgentHost: HostFact]]

        var recordIDs: Set<RecordID> { Set(hostsByRecord.keys) }
    }

    struct Location: Sendable {
        enum Kind: Hashable, Sendable {
            case link, copy, directory, routerMember, namedEntry, command
        }

        enum Position: Hashable, Sendable {
            case line(Int), section(String)
        }

        let scope: HostSkillScope
        let projectRoots: [URL]
        let asFoundURL: URL
        let kind: Kind
        let position: Position?
    }

    struct HostFact: Sendable {
        let reach: Reach
        let legacyHostNames: Set<String>
        let listed: Finding<Bool>
        let enabled: Finding<Bool>
        let authority: Finding<Distributor>
        let physicalAuthority: Distributor?
        let control: Control
        let evidence: [Reason]

        init(reach: Reach, legacyHostNames: Set<String>, listed: Finding<Bool>, enabled: Finding<Bool>,
             authority: Finding<Distributor>, physicalAuthority: Distributor? = nil, control: Control,
             evidence: [Reason]) {
            self.reach = reach
            self.legacyHostNames = legacyHostNames
            self.listed = listed
            self.enabled = enabled
            self.authority = authority
            self.physicalAuthority = physicalAuthority
            self.control = control
            self.evidence = evidence
        }

        var hasEnabledDistribution: Bool {
            guard reach == .profile, control != .readerOnly, listed == .known(true),
                  enabled == .known(true), case .known = authority else { return false }
            return true
        }
    }

    struct RuleEvidence: Sendable {
        enum Origin: Sendable {
            case original, library, project, history, entry
        }

        enum Effect: Equatable, Sendable {
            case explicitManualOnly, implicitDisabled, direct, routed, distributionSetting, unresolved
        }

        let origin: Origin
        let effect: Effect
        let host: AgentHost?
        let legacyHostName: String?
        let projectRoot: URL?
        let evidence: Reason
    }

    struct Reason: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case observed, missing, outsideScope, unreadable, incomplete, conflict
            case unsupported, insufficientEvidence
        }

        let kind: Kind
        let detail: String
        let locations: [URL]

        init(_ kind: Kind, detail: String, locations: [URL] = []) {
            self.kind = kind
            self.detail = detail
            self.locations = locations
        }
    }

    enum Finding<Value: Sendable>: Sendable {
        case known(Value), unknown(Reason)
    }

    enum Reach: Equatable, Sendable {
        case profile, versionCandidate(String), ruleOnly

        var isVersionCandidate: Bool {
            if case .versionCandidate = self { return true }
            return false
        }
    }

    enum Distributor: Equatable, Sendable {
        case magpie, reefward
    }

    enum Control: Equatable, Sendable {
        case agentList, projectList, readerOnly, unknown
    }

    enum Constraint: Equatable, Sendable {
        case independent, coupled(Reason), unknown(Reason)
    }

    enum ReadProblem: LocalizedError, Equatable, Sendable {
        case missingManifest, unreadableManifest, invalidManifest

        var errorDescription: String? {
            switch self {
            case .missingManifest: "所选目录没有 Magpie 清单。请另选目录。"
            case .unreadableManifest: "无法读取 Magpie 清单。检查权限后另选目录。"
            case .invalidManifest: "Magpie 清单格式无法识别。请另选目录。"
            }
        }
    }

    struct OriginalEvidence: Sendable {
        let recordID: RecordID
        let legacyCopy: Finding<Bool>
        let legacyDirectory: URL?
        let candidates: [OriginalCandidate]
        let gaps: [Reason]
        let absence: Reason?
        let legacyBodyDependency: Reason?

        init(recordID: RecordID, legacyCopy: Finding<Bool>, candidates: [OriginalCandidate],
             gaps: [Reason], absence: Reason? = nil, legacyBodyDependency: Reason? = nil,
             legacyDirectory: URL? = nil) {
            self.recordID = recordID
            self.legacyCopy = legacyCopy
            self.legacyDirectory = legacyDirectory
            self.candidates = candidates
            self.gaps = gaps
            self.absence = absence
            self.legacyBodyDependency = legacyBodyDependency
        }
    }

    struct OriginalCandidate: Sendable {
        enum Reference: Sendable {
            case libraryLink(target: URL)
            case sourceMapping(target: SkillIdentity)
        }

        let anchor: SourceAnchor
        let reference: Finding<Reference>
        let sourceMatches: Finding<Bool>
        let relativePathMatches: Finding<Bool>
        let bodyMatches: Finding<Bool>
    }
}

extension MagpieImport.Finding: Equatable where Value: Equatable {}
