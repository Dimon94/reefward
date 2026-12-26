import Foundation
import XCTest
@testable import Reefward

extension LoadReportTests {
    @MainActor
    func testRefreshCountsOnlyTheThirtyCalendarDaysShownInTheChart() async throws {
        let data = home.appendingPathComponent("data")
        let referenceDate = Date(timeIntervalSince1970: 1_798_286_400)
        let today = Calendar.current.startOfDay(for: referenceDate)
        let firstDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -29, to: today))
        let before = firstDay.addingTimeInterval(-1)
        let history = [
            snapshot(host: .pi, at: before, indexTokens: 0, skills: [("alpha", .manualOnly, 100)]),
            snapshot(host: .pi, at: firstDay, indexTokens: 0, skills: [("alpha", .manualOnly, 200)]),
            snapshot(host: .claude, at: before, indexTokens: 0, skills: [("beta", .manualOnly, 50)]),
        ]
        try LoadHistory.append(history, to: data.appendingPathComponent("load-history.json"))
        for (index, date) in [before, firstDay, referenceDate.addingTimeInterval(-1)].enumerated() {
            let session = "{\"type\":\"session\",\"timestamp\":\"\(iso(date))\",\"skills\":\"<available_skills>\"}"
            try write(session, at: ".pi/agent/sessions/test/\(index).jsonl", modifiedAt: date)
        }
        try write(claudeLine(at: firstDay), at: ".claude/projects/test/session.jsonl", modifiedAt: firstDay)
        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data), now: { referenceDate })
        await model.refreshLoadReport()

        let report = try XCTUnwrap(model.loadReport)
        XCTAssertEqual(report.days.count, 30)
        XCTAssertEqual(report.days.first?.day, firstDay)
        XCTAssertEqual(report.days.last?.day, today)
        XCTAssertEqual(report.days.first?.savedTokens, 200)
        XCTAssertEqual(report.days.last?.savedTokens, 200)
        XCTAssertEqual(report.savedTokens, report.days.reduce(0) { $0 + $1.savedTokens })
        XCTAssertEqual(report.savedTokens, 400)
        XCTAssertEqual(report.baselineTokens, 400)
        XCTAssertEqual(report.hosts.first { $0.host == .pi }?.startups, 2)
        XCTAssertEqual(report.hosts.first { $0.host == .claude }?.startups, 0)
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
