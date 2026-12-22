import CryptoKit
import Foundation

extension MagpieImportReader.Inventory {
    struct Placement {
        let path: String
        let folder: String
        let kind: MagpieImport.Location.Kind?
        let project: String?
        let listed: [String]
        let readers: Set<AgentHost>
        let forcedCopy: Bool
        let placed: Bool
    }

    mutating func entry(_ placement: Placement, id: MagpieImport.RecordID, slot: String, skill: Library.Skill,
                        duplicate: Bool, original: Original? = nil, folderCheckout: SourceAnchor? = nil,
                        command: Library.Command? = nil) -> MagpieImport.Entry? {
        let path = placement.path
        let link: String?
        do {
            link = try disk.link(path)
        } catch FS.Failure.missing {
            return nil
        } catch {
            gaps.append(FS.reason(error, at: path))
            return nil
        }

        let markerPath = path + "/.magpie-library"
        let marker = link == nil && command == nil ? try? disk.bytes(markerPath) : nil
        let kind = placement.kind ?? (link != nil ? .link : marker == nil ? .directory : .copy)
        let target: MagpieImport.Finding<URL>
        var evidence: [MagpieImport.Reason] = []
        var present = false
        do {
            let physical = try disk.resolve(path)
            let body = try disk.bytes(command == nil ? physical + "/SKILL.md" : physical)
            if body.isEmpty { throw FS.Failure.invalid }
            present = true
            target = .known(FS.url(physical))
        } catch {
            let reason = FS.reason(error, at: path)
            if link == nil, marker == nil, command == nil, kind == .directory {
                if reason.kind != .missing { gaps.append(reason) }
                return nil
            }
            target = .unknown(reason)
            evidence.append(reason)
        }
        let destination = link.map { FS.destination($0, at: path) }
        var exact = present && destination == slot
        if let marker {
            let first = String(decoding: marker, as: UTF8.self).split(whereSeparator: \.isNewline).first
            let expected = "copied from "
            let source = first.flatMap { line -> String? in
                guard line.hasPrefix(expected) else { return nil }
                return String(line.dropFirst(expected.count))
                    .replacingOccurrences(of: " by magpie, and copied again when it changes", with: "")
            }
            let matched = source.map { FS.absolute($0) && FS.path($0) == slot } == true
            exact = present && matched && (try? disk.sameContents(path, slot)) == true
            if !exact { evidence.append(note(.conflict, "复制标记或文件内容失配。保留副本供核对", at: path)) }
        }
        if let command, present, let body = try? disk.bytes(path) {
            let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            exact = hash == command.hash && link == nil
            if !exact { evidence.append(note(.conflict, "命令内容与旧分发记录失配。保留现文件", at: path)) }
        }
        if present, !exact, kind == .link {
            evidence.append(note(.conflict, "链接当前指向其他入口。核对原目标", at: path))
        }
        let isProject = placement.project != nil
        let candidate = isProject ? projectCandidate(placement.folder) : nil
        let managed = present && !isProject ? managedProjection(at: path, link: link) : nil
        let originalProblem = managed.flatMap {
            managedOriginalProblem($0.record, original: original, folderCheckout: folderCheckout, at: path)
        }
        let supported = Set(placement.listed.compactMap(Self.host))
        let hostIDs = placement.readers.union(supported).union(candidate.map { [$0.0] } ?? [])
        let slotAvailability: MagpieImport.Finding<Bool>
        do {
            slotAvailability = .known(try !disk.bytes(slot + "/SKILL.md").isEmpty)
        } catch FS.Failure.missing {
            slotAvailability = .known(false)
        } catch {
            slotAvailability = .unknown(FS.reason(error, at: slot))
        }
        let byHost = Dictionary(uniqueKeysWithValues: hostIDs.map { host -> (AgentHost, MagpieImport.HostFact) in
            let names = Set(placement.listed.filter { Self.host($0) == host })
            let listed = !names.isEmpty
            let reach: MagpieImport.Reach = placement.readers.contains(host) ? .profile
                : candidate?.0 == host ? .versionCandidate(candidate?.1 ?? "") : .ruleOnly
            let unknown = note(.insufficientEvidence, "当前未证实该宿主的独立分发", at: path)
            let sharedPersonal = !isProject && placement.folder.hasSuffix("/.agents/skills")
            let expectedProjectFolder = host == .claude ? ".claude/skills" : ".agents/skills"
            let projectMatch = !isProject || placement.folder == placement.project.map { $0 + "/" + expectedProjectFolder }
            let modes = names.compactMap(distributionMode)
            let expectsCopy = isProject ? placement.forcedCopy || supported.contains(.antigravity)
                : !sharedPersonal && modes.contains("copy")
            let settingMatch = (kind == .copy) == expectsCopy
            let routed = kind == .routerMember || kind == .namedEntry || kind == .command
            let currentRoute = kind != .namedEntry && manifest.skillRouter == true && skill.router != "direct"
                && (kind == .command || path == placement.folder + "/" + routerName + "/.skills/" + skill.name)
                && names.contains { manifest.applied?[$0]?.value?.router == true }
            let enabled: MagpieImport.Finding<Bool> = reach == .profile && listed
                ? (!isProject && skill.offHere == true ? .known(false) : slotAvailability)
                : .unknown(unknown)
            let owns = exact && listed && reach == .profile && placement.placed && projectMatch
                && !duplicate && enabled == .known(true) && (isProject || modes.count == names.count) && (routed ? currentRoute : settingMatch)
            let isManagedHost = managed?.host == host
            let conflicted = managed != nil && exact
            let authority: MagpieImport.Finding<MagpieImport.Distributor>
            let basis: MagpieImport.Reason
            if conflicted {
                basis = note(.conflict, "入口同时有两套分发归属证据，须人工核对", at: path)
                authority = .unknown(basis)
            } else if isManagedHost {
                if let originalProblem {
                    basis = originalProblem
                    authority = .unknown(basis)
                } else {
                    basis = note(.observed, "本条旧记录的已核实原件与受管投影吻合", at: path)
                    authority = .known(.reefward)
                }
            } else {
                basis = owns ? note(.observed, "名单、分发规则和当前入口吻合", at: path) : unknown
                authority = owns ? .known(.magpie) : .unknown(unknown)
            }
            let reportedEnabled = isManagedHost && listed && skill.offHere != true && authority != .known(.reefward)
                ? .unknown(basis) : enabled
            let control: MagpieImport.Control = owns && managed == nil ? (isProject ? .projectList : .agentList)
                : reach == .profile && !listed && !isManagedHost ? .readerOnly : .unknown
            let aliases = Set(placement.listed.filter { Self.host($0) == host }
                + (manifest.applied ?? [:]).keys.filter { Self.host($0) == host && manifest.applied?[$0]?.value?.skills?.contains(skill.name) == true })
            let physicalEvidence = isManagedHost
                ? [note(.observed, "Reefward 所有权标记与接管记录及宿主入口吻合", at: path + "/" + ManagedOwnershipMarker.fileName)]
                : []
            return (host, .init(reach: reach, legacyHostNames: aliases, listed: .known(listed),
                                enabled: reportedEnabled, authority: authority, physicalAuthority: isManagedHost ? .reefward : nil,
                                control: control, evidence: evidence + physicalEvidence + [basis]))
        })
        let shared = sharedConstraint(placement)
        let roots = placement.project.map { project in
            Set([project] + projectRoots.filter { FS.contains(FS.path(path), in: FS.path($0)) }).sorted().map(FS.url)
        } ?? []
        return .init(location: .init(scope: isProject ? .project : .personal, projectRoots: roots,
                                                      asFoundURL: FS.url(path), kind: kind,
                                                      position: kind == .routerMember ? .section(skill.name) : nil),
                     target: target, linkDestination: link, sharedConstraint: shared, hostsByRecord: [id: byHost])
    }

