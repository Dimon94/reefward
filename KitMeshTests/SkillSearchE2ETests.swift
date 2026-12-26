import Foundation
import XCTest

final class SkillSearchE2ETests: XCTestCase {
    func testS3PackagedSearchRanksFivePathsAndReadsOnlyTheCurrentHostIndex() throws {
        let fixture = try makeFixture()
        let host = fixture.appendingPathComponent("codex")
        let otherHost = fixture.appendingPathComponent("claude")
        let rows = try [
            installSkill("d-description", name: "fourth", description: "about PROBE", in: host),
            installSkill("ß-name", name: "with probe", in: host),
            installSkill("b-description", name: "second", description: "about probe", in: host),
            installSkill("z-exact", name: "Probe", in: host),
            installSkill("c-description", name: "third", description: "about probe", in: host),
            installSkill("z-name", name: "PROBE first", in: host),
            installSkill("a-description", name: "first", description: "about probe", in: host),
        ] + (0..<93).map { try installSkill("unrelated-\($0)", name: "unrelated-\($0)", in: host) }
        try JSONEncoder().encode(rows).write(to: host.appendingPathComponent("index.json"))
        let other = try installSkill("other", name: "other-host-only", in: otherHost)
        try JSONEncoder().encode([other]).write(to: otherHost.appendingPathComponent("index.json"))
        let excluded = ["manual-only", "disabled-only", "automatic-only"]
        for keyword in excluded {
            _ = try installSkill(keyword, name: keyword, in: host)
        }
        let before = try contents(of: fixture)

        let result = try run([" \t PROBE \n"], in: host)
        let expected = ["z-exact", "z-name", "ß-name", "a-description", "b-description"]
            .map { host.appendingPathComponent("\($0)/SKILL.md").path }
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(Data(result.stdout.utf8), Data((expected.joined(separator: "\n") + "\n").utf8))
        XCTAssertEqual(result.stderr, "")
        for path in expected {
            XCTAssertFalse(try Data(contentsOf: URL(fileURLWithPath: path)).isEmpty)
        }

        for keyword in excluded + ["other-host-only", "pro.*"] {
            let empty = try run([keyword], in: host)
            XCTAssertEqual(empty.status, 0, keyword)
            XCTAssertEqual(empty.stdout, "", keyword)
            XCTAssertEqual(empty.stderr, "", keyword)
        }
        XCTAssertEqual(try contents(of: fixture), before)

        let evidence = XCTAttachment(string: result.stdout)
        evidence.name = "S3 实际 stdout"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testS4PackagedSearchReportsIndexAndArgumentErrorsOnStderr() throws {
        let fixture = try makeFixture()
        let index = fixture.appendingPathComponent("index.json")
        let missing = try run(["probe"], in: fixture)
        XCTAssertEqual(missing.status, 1)
        XCTAssertEqual(missing.stdout, "")
        XCTAssertTrue(missing.stderr.contains("index.json"))

        for invalid in ["[", #"[{"name":"probe","description":"","skill_md_path":"relative/SKILL.md"}]"#] {
            try Data(invalid.utf8).write(to: index)
            let result = try run(["probe"], in: fixture)
            XCTAssertEqual(result.status, 1, invalid)
            XCTAssertEqual(result.stdout, "", invalid)
            XCTAssertTrue(result.stderr.contains("index.json"), invalid)
        }

        for arguments in [[], [" \t\n"], ["probe", "extra"]] {
            let result = try run(arguments, in: fixture)
            XCTAssertEqual(result.status, 2, "\(arguments)")
            XCTAssertEqual(result.stdout, "", "\(arguments)")
            XCTAssertTrue(result.stderr.contains("关键词"), "\(arguments)")
        }
    }

    func testPackagedSearchRejectsNonRegularIndexInCurrentDirectory() throws {
        let fixture = try makeFixture()
        let index = fixture.appendingPathComponent("index.json")
        let localData = fixture.appendingPathComponent("example.json")
        try Data("[]".utf8).write(to: localData)
        try FileManager.default.createSymbolicLink(atPath: index.path, withDestinationPath: localData.lastPathComponent)
        let linked = try run(["probe"], in: fixture)
        XCTAssertEqual(linked.status, 1)
        XCTAssertEqual(linked.stdout, "")
        XCTAssertTrue(linked.stderr.contains("index.json"))

        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        let directory = try run(["probe"], in: fixture)
        XCTAssertEqual(directory.status, 1)
        XCTAssertEqual(directory.stdout, "")
        XCTAssertTrue(directory.stderr.contains("index.json"))
    }

    private func makeFixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func installSkill(_ slug: String, name: String, description: String = "", in host: URL) throws -> [String: String] {
        let directory = host.appendingPathComponent(slug)
        let path = directory.appendingPathComponent("SKILL.md")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("# \(name)\n\(description)\n".utf8).write(to: path)
        return ["name": name, "description": description, "skill_md_path": path.path]
    }

    private func contents(of directory: URL) throws -> [String: Data] {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        return try Dictionary(uniqueKeysWithValues: paths.map { path in
            let url = directory.appendingPathComponent(path)
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            return (path, isDirectory ? Data() : try Data(contentsOf: url))
        })
    }

    private func run(_ arguments: [String], in directory: URL) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = try XCTUnwrap(Bundle.main.url(forAuxiliaryExecutable: "kitmesh-skill-search"))
        process.currentDirectoryURL = directory
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self), String(decoding: errors, as: UTF8.self))
    }
}
