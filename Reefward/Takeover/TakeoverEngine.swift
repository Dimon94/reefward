import CryptoKit
import Darwin
import Foundation

enum TakeoverProviderID: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case magpie
    case ccSwitch = "cc-switch"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .magpie: return "Magpie"
        case .ccSwitch: return "CC Switch"
        }
    }

    var badgeText: String {
        switch self {
        case .magpie: return "M"
        case .ccSwitch: return "CC"
        }
    }

    var journalFileName: String {
        switch self {
        case .magpie: return "magpie-takeover-journal.json"
        case .ccSwitch: return "cc-switch-takeover-journal.json"
        }
    }
}

enum TakeoverError: LocalizedError, Equatable, Sendable {
    case cliNotFound
    case cliFailed(command: String, exitCode: Int32, stderr: String)
    case originalMissing(String)
    case hashMismatch(String)
    case legacyEntryRemains(host: AgentHost, path: String)
    case backupMissing(String)
    case interrupted(String, TakeoverCheckpoint)

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "未找到 Magpie 命令行工具。"
        case .cliFailed(let command, let exitCode, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "Magpie 命令执行失败（\(command)，退出码 \(exitCode)）。"
                : "Magpie 命令执行失败（\(command)，退出码 \(exitCode)）：\(detail)"
        case .originalMissing(let name):
            return "\(name) 找不到原文件。"
        case .hashMismatch(let name):
            return "\(name) 复制后的内容校验不一致。"
        case .legacyEntryRemains(let host, let path):
            return "\(host.displayName) 旧入口仍存在：\(path)"
        case .backupMissing(let name):
            return "找不到 \(name) 的备份文件，无法撤销。"
        case .interrupted(let name, let checkpoint):
            return "接管 \(name) 在 \(checkpoint.rawValue) 前中断。"
        }
    }
}

enum TakeoverSkillPhase: String, Codable, Equatable, Sendable {
    case planned
    case originalSecured
    case legacyRevoked
    case projectionInstalled
    case completed
    case failed
    case undone

    var displayLabel: String {
        switch self {
        case .planned: return "等待开始"
        case .originalSecured: return "已备份原文件，尚未撤销旧分发"
        case .legacyRevoked: return "已撤销旧分发，尚未安装新投影与登记"
        case .projectionInstalled: return "已安装新投影，尚未保存登记"
        case .completed: return "已完成"
        case .failed: return "未接管"
        case .undone: return "已撤销"
        }
    }

    var isInFlightIncomplete: Bool {
        switch self {
        case .originalSecured, .legacyRevoked, .projectionInstalled: return true
        default: return false
        }
    }
}

enum TakeoverBatchStatus: String, Codable, Equatable, Sendable {
    case running
    case completed
    case interrupted
    case undone
}

enum TakeoverCheckpoint: String, Codable, Equatable, Sendable, CaseIterable {
    case beforeOriginalCopy
    case beforeLegacyRevoke
    case beforeProjectionInstall
    case beforeRegistrySave
}

enum TakeoverHostEntryTopology: Codable, Equatable, Sendable {
    case symlink(destination: String)
    case copiedDirectory(sha256: String)
}

struct TakeoverHostEntryRecord: Codable, Equatable, Sendable {
    let host: AgentHost
    let entryPath: String
    let topology: TakeoverHostEntryTopology
}

struct TakeoverSkippedSkill: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(skillName)|\(host?.rawValue ?? "")|\(entryPath)" }
    let skillName: String
    let host: AgentHost?
    let entryPath: String
    let reason: String
}

struct TakeoverSkillRecord: Identifiable, Codable, Equatable, Sendable {
    var id: String { skillName }
    let skillName: String
    var phase: TakeoverSkillPhase
    var originalSourcePath: String?
    var relocatedSourcePath: String?
    var backupSourcePath: String?
    var originalContentSHA256: String?
    let originalAgents: [String]
    let revokedAgentNames: [String]
    let revokedHosts: [AgentHost]
    let remainingAgents: [String]
    var wasRemovedFromMagpie: Bool
    let defaultLevel: ExposureLevel
    var managedSourceKey: String?
    var managedRelativePath: String?
    var failureReason: String?
    var hostEntries: [TakeoverHostEntryRecord]?