    mutating func unsupportedReaders(_ placement: Placement) -> MagpieImport.UnsupportedReaders {
        let unsupported = Array(Set(placement.listed.filter { Self.host($0) == nil })).sorted()
        let home = FS.path(scope.homeDirectory.path)
        let folder = FS.path(placement.folder)
        let directory: String?
        if placement.project == nil, folder.hasPrefix(home + "/"),
           (try? disk.resolve(folder)) == folder {
            directory = String(folder.dropFirst(home.count + 1))
        } else {
            directory = nil
        }
        var readers = MagpieImport.UnsupportedReaders()
        for id in unsupported {
            var verdict = MagpieImportReader.HostSkillDirectories.verdict(id, directory: directory)
            if verdict == .doesNotRead, let row = MagpieImportReader.HostSkillDirectories.evidence[id] {
                for folder in row.reads.sorted() {
                    let own = home + "/" + folder
                    do {
                        if try disk.resolve(own, within: own) != own { verdict = .unconfirmed; break }
                        if hostTrails[own] == nil {
                            hostTrails[own] = Result { try disk.linkTrail(in: own, home: home) }
                        }
                        let path = FS.comparable(FS.path(placement.path))
                        let reaches = try? hostTrails[own]?.get().contains { hop in
                            FS.contains(hop, in: path) || FS.contains(path, in: hop)
                        }
                        if reaches != false { verdict = .unconfirmed; break }
                    } catch FS.Failure.missing {
                        continue
                    } catch {
                        verdict = .unconfirmed
                        break
                    }
                }
            }
            let name = MagpieImportReader.HostSkillDirectories.displayName(id)
            switch verdict {
            case .reads: readers.reading.append(name)
            case .unconfirmed: readers.unconfirmed.append(name)
            case .doesNotRead: readers.unaffected.append(name)
            }
        }
        return readers
    }

