import Foundation

enum InstallMagpieReview: Equatable, Sendable {
    case checked(URL, [EntryImpact])
    case failed(URL, MagpieImport.ReadProblem)

    static func disclose(
        _ entries: [EntryImpact], for skill: SelectedSkill, using facts: MagpieImport.Facts, links: [String: String],
        original: (MagpieImport.OriginalEvidence) -> Original
    ) -> [EntryImpact] {
        let records = Set(facts.records.compactMap { record -> MagpieImport.RecordID? in
            let anchor: SourceAnchor?
            switch original(record.originalEvidence) {
            case .verified(.folder): anchor = record.managedFolderOriginal
            case .verified(let verified): anchor = verified
            default: anchor = nil
            }
            guard case .git(let key, let checkout, let relative) = anchor,
                  key == skill.id.sourceKey, relative == skill.id.repositoryRelativePath,
                  path(checkout.path) == path(skill.checkoutPath) else { return nil }
            return record.id
        })
        guard !records.isEmpty else { return entries }
        return entries.map { entry in
            guard case .installation(.symlink) = entry.kind, entry.identity == skill.id,
                  let checkout = entry.checkout, path(checkout) == path(skill.checkoutPath),
                  let target = entry.canonicalTarget, path(target) == path(skill.originalPath),
                  let link = links[entry.asFoundPath],
                  let observed = facts.entries.first(where: { matches($0, entry: entry, target: target, link: link) })
            else { return entry }

            let impacts = entry.hostImpacts.map { impact -> HostImpact in
                guard impact.reach == .confirmed, case .unknown = impact.authority else { return impact }
                guard let fact = distribution(observed, host: impact.host, records: records) else { return impact }
                let evidence = fact.evidence.filter { $0.kind == .observed }.flatMap { reason in
                    reason.locations.map { EntryEvidence(location: $0.path, detail: reason.detail) }
                }
                return HostImpact(host: impact.host, reach: impact.reach, reachEvidence: impact.reachEvidence,
                                  authority: .verified(.external("Magpie 分发")), authorityEvidence: impact.authorityEvidence + evidence)
            }
            return EntryImpact(kind: entry.kind, asFoundPath: entry.asFoundPath, canonicalTarget: entry.canonicalTarget,
                               scope: entry.scope, projectRoot: entry.projectRoot, identity: entry.identity,
                               checkout: entry.checkout, hostImpacts: impacts, pathEvidence: entry.pathEvidence,
                               recovery: entry.recovery, registrations: entry.registrations, expectedHosts: entry.expectedHosts)
        }
    }

    static func distribution(_ observed: MagpieImport.Entry, host: AgentHost,
                             records: Set<MagpieImport.RecordID>) -> MagpieImport.HostFact? {
        let byRecord = observed.hostsByRecord.compactMapValues { $0[host] }
        guard !byRecord.values.contains(where: { fact in
            fact.physicalAuthority != nil || fact.evidence.contains { $0.kind == .conflict }
        }), let fact = byRecord.first(where: { id, fact in
            records.contains(id) && fact.hasEnabledDistribution && fact.authority == .known(.magpie)
        })?.value else { return nil }
        return fact
    }

    static func matches(_ observed: MagpieImport.Entry, entry: EntryImpact, target: String, link: String) -> Bool {
        let location = observed.location
        guard path(location.asFoundURL.path) == path(entry.asFoundPath), location.scope == entry.scope,
              location.kind == .link, location.position == nil, observed.linkDestination == link,
              case .known(let actualTarget) = observed.target, path(actualTarget.path) == path(target) else { return false }
        if let project = entry.projectRoot {
            return location.projectRoots.contains { path($0.path) == path(project) }
        }
        return location.projectRoots.isEmpty
    }

    static func path(_ raw: String) -> String {
        URL(fileURLWithPath: raw).standardizedFileURL.path
    }
}
