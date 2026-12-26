import Foundation

private extension TargetChoice {
    var batchLevel: ExposureLevel? {
        switch self {
        case .unselected: nil
        case .disabled: .disabled
        case .enabled(let level): level
        }
    }
}

struct TakeoverSelectionPreview: Equatable, Sendable {
    let skillIdentity: SkillIdentity
    let upstreamCheckoutCanonicalPath: String
    let directorySlug: String
    let originalChoices: [String]
    let originalDirectory: DiskDirectoryIdentity?
    let selectedOriginal: String?
    let host: AgentHost?
    let level: ExposureLevel
    var targetPath: String?
    var desired: DesiredManagedSkill?
    var installation: InstallationImpact?
    var entries: [EntryImpact] = []
    var issue: String?
}

struct BatchExposurePreview: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let identity: SkillIdentity
        let name: String
        let host: AgentHost
        let previous: ExposureLevel?
        let level: ExposureLevel
        var installation: InstallationImpact?
        var withdrawal: WithdrawalPlan?
        var path: String?
        var issue: String?
    }

    let id = UUID()
    let choices: [SkillIdentity: [AgentHost: TargetChoice]]
    let rows: [Row]
    let retainedRowsByHost: [AgentHost: [SkillIndexRow]]
    var eligible: [Row] { rows.filter { $0.issue == nil && ($0.installation != nil || $0.withdrawal != nil) } }
}

enum LibrarySelection {
    static func takeover(
        for identity: SkillIdentity, original: String?, host: AgentHost?, level: ExposureLevel?,
        readModel: SkillReadModel, homeDirectory: URL, projectionReconciler: any ProjectionReconciling
    ) -> TakeoverSelectionPreview? {
        guard let entry = readModel.skillEntry(for: identity) else { return nil }
        let known = readModel.entryInventory.originals.filter { $0.identity == identity && $0.isAvailable }
        let paths = Set(known.map(\.path)).sorted()
        let path = original ?? (paths.count == 1 ? paths.first : nil)
        let target = known.first { $0.path == path }
        let slug = ((path ?? entry.canonicalPath) as NSString).lastPathComponent
        var preview = TakeoverSelectionPreview(
            skillIdentity: identity, upstreamCheckoutCanonicalPath: target?.checkout ?? "", directorySlug: slug,
            originalChoices: paths, originalDirectory: path.flatMap(DiskDirectoryIdentity.init), selectedOriginal: path,
            host: host, level: level ?? .defaultManaged
        )
        guard let path, let target, let directory = preview.originalDirectory else {
            if paths.count < 2 { preview.issue = "无法核实接管原件。请恢复原件或核对来源绑定后重查。" }
            return preview
        }
        let installationPaths = Set(entry.installations.filter {
            $0.canonicalPath == path || ($0.isManuallyMapped && paths.count == 1)
        }.map(\.asFoundPath))
        preview.entries = readModel.entryInventory.entries.filter {
            !$0.isExpectedPath && ($0.canonicalTarget == path || installationPaths.contains($0.asFoundPath))
        }
        guard let host else { return preview }
        let level = level ?? .defaultManaged
        let disk = ProjectionDisk(home: homeDirectory, checkoutPaths: [target.checkout])
        guard level != .disabled, let root = disk.roots[host], ProjectionDisk.isValidSlug(slug) else { return preview }
        let skill = DesiredManagedSkill(
            identity: identity, upstreamCheckoutCanonicalPath: target.checkout, upstreamSkillCanonicalPath: path,
            directorySlug: slug, levelsByHost: [host: level], actualSourceKey: identity.sourceKey, confirmedSharedLinks: [],
            localDirectory: readModel.projectScanRoots.first { $0.canonicalPath == path }?.localSkillDirectory
        )
        guard disk.upstreamCheckout(for: skill) == target.checkout, DiskDirectoryIdentity(path) == directory else {
            preview.issue = "原件已变化。请恢复登记路径后重查。"
            return preview
        }
        preview.desired = skill
        let projection = ProjectionDisk.target(for: skill, host: host, root: root)
        preview.targetPath = projection.entryPath
        let destination = URL(fileURLWithPath: projection.entryPath)
        do {
            if try disk.itemType(destination) == .typeSymbolicLink,
               let old = preview.entries.first(where: {
                   $0.scope == .personal &&
                       InstallMagpieReview.path($0.asFoundPath) == InstallMagpieReview.path(projection.entryPath) &&
                       $0.canonicalTarget == path && $0.involvedHosts == [host] &&
                       !$0.hostImpacts.contains { impact in
                           switch impact.authority {
                           case .verified(.external), .conflict: true
                           default: false
                           }
                       }
               }),
               let link = try disk.sharedLink(at: destination.path, pointingTo: path) {
                try disk.checkDirectoryPath(root)
                try disk.checkOutsideCheckouts(destination)
                let rule = level != .indexed ? nil : HostProfiles.all.first { $0.host == host }.flatMap {
                    DiscoveryRuleImpact(profile: $0, home: homeDirectory)
                }
                preview.installation = InstallationImpact(
                    target: projection, projectionIdentity: nil,
                    indexMode: readModel.indexHealthByHost[host]?.requestedMode ?? .catalog,
                    indexPath: root.appendingPathComponent(ProjectionDisk.indexName).path,
                    rule: rule, preservedEntries: preview.entries.filter { $0.asFoundPath != old.asFoundPath },
                    replacedLink: link
                )
            } else {
                preview.installation = try projectionReconciler.previewInstallation(
                    skill, host: host, mode: readModel.indexHealthByHost[host]?.requestedMode ?? .catalog,
                    preserves: preview.entries, maintainsRule: level == .indexed, homeDirectory: homeDirectory
                )
            }
        } catch {
            preview.issue = "\(projection.entryPath) · \(error.localizedDescription)"
        }
        return preview
    }