    mutating func sharedConstraint(_ placement: Placement) -> MagpieImport.Constraint {
        let path = placement.path
        let unsupported = unsupportedReaders(placement)
        let reading = unsupported.reading
        let unconfirmed = unsupported.unconfirmed
        var sentences: [String] = []
        if placement.readers.count > 1 {
            sentences.append(placement.readers.sorted().map(\.displayName).joined(separator: "、") + " 共用此入口")
        }
        if !reading.isEmpty {
            sentences.append(reading.joined(separator: "、") + " 也会读取此入口")
        }
        if !unconfirmed.isEmpty {
            sentences.append("无法确定 " + unconfirmed.joined(separator: "、") + " 是否读取此入口")
        }
        let detail = sentences.joined(separator: "。")
        if placement.readers.count > 1 || !reading.isEmpty {
            return .coupled(note(.observed, detail, at: path))
        }
        if !unconfirmed.isEmpty {
            return .unknown(note(.insufficientEvidence, detail, at: path))
        }
        if placement.readers.isEmpty {
            return .unknown(note(.insufficientEvidence, "待核实入口的实际读者", at: path))
        }
        return .independent
    }

    private func projectCandidate(_ folder: String) -> (AgentHost, String)? {
        if folder.hasSuffix("/.agents/skills") || folder.hasSuffix("/.pi/skills") { return (.pi, "Pi 1.9.1") }
        if folder.hasSuffix("/.codex/skills") { return (.codex, "Codex 0.177.0") }
        return nil
    }

    private func managedProjection(at path: String, link: String?) -> (host: AgentHost, record: ManagedSkillRecord)? {
        guard link == nil, let bytes = try? disk.bytes(path + "/" + ManagedOwnershipMarker.fileName, within: path),
              let marker = try? JSONDecoder().decode(ManagedOwnershipMarker.self, from: bytes),
              marker.schemaVersion == 1, marker.kind == .skillProjection,
              let host = HostProfiles.all.first(where: { $0.host == marker.host }),
              let folder = host.verificationStatus.managedTargetRootRelativePath,
              FS.parent(path).hasSuffix("/" + folder),
              let record = scope.managedRecords.first(where: { record in
                  record.skillSourceKey == marker.skillSourceKey && record.repositoryRelativePath == marker.repositoryRelativePath
                      && record.upstreamCheckoutCanonicalPath == marker.upstreamCheckoutCanonicalPath
                      && path.hasSuffix("/" + record.directorySlug)
              }) else { return nil }
        return (marker.host, record)
    }

