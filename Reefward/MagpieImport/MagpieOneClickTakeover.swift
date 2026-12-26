import CryptoKit
import Foundation

enum MagpieTakeoverError: LocalizedError, Equatable, Sendable {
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

protocol MagpieCLIExecuting: Sendable {
    func setSkillAgents(name: String, agents: [String], homeDirectory: URL) async throws
    func removeSkill(name: String, homeDirectory: URL) async throws
    func takeOverSkill(name: String, homeDirectory: URL) async throws
}

struct LiveMagpieCLIExecutor: MagpieCLIExecuting {
    let executableOverride: String?
    let extraSearchPaths: [URL]
    let timeoutSeconds: TimeInterval

    init(
        executableOverride: String? = nil,
        extraSearchPaths: [URL] = [],
        timeoutSeconds: TimeInterval = 30
    ) {
        self.executableOverride = executableOverride
        self.extraSearchPaths = extraSearchPaths
        self.timeoutSeconds = timeoutSeconds
    }

    func setSkillAgents(name: String, agents: [String], homeDirectory: URL) async throws {
        let arg = agents.isEmpty ? "none" : agents.joined(separator: ",")
        try await run(arguments: ["library", "skill", "agents", name, arg], homeDirectory: homeDirectory)
    }

    func removeSkill(name: String, homeDirectory: URL) async throws {
        try await run(arguments: ["library", "skill", "rm", name], homeDirectory: homeDirectory)
    }

    func takeOverSkill(name: String, homeDirectory: URL) async throws {
        try await run(arguments: ["library", "skill", "take-over", name], homeDirectory: homeDirectory)
    }

    private func resolveExecutable() throws -> (URL, [String]) {
        let fm = FileManager.default
        if let override = executableOverride ?? ProcessInfo.processInfo.environment["REEFWARD_MAGPIE_CLI"],
           !override.isEmpty, fm.isExecutableFile(atPath: override) {
            return (URL(fileURLWithPath: override), [])
        }
        let appBinary = "/Applications/magpie.app/Contents/MacOS/magpie"
        if fm.isExecutableFile(atPath: appBinary) {
            return (URL(fileURLWithPath: appBinary), [])
        }
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in pathDirs {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent("magpie").path
            if fm.isExecutableFile(atPath: candidate) {
                return (URL(fileURLWithPath: candidate), [])
            }
        }
        throw MagpieTakeoverError.cliNotFound
    }

    private func run(arguments: [String], homeDirectory: URL) async throws {
        let (executable, prefix) = try resolveExecutable()
        let fullArgs = prefix + arguments
        let timeout = timeoutSeconds
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = fullArgs
                var env = ProcessInfo.processInfo.environment
                env["HOME"] = homeDirectory.path
                env["NO_COLOR"] = "1"
                let basePaths = extraSearchPaths.map(\.path) + [
                    homeDirectory.appendingPathComponent(".local/bin").path,
                    "/opt/homebrew/bin",
                    "/usr/local/bin"
                ]
                let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                env["PATH"] = (basePaths + [existingPath]).joined(separator: ":")
                process.environment = env
                process.standardInput = FileHandle.nullDevice
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let deadline = DispatchTime.now() + timeout
                let sem = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in sem.signal() }
                if sem.wait(timeout: deadline) == .timedOut {
                    process.terminate()
                    _ = sem.wait(timeout: .now() + 2)
                    continuation.resume(throwing: MagpieTakeoverError.cliFailed(
                        command: fullArgs.joined(separator: " "),
                        exitCode: -1,
                        stderr: "timeout"
                    ))
                    return
                }
                let errData = stderr.fileHandleForReading.readDataToEndOfFile()
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: ())
                } else {
                    let message = String(data: errData, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
                        ?? String(data: outData, encoding: .utf8) ?? ""
                    continuation.resume(throwing: MagpieTakeoverError.cliFailed(
                        command: fullArgs.joined(separator: " "),
                        exitCode: process.terminationStatus,
                        stderr: message
                    ))
                }
            }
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

    var completedCount: Int {
        skills.filter { $0.phase == .completed }.count
    }

    var failedSkills: [TakeoverSkillRecord] {
        skills.filter { $0.phase == .failed }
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

struct TakeoverResolvedIdentity: Equatable, Sendable {
    let sourceKey: String
    let checkoutPath: String
    let relativePath: String
    let localDirectory: DiskDirectoryIdentity?
}

struct TakeoverJournalLogEntry: Codable, Equatable, Sendable {
    let batchID: String
    let updatedAt: Date
    let status: TakeoverBatchStatus?
    let skillIndex: Int?
    let skillName: String?
    let phase: TakeoverSkillPhase?
    let relocatedSourcePath: String?
    let backupSourcePath: String?
    let originalContentSHA256: String?
    let wasRemovedFromMagpie: Bool?
    let managedSourceKey: String?
    let managedRelativePath: String?
    let failureReason: String?

    init(
        batchID: String,
        updatedAt: Date,
        status: TakeoverBatchStatus? = nil,
        skillIndex: Int? = nil,
        skillName: String? = nil,
        phase: TakeoverSkillPhase? = nil,
        relocatedSourcePath: String? = nil,
        backupSourcePath: String? = nil,
        originalContentSHA256: String? = nil,
        wasRemovedFromMagpie: Bool? = nil,
        managedSourceKey: String? = nil,
        managedRelativePath: String? = nil,
        failureReason: String? = nil
    ) {
        self.batchID = batchID
        self.updatedAt = updatedAt
        self.status = status
        self.skillIndex = skillIndex
        self.skillName = skillName
        self.phase = phase
        self.relocatedSourcePath = relocatedSourcePath
        self.backupSourcePath = backupSourcePath
        self.originalContentSHA256 = originalContentSHA256
        self.wasRemovedFromMagpie = wasRemovedFromMagpie
        self.managedSourceKey = managedSourceKey
        self.managedRelativePath = managedRelativePath
        self.failureReason = failureReason
    }
}

struct MagpieDetectedSkill: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let originalSourcePath: String?
    let isInsideMagpieLibrary: Bool
    let originalAgents: [String]
    let revokedAgentNames: [String]
    let revokedHosts: [AgentHost]
    let remainingAgents: [String]
    let defaultLevel: ExposureLevel
}

