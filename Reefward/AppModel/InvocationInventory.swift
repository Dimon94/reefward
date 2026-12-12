import Foundation

extension EntryInventory {
    struct Original: Equatable, Sendable {
        let identity: SkillIdentity
        let checkout: String
        let path: String
        let discoveredPaths: [String]
        let isAvailable: Bool
        let isRegistered: Bool

        var recovery: String? {
            isAvailable ? nil : "请核对登记检出、来源键与原件路径后重查。"
        }
    }

    struct IndexInspection: Sendable {
        let actualMode: SkillIndexMode?
        let coverage: ProjectionInspection.IndexCoverage
    }

    static func assemble(
        scan: ScanResult, contents: SkillDirectoryContents,
        desired: [DesiredManagedSkill], projections: [AgentHost: ProjectionInspection],
        legacy: LegacyResidueReport, entryIssuesByHost: [AgentHost: ScanIssue], rejectedProjects: [ScanIssue]
    ) -> EntryInventory {
        let pathsByTarget = Dictionary(grouping: scan.entryPaths.compactMap { path in
            path.canonicalTarget.map { ($0, path.asFoundPath) }
        }, by: \.0)
        let registered = Dictionary(grouping: desired, by: \.upstreamSkillCanonicalPath)
        let available = contents.sources.flatMap { source in
            source.checkoutSkillInventories.flatMap { checkout in
                checkout.skillIdentities.map { identity in
                    let directory = (checkout.checkoutCanonicalPath as NSString)
                        .appendingPathComponent(identity.repositoryRelativePath)
                    let registration = registered[directory, default: []].first { $0.identity == identity }
                    return Original(
                        identity: identity, checkout: checkout.checkoutCanonicalPath, path: directory,
                        discoveredPaths: Set(pathsByTarget[directory, default: []].map(\.1)).sorted(),
                        isAvailable: registration.map { $0.actualSourceKey == identity.sourceKey } ?? true,
                        isRegistered: registration != nil
                    )
                }
            }
        }
        let unavailable = desired.compactMap { skill -> Original? in
            guard !available.contains(where: {
                $0.identity == skill.identity && $0.checkout == skill.upstreamCheckoutCanonicalPath
            }) else { return nil }
            return Original(
                identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath, path: skill.upstreamSkillCanonicalPath,
                discoveredPaths: [], isAvailable: false, isRegistered: true
            )
        }
        let originals = available + unavailable
        let directoryInstallations = contents.sources.flatMap(\.skills).flatMap { skill in
            skill.installations.map { (installation: $0, identity: skill.id) }
        }
        let installationsByTarget = Dictionary(grouping: directoryInstallations, by: \.installation.canonicalPath)
        let originalsByPath = Dictionary(grouping: available, by: \.path)
        let skillsByPath = Dictionary(scan.skills.map { ($0.canonicalPath, $0) }, uniquingKeysWith: { first, _ in first })
        let issuesByPath = Dictionary(grouping: scan.issues, by: \.path)
        let discovered = scan.entryPaths.compactMap { path -> EntryImpact? in
            let scope: HostSkillScope = path.origin == .personalSkillRoot ? .personal : .project
            let rootEvidence = EntryEvidence(location: path.scanRoot, detail: "本轮扫描命中的根。")
            let impacts = HostProfiles.all.flatMap { profile in
                profile.entryImpact(at: path.asFoundPath, scope: scope).map { reach in
                    let evidence = switch reach {
                    case .confirmed: rootEvidence
                    case .candidate(let runtime, let version):
                        EntryEvidence(location: path.asFoundPath, detail: "#66：\(runtime) \(version) 的版本候选。")
                    }
                    return HostImpact(
                        host: profile.host, reach: reach, reachEvidence: [evidence], authority: .unknown("缺少此入口的分发依据。"),
                        authorityEvidence: []
                    )
                }
            }
            guard !impacts.isEmpty else { return nil }
            let target = path.canonicalTarget
            let original = target.flatMap { originalsByPath[$0]?.first }
            let installation = target.flatMap { installationsByTarget[$0]?.first }
            let skill = target.flatMap { skillsByPath[$0] }
            let type: ProjectionType = if path.linkTarget != nil { .symlink }
                else if skill?.managedMarker != nil { .managed }
                else if original != nil { .repositorySelf }
                else { .copy }
            let markerPath = (path.asFoundPath as NSString).appendingPathComponent(ManagedOwnershipMarker.fileName)
            let problems = issuesByPath[path.asFoundPath, default: []] + issuesByPath[markerPath, default: []]
            let linkEvidence = path.linkTarget.map {
                [EntryEvidence(location: path.asFoundPath, detail: "软链接目标：\($0)")]
            } ?? []
            return EntryImpact(
                kind: .installation(type), asFoundPath: path.asFoundPath, canonicalTarget: target,
                scope: scope, projectRoot: path.projectRoot, identity: original?.identity ?? installation?.identity,
                checkout: original?.checkout,
                hostImpacts: impacts, pathEvidence: [rootEvidence] + linkEvidence + problems.map {
                    EntryEvidence(location: $0.path, detail: $0.reason)
                },
                recovery: problems.first?.reason ?? (type == .symlink && impacts.count > 1
                    ? "请核对共享路径的实际目标和全部消费者。" : nil)
            )
        }
        let inspections = AgentHost.allCases.compactMap { projections[$0] }
        return EntryInventory(
            outcome: scan.outcome == .complete && !rejectedProjects.isEmpty ? .partial : scan.outcome,
            entries: merge(discovered + inspections.flatMap(\.entries) + legacyEntries(legacy)),
            issues: scan.issues + rejectedProjects, originals: originals, conflicts: inspections.flatMap(\.conflicts),
            entryIssuesByHost: entryIssuesByHost,
            indexes: projections.mapValues { IndexInspection(actualMode: $0.health.actualMode, coverage: $0.indexCoverage) }
        )
    }

