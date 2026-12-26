import Foundation

enum TokenEstimate {
    static func tokens(characters: Int) -> Int {
        (characters + 3) / 4
    }
}

struct LoadSnapshot: Codable, Equatable, Sendable {
    struct Skill: Codable, Equatable, Sendable {
        let name: String
        let level: ExposureLevel
        let tokens: Int
    }

    let at: Date
    let host: AgentHost
    let indexTokens: Int
    let skills: [Skill]

    var baselineTokens: Int {
        skills.filter { $0.level != .disabled }.reduce(0) { $0 + $1.tokens }
    }

    var actualTokens: Int {
        let direct = skills.filter { $0.level == .direct }.reduce(0) { $0 + $1.tokens }
        return direct + (skills.contains { $0.level == .indexed } ? indexTokens : 0)
    }

    var savedTokens: Int {
        baselineTokens - actualTokens
    }
}

enum LoadHistory {
    static func load(from url: URL) throws -> [LoadSnapshot] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([LoadSnapshot].self, from: data)
    }

    @discardableResult
    static func append(_ snapshots: [LoadSnapshot], to url: URL) throws -> [LoadSnapshot] {
        let existing = try load(from: url)
        return try append(snapshots, to: url, existing: existing)
    }

    @discardableResult
    static func append(
        _ snapshots: [LoadSnapshot],
        to url: URL,
        existing: [LoadSnapshot]
    ) throws -> [LoadSnapshot] {
        var result = existing
        for snapshot in snapshots {
            let since = LoadReport.firstDay(endingAt: snapshot.at, calendar: .current)
            if let last = result.last(where: { $0.host == snapshot.host }),
               last.at >= since, last.at <= snapshot.at,
               last.skills == snapshot.skills, last.indexTokens == snapshot.indexTokens {
                continue
            }
            result.append(snapshot)
        }
        guard result.count != existing.count else { return result }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(result)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return result
    }
}

struct StartupRecord: Equatable, Sendable {
    let host: AgentHost
    let at: Date
}

final class StartupScanCache: @unchecked Sendable {
    struct Entry: Sendable {
        let modifiedAt: Date
        let fileSize: Int
        let record: StartupRecord?
    }

    struct Stats: Equatable, Sendable {
        let hits: Int
        let misses: Int
        let entryCount: Int
    }

    enum LookupResult: Sendable {
        case miss
        case hit(StartupRecord?)
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var lastStats = Stats(hits: 0, misses: 0, entryCount: 0)

    var stats: Stats {
        lock.lock()
        defer { lock.unlock() }
        return lastStats
    }

    var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    func lookup(path: String, modifiedAt: Date, fileSize: Int) -> LookupResult {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[path],
              entry.modifiedAt == modifiedAt,
              entry.fileSize == fileSize else {
            return .miss
        }
        return .hit(entry.record)
    }

    func store(path: String, modifiedAt: Date, fileSize: Int, record: StartupRecord?) {
        lock.lock()
        defer { lock.unlock() }
        entries[path] = Entry(modifiedAt: modifiedAt, fileSize: fileSize, record: record)
    }

    func finishScan(activePaths: Set<String>, hits: Int, misses: Int) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { activePaths.contains($0.key) }
        lastStats = Stats(hits: hits, misses: misses, entryCount: entries.count)
    }
}

enum StartupScanner {
    private final class TimestampParser {
        private let withFractional: ISO8601DateFormatter
        private let standard: ISO8601DateFormatter

        init() {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.withFractional = fractional
            self.standard = ISO8601DateFormatter()
        }

        func parse(_ string: String) -> Date? {
            withFractional.date(from: string) ?? standard.date(from: string)
        }
    }

    private struct ScanContext {
        let since: Date
        let cache: StartupScanCache?
        let timestampParser: TimestampParser
        var activePaths: Set<String> = []
        var hits = 0
        var misses = 0

        mutating func record(
            for file: URL,
            modifiedAt: Date,
            fileSize: Int,
            parse: (URL, TimestampParser) -> StartupRecord?
        ) -> StartupRecord? {
            let path = file.path
            activePaths.insert(path)
            if let cache {
                switch cache.lookup(path: path, modifiedAt: modifiedAt, fileSize: fileSize) {
                case .hit(let cached):
                    hits += 1
                    return cached
                case .miss:
                    break
                }
            }
            misses += 1
            let parsed = parse(file, timestampParser)
            if !Task.isCancelled {
                cache?.store(path: path, modifiedAt: modifiedAt, fileSize: fileSize, record: parsed)
            }
            return parsed
        }
    }

