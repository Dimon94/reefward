import CryptoKit
import Foundation
import XCTest
@testable import Reefward

final class LoadReportTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private var now: Date {
        Date(timeIntervalSince1970: 1_750_000_000)
    }

    private func secondsAgo(_ seconds: TimeInterval) -> Date {
        now.addingTimeInterval(-seconds)
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    @discardableResult
    private func write(_ content: String, at path: String, modifiedAt: Date? = nil) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try content.write(to: url, atomically: true, encoding: .utf8)
        if let modifiedAt {
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
        return url
    }

    private func snapshot(
        host: AgentHost,
        at: Date,
        indexTokens: Int,
        skills: [(String, ExposureLevel, Int)]
    ) -> LoadSnapshot {
        LoadSnapshot(
            at: at,
            host: host,
            indexTokens: indexTokens,
            skills: skills.map { LoadSnapshot.Skill(name: $0.0, level: $0.1, tokens: $0.2) }
        )
    }

    private func claudeLine(at date: Date) -> String {
        "{\"type\":\"attachment\",\"timestamp\":\"\(iso(date))\",\"attachment\":{\"type\":\"skill_listing\",\"isInitial\":true}}"
    }

    private func codexLine(at date: Date) -> String {
        "{\"type\":\"session_meta\",\"timestamp\":\"\(iso(date))\",\"payload\":{}}"
    }

    func testReportAggregatesStartupsAcrossHostsAndLevels() throws {
        let claudeStart1 = secondsAgo(5 * 86400)
        let claudeStart2 = secondsAgo(3 * 86400)
        let codexStart1 = secondsAgo(4 * 86400)
        let codexStart2 = secondsAgo(2 * 86400)
        try write(
            claudeLine(at: claudeStart1) + "\n",
            at: ".claude/projects/proj-a/session1.jsonl",
            modifiedAt: claudeStart1
        )
        try write(
            claudeLine(at: claudeStart2) + "\n",
            at: ".claude/projects/proj-a/session2.jsonl",
            modifiedAt: claudeStart2
        )
        try write(
            codexLine(at: codexStart1) + "\n",
            at: ".codex/sessions/2025/06/10/c1.jsonl",
            modifiedAt: codexStart1
        )
        try write(
            codexLine(at: codexStart2) + "\n",
            at: ".codex/sessions/2025/06/12/c2.jsonl",
            modifiedAt: codexStart2
        )

        let claudeSnapshot = snapshot(
            host: .claude,
            at: secondsAgo(10 * 86400),
            indexTokens: 300,
            skills: [
                ("alpha", .direct, 400),
                ("beta", .indexed, 2000),
                ("gamma", .manualOnly, 100),
                ("delta", .disabled, 999),
            ]
        )
        let codexSnapshot = snapshot(
            host: .codex,
            at: secondsAgo(10 * 86400),
            indexTokens: 150,
            skills: [
                ("epsilon", .indexed, 1000),
                ("zeta", .manualOnly, 250),
            ]
        )

        let since = now.addingTimeInterval(-30 * 86400)
        let startups = StartupScanner.startups(home: home, since: since)
        let report = LoadReport.make(
            startups: startups,
            history: [claudeSnapshot, codexSnapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )

        let claudeBaseline = 400 + 2000 + 100
        let claudeActual = 400 + 300
        let codexBaseline = 1000 + 250
        let codexActual = 150
        let expectedBaseline = 2 * claudeBaseline + 2 * codexBaseline
        let expectedSaved = 2 * (claudeBaseline - claudeActual) + 2 * (codexBaseline - codexActual)
        XCTAssertEqual(report.baselineTokens, expectedBaseline)
        XCTAssertEqual(report.savedTokens, expectedSaved)
        XCTAssertEqual(report.ratio, Double(expectedSaved) / Double(expectedBaseline), accuracy: 0.0001)

        let calendar = Calendar(identifier: .gregorian)
        XCTAssertEqual(report.days.count, 30)
        let claudeDay = calendar.startOfDay(for: claudeStart1)
        let claudeDay2 = calendar.startOfDay(for: claudeStart2)
        let codexDay = calendar.startOfDay(for: codexStart1)
        let codexDay2 = calendar.startOfDay(for: codexStart2)
        for day in report.days {
            switch day.day {
            case claudeDay, claudeDay2:
                XCTAssertEqual(day.savedTokens, claudeBaseline - claudeActual)
            case codexDay, codexDay2:
                XCTAssertEqual(day.savedTokens, codexBaseline - codexActual)
            default:
                XCTAssertEqual(day.savedTokens, 0)
            }
        }

        let rows = Dictionary(uniqueKeysWithValues: report.hosts.map { ($0.host, $0) })
        XCTAssertEqual(rows[.claude]?.startups, 2)
        XCTAssertEqual(rows[.claude]?.baselinePerStartup, claudeBaseline)
        XCTAssertEqual(rows[.claude]?.actualPerStartup, claudeActual)
        XCTAssertEqual(rows[.claude]?.savedPerStartup, claudeBaseline - claudeActual)
        XCTAssertEqual(rows[.codex]?.startups, 2)
        XCTAssertEqual(rows[.codex]?.baselinePerStartup, codexBaseline)
        XCTAssertEqual(rows[.codex]?.actualPerStartup, codexActual)
        XCTAssertNil(rows[.pi])
    }

    func testStartupsUseSnapshotInEffectAtTheirTime() throws {
        let beforeFirst = secondsAgo(25 * 86400)
        let duringFirst = secondsAgo(12 * 86400)
        let duringSecond = secondsAgo(2 * 86400)
        for (index, date) in [beforeFirst, duringFirst, duringSecond].enumerated() {
            try write(
                claudeLine(at: date) + "\n",
                at: ".claude/projects/proj/s\(index).jsonl",
                modifiedAt: date
            )
        }
        let first = snapshot(
            host: .claude,
            at: secondsAgo(20 * 86400),
            indexTokens: 100,
            skills: [("alpha", .indexed, 1000)]
        )
        let second = snapshot(
            host: .claude,
            at: secondsAgo(5 * 86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 1000)]
        )
        let since = now.addingTimeInterval(-30 * 86400)
        let report = LoadReport.make(
            startups: StartupScanner.startups(home: home, since: since),
            history: [first, second],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        let firstSaved = 1000 - 100
        let secondSaved = 0
        XCTAssertEqual(report.savedTokens, firstSaved + secondSaved)
        XCTAssertEqual(report.baselineTokens, 2000)
        let row = report.hosts.first { $0.host == .claude }
        XCTAssertEqual(row?.startups, 2)
        XCTAssertEqual(row?.baselinePerStartup, 1000)
        XCTAssertEqual(row?.actualPerStartup, 1000)
    }

    func testAllDirectProducesZeroSaved() throws {
        let snapshot = snapshot(
            host: .claude,
            at: secondsAgo(10 * 86400),
            indexTokens: 500,
            skills: [("alpha", .direct, 400), ("beta", .direct, 600)]
        )
        XCTAssertEqual(snapshot.savedTokens, 0)
        let report = LoadReport.make(
            startups: [StartupRecord(host: .claude, at: secondsAgo(5 * 86400))],
            history: [snapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertTrue(report.hasData)
        XCTAssertEqual(report.hosts.first { $0.host == .claude }?.actualPerStartup, 1000)
    }

    func testAntigravityRowHasNilStartupsAndExcludedFromTotals() throws {
        let snapshot = snapshot(
            host: .antigravity,
            at: secondsAgo(10 * 86400),
            indexTokens: 0,
            skills: [("alpha", .indexed, 1000)]
        )
        let report = LoadReport.make(
            startups: [StartupRecord(host: .antigravity, at: secondsAgo(5 * 86400))],
            history: [snapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertEqual(report.baselineTokens, 0)
        XCTAssertTrue(report.hasData)
        let row = report.hosts.first { $0.host == .antigravity }
        XCTAssertNotNil(row)
        XCTAssertNil(row?.startups)
        XCTAssertEqual(row?.baselinePerStartup, 1000)
        XCTAssertEqual(row?.actualPerStartup, 0)
        XCTAssertEqual(row?.savedPerStartup, 1000)
    }

    func testAntigravityOnlySnapshotShowsEntryWithoutStartups() throws {
        let snapshot = snapshot(
            host: .antigravity,
            at: secondsAgo(10 * 86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 400), ("beta", .manualOnly, 600)]
        )
        let report = LoadReport.make(
            startups: [],
            history: [snapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertTrue(report.hasData)
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertEqual(report.baselineTokens, 0)
        let row = report.hosts.first { $0.host == .antigravity }
        XCTAssertEqual(row?.baselinePerStartup, 1000)
        XCTAssertEqual(row?.actualPerStartup, 400)
        XCTAssertEqual(row?.savedPerStartup, 600)
    }

    func testExpiredAntigravitySnapshotIsNotReportData() throws {
        let snapshot = snapshot(
            host: .antigravity,
            at: secondsAgo(31 * 86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 400), ("beta", .manualOnly, 600)]
        )
        let report = LoadReport.make(
            startups: [],
            history: [snapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertFalse(report.hasData)
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertEqual(report.baselineTokens, 0)
        XCTAssertNil(report.hosts.first { $0.host == .antigravity })
    }

    func testNegativeSavingsClampToZero() throws {
        let startupAt = secondsAgo(2 * 86400)
        let snapshot = snapshot(
            host: .claude,
            at: secondsAgo(10 * 86400),
            indexTokens: 500,
            skills: [("alpha", .indexed, 100)]
        )
        XCTAssertEqual(snapshot.savedTokens, -400)
        let report = LoadReport.make(
            startups: [StartupRecord(host: .claude, at: startupAt)],
            history: [snapshot],
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertTrue(report.hasData)
        XCTAssertEqual(report.baselineTokens, 100)
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertEqual(report.ratio, 0)
        let day = report.days.first { $0.day == Calendar(identifier: .gregorian).startOfDay(for: startupAt) }
        XCTAssertEqual(day?.savedTokens, 0)
        XCTAssertEqual(day?.actualTokens, 500)
        let row = report.hosts.first { $0.host == .claude }
        XCTAssertEqual(row?.baselinePerStartup, 100)
        XCTAssertEqual(row?.actualPerStartup, 500)
        XCTAssertEqual(row?.savedPerStartup, 0)
        let entryText = "近 30 天少加载约 \(LoadTokenText.amount(report.savedTokens)) token"
        XCTAssertFalse(entryText.contains("-"))
        let percent = Int((report.ratio * 100).rounded())
        XCTAssertEqual(percent, 0)
    }

    func testNoSessionsHasNoData() throws {
        let since = now.addingTimeInterval(-30 * 86400)
        let startups = StartupScanner.startups(home: home, since: since)
        XCTAssertTrue(startups.isEmpty)
        let report = LoadReport.make(
            startups: startups, history: [], now: now, calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertFalse(report.hasData)
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertEqual(report.ratio, 0)
        XCTAssertEqual(report.days.count, 30)
    }

    func testCorruptPartialAndExpiredSessions() throws {
        let validDate = secondsAgo(2 * 86400)
        let corrupt = "{\"type\":\"attachment\" not json\n" + claudeLine(at: validDate) + "\n"
        let corruptURL = try write(
            corrupt, at: ".claude/projects/proj/corrupt.jsonl", modifiedAt: validDate
        )
        let partial = "{\"type\":\"attachment\",\"timestamp\":\"\(iso(validDate))\",\"attachment\":{\"type\":\"skill_l"
        let partialURL = try write(
            partial, at: ".claude/projects/proj/partial.jsonl", modifiedAt: validDate
        )
        let oldDate = now.addingTimeInterval(-31 * 86400)
        let oldURL = try write(
            claudeLine(at: oldDate) + "\n",
            at: ".claude/projects/proj/old.jsonl",
            modifiedAt: oldDate
        )
        let validURL = try write(
            claudeLine(at: validDate) + "\n",
            at: ".claude/projects/proj/valid.jsonl",
            modifiedAt: validDate
        )
        let urls = [corruptURL, partialURL, oldURL, validURL]
        let digestsBefore = try urls.map { try SHA256.hash(data: Data(contentsOf: $0)) }
        let since = now.addingTimeInterval(-30 * 86400)
        let startups = StartupScanner.startups(home: home, since: since)
        let digestsAfter = try urls.map { try SHA256.hash(data: Data(contentsOf: $0)) }
        XCTAssertEqual(digestsBefore, digestsAfter)
        XCTAssertEqual(startups.filter { $0.host == .claude }.count, 2)
        XCTAssertTrue(startups.allSatisfy { $0.at >= since })
    }

    func testSessionSecretsNeverReachHistoryFile() throws {
        let secret = "RW146-SECRET"
        let date = secondsAgo(2 * 86400)
        try write(
            claudeLine(at: date) + "\n{\"type\":\"message\",\"body\":\"\(secret)\"}\n",
            at: ".claude/projects/proj/secret.jsonl",
            modifiedAt: date
        )
        let historyURL = home.appendingPathComponent("reefward/load-history.json")
        let snap = snapshot(
            host: .claude,
            at: secondsAgo(3 * 86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 100)]
        )
        try LoadHistory.append([snap], to: historyURL)
        let since = now.addingTimeInterval(-30 * 86400)
        let history = try LoadHistory.load(from: historyURL)
        let startups = StartupScanner.startups(home: home, since: since)
        let report = LoadReport.make(
            startups: startups, history: history, now: now, calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertEqual(report.baselineTokens, 100)
        let persisted = try String(contentsOf: historyURL, encoding: .utf8)
        XCTAssertFalse(persisted.contains(secret))
    }

    func testDuplicateAppendDoesNotGrowHistory() throws {
        let historyURL = home.appendingPathComponent("reefward/load-history.json")
        let snap = snapshot(
            host: .claude,
            at: secondsAgo(3 * 86400),
            indexTokens: 10,
            skills: [("alpha", .direct, 100)]
        )
        XCTAssertEqual(try LoadHistory.load(from: historyURL), [])
        try LoadHistory.append([snap], to: historyURL)
        XCTAssertEqual(try LoadHistory.load(from: historyURL).count, 1)
        try LoadHistory.append([snap], to: historyURL)
        XCTAssertEqual(try LoadHistory.load(from: historyURL).count, 1)
        let changed = snapshot(
            host: .claude,
            at: now,
            indexTokens: 20,
            skills: [("alpha", .direct, 100)]
        )
        try LoadHistory.append([changed], to: historyURL)
        XCTAssertEqual(try LoadHistory.load(from: historyURL).count, 2)
    }

    func testSnapshotsOutsideWindowAreNotReusedOrShownAsRows() throws {
        let old = secondsAgo(31 * 86400)
        let startups = [AgentHost.claude, .codex, .pi].map { StartupRecord(host: $0, at: now) }
        let history = [AgentHost.claude, .codex, .pi].map { host in
            snapshot(
                host: host,
                at: old,
                indexTokens: 100,
                skills: [("alpha", .indexed, 1000)]
            )
        }
        let report = LoadReport.make(
            startups: startups,
            history: history,
            now: now,
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertEqual(report.baselineTokens, 0)
        XCTAssertEqual(report.savedTokens, 0)
        XCTAssertTrue(report.hosts.isEmpty)
        XCTAssertFalse(report.hasData)
    }

    func testLoadHistoryRejectsCorruptOrUnreadableFileWithoutOverwriting() throws {
        let historyURL = home.appendingPathComponent("reefward/load-history.json")
        try FileManager.default.createDirectory(
            at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: historyURL)
        XCTAssertThrowsError(try LoadHistory.load(from: historyURL))
        let snap = snapshot(
            host: .claude,
            at: secondsAgo(86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 100)]
        )
        XCTAssertThrowsError(try LoadHistory.append([snap], to: historyURL))
        XCTAssertEqual(try Data(contentsOf: historyURL), corrupt)

        let unreadableURL = home.appendingPathComponent("unreadable/load-history.json")
        try FileManager.default.createDirectory(at: unreadableURL, withIntermediateDirectories: true)
        XCTAssertThrowsError(try LoadHistory.load(from: unreadableURL))
        XCTAssertThrowsError(try LoadHistory.append([snap], to: unreadableURL))
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: unreadableURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    @MainActor
    func testRefreshLoadReportWritesEmptySnapshotForHostThatStoppedManagingAllSkills() async throws {
        let data = home.appendingPathComponent("data")
        let historyURL = data.appendingPathComponent("load-history.json")
        let managed = snapshot(
            host: .claude,
            at: secondsAgo(2 * 86400),
            indexTokens: 10,
            skills: [("alpha", .indexed, 1000)]
        )
        try LoadHistory.append([managed], to: historyURL)
        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data))
        await model.refreshLoadReport()

        let history = try LoadHistory.load(from: historyURL)
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.last?.host, .claude)
        XCTAssertEqual(history.last?.skills, [])
        XCTAssertEqual(history.last?.indexTokens, 0)
        XCTAssertEqual(Set(history.map(\.host)), [.claude])
        XCTAssertEqual(model.loadReport?.hosts.map(\.host), [.claude])
        XCTAssertEqual(model.loadReport?.hosts.first?.baselinePerStartup, 0)
        XCTAssertEqual(model.loadReport?.hosts.first?.actualPerStartup, 0)

        let emptyAt = try XCTUnwrap(history.last?.at)
        let nextStartup = LoadReport.make(
            startups: [StartupRecord(host: .claude, at: emptyAt.addingTimeInterval(60))],
            history: history,
            now: emptyAt.addingTimeInterval(120),
            calendar: Calendar(identifier: .gregorian)
        )
        XCTAssertEqual(nextStartup.baselineTokens, 0)
        XCTAssertEqual(nextStartup.savedTokens, 0)
    }

    @MainActor
    func testRefreshLoadReportWithoutManagedHistoryCreatesNoRows() async throws {
        let data = home.appendingPathComponent("data")
        let historyURL = data.appendingPathComponent("load-history.json")
        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data))
        await model.refreshLoadReport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyURL.path))
        XCTAssertEqual(model.loadReport?.hosts, [])
    }

    @MainActor
    func testRefreshLoadReportPublishesNilWhenHistoryIsCorrupt() async throws {
        let data = home.appendingPathComponent("data")
        let historyURL = data.appendingPathComponent("load-history.json")
        let valid = snapshot(
            host: .claude,
            at: secondsAgo(3 * 86400),
            indexTokens: 0,
            skills: [("alpha", .direct, 100)]
        )
        try LoadHistory.append([valid], to: historyURL)
        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data))
        await model.refreshLoadReport()
        XCTAssertNotNil(model.loadReport)

        let corrupt = Data("{corrupt".utf8)
        try corrupt.write(to: historyURL)
        await model.refreshLoadReport()
        XCTAssertNil(model.loadReport)
        XCTAssertEqual(try Data(contentsOf: historyURL), corrupt)
    }

    private func piSessionLine(at date: Date) -> String {
        "{\"type\":\"session\",\"timestamp\":\"\(iso(date))\"}"
    }

    private func fillerLines(targetBytes: Int) -> String {
        let line = "{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"" + String(repeating: "x", count: 960) + "\"}\n"
        let repeats = max(1, targetBytes / line.utf8.count)
        return String(repeating: line, count: repeats)
    }

    func testStreamingScanMatchesMultiMegabyteMalformedPartialAndPiDelayedSkills() throws {
        let claudeDate = secondsAgo(4 * 86400)
        let codexDate = secondsAgo(3 * 86400)
        let piDate = secondsAgo(2 * 86400)
        let trailingDate = secondsAgo(1 * 86400)
        let padding = fillerLines(targetBytes: 2 * 1024 * 1024)

        let claudeURL = try write(
            "{\"type\":\"attachment\" malformed\n" + claudeLine(at: claudeDate) + "\n" + padding,
            at: ".claude/projects/proj-big/big.jsonl",
            modifiedAt: claudeDate
        )
        let trailingURL = try write(
            claudeLine(at: trailingDate),
            at: ".claude/projects/proj-big/no-newline.jsonl",
            modifiedAt: trailingDate
        )
        let partialURL = try write(
            "{\"type\":\"attachment\",\"timestamp\":\"\(iso(trailingDate))\",\"attachment\":{\"type\":\"skill_l",
            at: ".claude/projects/proj-big/partial.jsonl",
            modifiedAt: trailingDate
        )
        let standardFormatter = ISO8601DateFormatter()
        let codexDateWhole = Date(timeIntervalSince1970: floor(codexDate.timeIntervalSince1970))
        let codexURL = try write(
            "{\"type\":\"message\",\"body\":\"preamble\"}\n"
                + "{\"type\":\"session_meta\",\"payload\":{\"timestamp\":\"\(standardFormatter.string(from: codexDateWhole))\"}}\n"
                + padding,
            at: ".codex/sessions/2025/06/15/big.jsonl",
            modifiedAt: codexDateWhole
        )
        let piURL = try write(
            piSessionLine(at: piDate) + "\n"
                + "{\"type\":\"message\",\"body\":\"warmup\"}\n"
                + "{\"type\":\"system\",\"content\":\"<available_skills>alpha</available_skills>\"}\n"
                + padding,
            at: ".pi/agent/sessions/s1/big.jsonl",
            modifiedAt: piDate
        )
        let piWithoutSkillsURL = try write(
            piSessionLine(at: piDate) + "\n{\"type\":\"message\",\"body\":\"no skills here\"}\n",
            at: ".pi/agent/sessions/s1/no-skills.jsonl",
            modifiedAt: piDate
        )

        let urls = [claudeURL, trailingURL, partialURL, codexURL, piURL, piWithoutSkillsURL]
        let digestsBefore = try urls.map { try SHA256.hash(data: Data(contentsOf: $0)) }
        let since = now.addingTimeInterval(-30 * 86400)
        let startups = StartupScanner.startups(home: home, since: since)
        let digestsAfter = try urls.map { try SHA256.hash(data: Data(contentsOf: $0)) }

        XCTAssertEqual(digestsBefore, digestsAfter)
        XCTAssertEqual(startups.count, 4)
        XCTAssertEqual(
            Set(startups.filter { $0.host == .claude }.map { Int($0.at.timeIntervalSince1970) }),
            Set([Int(claudeDate.timeIntervalSince1970), Int(trailingDate.timeIntervalSince1970)])
        )
        XCTAssertEqual(
            startups.first { $0.host == .codex }?.at.timeIntervalSince1970 ?? 0,
            codexDateWhole.timeIntervalSince1970,
            accuracy: 0.001
        )
        XCTAssertEqual(
            startups.first { $0.host == .pi }?.at.timeIntervalSince1970 ?? 0,
            piDate.timeIntervalSince1970,
            accuracy: 0.001
        )
    }

    func testStartupScanCacheReusesUnchangedInvalidatesModifiedAndPrunesDeletedOrExpired() throws {
        let claudeDate = secondsAgo(5 * 86400)
        let codexDate = secondsAgo(4 * 86400)
        let piDate = secondsAgo(3 * 86400)
        let claudeURL = try write(
            claudeLine(at: claudeDate) + "\n",
            at: ".claude/projects/proj/c.jsonl",
            modifiedAt: claudeDate
        )
        let codexURL = try write(
            codexLine(at: codexDate) + "\n",
            at: ".codex/sessions/2025/06/10/x.jsonl",
            modifiedAt: codexDate
        )
        let piURL = try write(
            piSessionLine(at: piDate) + "\n<available_skills>\n",
            at: ".pi/agent/sessions/s1/p.jsonl",
            modifiedAt: piDate
        )

        let cache = StartupScanCache()
        let since = now.addingTimeInterval(-30 * 86400)

        let first = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 0, misses: 3, entryCount: 3))

        let second = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(second, first)
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 3, misses: 0, entryCount: 3))

        let updatedClaudeDate = secondsAgo(1 * 86400)
        try (claudeLine(at: updatedClaudeDate) + "\n{\"type\":\"message\",\"body\":\"extra\"}\n")
            .write(to: claudeURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: updatedClaudeDate], ofItemAtPath: claudeURL.path)

        let third = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(third.count, 3)
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 2, misses: 1, entryCount: 3))
        XCTAssertEqual(
            third.first { $0.host == .claude }?.at.timeIntervalSince1970 ?? 0,
            updatedClaudeDate.timeIntervalSince1970,
            accuracy: 0.001
        )

        try FileManager.default.removeItem(at: codexURL)
        let expiredDate = now.addingTimeInterval(-31 * 86400)
        try FileManager.default.setAttributes([.modificationDate: expiredDate], ofItemAtPath: piURL.path)

        let fourth = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(fourth.map(\.host), [.claude])
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 1, misses: 0, entryCount: 1))
    }

    func testLoadHistoryAppendReturnsUpdatedSnapshotsWithSingleReadHelper() throws {
        let historyURL = home.appendingPathComponent("reefward/load-history.json")
        let snap1 = snapshot(
            host: .claude,
            at: secondsAgo(3 * 86400),
            indexTokens: 10,
            skills: [("alpha", .direct, 100)]
        )
        let afterFirst = try LoadHistory.append([snap1], to: historyURL)
        XCTAssertEqual(afterFirst.count, 1)

        let afterDuplicate = try LoadHistory.append([snap1], to: historyURL, existing: afterFirst)
        XCTAssertEqual(afterDuplicate, afterFirst)

        let snap2 = snapshot(
            host: .claude,
            at: now,
            indexTokens: 25,
            skills: [("alpha", .indexed, 100)]
        )
        let afterSecond = try LoadHistory.append([snap2], to: historyURL, existing: afterDuplicate)
        XCTAssertEqual(afterSecond.count, 2)
        XCTAssertEqual(try LoadHistory.load(from: historyURL).count, 2)
    }

    func testThirtyDayMultiMegabyteFixtureColdAndRepeatScan() throws {
        let padding = fillerLines(targetBytes: 1024 * 1024)
        for day in 1 ... 10 {
            let claudeDate = secondsAgo(Double(day) * 86400)
            let codexDate = secondsAgo(Double(day + 10) * 86400)
            let piDate = secondsAgo(Double(day + 19) * 86400)
            try write(
                claudeLine(at: claudeDate) + "\n" + padding,
                at: ".claude/projects/proj/d\(day).jsonl",
                modifiedAt: claudeDate
            )
            try write(
                codexLine(at: codexDate) + "\n" + padding,
                at: ".codex/sessions/2025/06/d\(day).jsonl",
                modifiedAt: codexDate
            )
            try write(
                piSessionLine(at: piDate) + "\n{\"type\":\"sys\",\"text\":\"<available_skills>\"}\n" + padding,
                at: ".pi/agent/sessions/s/d\(day).jsonl",
                modifiedAt: piDate
            )
        }
        let cache = StartupScanCache()
        let since = now.addingTimeInterval(-30 * 86400)
        let cold = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(cold.count, 30)
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 0, misses: 30, entryCount: 30))

        let repeatScan = StartupScanner.startups(home: home, since: since, cache: cache)
        XCTAssertEqual(repeatScan, cold)
        XCTAssertEqual(cache.stats, StartupScanCache.Stats(hits: 30, misses: 0, entryCount: 30))
    }

    private actor ScanGate {
        private var startedCount = 0
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        private var cancelledIDs: Set<UUID> = []
        private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
        private var released = false

        func enter() async -> Bool {
            startedCount += 1
            let count = startedCount
            let ready = startWaiters.filter { $0.0 <= count }
            startWaiters.removeAll { $0.0 <= count }
            for (_, continuation) in ready {
                continuation.resume()
            }
            let id = UUID()
            if !released {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if released || Task.isCancelled || cancelledIDs.contains(id) {
                            continuation.resume()
                        } else {
                            waiters[id] = continuation
                        }
                    }
                } onCancel: {
                    Task { await self.cancel(id: id) }
                }
            }
            if Task.isCancelled {
                cancelledIDs.insert(id)
                return false
            }
            return true
        }

        private func cancel(id: UUID) {
            cancelledIDs.insert(id)
            if let continuation = waiters.removeValue(forKey: id) {
                continuation.resume()
            }
        }

        func waitForStarts(_ target: Int) async {
            if startedCount >= target { return }
            await withCheckedContinuation { continuation in
                startWaiters.append((target, continuation))
            }
        }

        func release() {
            released = true
            let pending = Array(waiters.values)
            waiters.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }

        func stats() -> (started: Int, cancelled: Int) {
            (startedCount, cancelledIDs.count)
        }
    }

    @MainActor
    func testStartClearsActiveRunAndChangeExposureReturnsBeforeSlowLoadReportScanFinishes() async throws {
        let data = home.appendingPathComponent("data")
        let gate = ScanGate()
        let startupAt = secondsAgo(2 * 86400)
        let model = AppModel(
            personalRoots: [home.appendingPathComponent("skills").path],
            homeDirectory: home,
            persistence: Persistence(directoryURL: data),
            scanStartups: { _, _, _ in
                let completed = await gate.enter()
                return completed ? [StartupRecord(host: .claude, at: startupAt)] : []
            }
        )

        await model.start()
        XCTAssertNil(model.activeRun)
        XCTAssertTrue(model.registryReady)
        await gate.waitForStarts(1)
        XCTAssertNil(model.loadReport)

        let outcome = await model.changeExposure([:], sharedEntryApproved: true)
        XCTAssertEqual(outcome, .finished(issues: [:], distributedByMagpie: []))
        await gate.waitForStarts(2)
        XCTAssertNil(model.loadReport)

        await gate.release()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let stats = await gate.stats()
            if model.loadReport != nil && stats.cancelled == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(model.loadReport)
        let stats = await gate.stats()
        XCTAssertEqual(stats.started, 2)
        XCTAssertEqual(stats.cancelled, 1)
    }

    @MainActor
    func testTerminatingIgnoresInFlightLoadReportResult() async throws {
        let data = home.appendingPathComponent("data")
        let gate = ScanGate()
        let startupAt = secondsAgo(2 * 86400)
        let model = AppModel(
            personalRoots: [home.appendingPathComponent("skills").path],
            homeDirectory: home,
            persistence: Persistence(directoryURL: data),
            scanStartups: { _, _, _ in
                _ = await gate.enter()
                return [StartupRecord(host: .claude, at: startupAt)]
            }
        )

        await model.start()
        await gate.waitForStarts(1)
        model.terminateInFlightGitProcesses()
        await gate.release()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(model.loadReport)
    }
}