    mutating func add(_ entry: MagpieImport.Entry) {
        let path = entry.location.asFoundURL.path
        guard let old = entries[path] else {
            entries[path] = entry
            return
        }
        let use = entry.location.scope == .project ? entry : old
        let projectRoots = Set(entry.location.projectRoots + old.location.projectRoots).sorted { $0.path < $1.path }
        let location = MagpieImport.Location(scope: use.location.scope, projectRoots: projectRoots, asFoundURL: use.location.asFoundURL,
                                       kind: use.location.kind, position: use.location.position)
        let other = entry.location.scope == .project ? old : entry
        let hosts = use.hostsByRecord.merging(other.hostsByRecord) { preferred, fallback in
            preferred.merging(fallback) { first, _ in first }
        }
        let readers = Set(hosts.values.flatMap { facts in facts.filter { $0.value.reach == .profile }.keys })
        let shared: MagpieImport.Constraint
        if readers.count > 1 {
            shared = .coupled(note(.observed, "多个范围或宿主共用入口", at: path))
        } else if case .coupled = other.sharedConstraint {
            shared = other.sharedConstraint
        } else if case .coupled = use.sharedConstraint {
            shared = use.sharedConstraint
        } else if case .unknown = other.sharedConstraint {
            shared = other.sharedConstraint
        } else if case .unknown = use.sharedConstraint {
            shared = use.sharedConstraint
        } else {
            shared = .independent
        }
        entries[path] = .init(location: location, target: use.target, linkDestination: use.linkDestination,
                              sharedConstraint: shared, hostsByRecord: hosts)
    }

    func physicalEntries() -> [MagpieImport.Entry] {
        let paths = entries.keys.sorted()
        let routers = Dictionary(grouping: paths.filter { entries[$0]?.location.kind == .routerMember }) {
            FS.parent(FS.parent($0))
        }
        return paths.compactMap { path in
            guard let entry = entries[path] else { return nil }
            guard entry.location.kind == .routerMember else { return entry }
            let router = FS.parent(FS.parent(path))
            let otherMembers = routers[router, default: []].filter { $0 != path }
            let prior: MagpieImport.Reason?
            if case .coupled(let reason) = entry.sharedConstraint { prior = reason } else { prior = nil }
            let detail = "聚合路由及其成员共用入口。须核对未选成员" + (prior.map { "。\($0.detail)" } ?? "")
            let why = MagpieImport.Reason(.observed, detail: detail, locations: ([router] + otherMembers).map(FS.url))
            return .init(location: entry.location, target: entry.target, linkDestination: entry.linkDestination,
                         sharedConstraint: .coupled(why), hostsByRecord: entry.hostsByRecord)
        }
    }

    mutating func commandEntries(_ applied: [String: Row<Library.Applied>], skill: Library.Skill, id: MagpieImport.RecordID,
                                 slot: String, duplicate: Bool) -> [MagpieImport.RuleEvidence] {
        var rules: [MagpieImport.RuleEvidence] = []
        for row in applied["claude"]?.value?.routerCommands ?? [] {
            guard let command = row.value else { continue }
            guard command.name == skill.name, FS.absolute(command.path) else { continue }
            let path = FS.path(command.path)
            guard path.hasSuffix("/.claude/commands/\(skill.name).md") else { continue }
            rules.append(rule(.history, .routed, "旧分发记录曾写入路由命令", name: "claude", path: path))
            let list = skill.agents ?? []
            let placement = Placement(path: path, folder: FS.parent(path), kind: .command, project: nil,
                                      listed: list, readers: [.claude], forcedCopy: false, placed: true)
            if let result = entry(placement, id: id, slot: slot, skill: skill, duplicate: duplicate, command: command) {
                add(result)
            }
        }
        return rules
    }
}
