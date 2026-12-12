enum Distributor: Equatable, Sendable {
    case reefward
    case user
    case external(String)
}

enum Authority: Equatable, Sendable {
    case verified(Distributor)
    case unknown(String)
    case conflict(String)
}

struct EntryEvidence: Equatable, Sendable {
    let location: String
    let detail: String
}

struct HostImpact: Equatable, Sendable {
    let host: AgentHost
    let reach: HostReach
    let reachEvidence: [EntryEvidence]
    let authority: Authority
    let authorityEvidence: [EntryEvidence]
}

enum EntryKind: Equatable, Sendable {
    case installation(ProjectionType)
    case indexRow(String)
    case ruleSegment
    case legacyHint
}

struct EntryImpact: Equatable, Sendable {
    let kind: EntryKind
    let asFoundPath: String
    let canonicalTarget: String?
    let scope: HostSkillScope
    let projectRoot: String?
    let identity: SkillIdentity?
    let checkout: String?
    let hostImpacts: [HostImpact]
    let pathEvidence: [EntryEvidence]
    let recovery: String?
}