    static func batch(
        _ choices: [SkillIdentity: [AgentHost: TargetChoice]], desired: [DesiredManagedSkill],
        modes: [AgentHost: SkillIndexMode], readModel: SkillReadModel, homeDirectory: URL,
        projectionReconciler: any ProjectionReconciling, planExit: (SkillIdentity, AgentHost) throws -> WithdrawalPlan,
        exitBlocker: (WithdrawalPlan) -> String?
    ) -> BatchExposurePreview {
        let disk = ProjectionDisk(home: homeDirectory, checkoutPaths: desired.map(\.upstreamCheckoutCanonicalPath))
        var rows: [BatchExposurePreview.Row] = []
        for identity in choices.keys.sorted(by: { $0.sourceKey.registryValue + "/" + $0.repositoryRelativePath <
                                                 $1.sourceKey.registryValue + "/" + $1.repositoryRelativePath }) {
            for (host, choice) in choices[identity, default: [:]].sorted(by: { $0.key < $1.key }) where choice != .unselected {
                guard let level = choice.batchLevel else { continue }
                var row = BatchExposurePreview.Row(
                    identity: identity, name: readModel.managedSkill(for: identity)?.displayName ?? identity.repositoryRelativePath,
                    host: host, previous: desired.first { $0.identity == identity }?.levelsByHost[host], level: level
                )
                guard row.previous != level else { continue }
                do {
                    if level == .disabled {
                        guard row.previous != nil else { continue }
                        let plan = try planExit(identity, host)
                        row.withdrawal = plan
                        row.issue = exitBlocker(plan)
                    } else if var skill = desired.first(where: { $0.identity == identity }) {
                        skill.levelsByHost[host] = level
                        let impact = try projectionReconciler.previewInstallation(
                            skill, host: host, mode: modes[host, default: .catalog], preserves: [],
                            maintainsRule: level == .indexed || row.previous == .indexed, homeDirectory: homeDirectory
                        )
                        row.path = impact.target.entryPath
                        try disk.validateExposureChange(skill, target: impact.target)
                        row.installation = impact
                    } else {
                        row.issue = "接管原件不可用。恢复原件后重查。"
                    }
                } catch let blocked as ProjectionDisk.Blocked {
                    row.issue = HostProjectionConflict(skillIdentity: identity, host: host,
                        targetPath: blocked.path?.path ?? row.path ?? "", reason: blocked.reason).localizedDescription
                } catch {
                    row.issue = error.localizedDescription
                }
                rows.append(row)
            }
        }
        let validation = validateBatchHostImpacts(
            rows.filter { $0.issue == nil }.compactMap(\.installation),
            desired: desired,
            homeDirectory: homeDirectory,
            checkoutPaths: desired.map(\.upstreamCheckoutCanonicalPath)
        )
        for index in rows.indices {
            if let path = rows[index].path, validation.duplicateEntryPaths.contains(path) {
                rows[index].issue = "多个选择指向同一个宿主路径。请只选择其中一个技能。"
            } else if let error = validation.indexErrorsByHost[rows[index].host],
                      rows[index].installation != nil && rows[index].issue == nil {
                rows[index].issue = error
            }
        }
        return BatchExposurePreview(choices: choices, rows: rows, retainedRowsByHost: validation.retainedRowsByHost)
    }

    struct BatchHostValidation: Equatable, Sendable {
        let duplicateEntryPaths: Set<String>
        let retainedRowsByHost: [AgentHost: [SkillIndexRow]]
        let indexErrorsByHost: [AgentHost: String]
    }

    static func validateBatchHostImpacts(
        _ impacts: [InstallationImpact],
        desired: [DesiredManagedSkill],
        homeDirectory: URL,
        checkoutPaths: [String]
    ) -> BatchHostValidation {
        let paths = Dictionary(grouping: impacts.map(\.target.entryPath), by: { $0 })
        let duplicates = Set(paths.filter { $0.value.count > 1 }.keys)
        let nonDuplicateImpacts = impacts.filter { !duplicates.contains($0.target.entryPath) }
        let disk = ProjectionDisk(home: homeDirectory, checkoutPaths: checkoutPaths)
        let installsByHost = Dictionary(grouping: nonDuplicateImpacts) { $0.target.host }
        var retainedRows: [AgentHost: [SkillIndexRow]] = [:]
        var indexErrors: [AgentHost: String] = [:]
        for (host, hostImpacts) in installsByHost {
            do {
                retainedRows[host] = try disk.validateScopedIndex(for: host, impacts: hostImpacts, desired: desired)
            } catch {
                indexErrors[host] = "\(hostImpacts[0].indexPath) · \(error.localizedDescription)"
            }
        }
        return BatchHostValidation(
            duplicateEntryPaths: duplicates,
            retainedRowsByHost: retainedRows,
            indexErrorsByHost: indexErrors
        )
    }
}