    static func startups(home: URL, since: Date, cache: StartupScanCache? = nil) -> [StartupRecord] {
        var context = ScanContext(since: since, cache: cache, timestampParser: TimestampParser())
        var records: [StartupRecord] = []
        scanClaude(home: home, context: &context, records: &records)
        if !Task.isCancelled {
            scanCodex(home: home, context: &context, records: &records)
        }
        if !Task.isCancelled {
            scanPi(home: home, context: &context, records: &records)
        }
        if !Task.isCancelled {
            cache?.finishScan(activePaths: context.activePaths, hits: context.hits, misses: context.misses)
        }
        return records
    }

    private static func scanClaude(
        home: URL,
        context: inout ScanContext,
        records: inout [StartupRecord]
    ) {
        let root = home.appendingPathComponent(".claude/projects")
        let manager = FileManager.default
        guard let projectDirs = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return }
        for dir in projectDirs {
            if Task.isCancelled { return }
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let files = try? manager.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                if Task.isCancelled { return }
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = values.contentModificationDate,
                      let fileSize = values.fileSize,
                      mtime >= context.since else { continue }
                if let record = context.record(for: file, modifiedAt: mtime, fileSize: fileSize, parse: parseClaude),
                   record.at >= context.since {
                    records.append(record)
                }
            }
        }
    }

    private static func scanCodex(
        home: URL,
        context: inout ScanContext,
        records: inout [StartupRecord]
    ) {
        let root = home.appendingPathComponent(".codex/sessions")
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
        ) else { return }
        for case let file as URL in enumerator {
            if Task.isCancelled { return }
            guard file.pathExtension == "jsonl" else { continue }
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mtime = values.contentModificationDate,
                  let fileSize = values.fileSize,
                  mtime >= context.since else { continue }
            if let record = context.record(for: file, modifiedAt: mtime, fileSize: fileSize, parse: parseCodex),
               record.at >= context.since {
                records.append(record)
            }
        }
    }

    private static func scanPi(
        home: URL,
        context: inout ScanContext,
        records: inout [StartupRecord]
    ) {
        let root = home.appendingPathComponent(".pi/agent/sessions")
        let manager = FileManager.default
        guard let sessionDirs = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return }
        for dir in sessionDirs {
            if Task.isCancelled { return }
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let files = try? manager.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                if Task.isCancelled { return }
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = values.contentModificationDate,
                      let fileSize = values.fileSize,
                      mtime >= context.since else { continue }
                if let record = context.record(for: file, modifiedAt: mtime, fileSize: fileSize, parse: parsePi),
                   record.at >= context.since {
                    records.append(record)
                }
            }
        }
    }

    private static func parseClaude(
        file: URL,
        timestampParser: TimestampParser
    ) -> StartupRecord? {
        var result: StartupRecord?
        streamLines(at: file) { line in
            guard let object = parseObject(line, requiring: "\"skill_listing\"", "\"isInitial\""),
                  object["type"] as? String == "attachment",
                  let attachment = object["attachment"] as? [String: Any],
                  attachment["type"] as? String == "skill_listing",
                  attachment["isInitial"] as? Bool == true,
                  let stamp = object["timestamp"] as? String,
                  let at = timestampParser.parse(stamp) else {
                return false
            }
            result = StartupRecord(host: .claude, at: at)
            return true
        }
        return result
    }

    private static func parseCodex(
        file: URL,
        timestampParser: TimestampParser
    ) -> StartupRecord? {
        var result: StartupRecord?
        streamLines(at: file) { line in
            guard let object = parseObject(line, requiring: "\"session_meta\"", "\"timestamp\""),
                  object["type"] as? String == "session_meta" else {
                return false
            }
            let payload = object["payload"] as? [String: Any]
            let stamp = (payload?["timestamp"] as? String) ?? (object["timestamp"] as? String)
            guard let stamp, let at = timestampParser.parse(stamp) else {
                return false
            }
            result = StartupRecord(host: .codex, at: at)
            return true
        }
        return result
    }

    private static func parsePi(
        file: URL,
        timestampParser: TimestampParser
    ) -> StartupRecord? {
        var sessionAt: Date?
        var sawAvailableSkills = false
        streamLines(at: file) { line in
            if !sawAvailableSkills, line.contains("<available_skills>") {
                sawAvailableSkills = true
            }
            if sessionAt == nil,
               let object = parseObject(line, requiring: "\"session\"", "\"timestamp\""),
               object["type"] as? String == "session",
               let stamp = object["timestamp"] as? String,
               let at = timestampParser.parse(stamp) {
                sessionAt = at
            }
            return sessionAt != nil && sawAvailableSkills
        }
        guard sawAvailableSkills, let sessionAt else { return nil }
        return StartupRecord(host: .pi, at: sessionAt)
    }

    private static func streamLines(
        at url: URL,
        chunkSize: Int = 64 * 1024,
        visit: (String) -> Bool
    ) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        var buffer = Data()
        buffer.reserveCapacity(chunkSize)
        while !Task.isCancelled {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            buffer.append(chunk)
            var lineStart = buffer.startIndex
            while let newline = buffer[lineStart...].firstIndex(of: 0x0A) {
                if newline > lineStart,
                   let line = String(data: buffer[lineStart..<newline], encoding: .utf8) {
                    if visit(line) { return }
                }
                lineStart = buffer.index(after: newline)
            }
            if lineStart == buffer.endIndex {
                buffer.removeAll(keepingCapacity: true)
            } else if lineStart > buffer.startIndex {
                buffer = Data(buffer[lineStart...])
            }
        }
        if !Task.isCancelled, !buffer.isEmpty,
           let line = String(data: buffer, encoding: .utf8) {
            _ = visit(line)
        }
    }

    private static func parseObject(
        _ line: String,
        requiring firstMarker: String,
        _ secondMarker: String? = nil
    ) -> [String: Any]? {
        guard line.contains(firstMarker) else { return nil }
        if let secondMarker, !line.contains(secondMarker) { return nil }
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}

