import Foundation

struct EntryInventory: Sendable {
    let outcome: ScanOutcome
    let entries: [EntryImpact]
    let issues: [ScanIssue]
}

struct LibraryFilter: Sendable {
    enum Source: Sendable {
        case source(SkillSourceKey)
        case unattributed
    }

    enum Status: Sendable {
        case sourceOnly
        case installed
        case unclaimed
        case exposure(ExposureLevel)
        case residueOrConflict
        case insufficientEvidence
    }

    let query: String
    let source: Source?
    let host: AgentHost?
    let status: Status?

    init(query: String = "", source: Source? = nil, host: AgentHost? = nil, status: Status? = nil) {
        self.query = query
        self.source = source
        self.host = host
        self.status = status
    }
}

struct SurfaceScope: Equatable, Sendable {
    let host: AgentHost
    let version: String?
    let workspace: String
    let mode: SkillIndexMode?
}

struct EvidenceRef: Equatable, Sendable {
    let sessionAlias: String
    let observedAt: Date
    let location: String
    let matchedTarget: String?
    let basis: String
}

enum Observation: Equatable, Sendable {
    case yes(EvidenceRef)
    case no(EvidenceRef)
    case unknown(String)
}

struct SurfaceObservation: Sendable {
    enum Target: Equatable, Sendable {
        case node(SkillDirectoryNode)
        case path(String)
    }

    enum Dimension: Equatable, Sendable {
        case firstRequest
        case indexDiscovery
        case nativeCall
    }

    let target: Target
    let scope: SurfaceScope
    let level: ExposureLevel?
    let dimension: Dimension
    let result: Observation
}

struct SurfaceReport: Sendable {
    let claim: ExposureLevel?
    let impacts: [EntryImpact]
    let firstRequest: Observation
    let indexDiscovery: Observation
    let nativeCall: Observation
}

extension SkillReadModel {
    var entryInventory: EntryInventory { EntryInventory(outcome: .partial, entries: [], issues: issues) }

    func matches(_ filter: LibraryFilter) -> [SkillDirectoryNode] { [] }

    func surface(
        for node: SkillDirectoryNode, in scope: SurfaceScope, observations: [SurfaceObservation]
    ) -> SurfaceReport {
        let claim: ExposureLevel? = if case .skill(let identity) = node {
            visibilityClaims(for: identity).first { $0.host == scope.host }?.exposureLevel
        } else {
            nil
        }
        let unknown = Observation.unknown("调用面证据尚未核实。")
        return SurfaceReport(
            claim: claim, impacts: [], firstRequest: unknown, indexDiscovery: unknown, nativeCall: unknown
        )
    }
}