    var effectiveSourcePath: String? {
        relocatedSourcePath ?? originalSourcePath
    }
}

struct TakeoverBatchJournal: Codable, Equatable, Sendable {
    let batchID: String
    let toolName: String
    let createdAt: Date
    var updatedAt: Date
    let backupDirectory: String
    var status: TakeoverBatchStatus
    var skills: [TakeoverSkillRecord]
    var skippedSkills: [TakeoverSkippedSkill]?

    var completedCount: Int {
        skills.filter { $0.phase == .completed }.count
    }

    var failedSkills: [TakeoverSkillRecord] {
        skills.filter { $0.phase == .failed }
    }

    var allSkippedSkills: [TakeoverSkippedSkill] {
        skippedSkills ?? []
    }

    var incompleteSkills: [TakeoverSkillRecord] {
        skills.filter { $0.phase == .planned || $0.phase.isInFlightIncomplete }
    }

    var canUndo: Bool {
        guard status == .completed || status == .interrupted else { return false }
        return skills.contains {
            $0.phase == .completed || $0.phase == .projectionInstalled || $0.phase == .legacyRevoked || $0.phase == .originalSecured
        }
    }
}

struct TakeoverDetectedSkill: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let originalSourcePath: String?
    let isInsideProviderLibrary: Bool
    let originalAgents: [String]
    let revokedAgentNames: [String]
    let revokedHosts: [AgentHost]
    let remainingAgents: [String]
    let defaultLevel: ExposureLevel
    let hostEntries: [TakeoverHostEntryRecord]

    init(
        name: String,
        originalSourcePath: String?,
        isInsideProviderLibrary: Bool,
        originalAgents: [String],
        revokedAgentNames: [String],
        revokedHosts: [AgentHost],
        remainingAgents: [String],
        defaultLevel: ExposureLevel,
        hostEntries: [TakeoverHostEntryRecord] = []
    ) {
        self.name = name
        self.originalSourcePath = originalSourcePath
        self.isInsideProviderLibrary = isInsideProviderLibrary
        self.originalAgents = originalAgents
        self.revokedAgentNames = revokedAgentNames
        self.revokedHosts = revokedHosts
        self.remainingAgents = remainingAgents
        self.defaultLevel = defaultLevel
        self.hostEntries = hostEntries
    }

    var isInsideMagpieLibrary: Bool { isInsideProviderLibrary }
}

struct TakeoverDetectedInventory: Equatable, Sendable {
    let providerID: TakeoverProviderID
    let libraryRoot: URL
    let skills: [TakeoverDetectedSkill]
    let skippedSkills: [TakeoverSkippedSkill]

    init(
        providerID: TakeoverProviderID = .magpie,
        libraryRoot: URL,
        skills: [TakeoverDetectedSkill],
        skippedSkills: [TakeoverSkippedSkill] = []
    ) {
        self.providerID = providerID
        self.libraryRoot = libraryRoot
        self.skills = skills
        self.skippedSkills = skippedSkills
    }

    var actionableCount: Int { skills.count }
    var isEmpty: Bool { skills.isEmpty }
}

struct TakeoverProviderState: Equatable, Sendable {
    let providerID: TakeoverProviderID
    var inventory: TakeoverDetectedInventory
    var journal: TakeoverBatchJournal?
    var isRunning = false
    var bannerDismissed = false
    var error: String?

    var completedCount: Int {
        journal?.completedCount ?? 0
    }

    var totalCount: Int {
        journal?.skills.count ?? inventory.actionableCount
    }

    var showsBanner: Bool {
        if isRunning { return true }
        if journal?.status == .interrupted { return true }
        return !bannerDismissed && !inventory.isEmpty
    }

    var showsSettingsAction: Bool {
        isRunning
            || journal?.status == .interrupted
            || !inventory.isEmpty
            || journal?.canUndo == true
    }

    static func empty(for providerID: TakeoverProviderID) -> TakeoverProviderState {
        TakeoverProviderState(
            providerID: providerID,
            inventory: TakeoverDetectedInventory(
                providerID: providerID,
                libraryRoot: URL(fileURLWithPath: "/"),
                skills: []
            )
        )
    }
}

