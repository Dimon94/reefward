import Darwin
import Foundation

struct CCSwitchTakeoverProvider: TakeoverProvider {
    let id: TakeoverProviderID = .ccSwitch

    static func skillsRoot(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(".cc-switch/skills", isDirectory: true)
    }

    static func hostSkillDirectory(for host: AgentHost, homeDirectory: URL) -> URL {
        switch host {
        case .claude:
            return homeDirectory.appendingPathComponent(".claude/skills", isDirectory: true)
        case .codex:
            return homeDirectory.appendingPathComponent(".codex/skills", isDirectory: true)
        case .pi:
            return homeDirectory.appendingPathComponent(".pi/agent/skills", isDirectory: true)
        case .antigravity:
            return homeDirectory.appendingPathComponent(".gemini/config/skills", isDirectory: true)
        }
    }

    private struct MasterSkill {
        let name: String
        let url: URL
        let canonicalPath: String
        let sha256: String
        let defaultLevel: ExposureLevel
    }

    func detect(homeDirectory: URL, installedHosts: [AgentHost]) -> TakeoverDetectedInventory {
        let fm = FileManager.default
        let masterRoot = Self.skillsRoot(homeDirectory: homeDirectory)
        var masterIsDir: ObjCBool = false
        guard fm.fileExists(atPath: masterRoot.path, isDirectory: &masterIsDir), masterIsDir.boolValue else {
            return TakeoverDetectedInventory(
                providerID: .ccSwitch,
                libraryRoot: masterRoot,
                skills: [],
                skippedSkills: []
            )
        }

        let canonicalMasterRoot = Discovery.resolveCanonical(masterRoot.path)
        let masterChildren = (try? fm.contentsOfDirectory(
            at: masterRoot,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []

        var mastersByName: [String: MasterSkill] = [:]
        var mastersByCanonicalPath: [String: MasterSkill] = [:]
        for child in masterChildren.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            if name.hasPrefix(".") { continue }
            var childIsDir: ObjCBool = false
            guard fm.fileExists(atPath: child.path, isDirectory: &childIsDir), childIsDir.boolValue else {
                continue
            }
            let skillMD = child.appendingPathComponent("SKILL.md").path
            guard fm.fileExists(atPath: skillMD) else { continue }
            let canonicalPath = Discovery.resolveCanonical(child.path)
            guard let sha256 = try? TakeoverContentHash.contentHash(of: child) else { continue }
            let defaultLevel = TakeoverContentHash.inferDefaultLevel(skillDirectory: child)
            let master = MasterSkill(
                name: name,
                url: child,
                canonicalPath: canonicalPath,
                sha256: sha256,
                defaultLevel: defaultLevel
            )
            mastersByName[name] = master
            mastersByCanonicalPath[canonicalPath] = master
        }

        guard !mastersByName.isEmpty else {
            return TakeoverDetectedInventory(
                providerID: .ccSwitch,
                libraryRoot: masterRoot,
                skills: [],
                skippedSkills: []
            )
        }

        let installedSet = Set(installedHosts)
        let targetHosts = AgentHost.allCases.filter { installedSet.contains($0) }
        var entriesBySkillName: [String: [TakeoverHostEntryRecord]] = [:]
        var skipped: [TakeoverSkippedSkill] = []

        for host in targetHosts {
            let hostDir = Self.hostSkillDirectory(for: host, homeDirectory: homeDirectory)
            var hostDirIsDir: ObjCBool = false
            guard fm.fileExists(atPath: hostDir.path, isDirectory: &hostDirIsDir), hostDirIsDir.boolValue else {
                continue
            }
            let children = (try? fm.contentsOfDirectory(
                at: hostDir,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []

            for entryURL in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let entryName = entryURL.lastPathComponent
                if entryName.hasPrefix(".") { continue }
                var info = stat()
                guard lstat(entryURL.path, &info) == 0 else { continue }
                let mode = info.st_mode & S_IFMT

                if mode == S_IFLNK {
                    guard let rawDest = try? fm.destinationOfSymbolicLink(atPath: entryURL.path) else {
                        if mastersByName[entryName] != nil {
                            skipped.append(TakeoverSkippedSkill(
                                skillName: entryName,
                                host: host,
                                entryPath: entryURL.path,
                                reason: "无法读取软链接目标，已跳过"
                            ))
                        }
                        continue
                    }
                    let resolvedDest = Self.resolveSymlinkDestination(rawDest, relativeTo: hostDir)
                    if TakeoverContentHash.isInsidePath(resolvedDest, root: canonicalMasterRoot),
                       let master = mastersByCanonicalPath[resolvedDest] ?? mastersByName[entryName] {
                        let record = TakeoverHostEntryRecord(
                            host: host,
                            entryPath: entryURL.path,
                            topology: .symlink(destination: rawDest)
                        )
                        entriesBySkillName[master.name, default: []].append(record)
                    } else if mastersByName[entryName] != nil {
                        skipped.append(TakeoverSkippedSkill(
                            skillName: entryName,
                            host: host,
                            entryPath: entryURL.path,
                            reason: "软链接指向 CC Switch 目录之外，已跳过"
                        ))
                    }
                } else if mode == S_IFDIR {
                    let markerPath = entryURL.appendingPathComponent(ManagedOwnershipMarker.fileName).path
                    if fm.fileExists(atPath: markerPath) {
                        continue
                    }
                    guard let master = mastersByName[entryName] else { continue }
                    if let entryHash = try? TakeoverContentHash.contentHash(of: entryURL),
                       entryHash == master.sha256 {
                        let record = TakeoverHostEntryRecord(
                            host: host,
                            entryPath: entryURL.path,
                            topology: .copiedDirectory(sha256: entryHash)
                        )
                        entriesBySkillName[master.name, default: []].append(record)
                    } else {
                        skipped.append(TakeoverSkippedSkill(
                            skillName: entryName,
                            host: host,
                            entryPath: entryURL.path,
                            reason: "目录内容与 CC Switch 原件不一致，已跳过"
                        ))
                    }
                }
            }
        }

        var detected: [TakeoverDetectedSkill] = []
        for name in entriesBySkillName.keys.sorted() {
            guard let master = mastersByName[name],
                  let hostEntries = entriesBySkillName[name],
                  !hostEntries.isEmpty else { continue }
            let hostSet = Set(hostEntries.map(\.host))
            let orderedHosts = AgentHost.allCases.filter { hostSet.contains($0) }
            let agentNames = orderedHosts.map(\.rawValue)
            detected.append(TakeoverDetectedSkill(
                name: master.name,
                originalSourcePath: master.canonicalPath,
                isInsideProviderLibrary: true,
                originalAgents: agentNames,
                revokedAgentNames: agentNames,
                revokedHosts: orderedHosts,
                remainingAgents: [],
                defaultLevel: master.defaultLevel,
                hostEntries: hostEntries
            ))
        }

        return TakeoverDetectedInventory(
            providerID: .ccSwitch,
            libraryRoot: masterRoot,
            skills: detected,
            skippedSkills: skipped
        )
    }

    func needsRelocation(originalPath: String, homeDirectory: URL) -> Bool {
        let canonicalMasterRoot = Discovery.resolveCanonical(Self.skillsRoot(homeDirectory: homeDirectory).path)
        return TakeoverContentHash.isInsidePath(originalPath, root: canonicalMasterRoot)
            || TakeoverContentHash.isInsideAnyPersonalHostRoot(originalPath, homeDirectory: homeDirectory)
    }

    func revokeLegacy(record: inout TakeoverSkillRecord, homeDirectory: URL) async throws {
        let fm = FileManager.default
        let canonicalMasterRoot = Discovery.resolveCanonical(Self.skillsRoot(homeDirectory: homeDirectory).path)
        for entry in record.hostEntries ?? [] {
            var info = stat()
            guard lstat(entry.entryPath, &info) == 0 else { continue }
            let mode = info.st_mode & S_IFMT
            switch entry.topology {
            case .symlink(let expectedDestination):
                guard mode == S_IFLNK,
                      let currentDest = try? fm.destinationOfSymbolicLink(atPath: entry.entryPath) else {
                    throw TakeoverError.legacyEntryRemains(host: entry.host, path: entry.entryPath)
                }
                let hostDir = URL(fileURLWithPath: entry.entryPath).deletingLastPathComponent()
                let resolvedCurrent = Self.resolveSymlinkDestination(currentDest, relativeTo: hostDir)
                guard currentDest == expectedDestination
                        || TakeoverContentHash.isInsidePath(resolvedCurrent, root: canonicalMasterRoot) else {
                    throw TakeoverError.legacyEntryRemains(host: entry.host, path: entry.entryPath)
                }
                try fm.removeItem(atPath: entry.entryPath)
            case .copiedDirectory(let expectedSHA256):
                guard mode == S_IFDIR,
                      let currentHash = try? TakeoverContentHash.contentHash(of: URL(fileURLWithPath: entry.entryPath, isDirectory: true)),
                      currentHash == expectedSHA256 else {
                    throw TakeoverError.legacyEntryRemains(host: entry.host, path: entry.entryPath)
                }
                try fm.removeItem(atPath: entry.entryPath)
            }
            var afterInfo = stat()
            if lstat(entry.entryPath, &afterInfo) == 0 {
                throw TakeoverError.legacyEntryRemains(host: entry.host, path: entry.entryPath)
            }
        }
    }

    func restoreLegacy(record: TakeoverSkillRecord, homeDirectory: URL) async throws {
        let fm = FileManager.default
        for entry in record.hostEntries ?? [] {
            let entryURL = URL(fileURLWithPath: entry.entryPath)
            let parentDir = entryURL.deletingLastPathComponent()
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            var existingInfo = stat()
            if lstat(entry.entryPath, &existingInfo) == 0 {
                try fm.removeItem(atPath: entry.entryPath)
            }
            switch entry.topology {
            case .symlink(let destination):
                try fm.createSymbolicLink(atPath: entry.entryPath, withDestinationPath: destination)
            case .copiedDirectory(let expectedSHA256):
                guard let backupPath = record.backupSourcePath,
                      fm.fileExists(atPath: backupPath) else {
                    throw TakeoverError.backupMissing(record.skillName)
                }
                try fm.copyItem(at: URL(fileURLWithPath: backupPath, isDirectory: true), to: entryURL)
                guard try TakeoverContentHash.contentHash(of: entryURL) == expectedSHA256 else {
                    throw TakeoverError.hashMismatch(record.skillName)
                }
            }
        }
    }

    private static func resolveSymlinkDestination(_ rawDestination: String, relativeTo parentDirectory: URL) -> String {
        if rawDestination.hasPrefix("/") {
            return Discovery.resolveCanonical(rawDestination)
        }
        let combined = parentDirectory.appendingPathComponent(rawDestination).standardizedFileURL.path
        return Discovery.resolveCanonical(combined)
    }
}