struct LoadReport: Equatable, Sendable {
    struct HostRow: Equatable, Sendable, Identifiable {
        let host: AgentHost
        let startups: Int?
        let baselinePerStartup: Int
        let actualPerStartup: Int
        var id: AgentHost { host }
        var savedPerStartup: Int { max(0, baselinePerStartup - actualPerStartup) }
    }

    struct Day: Equatable, Sendable, Identifiable {
        let day: Date
        let savedTokens: Int
        let actualTokens: Int
        var id: Date { day }
    }

    let savedTokens: Int
    let baselineTokens: Int
    let days: [Day]
    let hosts: [HostRow]

    var ratio: Double {
        guard baselineTokens > 0, savedTokens > 0 else { return 0 }
        return Double(savedTokens) / Double(baselineTokens)
    }

    var hasData: Bool {
        baselineTokens > 0 || hosts.contains { $0.host == .antigravity }
    }

    private static let dayCount = 30

    static func firstDay(endingAt now: Date, calendar: Calendar) -> Date {
        let first = calendar.date(byAdding: .day, value: 1 - dayCount, to: now)!
        return calendar.startOfDay(for: first)
    }

    static func make(
        startups: [StartupRecord],
        history: [LoadSnapshot],
        now: Date,
        calendar: Calendar
    ) -> LoadReport {
        let since = firstDay(endingAt: now, calendar: calendar)
        let currentHistory = history.filter { $0.at >= since && $0.at <= now }
        var baselineTotal = 0
        var savedByDay: [Date: Int] = [:]
        var actualByDay: [Date: Int] = [:]
        var countedByHost: [AgentHost: Int] = [:]
        for startup in startups {
            guard startup.host != .antigravity, startup.at >= since, startup.at <= now else { continue }
            let candidates = currentHistory.filter { $0.host == startup.host && $0.at <= startup.at }
            guard let snapshot = candidates.max(by: { $0.at < $1.at }) else { continue }
            countedByHost[startup.host, default: 0] += 1
            baselineTotal += snapshot.baselineTokens
            let saved = max(0, snapshot.savedTokens)
            let day = calendar.startOfDay(for: startup.at)
            savedByDay[day, default: 0] += saved
            actualByDay[day, default: 0] += snapshot.actualTokens
        }
        let latestByHost = Dictionary(
            grouping: currentHistory, by: { $0.host }
        ).compactMapValues { $0.max(by: { $0.at < $1.at }) }
        let rows = AgentHost.allCases.compactMap { host -> HostRow? in
            guard let snapshot = latestByHost[host] else { return nil }
            return HostRow(
                host: host,
                startups: host == .antigravity ? nil : countedByHost[host] ?? 0,
                baselinePerStartup: snapshot.baselineTokens,
                actualPerStartup: snapshot.actualTokens
            )
        }
        let days = (0 ..< dayCount).compactMap { offset -> Day? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: since) else { return nil }
            let day = calendar.startOfDay(for: date)
            return Day(day: day, savedTokens: savedByDay[day] ?? 0, actualTokens: actualByDay[day] ?? 0)
        }
        let savedTotal = days.reduce(0) { $0 + $1.savedTokens }
        return LoadReport(savedTokens: savedTotal, baselineTokens: baselineTotal, days: days, hosts: rows)
    }
}
