import Foundation
import XCTest
@testable import Reefward

final class SkillCatalogTests: XCTestCase {
    func testStarterRepositoriesIncludeExpectedDefaultsAndValidate() throws {
        let addresses = StarterRepository.defaults.map(\.address)
        XCTAssertTrue(addresses.contains("anthropics/skills"))
        XCTAssertTrue(addresses.contains("ComposioHQ/awesome-claude-skills"))
        for repo in StarterRepository.defaults {
            let parsed = try PublicGitAddress(repo.address)
            XCTAssertEqual(parsed.url.scheme, "https")
            XCTAssertNotNil(repo.validatedAddress)
        }
    }

    func testCatalogClientRejectsShortQuery() async {
        let client = SkillsSHCatalogClient { _ in
            XCTFail("Network should not be called for short queries")
            throw URLError(.cancelled)
        }
        do {
            _ = try await client.search(query: "a", limit: 20)
            XCTFail("Expected queryTooShort")
        } catch let error as SkillsCatalogError {
            XCTAssertEqual(error, .queryTooShort)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCatalogClientDecodesPaginatesDeduplicatesAndFiltersUnsafeSources() async throws {
        let json = """
        {
          "query": "pdf",
          "count": 4,
          "skills": [
            {
              "id": "anthropics/skills/pdf",
              "source": "anthropics/skills",
              "skillId": "pdf",
              "name": "pdf",
              "description": "Edit and extract PDF documents",
              "installs": 256310
            },
            {
              "id": "anthropics/skills/pdf",
              "source": "anthropics/skills",
              "skillId": "pdf",
              "name": "pdf",
              "installs": 256310
            },
            {
              "id": "bad/credentialed",
              "source": "https://user:secret@github.com/evil/skills.git",
              "skillId": "evil",
              "name": "evil"
            },
            {
              "id": "bad/file",
              "source": "file:///tmp/repo",
              "skillId": "local",
              "name": "local"
            },
            {
              "id": "obra/superpowers/code-review",
              "source": "obra/superpowers",
              "skillId": "code-review",
              "name": "code-review",
              "subpath": "skills/code-review",
              "installs": 1200
            }
          ]
        }
        """
        let client = SkillsSHCatalogClient { request in
            let url = try XCTUnwrap(request.url)
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let queryItems = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(queryItems["q"], "pdf")
            XCTAssertEqual(queryItems["limit"], "4")
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            return (Data(json.utf8), response)
        }

        let page = try await client.search(query: "  pdf  ", limit: 4)
        XCTAssertEqual(page.query, "pdf")
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.requestedLimit, 4)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].id, "anthropics/skills/pdf")
        XCTAssertEqual(page.items[0].description, "Edit and extract PDF documents")
        XCTAssertEqual(page.items[0].formattedInstalls, "256.3k 安装")
        XCTAssertEqual(page.items[1].id, "obra/superpowers/code-review")
        XCTAssertEqual(page.items[1].preferredSelectionHint, "skills/code-review")
        XCTAssertEqual(page.items[1].formattedInstalls, "1.2k 安装")
    }

    func testCatalogClientSurfacesHTTPAndNetworkErrors() async {
        let httpClient = SkillsSHCatalogClient { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 503,
                httpVersion: nil,
                headerFields: nil
            )!
            return (Data(), response)
        }
        do {
            _ = try await httpClient.search(query: "pdf", limit: 20)
            XCTFail("Expected httpError")
        } catch let error as SkillsCatalogError {
            XCTAssertEqual(error, .httpError(503))
            XCTAssertTrue(error.localizedDescription.contains("503"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let offlineClient = SkillsSHCatalogClient { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await offlineClient.search(query: "pdf", limit: 20)
            XCTFail("Expected network error")
        } catch let error as SkillsCatalogError {
            if case .network = error {
                XCTAssertTrue(error.localizedDescription.contains("精选仓库"))
            } else {
                XCTFail("Expected network error, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testReadModelMarksInstalledRepositoriesAndCatalogItems() throws {
        let anthropicAddress = try PublicGitAddress("anthropics/skills")
        let pdfID = SkillIdentity(sourceKey: anthropicAddress.sourceKey, repositoryRelativePath: "skills/pdf")
        let pdfEntry = SkillDirectoryEntry(
            id: pdfID,
            displayName: "pdf",
            canonicalPath: "/tmp/anthropics/skills/pdf",
            installations: []
        )
        let sourceItem = SkillSourceItem(
            id: anthropicAddress.sourceKey,
            displayName: "skills",
            skills: [pdfEntry],
            checkouts: [SkillSourceCheckout(canonicalPath: "/tmp/anthropics")]
        )
        let readModel = SkillReadModel(
            sources: [sourceItem],
            unattributedInstallations: [],
            issues: [],
            scanOutcome: .complete
        )

        XCTAssertTrue(readModel.isRepositoryInstalled("anthropics/skills"))
        XCTAssertEqual(readModel.installedSkillCount(forRepository: "anthropics/skills"), 1)
        XCTAssertFalse(readModel.isRepositoryInstalled("ComposioHQ/awesome-claude-skills"))

        let pdfCatalogItem = SkillsCatalogItem(
            id: "anthropics/skills/pdf",
            skillID: "pdf",
            name: "pdf",
            description: "",
            source: "anthropics/skills",
            subpath: nil,
            installs: 100
        )
        let docxCatalogItem = SkillsCatalogItem(
            id: "anthropics/skills/docx",
            skillID: "docx",
            name: "docx",
            description: "",
            source: "anthropics/skills",
            subpath: nil,
            installs: 50
        )
        XCTAssertTrue(readModel.isCatalogItemInstalled(pdfCatalogItem))
        XCTAssertFalse(readModel.isCatalogItemInstalled(docxCatalogItem))
    }

    @MainActor
    func testAppModelPreviewSourcePreselectsPreferredSkillFromCatalog() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("reefward-catalog-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let templateRepo = tempRoot.appendingPathComponent("template-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: templateRepo, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], at: templateRepo)

        for skill in ["pdf", "docx"] {
            let dir = templateRepo.appendingPathComponent("skills/\(skill)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let content = """
            ---
            name: \(skill)
            description: Skill for \(skill)
            ---
            Body for \(skill)
            """
            try content.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try runGit(["add", "."], at: templateRepo)
        try runGit(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-m", "init"], at: templateRepo)

        struct StubCatalog: SkillsCatalogSearching {
            func search(query: String, limit: Int) async throws -> SkillsCatalogPage {
                SkillsCatalogPage(
                    query: query,
                    items: [
                        SkillsCatalogItem(
                            id: "anthropics/skills/pdf",
                            skillID: "pdf",
                            name: "pdf",
                            description: "Skill for pdf",
                            source: "anthropics/skills",
                            subpath: nil,
                            installs: 1000
                        )
                    ],
                    hasMore: false,
                    requestedLimit: limit
                )
            }
        }

        struct StubGitExecutor: GitExecuting {
            let template: URL
            func fetch(remote: String, upstreamRef: String, at checkoutPath: String) async throws {}
            func fastForward(to targetSHA: String, at checkoutPath: String) async throws {}
            func stagePublicRepository(_ address: PublicGitAddress, at directory: URL) async throws -> StagedCheckout {
                let name = UUID().uuidString
                let previews = directory.appendingPathComponent("SourcePreviews")
                let sources = directory.appendingPathComponent("Sources")
                let staged = try StagedCheckout(
                    temporary: previews.appendingPathComponent(name),
                    destination: sources.appendingPathComponent(name)
                )
                for item in try FileManager.default.contentsOfDirectory(atPath: template.path) {
                    try FileManager.default.copyItem(
                        at: template.appendingPathComponent(item),
                        to: staged.temporary.appendingPathComponent(item)
                    )
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                process.currentDirectoryURL = staged.temporary
                process.arguments = ["remote", "add", "origin", address.url.absoluteString]
                try process.run()
                process.waitUntilExit()
                return staged
            }
        }

        let home = tempRoot.appendingPathComponent("home", isDirectory: true)
        let support = tempRoot.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let model = AppModel(
            personalRoots: [home.appendingPathComponent(".claude/skills").path],
            homeDirectory: home,
            persistence: Persistence(directoryURL: support),
            gitInspector: GitClient(),
            gitExecutor: StubGitExecutor(template: templateRepo),
            hostSearchPaths: [home.appendingPathComponent("bin")],
            hostApplications: [home.appendingPathComponent("Applications")],
            hasDeveloperTools: { true },
            catalogClient: StubCatalog()
        )
        await model.start()

        let page = try await model.searchSkillsCatalog(query: "pdf")
        XCTAssertEqual(page.items.count, 1)
        let item = try XCTUnwrap(page.items.first)
        let choices = try await model.previewSource(item.source, preferredSkill: item.preferredSelectionHint)
        XCTAssertEqual(choices.count, 2)
        XCTAssertEqual(model.preselectedSourceChoices.map(\.name), ["pdf"])
        model.cancelPreview()
    }

    private func runGit(_ arguments: [String], at directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = directory
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
