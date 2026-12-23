import Darwin
import Foundation

typealias MagpieTakeoverError = TakeoverError
typealias MagpieDetectedSkill = TakeoverDetectedSkill
typealias MagpieDetectedInventory = TakeoverDetectedInventory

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
        throw TakeoverError.cliNotFound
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
                    continuation.resume(throwing: TakeoverError.cliFailed(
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
                    continuation.resume(throwing: TakeoverError.cliFailed(
                        command: fullArgs.joined(separator: " "),
                        exitCode: process.terminationStatus,
                        stderr: message
                    ))
                }
            }
        }
    }
}

struct MagpieTakeoverProvider: TakeoverProvider {
    let id: TakeoverProviderID = .magpie
    let cli: any MagpieCLIExecuting

    init(cli: any MagpieCLIExecuting = LiveMagpieCLIExecutor()) {
        self.cli = cli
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

    func detect(homeDirectory: URL, installedHosts: [AgentHost]) -> TakeoverDetectedInventory {
        let root = Self.magpieRoot(homeDirectory: homeDirectory)
        let manifestURL = root.appendingPathComponent("library.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(MagpieImportReader.Library.self, from: data) else {
            return TakeoverDetectedInventory(providerID: .magpie, libraryRoot: root, skills: [])
        }
        let installedSet = Set(installedHosts)
        let librarySkillsRoot = root.appendingPathComponent("library/skills", isDirectory: true)
        let fm = FileManager.default
        var detected: [TakeoverDetectedSkill] = []
        for row in manifest.skills ?? [] {
            guard let skill = row.value else { continue }
            let agents = skill.agents ?? []
            var revokedAgentNames: [String] = []
            var revokedHostSet: Set<AgentHost> = []
            var remainingAgents: [String] = []
            for agent in agents {
                if let mapped = Self.host(forMagpieAgent: agent), installedSet.contains(mapped) {
                    revokedAgentNames.append(agent)
                    revokedHostSet.insert(mapped)
                } else {
                    remainingAgents.append(agent)
                }
            }
            guard !revokedHostSet.isEmpty else { continue }
            let resolved = Self.resolveOriginal(
                skill: skill,
                librarySkillsRoot: librarySkillsRoot,
                fileManager: fm
            )
            let defaultLevel = resolved.path.map { TakeoverContentHash.inferDefaultLevel(skillDirectory: URL(fileURLWithPath: $0)) } ?? .indexed
            detected.append(TakeoverDetectedSkill(
                name: skill.name,
                originalSourcePath: resolved.path,
                isInsideProviderLibrary: resolved.isInsideLibrary,
                originalAgents: agents,
                revokedAgentNames: revokedAgentNames,
                revokedHosts: AgentHost.allCases.filter { revokedHostSet.contains($0) },
                remainingAgents: remainingAgents,
                defaultLevel: defaultLevel
            ))
        }
        return TakeoverDetectedInventory(providerID: .magpie, libraryRoot: root, skills: detected)
    }

    func needsRelocation(originalPath: String, homeDirectory: URL) -> Bool {
        let canonicalLibSkills = Discovery.resolveCanonical(
            Self.magpieRoot(homeDirectory: homeDirectory).appendingPathComponent("library/skills").path
        )
        return TakeoverContentHash.isInsidePath(originalPath, root: canonicalLibSkills)
            || TakeoverContentHash.isInsideAnyPersonalHostRoot(originalPath, homeDirectory: homeDirectory)
    }

    func revokeLegacy(record: inout TakeoverSkillRecord, homeDirectory: URL) async throws {
        if record.remainingAgents.isEmpty {
            try await cli.removeSkill(name: record.skillName, homeDirectory: homeDirectory)
            record.wasRemovedFromMagpie = true
        } else {
            try await cli.setSkillAgents(name: record.skillName, agents: record.remainingAgents, homeDirectory: homeDirectory)
            record.wasRemovedFromMagpie = false
        }
        try verifyAndCleanRevokedHostEntries(record: record, homeDirectory: homeDirectory)
    }

    func restoreLegacy(record: TakeoverSkillRecord, homeDirectory: URL) async throws {
        let fm = FileManager.default
        if record.wasRemovedFromMagpie {
            guard let backupPath = record.backupSourcePath,
                  fm.fileExists(atPath: backupPath) else {
                throw TakeoverError.backupMissing(record.skillName)
            }
            guard let anchorHost = record.revokedHosts.first else {
                throw TakeoverError.backupMissing(record.skillName)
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

    private func verifyAndCleanRevokedHostEntries(record: TakeoverSkillRecord, homeDirectory: URL) throws {
        let fm = FileManager.default
        for host in record.revokedHosts {
            for entry in Self.personalSkillPaths(for: host, skillName: record.skillName, homeDirectory: homeDirectory) {
                var info = stat()
                guard lstat(entry.path, &info) == 0 else { continue }
                let isSymlink = (info.st_mode & S_IFMT) == S_IFLNK
                if isSymlink {
                    throw TakeoverError.legacyEntryRemains(host: host, path: entry.path)
                }
                if record.wasRemovedFromMagpie,
                   let expectedHash = record.originalContentSHA256,
                   let currentHash = try? TakeoverContentHash.contentHash(of: entry),
                   currentHash == expectedHash {
                    try fm.removeItem(at: entry)
                    continue
                }
                throw TakeoverError.legacyEntryRemains(host: host, path: entry.path)
            }
        }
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
}

struct MagpieOneClickTakeoverEngine: Sendable {
    private let engine: TakeoverBatchEngine

    init(
        cli: any MagpieCLIExecuting = LiveMagpieCLIExecutor(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        appSupportDirectory: URL,
        faultInjector: (@Sendable (String, TakeoverCheckpoint) throws -> Void)? = nil
    ) {
        self.engine = TakeoverBatchEngine(
            provider: MagpieTakeoverProvider(cli: cli),
            homeDirectory: homeDirectory,
            appSupportDirectory: appSupportDirectory,
            faultInjector: faultInjector
        )
    }

    var journalURL: URL {
        engine.journalURL
    }

    static func magpieRoot(homeDirectory: URL) -> URL {
        MagpieTakeoverProvider.magpieRoot(homeDirectory: homeDirectory)
    }

    static func host(forMagpieAgent name: String) -> AgentHost? {
        MagpieTakeoverProvider.host(forMagpieAgent: name)
    }

    static func personalSkillPaths(for host: AgentHost, skillName: String, homeDirectory: URL) -> [URL] {
        MagpieTakeoverProvider.personalSkillPaths(for: host, skillName: skillName, homeDirectory: homeDirectory)
    }

    static func primaryHostSkillDirectory(for host: AgentHost, homeDirectory: URL) -> URL {
        MagpieTakeoverProvider.primaryHostSkillDirectory(for: host, homeDirectory: homeDirectory)
    }

    static func detect(homeDirectory: URL, installedHosts: [AgentHost]) -> MagpieDetectedInventory {
        MagpieTakeoverProvider().detect(homeDirectory: homeDirectory, installedHosts: installedHosts)
    }

    static func inferDefaultLevel(skillDirectory: URL) -> ExposureLevel {
        TakeoverContentHash.inferDefaultLevel(skillDirectory: skillDirectory)
    }

    static func contentHash(of directory: URL) throws -> String {
        try TakeoverContentHash.contentHash(of: directory)
    }

    func loadJournal() -> TakeoverBatchJournal? {
        engine.loadJournal()
    }

    func saveJournal(_ journal: TakeoverBatchJournal) throws {
        try engine.saveJournal(journal)
    }

    func execute(
        inventory: MagpieDetectedInventory,
        installProjection: @Sendable (TakeoverSkillRecord) async throws -> (sourceKey: String, relativePath: String),
        saveRegistration: @Sendable (TakeoverSkillRecord, String, String) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        try await engine.execute(
            inventory: inventory,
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
        try await engine.resume(
            journal: existing,
            installProjection: installProjection,
            saveRegistration: saveRegistration,
            onProgress: onProgress
        )
    }

    func undo(
        journal existing: TakeoverBatchJournal,
        withdrawSkill: @Sendable (TakeoverSkillRecord) async throws -> Void,
        onProgress: @Sendable (TakeoverBatchJournal) async -> Void
    ) async throws -> TakeoverBatchJournal {
        try await engine.undo(
            journal: existing,
            withdrawSkill: withdrawSkill,
            onProgress: onProgress
        )
    }
}
