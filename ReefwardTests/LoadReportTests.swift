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
}