struct TakeoverToastState: Equatable, Sendable {
    let providerID: TakeoverProviderID
    let message: String
}

enum TakeoverContentHash {
    static func inferDefaultLevel(skillDirectory: URL) -> ExposureLevel {
        let skillMD = skillDirectory.appendingPathComponent("SKILL.md")
        guard let text = try? String(contentsOf: skillMD, encoding: .utf8) else { return .indexed }
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return .indexed }
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { break }
            if trimmed.lowercased().hasPrefix("disable-model-invocation:") {
                let value = trimmed.dropFirst("disable-model-invocation:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if value == "true" || value == "yes" {
                    return .manualOnly
                }
            }
        }
        return .indexed
    }

    static func contentHash(of directory: URL) throws -> String {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: Discovery.resolveCanonical(directory.path), isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw TakeoverError.originalMissing(directory.lastPathComponent)
        }
        var relativePaths: [String] = []
        let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: []
        )
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        while let item = enumerator?.nextObject() as? URL {
            let name = item.lastPathComponent
            if name == ".DS_Store" || name == ".magpie-library" { continue }
            let itemPath = item.path
            guard itemPath.hasPrefix(prefix) else { continue }
            let rel = String(itemPath.dropFirst(prefix.count))
            relativePaths.append(rel)
        }
        relativePaths.sort()
        var hasher = SHA256()
        for rel in relativePaths {
            let url = root.appendingPathComponent(rel)
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data([0]))
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                hasher.update(data: Data("L".utf8))
                let dest = try fm.destinationOfSymbolicLink(atPath: url.path)
                hasher.update(data: Data(dest.utf8))
            } else if values.isRegularFile == true {
                hasher.update(data: Data("F".utf8))
                let data = try Data(contentsOf: url)
                hasher.update(data: data)
            } else if values.isDirectory == true {
                hasher.update(data: Data("D".utf8))
            }
            hasher.update(data: Data([0]))
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func isInsidePath(_ path: String, root: String) -> Bool {
        let canonical = Discovery.resolveCanonical(path)
        return canonical == root || canonical.hasPrefix(root + "/")
    }

    static func isInsideAnyPersonalHostRoot(_ path: String, homeDirectory: URL) -> Bool {
        let roots = HostProfiles.personalSkillRoots(homeDirectory: homeDirectory).map {
            Discovery.resolveCanonical($0)
        }
        return roots.contains { isInsidePath(path, root: $0) }
    }
}

protocol TakeoverProvider: Sendable {
    var id: TakeoverProviderID { get }
    var displayName: String { get }
    var journalFileName: String { get }

    func detect(homeDirectory: URL, installedHosts: [AgentHost]) -> TakeoverDetectedInventory
    func needsRelocation(originalPath: String, homeDirectory: URL) -> Bool
    func revokeLegacy(record: inout TakeoverSkillRecord, homeDirectory: URL) async throws
    func restoreLegacy(record: TakeoverSkillRecord, homeDirectory: URL) async throws
}

extension TakeoverProvider {
    var displayName: String { id.displayName }
    var journalFileName: String { id.journalFileName }
}

