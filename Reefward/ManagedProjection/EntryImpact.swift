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

struct EntryEvidence: Hashable, Sendable {
    let location: String
    let detail: String
}

struct HostImpact: Equatable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let host: AgentHost
        let reach: HostReach
    }

    let host: AgentHost
    let reach: HostReach
    let reachEvidence: [EntryEvidence]
    let authority: Authority
    let authorityEvidence: [EntryEvidence]

    var id: ID { ID(host: host, reach: reach) }
}

enum EntryKind: Equatable, Sendable {
    case installation(ProjectionType)
    case indexRow(String)
    case ruleSegment
    case legacyHint
}

struct EntryImpact: Equatable, Sendable {
    struct LocationID: Hashable, Sendable {
        let scope: HostSkillScope
        let projectRoot: String?
        let path: String
    }

    struct Registration: Equatable, Sendable {
        let identity: SkillIdentity
        let checkout: String
    }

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
    var registrations: [Registration] = []
    var expectedHosts: Set<AgentHost> = []

    var locationID: LocationID { LocationID(scope: scope, projectRoot: projectRoot, path: asFoundPath) }
    var involvedHosts: Set<AgentHost> { expectedHosts.union(hostImpacts.map(\.host)) }
    var isExpectedPath: Bool { !expectedHosts.isEmpty && hostImpacts.isEmpty }
}
