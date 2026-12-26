import Foundation

enum HandoffBlock: Equatable, Sendable {
    case sharedEntry(paths: [String], constraint: MagpieImport.Constraint)
    case stillDistributed(listed: Bool, bodyPresent: Bool)
    case readersChanged
    case originalOnlyInLibrary
    case unsupportedLocation(MagpieImport.Location.Kind, HostSkillScope)
    case unknown(String)

    var message: String {
        switch self {
        case .sharedEntry(let paths, let constraint):
            Self.sharedEntryMessage(paths, constraint)
        case .stillDistributed(let listed, let body):
            "Magpie 名单\(listed ? "仍含" : "已移除")所选宿主，路径\(body ? "仍被占用" : "已空")。请在 Magpie 停发并核对路径后重新核对。"
        case .readersChanged:
            "Magpie 名单或入口读者已变化，上次确认已作废。请复核停发，查看更新后的影响，再重新确认。"
        case .originalOnlyInLibrary:
            "原件仅存旧库。请先迁出独立原件，再重新核对。"
        case .unsupportedLocation(let kind, let scope):
            "V1 不支持该入口（\(scope) · \(kind)）。请改用个人专属链接后重新核对。"
        case .unknown(let reason):
            "\(reason) 请核实原件、名单和入口后重新核对。"
        }
    }
}

private extension HandoffBlock {
    static func sharedEntryMessage(_ paths: [String], _ constraint: MagpieImport.Constraint) -> String {
        let joined = paths.joined(separator: "、")
        return switch constraint {
        case .coupled(let reason):
            "共享入口 · \(joined)。\(reason.detail)。请先在 Magpie 改为专属链接，再重新核对。"
        case .unknown(let reason):
            "入口读者未核实 · \(joined)。\(reason.detail)。确认这些宿主不读取此入口前，请继续由 Magpie 分发。"
        case .independent:
            joined
        }
    }
}

struct EntryReadback: Equatable, Sendable {
    let stoppedAt: Date
    let remainingAgents: Set<String>
    let readers: MagpieImport.UnsupportedReaders
}

enum HandoffEntryState: Equatable, Sendable {
    case awaitingStop
    case stopped(EntryReadback)
    case blocked(HandoffBlock)
    case failed(String)

    var canRecheckStop: Bool {
        switch self {
        case .awaitingStop, .blocked(.stillDistributed), .blocked(.readersChanged): true
        default: false
        }
    }

    var message: String {
        switch self {
        case .awaitingStop: "已核对 Magpie 分发。请在 Magpie 停发所选宿主，再复核停发。"
        case .stopped(let readback):
            "已复核停发 · Magpie 名单已移除所选宿主，入口路径已空。剩余名单："
                + (readback.remainingAgents.isEmpty ? "无" : readback.remainingAgents.sorted().joined(separator: "、"))
        case .blocked(let block): block.message
        case .failed(let detail): "交接失败 · \(detail) 请处理后重新核对。"
        }
    }
}

struct ExternalHandoffPreview: Equatable, Sendable {
    let original: SourceAnchor
    let target: ProjectionTarget
    let recordID: MagpieImport.RecordID
    let fingerprint: String
    let entries: [String]
    var relocatedOriginal: MagpieExportReceipt? = nil
    var host: AgentHost { target.host }
    var level: ExposureLevel { target.level }

    private func stillMatches(_ evidence: MagpieImport.OriginalEvidence,
                              originalVerdict: (MagpieImport.OriginalEvidence) -> Original) -> Bool {
        if let relocatedOriginal {
            let export = relocatedOriginal.export
            return export.sourceMatches(evidence) && export.destinationMatches(relocatedOriginal.directory)
        }
        return originalVerdict(evidence) == .verified(original)
    }

