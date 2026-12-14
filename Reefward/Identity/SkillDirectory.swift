import Foundation

enum SkillDirectory {
    private struct SourceAccumulator {
        var checkoutsByPath: [String: SkillSourceCheckout] = [:]
        var entriesByIdentity: [SkillIdentity: SkillDirectoryEntry] = [:]
        var skillIdentitiesByCheckoutPath: [String: Set<SkillIdentity>] = [:]
    }

    static func contents(
        from result: ScanResult,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        gitFactsByCheckoutPath: [String: CheckoutGitFacts] = [:],
        mappings: [String: SourceMappingRecord] = [:],
        managedRecords: [ManagedSkillRecord] = [], localSkillPaths: Set<String> = []
    ) -> SkillDirectoryContents {
        var byCanonical: [String: (skill: DiscoveredSkill, installations: [SkillInstallation])] = [:]
        let recordPairs = managedRecords.compactMap { record in
            SkillSourceKey(registryValue: record.skillSourceKey).map { key in
                (SkillIdentity(sourceKey: key, repositoryRelativePath: record.repositoryRelativePath), record)
            }
        }
        let recordsByIdentity = Dictionary(recordPairs, uniquingKeysWith: { first, _ in first })
        let managedIdentitiesByCheckout = Dictionary(grouping: recordPairs, by: { $0.1.upstreamCheckoutCanonicalPath })
            .mapValues { Set($0.map(\.0)) }

        for skill in result.skills {
            let scope: HostSkillScope = skill.origin == .personalSkillRoot ? .personal : .project
            let hosts = HostProfiles.hosts(for: skill.asFoundPath, scope: scope, homeDirectory: homeDirectory)
            let producesInstallation = skill.origin == .personalSkillRoot
                || (skill.origin == .projectScanRoot && !hosts.isEmpty)
            if var existing = byCanonical[skill.canonicalPath] {
                if producesInstallation {
                    existing.installations.append(installation(for: skill, hosts: hosts, scope: scope))
                }
                byCanonical[skill.canonicalPath] = existing
            } else {
                byCanonical[skill.canonicalPath] = (
                    skill: skill,
                    installations: producesInstallation ? [installation(for: skill, hosts: hosts, scope: scope)] : []
                )
            }
        }

        var sourcesByKey: [SkillSourceKey: SourceAccumulator] = [:]
        var unattributedByGroup: [String: (name: String, representativeCanonical: String, installations: [SkillInstallation])] = [:]

        let originalRoots = byCanonical.compactMapValues { value -> String? in
            guard value.skill.managedMarker == nil else { return nil }
            let path = value.skill.canonicalPath
            return localSkillPaths.contains(path) ? path : value.skill.repositoryRootPath
        }
        for (canonicalPath, value) in byCanonical {
            guard let root = originalRoots[canonicalPath] else { continue }
            let key = SkillSourceKey(checkoutPath: root, facts: gitFactsByCheckoutPath[root])
            let relativePath = canonicalPath == root
                ? ""
                : String(canonicalPath.dropFirst(root.count + 1))
            let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: relativePath)
            if value.skill.origin == .managedUpstream,
               let managedIdentities = managedIdentitiesByCheckout[root],
               managedIdentities.contains(where: { $0.repositoryRelativePath == relativePath }),
               !managedIdentities.contains(identity) { continue }
            let installations = value.installations.sorted { $0.asFoundPath < $1.asFoundPath }
            var source = sourcesByKey[key] ?? SourceAccumulator()
            source.checkoutsByPath[root] = SkillSourceCheckout(canonicalPath: root)
            source.skillIdentitiesByCheckoutPath[root, default: []].insert(identity)
            if let existing = source.entriesByIdentity[identity] {
                source.entriesByIdentity[identity] = SkillDirectoryEntry(
                    id: identity,
                    displayName: existing.displayName,
                    canonicalPath: min(existing.canonicalPath, canonicalPath),
                    installations: (existing.installations + installations).sorted { $0.asFoundPath < $1.asFoundPath },
                    managedRecord: existing.managedRecord
                )
            } else {
                source.entriesByIdentity[identity] = SkillDirectoryEntry(
                    id: identity,
                    displayName: value.skill.name,
                    canonicalPath: canonicalPath,
                    installations: installations,
                    managedRecord: recordsByIdentity[identity]
                )
            }
            sourcesByKey[key] = source
        }

