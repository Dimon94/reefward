import Foundation

extension ProjectionDisk {
    func inspectIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, bundle: Bundle
    ) throws -> SkillIndexHealth {
        try readIndex(for: host, requested: requested, expectsIndex: expectsIndex, bundle: bundle).health
    }

    private func readIndex(
        for host: AgentHost, requested: SkillIndexMode, expectsIndex: Bool, bundle: Bundle
    ) throws -> (health: SkillIndexHealth, rows: [SkillIndexRow]?) {
        guard let root = roots[host] else {
            let status = HostProfiles.all.first { $0.host == host }!.verificationStatus
            guard case .unverified(let lockReason) = status else { preconditionFailure("宿主写入根缺失") }
            return (SkillIndexHealth(requestedMode: requested, state: .locked(lockReason)), nil)
        }
        let target = root.appendingPathComponent(Self.indexName)
        do {
            try checkInspectionParent(root)
            guard try itemType(target) != nil else {
                if expectsIndex {
                    return (SkillIndexHealth(
                        requestedMode: requested, state: .unavailable(.missingDirectory),
                        cliStatus: requested == .catalog ? .notNeeded : .unavailable
                    ), nil)
                }
                return (SkillIndexHealth(
                    requestedMode: requested, state: .notGenerated,
                    cliStatus: requested == .catalog ? .notNeeded : .notGenerated,
                    indexedCount: 0, l1EstimatedTokens: 0, l2EstimatedTokens: 0
                ), nil)
            }
            try requireOwnership(of: target, matching: Self.marker(host: host, skill: nil))
        } catch let blocked as Blocked {
            let issue: SkillIndexIssue = switch blocked.reason {
            case .parentPathBlocked(let path): .parentPathBlocked(path)
            case .foreignManagedIdentity: .foreignTarget
            default: .unmanagedTarget
            }
            return (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(issue),
                cliStatus: requested == .catalog ? .notNeeded : .unavailable
            ), nil)
        }

        let entry = try indexEntry(at: target)
        guard let actual = try existingIndexMode(at: target, entry: entry) else {
            return (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(.invalidEntry),
                cliStatus: requested == .catalog ? .notNeeded : .unavailable,
                l1EstimatedTokens: SkillIndexArtifact.l1Estimate(for: entry)
            ), nil)
        }
        let content = try? indexData(at: target, mode: actual)
        let entryMatches = entry == SkillIndexArtifact.entry(for: actual)
        let cliIssue: SkillIndexIssue?
        do {
            cliIssue = actual == .cliTop5 ? try inspectSearchLink(at: target, bundle: bundle) : nil
        } catch {
            cliIssue = .inspectionFailed(error.localizedDescription)
        }
        let artifactIssue: SkillIndexIssue? = if content == nil {
            .invalidData(actual)
        } else if !entryMatches {
            .invalidEntry
        } else {
            cliIssue
        }

        let cliStatus: SkillIndexHealth.CLIStatus = if actual == .cliTop5 {
            artifactIssue == nil ? .available : .unavailable
        } else {
            requested == .catalog ? .notNeeded : .unavailable
        }
        let issue = artifactIssue ?? (actual == requested ? nil : .modeMismatch)
        return (SkillIndexHealth(
            requestedMode: requested, actualMode: actual, state: issue.map { .unavailable($0) } ?? .ready,
            cliStatus: cliStatus, indexedCount: content?.rows.count,
            l1EstimatedTokens: SkillIndexArtifact.l1Estimate(for: entry),
            l2EstimatedTokens: entryMatches && cliIssue != .searchLinkMissing ? content?.l2Estimate : nil
        ), content?.rows)
    }

    private func inspectSearchLink(at target: URL, bundle: Bundle) throws -> SkillIndexIssue? {
        let helper = try packagedHelper(in: bundle)
        if let issue = helper.issue { return issue }
        let link = target.appendingPathComponent("search")
        guard let type = try itemType(link) else { return .searchLinkMissing }
        guard type == .typeSymbolicLink, try fm.destinationOfSymbolicLink(atPath: link.path) == helper.url?.path
        else { return .searchLinkMismatch }
        return nil
    }

    func inspectEntries(
        for host: AgentHost, desired: [DesiredManagedSkill], requested: SkillIndexMode, bundle: Bundle
    ) -> ProjectionInspection {
        let hostSkills = desired.filter { $0.levelsByHost[host] != nil }.sorted { $0.directorySlug < $1.directorySlug }
        let indexed = hostSkills.filter { $0.levelsByHost[host] == .indexed }
        let index: (health: SkillIndexHealth, rows: [SkillIndexRow]?)
        do {
            index = try readIndex(for: host, requested: requested, expectsIndex: !indexed.isEmpty, bundle: bundle)
        } catch {
            index = (SkillIndexHealth(
                requestedMode: requested, state: .unavailable(.inspectionFailed(error.localizedDescription))
            ), nil)
        }
        let issue: SkillIndexIssue? = switch index.health.state {
        case .locked(let reason): .inspectionFailed(reason)
        case .unavailable(let issue) where index.rows == nil || issue == .invalidEntry: issue
        default: nil
        }
        guard let root = roots[host] else {
            let coverage: ProjectionInspection.IndexCoverage = issue.map { .unknown($0, path: nil) } ?? .verified
            return ProjectionInspection(health: index.health, indexCoverage: coverage, entries: [], conflicts: [])
        }

        let rootAccess = Result { try checkInspectionParent(root) }
        let indexDirectory = root.appendingPathComponent(Self.indexName)
        let coverage: ProjectionInspection.IndexCoverage = switch (index.health.state, issue) {
        case (.notGenerated, _): .notGenerated
        case (_, .some(let issue)):
            .unknown(issue, path: indexIssuePath(issue, directory: indexDirectory).path)
        default: .verified
        }
        var entries: [EntryImpact] = []
        var conflicts: [HostProjectionConflict] = []
        var projectionsByBody: [String: [EntryImpact]] = [:]
        var seenSharedLinks: Set<String> = []
        for skill in hostSkills {
            guard Self.isValidSlug(skill.directorySlug) else {
                conflicts.append(conflict(skill, host, root, Blocked(reason: .invalidSlug)))
                continue
            }
            let target = root.appendingPathComponent(skill.directorySlug, isDirectory: true)
            let projection = inspectProjection(skill, host: host, at: target, rootAccess: rootAccess)
            entries.append(projection.entry)
            projectionsByBody[target.appendingPathComponent("SKILL.md").path, default: []].append(projection.entry)
            conflicts += projection.conflicts

            for confirmation in skill.confirmedSharedLinks where seenSharedLinks.insert(confirmation.path).inserted {
                guard let hosts = personalHosts(for: confirmation.path), hosts.count > 1, hosts.contains(host) else { continue }
                let link = URL(fileURLWithPath: confirmation.path)
                do {
                    if let entry = try inspectSharedLink(link, hosts: hosts, confirmation: confirmation, registered: skill) {
                        entries.append(entry)
                        if skill.levelsByHost[host] == .disabled {
                            conflicts.append(conflict(skill, host, link, Blocked(reason: .projectionRetained)))
                        }
                    }
                } catch {
                    conflicts.append(conflict(skill, host, link, error))
                }
            }
        }

        let rowPaths = (index.rows ?? []).map(\.skill_md_path)
        if let mode = index.health.actualMode {
            let data = indexDirectory.appendingPathComponent(mode.dataFileName)
            entries += rowPaths.enumerated().map { offset, path in
                inspectRow(path, position: offset + 1, data: data, host: host,
                           candidates: projectionsByBody[path, default: []], issue: issue)
            }
        }
        if case .unavailable(let issue) = index.health.state {
            conflicts += indexed.map { conflict($0, host, indexDirectory, Blocked(reason: .indexUnavailable(issue))) }
        }
        if let profile = HostProfiles.all.first(where: { $0.host == host }),
           let rule = DiscoveryRuleImpact(profile: profile, home: home),
           let observed = inspectRule(rule, host: host, expectsRule: !indexed.isEmpty, rowPaths: rowPaths, coverage: coverage) {
            entries.append(observed.entry)
            if let error = observed.error {
                conflicts += indexed.map { conflict($0, host, rule.file, error) }
            }
        }
        return ProjectionInspection(health: index.health, indexCoverage: coverage, entries: entries, conflicts: conflicts)
    }

    private func indexIssuePath(_ issue: SkillIndexIssue, directory: URL) -> URL {
        switch issue {
        case .parentPathBlocked(let path): URL(fileURLWithPath: path)
        case .invalidData(let mode): directory.appendingPathComponent(mode.dataFileName)
        case .invalidEntry: directory.appendingPathComponent("SKILL.md")
        default: directory
        }
    }

    private func checkInspectionParent(_ directory: URL) throws {
        if let parent = try blockingParent(of: directory) { throw Blocked(reason: .parentPathBlocked(parent.path)) }
    }

    private func inspectProjection(
        _ skill: DesiredManagedSkill, host: AgentHost, at target: URL, rootAccess: Result<Void, any Error>
    ) -> (entry: EntryImpact, conflicts: [HostProjectionConflict]) {
        let marker = target.appendingPathComponent(ManagedOwnershipMarker.fileName)
        let body = target.appendingPathComponent("SKILL.md")
        let level = skill.levelsByHost[host]!
        let disabled = level == .disabled
        let registration = EntryImpact.Registration(identity: skill.identity, checkout: skill.upstreamCheckoutCanonicalPath)
        var pathEvidence = [
            EntryEvidence(location: skill.upstreamCheckoutCanonicalPath, detail: "接管登记的检出路径。"),
            EntryEvidence(location: skill.upstreamSkillCanonicalPath, detail: "接管登记的原件路径。")
        ]
        var ownership: [EntryEvidence] = []
        var canonicalTarget: String?
        var observed = false
        var observedSkill: DesiredManagedSkill?
        var kind = ProjectionType.managed
        var conflicts: [HostProjectionConflict] = []
        var authority = Authority.verified(.reefward)
        var recovery: String?

        func record(_ reason: HostProjectionConflict.Reason, at path: URL, detail: String) {
            pathEvidence.append(EntryEvidence(location: path.path, detail: detail))
            let problem = conflict(skill, host, path, Blocked(reason: reason))
            recovery = recovery ?? problem.inspectionReview
            conflicts.append(problem)
        }

        do {
            try rootAccess.get()
            let type = try itemType(target)
            observed = type != nil
            if type == nil, disabled {
                let detail = "当前为停用，未见专属投影。"
                let entry = personalEntry(
                    .installation(.managed), at: target, canonicalTarget: nil, hosts: [host], observed: false,
                    authority: .unknown(detail), evidence: pathEvidence + [EntryEvidence(location: target.path, detail: detail)],
                    recovery: nil, registrations: [registration]
                )
                return (entry, [])
            }
            let source = URL(fileURLWithPath: skill.upstreamSkillCanonicalPath)
            let upstream: (reason: HostProjectionConflict.Reason, detail: String)?
            if upstreamCheckout(for: skill.identity, skill: source.path) != skill.upstreamCheckoutCanonicalPath {
                upstream = (.upstreamMissing, "登记的检出或原件不可用。")
            } else if let actual = skill.actualSourceKey {
                upstream = actual == skill.identity.sourceKey ? nil :
                    (.upstreamSourceMismatch, "当前来源键为 \(actual.registryValue)，与登记来源键不一致。")
            } else {
                upstream = (.upstreamSourceUnverified, "缺少当前来源证据。")
            }
            if let upstream {
                record(upstream.reason, at: source, detail: upstream.detail)
            }

            let targetIssue: (reason: HostProjectionConflict.Reason, path: URL, detail: String)?
            if type == nil {
                targetIssue = (.projectionMissing, target, "未找到登记的投影目录。")
            } else if type == .typeSymbolicLink {
                kind = .symlink
                let destination = try fm.destinationOfSymbolicLink(atPath: target.path)
                if upstream?.reason != .upstreamMissing, Discovery.resolveCanonical(target.path) == source.path {
                    canonicalTarget = source.path
                    if upstream == nil { observedSkill = skill }
                }
                targetIssue = (.unmanagedTargetExists, target, "当前路径为软链接，指向 \(destination)。")
            } else {
                let bodyType = try type == .typeDirectory ? itemType(body) : nil
                if bodyType == .typeRegular { canonicalTarget = Discovery.resolveCanonical(target.path) }
                if let actual = try readMarker(at: target), actual.schemaVersion == Self.markerVersion {
                    let expected = Self.marker(host: host, skill: skill)
                    ownership.append(EntryEvidence(location: marker.path, detail:
                        "标记记录 \(actual.kind.rawValue)、\(actual.host.rawValue)、\(actual.skillSourceKey ?? "无来源")、\(actual.repositoryRelativePath ?? "无相对路径")、\(actual.upstreamCheckoutCanonicalPath ?? "无检出路径")。"
                    ))
                    if !Self.matches(actual, expected: expected) {
                        targetIssue = (.foreignManagedIdentity, marker, "标记种类、宿主或身份与接管记录不一致。")
                    } else if actual.upstreamCheckoutCanonicalPath != expected.upstreamCheckoutCanonicalPath {
                        targetIssue = (.projectionCheckoutMismatch, marker, "标记的检出路径与接管记录不一致。")
                    } else if bodyType == nil {
                        targetIssue = (.projectionMissing, body, "标记与登记一致，投影缺少 SKILL.md。")
                    } else if bodyType != .typeRegular {
                        targetIssue = (.projectionModified, body, "投影的 SKILL.md 已变更为非常规文件。")
                    } else {
                        observedSkill = skill
                        targetIssue = nil
                    }
                } else {
                    kind = .copy
                    let detail = try type == .typeDirectory && itemType(marker) != nil
                        ? "所有权标记损坏或无法识别。" : "实物缺少 Reefward 所有权标记。"
                    ownership.append(EntryEvidence(location: marker.path, detail: detail))
                    targetIssue = (.unmanagedTargetExists, target, detail)
                }
            }

            if let problem = targetIssue {
                record(problem.reason, at: problem.path, detail: problem.detail)
                switch problem.reason {
                case .unmanagedTargetExists, .projectionMissing:
                    authority = .unknown(problem.detail)
                default:
                    authority = .conflict(problem.detail)
                }
            } else if let upstream {
                authority = upstream.reason == .upstreamSourceMismatch ? .conflict(upstream.detail) : .unknown(upstream.detail)
            } else {
                let isolated: Bool
                if disabled {
                    let agents = target.appendingPathComponent("agents")
                    isolated = try itemType(agents) == .typeDirectory && itemType(agents.appendingPathComponent("openai.yaml")) != nil
                } else {
                    isolated = level != .direct
                }
                let markdown = try SkillMarkdown(at: source.appendingPathComponent("SKILL.md"))
                let expected = try projectionEntries(at: source, markdown: markdown, isolated: isolated)
                let ignored: Set<String> = [ManagedOwnershipMarker.fileName]
                let changes = try differences(in: target, from: expected, ignoring: ignored)
                if let first = changes.first {
                    if !disabled, try differences(in: target, from: projectionEntries(
                        at: source, markdown: markdown, isolated: !isolated
                    ), ignoring: ignored).isEmpty {
                        for change in changes {
                            record(.projectionLevelMismatch, at: change.path, detail: change.detail)
                        }
                    } else {
                        record(.projectionModified, at: first.path, detail: first.detail)
                        pathEvidence += changes.dropFirst().map { EntryEvidence(location: $0.path.path, detail: $0.detail) }
                        authority = .conflict("投影实物与登记原件的生成内容不一致。")
                    }
                }
            }
            if type != nil, disabled {
                record(.projectionRetained, at: target, detail: "已停用，当前路径仍有实物。")
            }
        } catch {
            let problem = conflict(skill, host, target, error)
            conflicts.append(problem)
            let detail = problem.reason.blockedParentReview ?? "无法核实实物或读取依据。"
            pathEvidence.append(EntryEvidence(location: target.path, detail: detail))
            authority = .unknown(detail)
            recovery = problem.inspectionReview
        }
        return (personalEntry(
            .installation(kind), at: target, canonicalTarget: canonicalTarget, skill: observedSkill, hosts: [host], observed: observed,
            authority: authority, evidence: pathEvidence, authorityEvidence: ownership, recovery: recovery,
            registrations: [registration]
        ), conflicts)
    }

    private func inspectSharedLink(
        _ link: URL, hosts: Set<AgentHost>, confirmation: ManagedSkillRecord.ConfirmedSharedLink, registered skill: DesiredManagedSkill
    ) throws -> EntryImpact? {
        try checkDirectoryPath(link.deletingLastPathComponent())
        guard let type = try itemType(link) else { return nil }
        let isLink = type == .typeSymbolicLink
        let related = try isLink && Discovery.resolveCanonical(link.path) == skill.upstreamSkillCanonicalPath
            && itemType(link.appendingPathComponent("SKILL.md")) == .typeRegular
        let destination = isLink ? try fm.destinationOfSymbolicLink(atPath: link.path) : nil
        let sameLink = try isLink && sharedLink(at: link.path, pointingTo: skill.upstreamSkillCanonicalPath) == confirmation
        let detail = sameLink ? "当前软链接与历史接管记录一致。" : "当前实物与历史接管记录不同。"
        let evidence = [EntryEvidence(location: link.path, detail: detail)] + (destination.map {
            [EntryEvidence(location: $0, detail: "当前软链接的目标。")]
        } ?? [])
        return personalEntry(
            .installation(isLink ? .symlink : .copy), at: link,
            canonicalTarget: related ? skill.upstreamSkillCanonicalPath : nil,
            skill: related && skill.actualSourceKey == skill.identity.sourceKey ? skill : nil,
            hosts: hosts, observed: true, authority: .unknown("历史接管记录缺少当前分发方证据。"),
            evidence: evidence, recovery: "请先核对共享路径的全部消费者和当前目标。"
        )
    }

    private func inspectRow(
        _ path: String, position: Int, data: URL, host: AgentHost, candidates: [EntryImpact], issue: SkillIndexIssue?
    ) -> EntryImpact {
        let row = EntryEvidence(location: data.path, detail: "第 \(position) 条数据行指向 \(path)。")
        let marker = data.deletingLastPathComponent().appendingPathComponent(ManagedOwnershipMarker.fileName)
        let ownership = EntryEvidence(location: marker.path, detail: "数据所在索引的 Reefward 标记与宿主一致。")
        let verified = candidates.filter { $0.hostImpacts.first?.authority == .verified(.reefward) }
        let projection = candidates.count == 1 ? candidates.first : (verified.count == 1 ? verified.first : nil)
        let target = projection?.canonicalTarget.map { ($0 as NSString).appendingPathComponent("SKILL.md") }
        let impact = projection?.hostImpacts.first
        let authority = if let issue {
            Authority.unknown(issue.localizedDescription)
        } else {
            impact?.authority ?? .unknown("行目标缺少此宿主的唯一投影归属依据。")
        }
        let recovery = if let issue {
            issue.recoverySuggestion
        } else if authority != .verified(.reefward) {
            projection?.recovery ?? "请核对该行的目标路径和接管记录。"
        } else {
            projection?.recovery
        }
        return EntryImpact(
            kind: .indexRow(path), asFoundPath: data.path, canonicalTarget: target, scope: .personal, projectRoot: nil,
            identity: projection?.identity, checkout: projection?.checkout,
            hostImpacts: [HostImpact(
                host: host, reach: .confirmed, reachEvidence: [row], authority: authority,
                authorityEvidence: [ownership] + (impact?.authorityEvidence ?? [])
            )],
            pathEvidence: [row] + (projection?.pathEvidence ?? []),
            recovery: recovery
        )
    }

    private func inspectRule(
        _ rule: DiscoveryRuleImpact, host: AgentHost, expectsRule: Bool, rowPaths: [String],
        coverage: ProjectionInspection.IndexCoverage
    ) -> (entry: EntryImpact, error: (any Error)?)? {
        let authority: Authority
        let line: Int?
        let error: (any Error)?
        do {
            try checkInspectionParent(rule.file.deletingLastPathComponent())
            if let segment = try DiscoveryRule.inspect(rule) {
                authority = segment.authority
                line = segment.line
                error = authority == .verified(.reefward) ? nil : Blocked(reason: .discoveryRuleConflict)
            } else {
                guard expectsRule else { return nil }
                authority = .unknown("未找到此宿主的受管规则段。")
                line = nil
                error = Blocked(reason: .discoveryRuleMissing)
            }
        } catch is DiscoveryRule.Conflict {
            authority = .conflict("个人规则路径指向链接、非常规文件或检查期间发生了变化。")
            line = nil
            error = Blocked(reason: .discoveryRuleConflict)
        } catch let readError {
            let reason = (readError as? Blocked)?.reason.blockedParentReview ?? readError.localizedDescription
            authority = .unknown("无法读取个人规则。\(reason)")
            line = nil
            error = readError
        }
        let detail = switch authority {
        case .verified: "固定指引和成对标记已核实。归属限于受管段，段外为独立内容。"
        case .unknown(let reason), .conflict(let reason): reason
        }
        let segment = EntryEvidence(location: rule.file.path, detail: line.map { "第 \($0) 行。\(detail)" } ?? detail)
        let verified = authority == .verified(.reefward)
        let index = EntryEvidence(location: rule.indexEntry.path, detail: "固定指引记录的预期索引入口。")
        let consumers = rowPaths.map { EntryEvidence(location: $0, detail: "当前索引行的目标。") }
        let recovery: String? = switch (error, coverage) {
        case (let blocked as Blocked, _) where blocked.reason.blockedParent != nil: blocked.reason.blockedParentReview
        case (.some, _): "请核对个人规则段与仍依赖索引的条目。"
        case (_, .notGenerated): "技能索引未生成。请保留规则文件，回到 \(host.displayName) 复核这段指引。"
        case (_, .unknown(let issue, _)): issue.recoverySuggestion
        case (_, .verified): nil
        }
        let target: String? = if verified, case .verified = coverage { rule.indexEntry.path } else { nil }
        let entry = personalEntry(
            .ruleSegment, at: rule.file, canonicalTarget: target,
            hosts: [host], observed: line != nil, authority: authority, evidence: [segment, index] + consumers, authorityEvidence: [segment],
            recovery: recovery
        )
        return (entry, error)
    }

    private func personalEntry(
        _ kind: EntryKind, at path: URL, canonicalTarget: String?, skill: DesiredManagedSkill? = nil,
        hosts: Set<AgentHost>, observed: Bool, authority: Authority, evidence: [EntryEvidence],
        authorityEvidence: [EntryEvidence] = [], recovery: String?, registrations: [EntryImpact.Registration] = []
    ) -> EntryImpact {
        let reach = EntryEvidence(location: path.path, detail: "此路径属于宿主档案的个人范围。")
        return EntryImpact(
            kind: kind, asFoundPath: path.path, canonicalTarget: canonicalTarget, scope: .personal, projectRoot: nil,
            identity: skill?.identity, checkout: skill?.upstreamCheckoutCanonicalPath,
            hostImpacts: observed ? hosts.sorted().map {
                HostImpact(host: $0, reach: .confirmed, reachEvidence: [reach], authority: authority, authorityEvidence: authorityEvidence)
            } : [],
            pathEvidence: evidence, recovery: recovery, registrations: registrations, expectedHosts: observed ? [] : hosts
        )
    }

    private func differences(
        in directory: URL, from entries: [String: Entry], ignoring: Set<String> = []
    ) throws -> [(path: URL, detail: String)] {
        let names = Set(try fm.contentsOfDirectory(atPath: directory.path)).subtracting(ignoring)
        var changed = names.subtracting(entries.keys).sorted().map {
            (directory.appendingPathComponent($0), "多出生成内容未包含的路径。")
        }
        for (name, entry) in entries.sorted(by: { $0.key < $1.key }) {
            let path = directory.appendingPathComponent(name)
            let type = try itemType(path)
            if try !matches(entry, at: path, type: type) {
                let detail = type == nil ? "缺少应生成的路径。" : "实物与生成内容不一致。"
                changed.append((path, detail))
            } else if case .directory(let children) = entry {
                changed += try differences(in: path, from: children)
            }
        }
        return changed
    }
}