    func stopState(_ facts: MagpieImport.Facts, originalVerdict: (MagpieImport.OriginalEvidence) -> Original,
                   disk: ProjectionDisk, approved: EntryReadback?, hasVerifiedProjection: Bool = false) -> HandoffEntryState {
        guard let record = facts.records.first(where: { $0.id == recordID }),
              stillMatches(record.originalEvidence, originalVerdict: originalVerdict) else {
            return .blocked(.unknown("旧库记录或原件已变化。"))
        }
        let list = record.rules.filter {
            $0.origin == .library && ($0.effect == .distributionSetting || $0.effect == .unresolved)
        }
        let listed = list.contains { $0.host == host }
        if listed && approved != nil { return .awaitingStop }
        let remaining = Set(list.compactMap(\.legacyHostName))
        let readers = record.unsupportedReaders(at: target.entryPath)
        if let approved, approved.remainingAgents != remaining || approved.readers != readers {
            return .blocked(.readersChanged)
        }
        if record.command(for: host) != nil { return .blocked(.unsupportedLocation(.command, .personal)) }
        let occupied: Bool
        do {
            occupied = try disk.itemType(URL(fileURLWithPath: target.entryPath)) != nil
        } catch { return .blocked(.unknown(error.localizedDescription)) }
        if listed || (occupied && !hasVerifiedProjection) {
            return .blocked(.stillDistributed(listed: listed, bodyPresent: occupied))
        }
        if let other = facts.entries.first(where: { entry in
            guard entry.hostsByRecord[recordID]?[host]?.reach == .profile else { return false }
            return !hasVerifiedProjection || entry.location.scope != .personal ||
                InstallMagpieReview.path(entry.location.asFoundURL.path) != InstallMagpieReview.path(target.entryPath)
        }) {
            return .blocked(.unknown("仍有入口可供所选宿主读取：\(other.location.asFoundURL.path)。"))
        }
        return .stopped(approved ?? EntryReadback(stoppedAt: Date(), remainingAgents: remaining, readers: readers))
    }
}

extension MagpieImport.Record {
    fileprivate func command(for host: AgentHost) -> MagpieImport.RuleEvidence? {
        rules.first {
            $0.origin == .history && $0.host == host && $0.effect == .routed &&
                $0.evidence.locations.contains { $0.pathExtension == "md" }
        }
    }

    func unsupportedReaders(at entryPath: String) -> MagpieImport.UnsupportedReaders {
        let path = InstallMagpieReview.path(entryPath)
        if let readers = unsupportedReaders.first(where: { InstallMagpieReview.path($0.key.path) == path })?.value { return readers }
        let names = Set(rules.filter { $0.origin == .library && $0.host == nil }.compactMap(\.legacyHostName))
        return .init(unconfirmed: names.sorted().map(MagpieImportReader.HostSkillDirectories.displayName))
    }
}

struct MagpieHandoff {
    struct RegistrationRetry {
        var stop: EntryReadback
        let directory: DiskDirectoryIdentity
        let contents: [String: MagpieExport.Item]

        init?(stop: EntryReadback, path: String) {
            let path = Discovery.resolveCanonical(path)
            guard let directory = DiskDirectoryIdentity(path),
                  let contents = try? MagpieExport.tree(at: URL(fileURLWithPath: path))
            else { return nil }
            self.stop = stop
            self.directory = directory
            self.contents = contents
        }

        func matches(_ path: String) -> Bool {
            Self(stop: stop, path: path).map {
                $0.directory == directory && $0.contents == contents
            } == true
        }
    }

    var registrationRetry: RegistrationRetry? = nil
    let preview: ExternalHandoffPreview?
    private let blockedEntries: [String]
    var readers: MagpieImport.UnsupportedReaders
    var state: HandoffEntryState
    var approval: EntryReadback? = nil

    var entries: [String] {
        (preview?.entries ?? blockedEntries) + readers.unaffected.map { $0 + " · 在名单 · 分发不受本次交接影响" }
    }

    var verifiedStop: EntryReadback? {
        switch state {
        case .stopped(let readback): readback
        case .blocked(.readersChanged): nil
        default: registrationRetry?.stop
        }
    }

    var canConfirm: Bool {
        guard let verifiedStop else { return false }
        return !verifiedStop.readers.needsApproval || approval == verifiedStop
    }