    private struct EntryKey: Hashable {
        let path: String
        let scope: HostSkillScope
        let indexTarget: String?
        let category: Int

        init(_ entry: EntryImpact) {
            path = entry.asFoundPath
            scope = entry.scope
            switch entry.kind {
            case .installation: category = 0; indexTarget = nil
            case .indexRow(let path): category = 1; indexTarget = path
            case .ruleSegment: category = 2; indexTarget = nil
            case .legacyHint: category = 3; indexTarget = nil
            }
        }
    }

    private static func merge(_ entries: [EntryImpact]) -> [EntryImpact] {
        var indices: [EntryKey: Int] = [:]
        var merged: [EntryImpact] = []
        for entry in entries {
            let key = EntryKey(entry)
            guard let index = indices[key] else {
                indices[key] = merged.count
                merged.append(entry)
                continue
            }
            let existing = merged[index]
            var hosts = existing.hostImpacts
            for impact in entry.hostImpacts {
                if let slot = hosts.firstIndex(where: { $0.host == impact.host && $0.reach == impact.reach }) {
                    let previous = hosts[slot]
                    hosts[slot] = HostImpact(
                        host: impact.host, reach: impact.reach,
                        reachEvidence: unique(previous.reachEvidence + impact.reachEvidence),
                        authority: impact.authority,
                        authorityEvidence: unique(previous.authorityEvidence + impact.authorityEvidence)
                    )
                } else {
                    hosts.append(impact)
                }
            }
            merged[index] = EntryImpact(
                kind: entry.kind, asFoundPath: entry.asFoundPath,
                canonicalTarget: entry.canonicalTarget ?? existing.canonicalTarget,
                scope: entry.scope, projectRoot: existing.projectRoot ?? entry.projectRoot,
                identity: entry.identity ?? existing.identity, checkout: entry.checkout ?? existing.checkout,
                hostImpacts: hosts, pathEvidence: unique(existing.pathEvidence + entry.pathEvidence),
                recovery: entry.recovery ?? existing.recovery
            )
        }
        return merged
    }

    private static func unique(_ evidence: [EntryEvidence]) -> [EntryEvidence] {
        var result: [EntryEvidence] = []
        for item in evidence where !result.contains(item) { result.append(item) }
        return result
    }

    private static func legacyEntries(_ legacy: LegacyResidueReport) -> [EntryImpact] {
        var entries = legacy.sharedConfigHints.map { hint in
            legacyEntry(path: hint.path, host: hint.host, authority: .unknown("配置或备份仅提供宿主级线索。"),
                        evidence: [], recovery: hint.manualCleanupSteps)
        }
        if let path = legacy.unrecognizedPiExtensionPath {
            entries.append(legacyEntry(
                path: path, host: .pi, authority: .unknown("未核实旧版 Pi 扩展的标记。"),
                evidence: [], recovery: "请核对扩展来源与当前路由。"
            ))
        }
        entries += legacy.verifiedPiArtifacts.map { artifact in
            legacyEntry(
                path: artifact.path, host: .pi,
                authority: .verified(artifact.owner == .reefward ? .reefward : .external("Pagugu")),
                evidence: [EntryEvidence(location: artifact.markerPath, detail: "已核实 Pi 独占扩展版本标记及其专属路径。")],
                recovery: "请核对旧版 Pi 扩展及其配置是否仍参与分发。"
            )
        }
        return entries
    }

    private static func legacyEntry(
        path: String, host: AgentHost, authority: Authority, evidence: [EntryEvidence], recovery: String
    ) -> EntryImpact {
        let clue = EntryEvidence(location: path, detail: "旧配置线索。")
        return EntryImpact(
            kind: .legacyHint, asFoundPath: path, canonicalTarget: nil, scope: .personal, projectRoot: nil,
            identity: nil, checkout: nil, hostImpacts: [
                HostImpact(host: host, reach: .confirmed, reachEvidence: [clue], authority: authority, authorityEvidence: evidence)
            ], pathEvidence: [clue], recovery: recovery
        )
    }
}

extension EntryImpact {
    var isInstallation: Bool {
        if case .installation = kind { return true }
        return false
    }

    func isInWorkspace(_ workspace: String, projectRoots: [ProjectScanRoot]) -> Bool {
        if scope == .personal { return true }
        return projectRoots.contains { $0.passesGuardrails && Self.isWithin(workspace, root: $0.canonicalPath) }
            && Self.isWithin(asFoundPath, root: workspace)
    }

    private static func isWithin(_ path: String, root: String) -> Bool {
        !root.isEmpty && (path == root || path.hasPrefix(root + "/"))
    }
}