struct MagpieDetectedInventory: Equatable, Sendable {
    let libraryRoot: URL
    let skills: [MagpieDetectedSkill]

    var actionableCount: Int { skills.count }
    var isEmpty: Bool { skills.isEmpty }
}

struct MagpieOneClickTakeoverEngine: Sendable {
    let cli: any MagpieCLIExecuting
    let homeDirectory: URL
    let appSupportDirectory: URL
    let faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)?

    init(
        cli: any MagpieCLIExecuting = LiveMagpieCLIExecutor(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL,
        faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil
    ) {
        self.cli = cli
        self.homeDirectory = homeDirectory
        self.appSupportDirectory = appSupportDirectory
        self.faultInjector = faultInjector
    }

    var journalURL: URL {
        appSupportDirectory.appendingPathComponent("magpie-takeover-journal.json")
    }

    var journalLogURL: URL {
        appSupportDirectory.appendingPathComponent("magpie-takeover-journal.jsonl")
    }

    static func magpieRoot(homeDirectory: URL) -> URL {
        homeDirectory.appendingPathComponent(".config/magpie", isDirectory: true)
    }

    static func host(forMagpieAgent name: String) -> AgentHost? {
        switch name.lowercased() {
        case "claude": return .claude
        case "codex": return .codex
        case "pi": return .pi
        case "antigravity", "agy": return .antigravity
        default: return nil
        }
    }

    static func personalSkillPaths(for host: AgentHost, skillName: String, homeDirectory: URL) -> [URL] {
        switch host {
        case .claude:
            return [homeDirectory.appendingPathComponent(".claude/skills/\(skillName)")]
        case .codex:
            return [homeDirectory.appendingPathComponent(".codex/skills/\(skillName)")]
        case .pi:
            return [homeDirectory.appendingPathComponent(".pi/agent/skills/\(skillName)")]
        case .antigravity:
            return [
                homeDirectory.appendingPathComponent(".gemini/antigravity/skills/\(skillName)"),
                homeDirectory.appendingPathComponent(".gemini/config/skills/\(skillName)")
            ]
        }
    }

    static func primaryHostSkillDirectory(for host: AgentHost, homeDirectory: URL) -> URL {
        switch host {
        case .claude: return homeDirectory.appendingPathComponent(".claude/skills", isDirectory: true)
        case .codex: return homeDirectory.appendingPathComponent(".codex/skills", isDirectory: true)
        case .pi: return homeDirectory.appendingPathComponent(".pi/agent/skills", isDirectory: true)
        case .antigravity: return homeDirectory.appendingPathComponent(".gemini/config/skills", isDirectory: true)
        }
    }

    static func detect(homeDirectory: URL, installedHosts: [AgentHost]) -> MagpieDetectedInventory {
        let root = magpieRoot(homeDirectory: homeDirectory)
        let manifestURL = root.appendingPathComponent("library.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(MagpieImportReader.Library.self, from: data) else {
            return MagpieDetectedInventory(libraryRoot: root, skills: [])
        }
        let installedSet = Set(installedHosts)
        let librarySkillsRoot = root.appendingPathComponent("library/skills", isDirectory: true)
        let fm = FileManager.default
        var detected: [MagpieDetectedSkill] = []
        for row in manifest.skills ?? [] {
            guard let skill = row.value else { continue }
            let agents = skill.agents ?? []
            var revokedAgentNames: [String] = []
            var revokedHostSet: Set<AgentHost> = []
            var remainingAgents: [String] = []
            for agent in agents {
                if let mapped = host(forMagpieAgent: agent), installedSet.contains(mapped) {
                    revokedAgentNames.append(agent)
                    revokedHostSet.insert(mapped)
                } else {
                    remainingAgents.append(agent)
                }
            }
            guard !revokedHostSet.isEmpty else { continue }
            let resolved = resolveOriginal(
                skill: skill,
                librarySkillsRoot: librarySkillsRoot,
                fileManager: fm
            )
            let defaultLevel = resolved.path.map { inferDefaultLevel(skillDirectory: URL(fileURLWithPath: $0)) } ?? .indexed
            detected.append(MagpieDetectedSkill(
                name: skill.name,
                originalSourcePath: resolved.path,
                isInsideMagpieLibrary: resolved.isInsideLibrary,
                originalAgents: agents,
                revokedAgentNames: revokedAgentNames,
                revokedHosts: AgentHost.allCases.filter { revokedHostSet.contains($0) },
                remainingAgents: remainingAgents,
                defaultLevel: defaultLevel
            ))
        }
        return MagpieDetectedInventory(libraryRoot: root, skills: detected)
    }

    private static func resolveOriginal(
        skill: MagpieImportReader.Library.Skill,
        librarySkillsRoot: URL,
        fileManager: FileManager
    ) -> (path: String?, isInsideLibrary: Bool) {
        let libraryEntry = librarySkillsRoot.appendingPathComponent(skill.name, isDirectory: true)
        let canonicalLibRoot = Discovery.resolveCanonical(librarySkillsRoot.path)
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: libraryEntry.path, isDirectory: &isDir), isDir.boolValue {
            let skillMD = libraryEntry.appendingPathComponent("SKILL.md").path
            if fileManager.fileExists(atPath: skillMD) {
                let canonicalEntry = Discovery.resolveCanonical(libraryEntry.path)
                let inside = canonicalEntry == canonicalLibRoot || canonicalEntry.hasPrefix(canonicalLibRoot + "/")
                return (canonicalEntry, inside)
            }
        }
        if let homeDir = skill.home?.dir, !homeDir.isEmpty {
            var homeIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: homeDir, isDirectory: &homeIsDir), homeIsDir.boolValue {
                let skillMD = URL(fileURLWithPath: homeDir).appendingPathComponent("SKILL.md").path
                if fileManager.fileExists(atPath: skillMD) {
                    let canonical = Discovery.resolveCanonical(homeDir)
                    let inside = canonical == canonicalLibRoot || canonical.hasPrefix(canonicalLibRoot + "/")
                    return (canonical, inside)
                }
            }
        }
        return (nil, false)
    }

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
            throw MagpieTakeoverError.originalMissing(directory.lastPathComponent)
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

    func loadJournal() -> TakeoverBatchJournal? {
        guard let data = try? Data(contentsOf: journalURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var journal = try? decoder.decode(TakeoverBatchJournal.self, from: data) else { return nil }
        var needsCompaction = false
        if FileManager.default.fileExists(atPath: journalLogURL.path) {
            needsCompaction = true
            if let logData = try? Data(contentsOf: journalLogURL) {
                for rawLine in logData.split(separator: 0x0A, omittingEmptySubsequences: true) {
                    guard let entry = try? decoder.decode(TakeoverJournalLogEntry.self, from: Data(rawLine)),
                          entry.batchID == journal.batchID else {
                        continue
                    }
                    journal.updatedAt = entry.updatedAt
                    if let status = entry.status {
                        journal.status = status
                    }
                    if let index = entry.skillIndex,
                       journal.skills.indices.contains(index),
                       entry.skillName == nil || journal.skills[index].skillName == entry.skillName {
                        if let phase = entry.phase {
                            journal.skills[index].phase = phase
                        }
                        if let relocated = entry.relocatedSourcePath {
                            journal.skills[index].relocatedSourcePath = relocated
                        }
                        if let backup = entry.backupSourcePath {
                            journal.skills[index].backupSourcePath = backup
                        }
                        if let sha = entry.originalContentSHA256 {
                            journal.skills[index].originalContentSHA256 = sha
                        }
                        if let removed = entry.wasRemovedFromMagpie {
                            journal.skills[index].wasRemovedFromMagpie = removed
                        }
                        if let sourceKey = entry.managedSourceKey {
                            journal.skills[index].managedSourceKey = sourceKey
                        }
                        if let relativePath = entry.managedRelativePath {
                            journal.skills[index].managedRelativePath = relativePath
                        }
                        if let failureReason = entry.failureReason {
                            journal.skills[index].failureReason = failureReason
                        }
                    }
                }
            }
        }
        if journal.status == .running {
            journal.status = .interrupted
            journal.updatedAt = Date()
            needsCompaction = true
        }
        if needsCompaction {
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
        let tempURL = appSupportDirectory.appendingPathComponent(".magpie-takeover-journal-\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: .atomic)
        if fm.fileExists(atPath: journalURL.path) {
            _ = try fm.replaceItemAt(journalURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: journalURL)
        }
        if fm.fileExists(atPath: journalLogURL.path) {
            try? fm.removeItem(at: journalLogURL)
        }
    }

    func appendJournalLog(_ entry: TakeoverJournalLogEntry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(entry)
        line.append(0x0A)
        let fm = FileManager.default
        if !fm.fileExists(atPath: journalLogURL.path) {
            try fm.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
            fm.createFile(atPath: journalLogURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: journalLogURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    func execute(
        inventory: MagpieDetectedInventory,
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> TakeoverResolvedIdentity,
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String, TakeoverResolvedIdentity?) async throws -> Void,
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
                wasRemovedFromMagpie: skill.remainingAgents.isEmpty,
                defaultLevel: skill.defaultLevel,
                managedSourceKey: nil,
                managedRelativePath: nil,
                failureReason: nil
            )
        }
        let journal = TakeoverBatchJournal(
            batchID: batchID,
            toolName: "Magpie",
            createdAt: now,
            updatedAt: now,
            backupDirectory: backupRoot.path,
            status: .running,
            skills: records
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
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> TakeoverResolvedIdentity,
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String, TakeoverResolvedIdentity?) async throws -> Void,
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
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> TakeoverResolvedIdentity,
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String, TakeoverResolvedIdentity?) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        var journal = initial
        let fm = FileManager.default
        let backupRoot = URL(fileURLWithPath: journal.backupDirectory, isDirectory: true)
        let managedSourcesRoot = appSupportDirectory.appendingPathComponent("TakeoverSources", isDirectory: true)
        let canonicalLibSkills = Discovery.resolveCanonical(
            Self.magpieRoot(homeDirectory: homeDirectory).appendingPathComponent("library/skills").path
        )

        for index in journal.skills.indices {
            var record = journal.skills[index]
            if record.phase == .completed || record.phase == .failed || record.phase == .undone {
                continue
            }
            var resolvedIdentity: TakeoverResolvedIdentity?
            do {
                if record.phase == .planned {
                    guard let originalPath = record.originalSourcePath,
                          fm.fileExists(atPath: URL(fileURLWithPath: originalPath).appendingPathComponent("SKILL.md").path) else {
                        record.phase = .failed
                        record.failureReason = "找不到原文件"
                        journal.skills[index] = record
                        journal.updatedAt = Date()
                        try appendJournalLog(TakeoverJournalLogEntry(
                            batchID: journal.batchID,
                            updatedAt: journal.updatedAt,
                            skillIndex: index,
                            skillName: record.skillName,
                            phase: record.phase,
                            failureReason: record.failureReason
                        ))
                        await onProgress(journal)
                        continue
                    }
                    try faultInjector?(record.skillName, .beforeOriginalCopy)
                    let originalURL = URL(fileURLWithPath: originalPath, isDirectory: true)
                    let originalHash = try Self.contentHash(of: originalURL)
                    record.originalContentSHA256 = originalHash

                    try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
                    let backupDest = backupRoot.appendingPathComponent(record.skillName, isDirectory: true)
                    if fm.fileExists(atPath: backupDest.path) {
                        try fm.removeItem(at: backupDest)
                    }
                    try fm.copyItem(at: originalURL, to: backupDest)
                    guard try Self.contentHash(of: backupDest) == originalHash else {
                        throw MagpieTakeoverError.hashMismatch(record.skillName)
                    }
                    record.backupSourcePath = backupDest.path

                    let needsRelocation = isInsidePath(originalPath, root: canonicalLibSkills) || isInsideAnyPersonalHostRoot(originalPath)
                    if needsRelocation {
                        try fm.createDirectory(at: managedSourcesRoot, withIntermediateDirectories: true)
                        let target = uniqueDirectoryURL(baseDirectory: managedSourcesRoot, preferredName: record.skillName)
                        try fm.copyItem(at: originalURL, to: target)
                        guard try Self.contentHash(of: target) == originalHash else {
                            try? fm.removeItem(at: target)
                            throw MagpieTakeoverError.hashMismatch(record.skillName)
                        }
                        record.relocatedSourcePath = Discovery.resolveCanonical(target.path)
                    }

                    record.phase = .originalSecured
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try appendJournalLog(TakeoverJournalLogEntry(
                        batchID: journal.batchID,
                        updatedAt: journal.updatedAt,
                        skillIndex: index,
                        skillName: record.skillName,
                        phase: record.phase,
                        relocatedSourcePath: record.relocatedSourcePath,
                        backupSourcePath: record.backupSourcePath,
                        originalContentSHA256: record.originalContentSHA256
                    ))
                    await onProgress(journal)
                }

                if record.phase == .originalSecured {
                    try faultInjector?(record.skillName, .beforeLegacyRevoke)
                    if record.remainingAgents.isEmpty {
                        try await cli.removeSkill(name: record.skillName, homeDirectory: homeDirectory)
                        record.wasRemovedFromMagpie = true
                    } else {
                        try await cli.setSkillAgents(name: record.skillName, agents: record.remainingAgents, homeDirectory: homeDirectory)
                        record.wasRemovedFromMagpie = false
                    }
                    try verifyAndCleanRevokedHostEntries(record: record)
                    record.phase = .legacyRevoked
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try appendJournalLog(TakeoverJournalLogEntry(
                        batchID: journal.batchID,
                        updatedAt: journal.updatedAt,
                        skillIndex: index,
                        skillName: record.skillName,
                        phase: record.phase,
                        wasRemovedFromMagpie: record.wasRemovedFromMagpie
                    ))
                    await onProgress(journal)
                }

                if record.phase == .legacyRevoked {
                    try faultInjector?(record.skillName, .beforeProjectionInstall)
                    let installed = try await installProjection(record)
                    resolvedIdentity = installed
                    record.managedSourceKey = installed.sourceKey
                    record.managedRelativePath = installed.relativePath
                    record.phase = .projectionInstalled
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try appendJournalLog(TakeoverJournalLogEntry(
                        batchID: journal.batchID,
                        updatedAt: journal.updatedAt,
                        skillIndex: index,
                        skillName: record.skillName,
                        phase: record.phase,
                        managedSourceKey: record.managedSourceKey,
                        managedRelativePath: record.managedRelativePath
                    ))
                    await onProgress(journal)
                }

                if record.phase == .projectionInstalled {
                    try faultInjector?(record.skillName, .beforeRegistrySave)
                    guard let sourceKey = record.managedSourceKey, let relativePath = record.managedRelativePath else {
                        throw MagpieTakeoverError.originalMissing(record.skillName)
                    }
                    try await saveRegistration(record, sourceKey, relativePath, resolvedIdentity)
                    record.phase = .completed
                    journal.skills[index] = record
                    journal.updatedAt = Date()
                    try appendJournalLog(TakeoverJournalLogEntry(
                        batchID: journal.batchID,
                        updatedAt: journal.updatedAt,
                        skillIndex: index,
                        skillName: record.skillName,
                        phase: record.phase
                    ))
                    await onProgress(journal)
                }
            } catch let error as MagpieTakeoverError {
                if case .interrupted = error {
                    journal.status = .interrupted
                    journal.updatedAt = Date()
                    try? appendJournalLog(TakeoverJournalLogEntry(
                        batchID: journal.batchID,
                        updatedAt: journal.updatedAt,
                        status: .interrupted
                    ))
                    await onProgress(journal)
                    throw error
                }
                record.phase = .failed
                record.failureReason = error.localizedDescription
                journal.skills[index] = record
                journal.updatedAt = Date()
                try? appendJournalLog(TakeoverJournalLogEntry(
                    batchID: journal.batchID,
                    updatedAt: journal.updatedAt,
                    skillIndex: index,
                    skillName: record.skillName,
                    phase: record.phase,
                    failureReason: record.failureReason
                ))
                await onProgress(journal)
            } catch {
                record.phase = .failed
                record.failureReason = error.localizedDescription
                journal.skills[index] = record
                journal.updatedAt = Date()
                try? appendJournalLog(TakeoverJournalLogEntry(
                    batchID: journal.batchID,
                    updatedAt: journal.updatedAt,
                    skillIndex: index,
                    skillName: record.skillName,
                    phase: record.phase,
                    failureReason: record.failureReason
                ))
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
        try saveJournal(journal)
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
                if record.wasRemovedFromMagpie {
                    guard let backupPath = record.backupSourcePath,
                          fm.fileExists(atPath: backupPath) else {
                        throw MagpieTakeoverError.backupMissing(record.skillName)
                    }
                    guard let anchorHost = record.revokedHosts.first else {
                        throw MagpieTakeoverError.backupMissing(record.skillName)
                    }
                    let hostDir = Self.primaryHostSkillDirectory(for: anchorHost, homeDirectory: homeDirectory)
                    try fm.createDirectory(at: hostDir, withIntermediateDirectories: true)
                    let restorePath = hostDir.appendingPathComponent(record.skillName, isDirectory: true)
                    if fm.fileExists(atPath: restorePath.path) || (try? fm.attributesOfItem(atPath: restorePath.path)) != nil {
                        try fm.removeItem(at: restorePath)
                    }
                    try fm.copyItem(at: URL(fileURLWithPath: backupPath, isDirectory: true), to: restorePath)
                    try await cli.takeOverSkill(name: record.skillName, homeDirectory: homeDirectory)
                    try await cli.setSkillAgents(name: record.skillName, agents: record.originalAgents, homeDirectory: homeDirectory)
                } else {
                    try await cli.setSkillAgents(name: record.skillName, agents: record.originalAgents, homeDirectory: homeDirectory)
                }
            }
            if let relocated = record.relocatedSourcePath, fm.fileExists(atPath: relocated) {
                try? fm.removeItem(atPath: relocated)
            }
            record.phase = .undone
            journal.skills[index] = record
            journal.updatedAt = Date()
            try appendJournalLog(TakeoverJournalLogEntry(
                batchID: journal.batchID,
                updatedAt: journal.updatedAt,
                skillIndex: index,
                skillName: record.skillName,
                phase: record.phase
            ))
            await onProgress(journal)
        }
        journal.status = .undone
        journal.updatedAt = Date()
        try saveJournal(journal)
        await onProgress(journal)
        return journal
    }

    private func verifyAndCleanRevokedHostEntries(record: TakeoverSkillRecord) throws {
        let fm = FileManager.default
        for host in record.revokedHosts {
            for entry in Self.personalSkillPaths(for: host, skillName: record.skillName, homeDirectory: homeDirectory) {
                var info = stat()
                guard lstat(entry.path, &info) == 0 else { continue }
                let isSymlink = (info.st_mode & S_IFMT) == S_IFLNK
                if isSymlink {
                    throw MagpieTakeoverError.legacyEntryRemains(host: host, path: entry.path)
                }
                if record.wasRemovedFromMagpie,
                   let expectedHash = record.originalContentSHA256,
                   let currentHash = try? Self.contentHash(of: entry),
                   currentHash == expectedHash {
                    try fm.removeItem(at: entry)
                    continue
                }
                throw MagpieTakeoverError.legacyEntryRemains(host: host, path: entry.path)
            }
        }
    }

    private func isInsidePath(_ path: String, root: String) -> Bool {
        let canonical = Discovery.resolveCanonical(path)
        return canonical == root || canonical.hasPrefix(root + "/")
    }

    private func isInsideAnyPersonalHostRoot(_ path: String) -> Bool {
        let roots = HostProfiles.personalSkillRoots(homeDirectory: homeDirectory).map {
            Discovery.resolveCanonical($0)
        }
        return roots.contains { isInsidePath(path, root: $0) }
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