struct TakeoverBatchEngine: Sendable {
    let provider: any TakeoverProvider
    let homeDirectory: URL
    let appSupportDirectory: URL
    let faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)?

    init(
        provider: any TakeoverProvider,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL,
        faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil
    ) {
        self.provider = provider
        self.homeDirectory = homeDirectory
        self.appSupportDirectory = appSupportDirectory
        self.faultInjector = faultInjector
    }

    var journalURL: URL {
        appSupportDirectory.appendingPathComponent(provider.journalFileName)
    }

    func loadJournal() -> TakeoverBatchJournal? {
        guard let data = try? Data(contentsOf: journalURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var journal = try? decoder.decode(TakeoverBatchJournal.self, from: data) else { return nil }
        if journal.status == .running {
            journal.status = .interrupted
            journal.updatedAt = Date()
            try? saveJournal(journal)
        }
        return journal
    }

    func saveJournal(_ journal: TakeoverBatchJournal) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(journal)
        let tempURL = appSupportDirectory.appendingPathComponent(".\(provider.journalFileName)-\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: .atomic)
        if fm.fileExists(atPath: journalURL.path) {
            _ = try fm.replaceItemAt(journalURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: journalURL)
        }
    }

    func execute(
        inventory: TakeoverDetectedInventory,
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> (sourceKey: String, relativePath: String),
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        let batchID = UUID().uuidString.lowercased()
        let backupRoot = appSupportDirectory
            .appendingPathComponent("TakeoverBackups", isDirectory: true)
            .appendingPathComponent(batchID, isDirectory: true)
        let now = Date()
        let records = inventory.skills.map { skill in
            TakeoverSkillRecord(
                skillName: skill.name,
                phase: .planned,
                originalSourcePath: skill.originalSourcePath,
                relocatedSourcePath: nil,
                backupSourcePath: nil,
                originalContentSHA256: nil,
                originalAgents: skill.originalAgents,
                revokedAgentNames: skill.revokedAgentNames,
                revokedHosts: skill.revokedHosts,
                remainingAgents: skill.remainingAgents,
                wasRemovedFromMagpie: provider.id == .magpie && skill.remainingAgents.isEmpty,
                defaultLevel: skill.defaultLevel,
                managedSourceKey: nil,
                managedRelativePath: nil,
                failureReason: nil,
                hostEntries: skill.hostEntries.isEmpty ? nil : skill.hostEntries
            )
        }
        let journal = TakeoverBatchJournal(
            batchID: batchID,
            toolName: provider.displayName,
            createdAt: now,
            updatedAt: now,
            backupDirectory: backupRoot.path,
            status: .running,
            skills: records,
            skippedSkills: inventory.skippedSkills.isEmpty ? nil : inventory.skippedSkills
        )
        try saveJournal(journal)
        await onProgress(journal)
        return try await process(
            journal: journal,
            installProjection: installProjection,
            saveRegistration: saveRegistration,
            onProgress: onProgress
        )
    }

    func resume(
        journal existing: TakeoverBatchJournal,
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> (sourceKey: String, relativePath: String),
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        var journal = existing
        journal.status = .running
        journal.updatedAt = Date()
        try saveJournal(journal)
        await onProgress(journal)
        return try await process(
            journal: journal,
            installProjection: installProjection,
            saveRegistration: saveRegistration,
            onProgress: onProgress
        )
    }

    private func process(
        journal initial: TakeoverBatchJournal,
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> (sourceKey: String, relativePath: String),
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        var journal = initial
        let fm = FileManager.default
        let backupRoot = URL(fileURLWithPath: journal.backupDirectory, isDirectory: true)
        let managedSourcesRoot = appSupportDirectory.appendingPathComponent("TakeoverSources", isDirectory: true)

        for index in journal.skills.indices {
            var record = journal.skills[index]
            if record.phase == .completed || record.phase == .failed || record.phase == .undone {
                continue
            }
            do {
                if record.phase == .planned {
                    guard let originalPath = record.originalSourcePath,
                          fm.fileExists(atPath: URL(fileURLWithPath: originalPath).appendingPathComponent("SKILL.md").path) else {
                        record.phase = .failed
                        record.failureReason = "找不到原文件"
                        journal.skills[index] = record
                        journal.updatedAt = Date()
                        try saveJournal(journal)
                        await onProgress(journal)
                        continue
                    }
                    try faultInjector?(record.skillName, .beforeOriginalCopy)
                    let originalURL = URL(fileURLWithPath: originalPath, isDirectory: true)
                    let originalHash = try TakeoverContentHash.contentHash(of: originalURL)
                    record.originalContentSHA256 = originalHash

                    try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                    let backupDest = backupRoot.appendingPathComponent(record.skillName, isDirectory: true)
                    if fm.fileExists(atPath: backupDest.path) {
                        try fm.removeItem(at: backupDest)
                    }
                    try fm.copyItem(at: originalURL, to: backupDest)
                    guard try TakeoverContentHash.contentHash(of: backupDest) == originalHash else {
                        throw TakeoverError.hashMismatch(record.skillName)
                    }
                    record.backupSourcePath = backupDest.path

                    if provider.needsRelocation(originalPath: originalPath, homeDirectory: homeDirectory) {
                        try fm.createDirectory(at: managedSourcesRoot, withIntermediateDirectories: true)
                        let target = uniqueDirectoryURL(baseDirectory: managedSourcesRoot, preferredName: record.skillName)
                        try fm.copyItem(at: originalURL, to: target)
                        guard try TakeoverContentHash.contentHash(of: target) == originalHash else {
                            try? fm.removeItem(at: target)
                            throw TakeoverError.hashMismatch(record.skillName)
                        }
                        record.relocatedSourcePath = Discovery.resolveCanonical(target.path)
                    }

                    record.phase = .originalSecured
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try saveJournal(journal)
                    await onProgress(journal)
                }

                if record.phase == .originalSecured {
                    try faultInjector?(record.skillName, .beforeLegacyRevoke)
                    try await provider.revokeLegacy(record: &record, homeDirectory: homeDirectory)
                    record.phase = .legacyRevoked
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try saveJournal(journal)
                    await onProgress(journal)
                }

                if record.phase == .legacyRevoked {
                    try faultInjector?(record.skillName, .beforeProjectionInstall)
                    let installed = try await installProjection(record)
                    record.managedSourceKey = installed.sourceKey
                    record.managedRelativePath = installed.relativePath
                    record.phase = .projectionInstalled
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try saveJournal(journal)
                    await onProgress(journal)
                }

                if record.phase == .projectionInstalled {
                    try faultInjector?(record.skillName, .beforeRegistrySave)
                    guard let sourceKey = record.managedSourceKey, let relativePath = record.managedRelativePath else {
                        throw TakeoverError.originalMissing(record.skillName)
                    }
                    try await saveRegistration(record, sourceKey, relativePath)
                    record.phase = .completed
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try saveJournal(journal)
                    await onProgress(journal)
                }
            } catch let error as TakeoverError {
                if case .interrupted = error {
                    journal.status = .interrupted
                    journal.updatedAt = Date()
                    try? saveJournal(journal)
                    await onProgress(journal)
                    throw error
                }
                record.phase = .failed
                record.failureReason = error.localizedDescription
                journal.skills[index] = record
                journal.updatedAt = Date()
                try? saveJournal(journal)
                await onProgress(journal)
            } catch {
                record.phase = .failed
                record.failureReason = error.localizedDescription
                journal.skills[index] = record
                journal.updatedAt = Date()
                try? saveJournal(journal)
                await onProgress(journal)
            }
        }

        journal.status = journal.incompleteSkills.isEmpty ? .completed : .interrupted
        journal.updatedAt = Date()
        try saveJournal(journal)
        await onProgress(journal)
        return journal
    }

    func undo(
        journal existing: TakeoverBatchJournal,
        withdrawSkill: @Sendable (TakeoverSkillRecord) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        var journal = existing
        let fm = FileManager.default
        for index in journal.skills.indices {
            var record = journal.skills[index]
            guard record.phase != .planned && record.phase != .failed && record.phase != .undone else {
                continue
            }
            if record.phase == .completed || record.phase == .projectionInstalled {
                try await withdrawSkill(record)
            }
            if record.phase == .completed || record.phase == .projectionInstalled || record.phase == .legacyRevoked {
                try await provider.restoreLegacy(record: record, homeDirectory: homeDirectory)
            }
            if let relocated = record.relocatedSourcePath, fm.fileExists(atPath: relocated) {
                try? fm.removeItem(atPath: relocated)
            }
            record.phase = .undone
            journal.skills[index] = record
            journal.updatedAt = Date()
            try saveJournal(journal)
            await onProgress(journal)
        }
        journal.status = .undone
        journal.updatedAt = Date()
        try saveJournal(journal)
        await onProgress(journal)
        return journal
    }

    private func uniqueDirectoryURL(baseDirectory: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let first = baseDirectory.appendingPathComponent(preferredName, isDirectory: true)
        if !fm.fileExists(atPath: first.path) {
            return first
        }
        for suffix in 2...999 {
            let candidate = baseDirectory.appendingPathComponent("\(preferredName)-\(suffix)", isDirectory: true)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return baseDirectory.appendingPathComponent("\(preferredName)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }
}