    static func failure(_ target: ProjectionTarget, _ reason: String, _ artifacts: [String]) -> String {
        let detail = artifacts.isEmpty ? "" : "\n未登记的落盘实物：\n" + artifacts.joined(separator: "\n")
        return target.entryPath + " · " + reason + detail
    }

    static func blocked(_ block: HandoffBlock, entries: [String] = [],
                        readers: MagpieImport.UnsupportedReaders = .init()) -> Self {
        Self(preview: nil, blockedEntries: entries, readers: readers, state: .blocked(block))
    }

    static func review(_ choice: TakeoverSelectionPreview, library: URL, facts: MagpieImport.Facts, links: [String: String],
                       original: (MagpieImport.OriginalEvidence) -> Original) -> Self {
        guard let host = choice.host, let path = choice.selectedOriginal else {
            return .blocked(.unknown("请先选择原件与宿主。"))
        }
        if Discovery.contains(path, inCheckout: Discovery.resolveCanonical(library.path)) {
            return .blocked(.originalOnlyInLibrary)
        }
        let unknown = HandoffBlock.unknown("无法核实 Magpie 分发归属。")
        let records = facts.records.filter { record in
            guard case .verified(let anchor) = original(record.originalEvidence) else { return false }
            switch anchor {
            case .folder(_, let skill): return InstallMagpieReview.path(skill.path) == InstallMagpieReview.path(path)
            case .git(let key, let checkout, let relative):
                return key == choice.skillIdentity.sourceKey && relative == choice.skillIdentity.repositoryRelativePath &&
                    InstallMagpieReview.path(checkout.path) == InstallMagpieReview.path(choice.upstreamCheckoutCanonicalPath)
            }
        }
        let candidates = choice.entries.map(\.asFoundPath) + [choice.targetPath].compactMap { $0 }
        let paths = Set(candidates.map(InstallMagpieReview.path))
        if facts.records.contains(where: { record in
            original(record.originalEvidence) == .legacyOnly && facts.entries.contains {
                $0.recordIDs.contains(record.id) && paths.contains(InstallMagpieReview.path($0.location.asFoundURL.path))
            }
        }) { return .blocked(.originalOnlyInLibrary) }
        guard records.count == 1, let record = records.first,
              case .verified(let anchor) = original(record.originalEvidence) else { return .blocked(unknown) }
        let observed = facts.entries.filter { $0.recordIDs.contains(record.id) }
        let rows = observed.map { entry in
            let readers = entry.hostsByRecord[record.id, default: [:]].filter { $0.value.reach == .profile }
            let detail = readers.keys.sorted().map { reader in
                let fact = readers[reader]
                let listed = switch fact?.listed {
                case .known(true): "在名单"
                case .known(false): "不在名单"
                default: "名单待核实"
                }
                let distributed = fact?.authority == .known(.magpie)
                let owner = distributed ? "Magpie 分发" : "归属待核对"
                let selection = reader == host ? "已选" : "未选，" + (distributed ? "继续由 Magpie 分发" : "保留原入口")
                return "\(reader.displayName) · \(listed) · \(owner) · \(selection)"
            }
            return entry.location.asFoundURL.path + "\n" + detail.joined(separator: "\n")
        }
        let readers = choice.targetPath.map(record.unsupportedReaders(at:)) ?? .init()
        if let command = record.command(for: host) {
            let history = command.evidence.locations.map { $0.path + " · " + host.displayName + " · 历史命令，现状待核实" }
            return .blocked(.unsupportedLocation(.command, .personal), entries: rows + history, readers: readers)
        }
        let selected = observed.filter { $0.hostsByRecord[record.id]?[host]?.reach == .profile }
        for entry in selected {
            let location = entry.location
            guard location.scope == .personal, location.kind == .link else {
                return .blocked(.unsupportedLocation(location.kind, location.scope), entries: rows, readers: readers)
            }
            let supported = Set(entry.hostsByRecord.values.flatMap { $0.filter { $0.value.reach == .profile }.keys })
            guard supported == [host], entry.sharedConstraint == .independent || readers.needsApproval else {
                return .blocked(.sharedEntry(paths: [location.asFoundURL.path], constraint: entry.sharedConstraint),
                                entries: rows, readers: readers)
            }
        }
        guard selected.count == 1, let entry = selected.first, let impact = choice.installation,
              let old = choice.entries.first(where: {
                  $0.scope == .personal &&
                  InstallMagpieReview.path($0.asFoundPath) == InstallMagpieReview.path(impact.target.entryPath)
              }),
              old.identity == choice.skillIdentity, old.checkout == choice.upstreamCheckoutCanonicalPath,
              old.canonicalTarget == path, old.involvedHosts == [host],
              let link = links[old.asFoundPath],
              InstallMagpieReview.matches(entry, entry: old, target: path, link: link),
              InstallMagpieReview.distribution(entry, host: host, records: [record.id])?.control == .agentList,
              let fingerprint = Discovery.contentFingerprint(ofSkillAtCanonicalPath: path,
                                                             checkoutBoundary: choice.upstreamCheckoutCanonicalPath)
        else { return .blocked(unknown, entries: rows, readers: readers) }
        let preview = ExternalHandoffPreview(original: anchor, target: impact.target, recordID: record.id,
                                             fingerprint: fingerprint, entries: rows)
        return Self(preview: preview, blockedEntries: [], readers: readers, state: .awaitingStop)
    }
}

