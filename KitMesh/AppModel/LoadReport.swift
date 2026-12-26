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

    static func append(_ snapshots: [LoadSnapshot], to url: URL) throws {
        let existing = try load(from: url)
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
        guard result.count != existing.count else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(result)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

struct StartupRecord: Equatable, Sendable {
    let host: AgentHost
    let at: Date
}

enum StartupScanner {
    static func startups(home: URL, since: Date) -> [StartupRecord] {
        scanClaude(home: home, since: since) + scanCodex(home: home, since: since) + scanPi(home: home, since: since)
    }

    private static func scanClaude(home: URL, since: Date) -> [StartupRecord] {
        let root = home.appendingPathComponent(".claude/projects")
        let manager = FileManager.default
        guard let projectDirs = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return [] }
        var records: [StartupRecord] = []
        for dir in projectDirs {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let files = try? manager.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                guard let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      mtime >= since else { continue }
                guard let lines = readLines(file) else { continue }
                for line in lines {
                    guard let object = parseObject(line),
                          object["type"] as? String == "attachment",
                          let attachment = object["attachment"] as? [String: Any],
                          attachment["type"] as? String == "skill_listing",
                          attachment["isInitial"] as? Bool == true,
                          let stamp = object["timestamp"] as? String,
                          let at = parseTimestamp(stamp),
                          at >= since else { continue }
                    records.append(StartupRecord(host: .claude, at: at))
                    break
                }
            }
        }
        return records
    }

    private static func scanCodex(home: URL, since: Date) -> [StartupRecord] {
        let root = home.appendingPathComponent(".codex/sessions")
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return [] }
        var records: [StartupRecord] = []
        for case let file as URL in enumerator {
            guard file.pathExtension == "jsonl" else { continue }
            guard let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  mtime >= since else { continue }
            guard let lines = readLines(file) else { continue }
            for line in lines {
                guard let object = parseObject(line),
                      object["type"] as? String == "session_meta" else { continue }
                let payload = object["payload"] as? [String: Any]
                let stamp = (payload?["timestamp"] as? String) ?? (object["timestamp"] as? String)
                guard let stamp, let at = parseTimestamp(stamp), at >= since else { continue }
                records.append(StartupRecord(host: .codex, at: at))
                break
            }
        }
        return records
    }

    private static func scanPi(home: URL, since: Date) -> [StartupRecord] {
        let root = home.appendingPathComponent(".pi/agent/sessions")
        let manager = FileManager.default
        guard let sessionDirs = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil
        ) else { return [] }
        var records: [StartupRecord] = []
        for dir in sessionDirs {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let files = try? manager.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                guard let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      mtime >= since else { continue }
                guard let text = FileManager.default.contents(atPath: file.path).flatMap({ String(data: $0, encoding: .utf8) }),
                      text.contains("<available_skills>") else { continue }
                for line in text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
                    guard let object = parseObject(line),
                          object["type"] as? String == "session",
                          let stamp = object["timestamp"] as? String,
                          let at = parseTimestamp(stamp),
                          at >= since else { continue }
                    records.append(StartupRecord(host: .pi, at: at))
                    break
                }
            }
        }
        return records
    }

    private static func readLines(_ url: URL) -> [String]? {
        guard let data = FileManager.default.contents(atPath: url.path),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private static func parseObject(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private static func parseTimestamp(_ string: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)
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