        let copyPaths = Set(byCanonical.compactMap { path, value in
            value.skill.repositoryRootPath == nil && value.installations.contains { $0.projectionType == .copy }
                ? path
                : nil
        })
        let candidateRoots = result.candidateSourceRoots.union(result.skills.compactMap(\.repositoryRootPath))
        let discoveredSourceKeys = Set(candidateRoots.map {
            SkillSourceKey(checkoutPath: $0, facts: gitFactsByCheckoutPath[$0])
        })
        let discoveredSkillIdentities = Set(sourcesByKey.values.flatMap { $0.entriesByIdentity.keys })
        var projectionsByPath: [String: SourceMappingProjection] = [:]
        for (path, record) in mappings {
            guard let key = SkillSourceKey(registryValue: record.skillSourceKey) else { continue }
            let identity = SkillIdentity(sourceKey: key, repositoryRelativePath: record.repositoryRelativePath)
            projectionsByPath[path] = SourceMappingProjection(
                installationCanonicalPath: path,
                targetIdentity: identity,
                validity: SourceMappingEvaluator.evaluate(
                    installationCanonicalPath: path,
                    targetIdentity: identity,
                    scanOutcome: result.outcome,
                    copyInstallationPaths: copyPaths,
                    discoveredSourceKeys: discoveredSourceKeys,
                    discoveredSkillIdentities: discoveredSkillIdentities
                )
            )
        }

        for (canonicalPath, value) in byCanonical
        where originalRoots[canonicalPath] == nil {
            let projection = projectionsByPath[canonicalPath]
            let installations = value.installations
                .map { $0.projectionType == .copy ? installation($0, sourceMapping: projection) : $0 }
                .sorted { $0.asFoundPath < $1.asFoundPath }

            let target: SkillIdentity?
            if let marker = value.skill.managedMarker {
                let identity = managedIdentity(for: marker)
                let checkout = marker.upstreamCheckoutCanonicalPath
                if let identity, let checkout,
                   sourcesByKey[identity.sourceKey]?.skillIdentitiesByCheckoutPath[checkout]?.contains(identity) == true {
                    target = identity
                } else if let identity, let record = recordsByIdentity[identity],
                          record.upstreamCheckoutCanonicalPath == checkout,
                          record.directorySlug == (value.skill.asFoundPath as NSString).lastPathComponent,
                          installations.contains(where: { $0.scope == .personal && $0.hosts == [marker.host] }) {
                    continue
                } else {
                    target = nil
                }
            } else {
                target = projection?.validity == .valid ? projection?.targetIdentity : nil
            }

            if let target, var source = sourcesByKey[target.sourceKey],
               let entry = source.entriesByIdentity[target] {
                source.entriesByIdentity[target] = SkillDirectoryEntry(
                    id: entry.id,
                    displayName: entry.displayName,
                    canonicalPath: entry.canonicalPath,
                    installations: (entry.installations + installations).sorted { $0.asFoundPath < $1.asFoundPath },
                    managedRecord: entry.managedRecord
                )
                sourcesByKey[target.sourceKey] = source
            } else {
                let mergeable = !installations.isEmpty
                let groupKey = (mergeable ? value.skill.contentFingerprint : nil).map { "sha256:" + $0 } ?? canonicalPath
                if var group = unattributedByGroup[groupKey] {
                    group.installations.append(contentsOf: installations)
                    group.representativeCanonical = min(group.representativeCanonical, canonicalPath)
                    unattributedByGroup[groupKey] = group
                } else {
                    unattributedByGroup[groupKey] = (
                        name: value.skill.name,
                        representativeCanonical: canonicalPath,
                        installations: installations
                    )
                }
            }
        }