extension MagpieHandoff {
    static func reviewRelocated(_ receipt: MagpieExportReceipt, record: MagpieImport.Record,
                                facts: MagpieImport.Facts, target: ProjectionTarget) -> Self {
        let host = target.host
        let export = receipt.export
        let observed = facts.entries.filter { $0.recordIDs.contains(record.id) }
        let rows = observed.map { entry in
            let readers = AgentHost.allCases.filter { entry.hostsByRecord[record.id]?[$0]?.reach == .profile }
            return entry.location.asFoundURL.path + " · " + readers.map(\.displayName).joined(separator: "、")
        }
        let readers = record.unsupportedReaders(at: target.entryPath)
        if record.command(for: host) != nil { return .blocked(.unsupportedLocation(.command, .personal), entries: rows, readers: readers) }
        let selected = observed.filter { $0.hostsByRecord[record.id]?[host]?.reach == .profile }
        for entry in selected {
            let location = entry.location
            guard location.scope == .personal, location.kind == .link else {
                return .blocked(.unsupportedLocation(location.kind, location.scope), entries: rows, readers: readers)
            }
            let supported = Set(entry.hostsByRecord.values.flatMap { $0.filter { $0.value.reach == .profile }.keys })
            guard supported == [host], entry.sharedConstraint == .independent || readers.needsApproval else {
                return .blocked(.sharedEntry(paths: [location.asFoundURL.path], constraint: entry.sharedConstraint),
                                entries: rows, readers: readers)
            }
        }
        let path = export.destination.path
        guard selected.count == 1, let entry = selected.first,
              entry.recordIDs == [record.id],
              entry.location.projectRoots.isEmpty, entry.location.position == nil,
              Discovery.resolveCanonical(entry.location.asFoundURL.deletingLastPathComponent().path) ==
                Discovery.resolveCanonical((target.entryPath as NSString).deletingLastPathComponent),
              entry.location.asFoundURL.lastPathComponent == (target.entryPath as NSString).lastPathComponent,
              case .known(let linkedSource) = entry.target,
              MagpieExport.canonicalURL(linkedSource) == export.source,
              InstallMagpieReview.distribution(entry, host: host, records: [record.id])?.control == .agentList,
              let fingerprint = Discovery.contentFingerprint(ofSkillAtCanonicalPath: path, checkoutBoundary: path)
        else { return .blocked(.unknown("无法核实 Magpie 分发归属。"), entries: rows, readers: readers) }
        let preview = ExternalHandoffPreview(original: .folder(root: export.destination, skill: export.destination),
                                             target: target, recordID: record.id, fingerprint: fingerprint,
                                             entries: rows, relocatedOriginal: receipt)
        return Self(preview: preview, blockedEntries: [], readers: readers, state: .awaitingStop)
    }
}
