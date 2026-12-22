import Foundation
import XCTest
@testable import Reefward

final class RegistryV3Tests: XCTestCase {
    func testV1AndV2MigrateWithOneExactSnapshotAndNoTakeover() async throws {
        for version in [1, 2] {
            let directory = try temporaryDirectory()
            let registryURL = directory.appendingPathComponent("registry.json")
            let original = legacyRegistryBytes(version: version)
            try original.write(to: registryURL)

            let result = await Persistence(directoryURL: directory).loadRegistry()

            guard case .ready(let document) = result else {
                XCTFail("Registry v\(version) 应迁移成功，实际结果为 \(result)")
                continue
            }
            XCTAssertEqual(document.schemaVersion, 3)
            XCTAssertTrue(document.managedSkills.isEmpty)
            XCTAssertEqual(document.projectScanRoots, [
                ProjectScanRootRecord(canonicalPath: "/projects", asFoundPath: "/projects"),
            ])
            XCTAssertEqual(document.sourceMappings["/installation"],
                           SourceMappingRecord(skillSourceKey: "github.com/Owner/repo", repositoryRelativePath: ""))
            XCTAssertEqual(document.visibilityClaims, version == 1 ? [] : [
                claim("alpha", .claude, .indexed),
                claim("beta", .claude, .direct),
                claim("gamma", .codex, .manualOnly),
                claim("delta", .codex, .disabled),
            ])
            XCTAssertEqual(try JSONDecoder().decode(RegistryDocument.self, from: Data(contentsOf: registryURL)),
                           document)
            let reopened = await Persistence(directoryURL: directory).loadRegistry()
            XCTAssertEqual(reopened, result)
            let snapshots = try snapshotURLs(in: directory, version: version)
            XCTAssertEqual(snapshots.count, 1)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(snapshots.first)), original)
        }
        XCTAssertNil(ExposureLevel(rawValue: "nameOnly"))
    }

    func testV2ChangedAfterSnapshotAndFutureVersionKeepRegistryBytes() async throws {
        let directory = try temporaryDirectory()
        let registryURL = directory.appendingPathComponent("registry.json")
        let original = legacyRegistryBytes(version: 2)
        let externalBytes = Data(#"{"schemaVersion":99,"futureField":"外部修改"}"#.utf8)
        try original.write(to: registryURL)
        let persistence = Persistence(directoryURL: directory, beforeAtomicReplace: {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            if files.contains(where: { $0.hasPrefix("registry.v2.pre-migration-") }) {
                try externalBytes.write(to: registryURL, options: .atomic)
            }
        })

        let drift = await persistence.loadRegistry()
        XCTAssertEqual(drift, .restricted(RegistryRecovery(kind: .externallyModified, evidenceURL: registryURL)))
        XCTAssertEqual(try Data(contentsOf: registryURL), externalBytes)
        let snapshots = try snapshotURLs(in: directory, version: 2)
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(snapshots.first)), original)

        let future = await Persistence(directoryURL: directory).loadRegistry()
        XCTAssertEqual(future, .restricted(RegistryRecovery(kind: .unknownFutureVersion, evidenceURL: registryURL)))
        XCTAssertEqual(try Data(contentsOf: registryURL), externalBytes)
    }

    func testV2RejectsClaimsOutsideItsHostExposureMatrixBeforeMigration() async throws {
        for (host, level) in [("pi", "fullyDisabled"), ("codex", "nameOnly")] {
            let directory = try temporaryDirectory()
            let registryURL = directory.appendingPathComponent("registry.json")
            let original = Data("""
            {
                "schemaVersion":2,
                "projectScanRoots":[],
                "sourceMappings":{},
                "checkoutObservations":{},
                "visibilityClaims":[
                    {"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"alpha","host":"\(host)","exposureLevel":"\(level)"}
                ]
            }
            """.utf8)
            try original.write(to: registryURL)

            let result = await Persistence(directoryURL: directory).loadRegistry()

            XCTAssertFalse(FileManager.default.fileExists(atPath: registryURL.path), "\(host)/\(level)")
            XCTAssertTrue(try snapshotURLs(in: directory, version: 2).isEmpty, "\(host)/\(level)")
            guard case .restricted(let recovery) = result else {
                XCTFail("Registry v2 的 \(host)/\(level) 应进入受限恢复")
                continue
            }
            XCTAssertEqual(recovery.kind, .corrupt)
            XCTAssertEqual(try Data(contentsOf: recovery.evidenceURL), original)
        }
    }

    func testRegistryPersistsTakeoverAndMergesClaimChangesWithoutTouchingOtherSlots() async throws {
        let directory = try temporaryDirectory()
        let registryURL = directory.appendingPathComponent("registry.json")
        try legacyRegistryBytes(version: 2).write(to: registryURL)
        let persistence = Persistence(directoryURL: directory)
        let registry = AppRegistry(persistence: persistence)
        _ = await registry.load()
        let managed = ManagedSkillRecord(
            skillSourceKey: "github.com/Owner/repo",
            repositoryRelativePath: "alpha",
            upstreamCheckoutCanonicalPath: "/checkout",
            directorySlug: "alpha"
        )
        let initialClaims = [AgentHost.claude, .codex, .pi].map { claim("alpha", $0, .indexed) }

        try await registry.upsertManagedSkill(managed, initialClaims: initialClaims)
        try await registry.setVisibilityClaims([claim("alpha", .claude, .direct), claim("alpha", .pi, .disabled)])
        try await registry.upsertManagedSkill(managed, initialClaims: initialClaims)

        let reopened = AppRegistry(persistence: Persistence(directoryURL: directory))
        _ = await reopened.load()
        let records = await reopened.managedSkills()
        let claims = await reopened.visibilityClaims()
        XCTAssertEqual(records, [managed])
        XCTAssertEqual(Set(claims), Set([
            claim("alpha", .claude, .direct), claim("alpha", .codex, .indexed), claim("alpha", .pi, .indexed).disabled(),
            claim("beta", .claude, .direct), claim("gamma", .codex, .manualOnly), claim("delta", .codex, .disabled),
        ]))

        try await reopened.setVisibilityClaims([claim("alpha", .antigravity, .indexed)])
        try await reopened.setIndexMode(.cliTop5, for: .antigravity)
        let upgraded = AppRegistry(persistence: Persistence(directoryURL: directory))
        _ = await upgraded.load()
        let upgradedClaims = await upgraded.visibilityClaims()
        let upgradedMode = await upgraded.indexMode(for: .antigravity)
        XCTAssertEqual(Set(upgradedClaims), Set(claims + [claim("alpha", .antigravity, .indexed)]))
        XCTAssertEqual(upgradedMode, .cliTop5)
    }

    func testInvalidIndexPreferencesRequireRecovery() async throws {
        for invalid in [#"{"unknown":"catalog"}"#, #"{"pi":"bad"}"#, "null"] {
            let directory = try temporaryDirectory()
            let bytes = Data("""
            {"schemaVersion":3,"projectScanRoots":[],"sourceMappings":{},"checkoutObservations":{},
             "managedSkills":[],"visibilityClaims":[],"indexModes":\(invalid)}
            """.utf8)
            try bytes.write(to: directory.appendingPathComponent("registry.json"))
            guard case .restricted(let recovery) = await Persistence(directoryURL: directory).loadRegistry() else {
                XCTFail("非法偏好应进入受限恢复：\(invalid)")
                continue
            }
            XCTAssertEqual(recovery.kind, .corrupt)
        }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func snapshotURLs(in directory: URL, version: Int) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("registry.v\(version).pre-migration-") }
    }

    private func claim(_ path: String, _ host: AgentHost, _ level: ExposureLevel) -> VisibilityClaim {
        VisibilityClaim(
            skillSourceKey: "github.com/Owner/repo",
            repositoryRelativePath: path,
            host: host,
            exposureLevel: level
        )
    }

    private func legacyRegistryBytes(version: Int) -> Data {
        let claims = version == 1 ? "" : """
        ,"visibilityClaims":[
            {"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"alpha","host":"claude","exposureLevel":"nameOnly"},
            {"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"beta","host":"claude","exposureLevel":"fullyExposed"},
            {"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"gamma","host":"codex","exposureLevel":"explicitOnly"},
            {"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"delta","host":"codex","exposureLevel":"fullyDisabled"}
        ]
        """
        return Data("""
        {
            "schemaVersion":\(version),
            "projectScanRoots":[{"canonicalPath":"/projects","asFoundPath":"/projects"}],
            "sourceMappings":{"/installation":{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":""}},
            "checkoutObservations":{}\(claims)
        }
        """.utf8)
    }
}