        let sources = sourcesByKey.map { key, source in
            SkillSourceItem(
                id: key,
                displayName: (key.displayString as NSString).lastPathComponent,
                skills: source.entriesByIdentity.values.sorted {
                    $0.id.repositoryRelativePath != $1.id.repositoryRelativePath
                        ? $0.id.repositoryRelativePath < $1.id.repositoryRelativePath
                        : $0.displayName < $1.displayName
                },
                checkouts: source.checkoutsByPath.values.sorted { $0.canonicalPath < $1.canonicalPath },
                checkoutSkillInventories: source.skillIdentitiesByCheckoutPath.map { path, identities in
                    CheckoutSkillInventory(
                        checkoutCanonicalPath: path,
                        skillIdentities: identities.sorted {
                            $0.repositoryRelativePath < $1.repositoryRelativePath
                        }
                    )
                }.sorted { $0.checkoutCanonicalPath < $1.checkoutCanonicalPath }
            )
        }
        .sorted {
            $0.displayName != $1.displayName
                ? $0.displayName < $1.displayName
                : $0.id.displayString < $1.id.displayString
        }

        let unattributed = unattributedByGroup.map { groupKey, group in
            UnattributedInstallationItem(
                id: groupKey,
                displayName: group.name,
                canonicalPath: group.representativeCanonical,
                installations: group.installations.sorted { $0.asFoundPath < $1.asFoundPath }
            )
        }
        .sorted {
            $0.displayName != $1.displayName
                ? $0.displayName < $1.displayName
                : $0.id < $1.id
        }

        return SkillDirectoryContents(
            sources: sources,
            unattributedInstallations: unattributed,
            mappingTargets: sources.flatMap(\.skills),
            invalidMappings: projectionsByPath.values
                .filter { if case .invalid = $0.validity { return true }; return false }
                .sorted { $0.installationCanonicalPath < $1.installationCanonicalPath }
        )
    }

    private static func managedIdentity(for marker: ManagedOwnershipMarker) -> SkillIdentity? {
        guard let keyValue = marker.skillSourceKey, let key = SkillSourceKey(registryValue: keyValue),
              let relative = marker.repositoryRelativePath else {
            return nil
        }
        return SkillIdentity(sourceKey: key, repositoryRelativePath: relative)
    }

    private static func installation(
        for skill: DiscoveredSkill,
        hosts: Set<AgentHost>,
        scope: HostSkillScope
    ) -> SkillInstallation {
        SkillInstallation(
            asFoundPath: skill.asFoundPath,
            canonicalPath: skill.canonicalPath,
            hosts: hosts,
            scope: scope,
            projectionType: projectionType(of: skill),
            sourceMapping: nil
        )
    }

    private static func installation(
        _ installation: SkillInstallation,
        sourceMapping: SourceMappingProjection?
    ) -> SkillInstallation {
        SkillInstallation(
            asFoundPath: installation.asFoundPath,
            canonicalPath: installation.canonicalPath,
            hosts: installation.hosts,
            scope: installation.scope,
            projectionType: installation.projectionType,
            sourceMapping: sourceMapping
        )
    }

    /// L4 IN: `asFoundPath` 保留发现入口形式，`canonicalPath` 已完全解析；`repositoryRootPath` 表示工作树归因。
    /// OUT: `/var` 与 `/private/var` 系统别名视为同一路径；其他路径差异保持软链接投影。
    /// INVARIANT: 系统路径别名不得伪造软链接，真实 Skill 软链接不得降级为仓库本体或复制。
    /// TEST: repo://ReefwardTests/IdentityTests.swift `testContentsAggregatesInstallationsAcrossRootsForSameSkill`。
    private static func projectionType(of skill: DiscoveredSkill) -> ProjectionType {
        if skill.managedMarker?.kind == .skillProjection { return .managed }
        let expanded = (skill.asFoundPath as NSString).expandingTildeInPath
        // macOS runner 可能以 /var 暴露路径，而 Canonical Path 使用同一目录的 /private/var 形式。
        // 只归一该系统别名；解析任意 as-found 软链接会抹掉 Projection Type 事实。
        let usesVarAlias = expanded == "/var" || expanded.hasPrefix("/var/")
        let matchesCanonicalPath = expanded == skill.canonicalPath
            || (usesVarAlias && "/private\(expanded)" == skill.canonicalPath)
        if !matchesCanonicalPath { return .symlink }
        return skill.repositoryRootPath != nil ? .repositorySelf : .copy
    }
}
