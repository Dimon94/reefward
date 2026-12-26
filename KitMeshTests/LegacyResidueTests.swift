import Foundation
import XCTest
@testable import KitMesh

final class LegacyResidueTests: XCTestCase {
    func testInspectAndUninstallOnlyChangeVerifiedPiFiles() throws {
        let handler: any LegacyResidueHandling = FileSystemLegacyResidueHandler()
        let homeDirectory = try makeHome()
        XCTAssertTrue(handler.inspect(homeDirectory: homeDirectory).isEmpty)
        let owned = [
            ".pi/agent/extensions/reefward-visibility/index.ts": #"export const REEFWARD_PI_EXTENSION_VERSION = "1";"#,
            ".pi/agent/reefward/visibility.json": #"{"hiddenSkills":["alpha"],"disabledSkills":[]}"#,
            ".pi/agent/reefward/visibility.json.reefward-backup": "{}",
            ".pi/agent/reefward/visibility.json.reefward-backup-missing": "",
        ]
        let unknownExtension = ".pi/agent/extensions/pagugu-visibility/index.ts"
        let shared = [
            ".claude/settings.json": #"{"skillOverrides":{"alpha":"off"},"other":true}"#,
            ".claude/settings.json.reefward-backup": #"{"other":true}"#,
            ".codex/config.toml": "model = \"test\"\n[[skills.config]] # 用户可以有其他设置\npath = \"/alpha\"\nenabled = false\n",
            ".codex/config.toml.reefward-backup": "model = \"test\"\n",
            ".codex/agents/openai.yaml": "policy:\n  allow_implicit_invocation: false\n",
            ".codex/agents/openai.yaml.reefward-backup-missing": "",
        ]
        let preserved = shared.merging([
            unknownExtension: #"// export const PAGUGU_PI_EXTENSION_VERSION = "1";"#,
            ".pi/agent/extensions/reefward-visibility/custom.txt": "用户文件",
            ".pi/agent/extensions/custom/index.ts": "export default () => {}",
            ".pi/agent/reefward/visibility.json.reefward-backup-personal": "用户备份\n",
            ".pi/agent/reefward/visibility.json.reefward-backup-missing.old": "用户旧副本\r\n",
        ], uniquingKeysWith: { _, extra in extra })
        let fixtures = owned.merging(preserved, uniquingKeysWith: { _, extra in extra })
        for (path, contents) in fixtures {
            try write(contents, at: path, in: homeDirectory)
        }

        let report = handler.inspect(homeDirectory: homeDirectory)

        XCTAssertTrue(report.hasRemovablePiArtifacts)
        XCTAssertEqual(Set(report.removablePiPaths), Set(owned.keys.map { homeDirectory.appendingPathComponent($0).path }))
        XCTAssertEqual(report.unrecognizedPiExtensionPath, homeDirectory.appendingPathComponent(unknownExtension).path)
        XCTAssertEqual(Set(report.sharedConfigHints.map(\.path)),
                       Set(shared.keys.map { homeDirectory.appendingPathComponent($0).path }))
        XCTAssertTrue(report.sharedConfigHints.contains { $0.host == .claude && $0.manualCleanupSteps.contains("skillOverrides") })
        XCTAssertTrue(report.sharedConfigHints.contains { $0.host == .codex && $0.manualCleanupSteps.contains("[[skills.config]]") })
        XCTAssertTrue(report.sharedConfigHints.contains { $0.host == .codex && $0.manualCleanupSteps.contains("allow_implicit_invocation") })
        try assertContents(fixtures, in: homeDirectory)

        let remaining = try handler.uninstallLegacyPiArtifacts(homeDirectory: homeDirectory)

        XCTAssertFalse(remaining.hasRemovablePiArtifacts)
        XCTAssertTrue(remaining.removablePiPaths.isEmpty)
        XCTAssertEqual(remaining.unrecognizedPiExtensionPath, report.unrecognizedPiExtensionPath)
        XCTAssertEqual(remaining.sharedConfigHints, report.sharedConfigHints)
        for path in owned.keys {
            XCTAssertFalse(FileManager.default.fileExists(atPath: homeDirectory.appendingPathComponent(path).path))
        }
        try assertContents(preserved, in: homeDirectory)
    }

    func testHistoricalPiVersionCanBeUninstalledFromItsOriginalPaths() throws {
        let handler = FileSystemLegacyResidueHandler()
        let homeDirectory = try makeHome()
        let extensionPath = ".pi/agent/extensions/pagugu-visibility/index.ts"
        try write(#"export const PAGUGU_PI_EXTENSION_VERSION = "1";"#, at: extensionPath, in: homeDirectory)
        try write("{}", at: ".pi/agent/pagugu/visibility.json", in: homeDirectory)
        let unrelated = [
            ".claude/settings.json": #"{"permissions":{}}"#,
            ".codex/config.toml": "model = \"test\" # [[skills.config]]\n",
        ]
        for (path, contents) in unrelated { try write(contents, at: path, in: homeDirectory) }

        let remaining = try handler.uninstallLegacyPiArtifacts(homeDirectory: homeDirectory)

        XCTAssertTrue(remaining.isEmpty)
        for path in [".pi/agent/extensions/pagugu-visibility", ".pi/agent/pagugu"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: homeDirectory.appendingPathComponent(path).path))
        }
        try assertContents(unrelated, in: homeDirectory)
    }

    func testSymlinkToMarkedPiExtensionDoesNotAuthorizeUninstall() throws {
        let handler = FileSystemLegacyResidueHandler()
        let homeDirectory = try makeHome()
        let target = try makeHome()
        let marker = #"export const REEFWARD_PI_EXTENSION_VERSION = "1";"#
        try write(marker, at: "index.ts", in: target)
        let extensionDirectory = homeDirectory.appendingPathComponent(".pi/agent/extensions")
        let link = extensionDirectory.appendingPathComponent("reefward-visibility")
        try FileManager.default.createDirectory(at: extensionDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let visibilityPath = ".pi/agent/reefward/visibility.json"
        try write("{}", at: visibilityPath, in: homeDirectory)

        let report = try handler.uninstallLegacyPiArtifacts(homeDirectory: homeDirectory)

        XCTAssertFalse(report.hasRemovablePiArtifacts)
        XCTAssertEqual(report.unrecognizedPiExtensionPath, link.appendingPathComponent("index.ts").path)
        XCTAssertTrue(report.sharedConfigHints.contains { $0.host == .pi &&
            $0.path == homeDirectory.appendingPathComponent(visibilityPath).path })
        try assertContents(["index.ts": marker], in: target)
        try assertContents([visibilityPath: "{}"], in: homeDirectory)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
    }

    private func makeHome() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func write(_ contents: String, at path: String, in home: URL) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func assertContents(_ files: [String: String], in home: URL) throws {
        for (path, contents) in files {
            XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent(path)), Data(contents.utf8), path)
        }
    }
}
