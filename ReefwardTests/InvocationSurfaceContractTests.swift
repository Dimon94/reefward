import XCTest
@testable import Reefward

final class InvocationSurfaceContractTests: XCTestCase {
    func testSharedPathKeepsConfirmedHostsAndVersionCandidate() throws {
        let project = try makeDirectory()
        let skill = project.appendingPathComponent(".agents/skills/example")
        let fm = FileManager.default
        try fm.createDirectory(at: skill, withIntermediateDirectories: true)
        try "---\nname: example\ndescription: Shared project entry\n---\n".write(
            to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
        )

        let scan = Discovery.scanAll(personalRoots: [], projectRoots: [project.path])
        let discovered = try XCTUnwrap(scan.skills.first)
        let path = try XCTUnwrap(scan.entryPaths.first)
        XCTAssertEqual(scan.outcome, .complete)
        XCTAssertEqual(path.asFoundPath, skill.path)
        XCTAssertEqual(HostProfiles.hosts(for: path.asFoundPath, scope: .project), [.codex, .antigravity])
        XCTAssertEqual(HostProfiles.pi.entryImpact(at: path.asFoundPath, scope: .project),
                       [.candidate(runtime: "Pi", version: "1.9.1")])
        XCTAssertEqual(HostProfiles.pi.nativeCommand(name: discovered.name), "/skill:example")
    }

    @MainActor
    func testMissingIndexEvidenceStaysUnknownWithoutCreatingHostOrRegistryData() async throws {
        let home = try makeDirectory()
        let data = home.appendingPathComponent("registry")
        let skill = home.appendingPathComponent("checkout/example")
        let identity = SkillIdentity(sourceKey: .localPath(skill.deletingLastPathComponent().path),
                                     repositoryRelativePath: "example")
        let desired = DesiredManagedSkill(
            identity: identity, upstreamCheckoutCanonicalPath: skill.deletingLastPathComponent().path,
            upstreamSkillCanonicalPath: skill.path, directorySlug: "example", levelsByHost: [.codex: .indexed],
            actualSourceKey: identity.sourceKey, confirmedSharedLinks: []
        )
        let reconciler: any ProjectionReconciling = FileSystemProjectionReconciler()
        let inspection = try reconciler.inspectEntries(for: .codex, desired: [desired], requested: .catalog,
                                                       homeDirectory: home)
        guard case .unknown = inspection.indexCoverage else {
            return XCTFail("缺失的索引不能证明收录情况")
        }

        let model = AppModel(homeDirectory: home, persistence: Persistence(directoryURL: data))
        await model.inspectInvocationSurface()
        let node = SkillDirectoryNode.skill(identity)
        let scope = SurfaceScope(host: .codex, version: "fixture", workspace: home.path, mode: .catalog)
        let report = model.readModel.surface(for: node, in: scope, observations: [])
        XCTAssertTrue(model.readModel.matches(LibraryFilter(query: "missing")).isEmpty)
        XCTAssertEqual(model.readModel.entryInventory.entries.count, 0)
        XCTAssertEqual(report.installation, .unknown)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: home.path).isEmpty)
    }

    func testPreIndexedLookupsPreserveFirstMatchSemanticsAndTotalCount() {
        let sourceKey = SkillSourceKey.remoteURL("github.com/owner/repo")
        let identity = SkillIdentity(sourceKey: sourceKey, repositoryRelativePath: "skills/alpha")
        let firstEntry = SkillDirectoryEntry(
            id: identity,
            displayName: "alpha-first",
            canonicalPath: "/repos/repo/skills/alpha-first",
            installations: []
        )
        let duplicateEntry = SkillDirectoryEntry(
            id: identity,
            displayName: "alpha-second",
            canonicalPath: "/repos/repo/skills/alpha-second",
            installations: []
        )
        let firstSource = SkillSourceItem(
            id: sourceKey,
            displayName: "Repo First",
            skills: [firstEntry, duplicateEntry],
            checkouts: [SkillSourceCheckout(canonicalPath: "/repos/repo")]
        )
        let duplicateSource = SkillSourceItem(
            id: sourceKey,
            displayName: "Repo Second",
            skills: [duplicateEntry],
            checkouts: [SkillSourceCheckout(canonicalPath: "/repos/repo-2")]
        )
        let firstManaged = ManagedSkillReadModel(
            id: identity,
            upstreamSkillCanonicalPath: "/repos/repo/skills/alpha-first",
            displayName: "managed-first",
            isUpstreamAvailable: true,
            levelsByHost: [.codex: .indexed],
            conflicts: []
        )
        let duplicateManaged = ManagedSkillReadModel(
            id: identity,
            upstreamSkillCanonicalPath: "/repos/repo/skills/alpha-second",
            displayName: "managed-second",
            isUpstreamAvailable: true,
            levelsByHost: [.claude: .direct],
            conflicts: []
        )
        let firstUnattributed = UnattributedInstallationItem(
            id: "dup-loose",
            displayName: "loose-first",
            canonicalPath: "/loose/first",
            installations: []
        )
        let duplicateUnattributed = UnattributedInstallationItem(
            id: "dup-loose",
            displayName: "loose-second",
            canonicalPath: "/loose/second",
            installations: []
        )
        let claimCodex = VisibilityClaim(
            skillSourceKey: sourceKey.registryValue,
            repositoryRelativePath: "skills/alpha",
            host: .codex,
            exposureLevel: .indexed
        )
        let claimClaude = VisibilityClaim(
            skillSourceKey: sourceKey.registryValue,
            repositoryRelativePath: "skills/alpha",
            host: .claude,
            exposureLevel: .direct
        )
        let readModel = SkillReadModel(
            sources: [firstSource, duplicateSource],
            unattributedInstallations: [firstUnattributed, duplicateUnattributed],
            issues: [],
            scanOutcome: .complete,
            managedSkills: [firstManaged, duplicateManaged],
            visibilityClaims: [claimCodex, claimClaude]
        )

        XCTAssertEqual(readModel.sourceItem(for: sourceKey)?.displayName, "Repo First")
        XCTAssertEqual(readModel.skillEntry(for: identity)?.displayName, "alpha-first")
        XCTAssertEqual(readModel.managedSkill(for: identity)?.displayName, "managed-first")
        XCTAssertEqual(readModel.unattributedItem(for: "dup-loose")?.displayName, "loose-first")
        XCTAssertEqual(readModel.visibilityClaims(for: identity), [claimCodex, claimClaude])
        XCTAssertEqual(readModel.totalSkillNodeCount, readModel.matches(LibraryFilter()).count)
    }

    func testMatchesFiltersEquivalenceAcrossSourcesTextHostsStatusesAndUnattributed() {
        let sourceKeyA = SkillSourceKey.remoteURL("github.com/owner/alpha-repo")
        let sourceKeyB = SkillSourceKey.remoteURL("github.com/owner/beta-repo")
        let alphaID = SkillIdentity(sourceKey: sourceKeyA, repositoryRelativePath: "skills/alpha")
        let betaID = SkillIdentity(sourceKey: sourceKeyA, repositoryRelativePath: "skills/beta")
        let gammaID = SkillIdentity(sourceKey: sourceKeyB, repositoryRelativePath: "skills/gamma")
        let deltaID = SkillIdentity(sourceKey: sourceKeyB, repositoryRelativePath: "skills/delta")

        let alphaPath = "/repos/alpha-repo/skills/alpha"
        let betaPath = "/repos/alpha-repo/skills/beta"
        let betaOriginalPath = "/repos/alpha-repo-alt/skills/beta"
        let gammaPath = "/repos/beta-repo/skills/gamma"
        let gammaInstallTarget = "/installed/gamma-copy"
        let deltaPath = "/repos/beta-repo/skills/delta"
        let loosePathA = "/loose/a"
        let loosePathB = "/loose/b"

        let sourceA = SkillSourceItem(
            id: sourceKeyA,
            displayName: "Alpha Repo",
            skills: [
                SkillDirectoryEntry(id: alphaID, displayName: "Alpha Skill", canonicalPath: alphaPath, installations: []),
                SkillDirectoryEntry(id: betaID, displayName: "Beta Skill", canonicalPath: betaPath, installations: []),
            ],
            checkouts: [SkillSourceCheckout(canonicalPath: "/repos/alpha-repo")]
        )
        let sourceB = SkillSourceItem(
            id: sourceKeyB,
            displayName: "Beta Repo",
            skills: [
                SkillDirectoryEntry(id: gammaID, displayName: "Gamma Skill", canonicalPath: gammaPath, installations: []),
            ],
            checkouts: [SkillSourceCheckout(canonicalPath: "/repos/beta-repo")]
        )
        let looseItem = UnattributedInstallationItem(
            id: "sha256:loose",
            displayName: "Loose Helper",
            canonicalPath: loosePathA,
            installations: [
                SkillInstallation(
                    asFoundPath: "/home/.codex/skills/loose-a",
                    canonicalPath: loosePathA,
                    hosts: [.codex],
                    scope: .personal,
                    projectionType: .copy,
                    sourceMapping: nil
                ),
                SkillInstallation(
                    asFoundPath: "/home/.codex/skills/loose-b",
                    canonicalPath: loosePathB,
                    hosts: [.codex],
                    scope: .personal,
                    projectionType: .copy,
                    sourceMapping: nil
                ),
            ]
        )
        let alphaManaged = ManagedSkillReadModel(
            id: alphaID,
            upstreamSkillCanonicalPath: alphaPath,
            displayName: "Alpha Skill",
            isUpstreamAvailable: true,
            levelsByHost: [.codex: .indexed],
            conflicts: []
        )
        let deltaManaged = ManagedSkillReadModel(
            id: deltaID,
            upstreamSkillCanonicalPath: deltaPath,
            displayName: "Delta Managed Only",
            isUpstreamAvailable: true,
            levelsByHost: [.codex: .disabled],
            conflicts: []
        )
        let claims = [
            VisibilityClaim(
                skillSourceKey: sourceKeyA.registryValue,
                repositoryRelativePath: "skills/alpha",
                host: .codex,
                exposureLevel: .indexed
            ),
            VisibilityClaim(
                skillSourceKey: sourceKeyB.registryValue,
                repositoryRelativePath: "skills/gamma",
                host: .claude,
                exposureLevel: .direct
            ),
            VisibilityClaim(
                skillSourceKey: sourceKeyB.registryValue,
                repositoryRelativePath: "skills/delta",
                host: .codex,
                exposureLevel: .disabled
            ),
        ]
        let codexImpact = HostImpact(
            host: .codex,
            reach: .confirmed,
            reachEvidence: [EntryEvidence(location: "/home/.codex/skills", detail: "root")],
            authority: .verified(.reefward),
            authorityEvidence: []
        )
        let claudeImpact = HostImpact(
            host: .claude,
            reach: .confirmed,
            reachEvidence: [EntryEvidence(location: "/home/.claude/skills", detail: "root")],
            authority: .verified(.user),
            authorityEvidence: []
        )
        let looseEntryFirst = EntryImpact(
            kind: .installation(.copy),
            asFoundPath: "/home/.codex/skills/loose-b",
            canonicalTarget: loosePathB,
            scope: .personal,
            projectRoot: nil,
            identity: nil,
            checkout: nil,
            hostImpacts: [codexImpact],
            pathEvidence: [],
            recovery: nil
        )
        let looseEntrySecond = EntryImpact(
            kind: .installation(.copy),
            asFoundPath: "/home/.codex/skills/loose-a",
            canonicalTarget: loosePathA,
            scope: .personal,
            projectRoot: nil,
            identity: nil,
            checkout: nil,
            hostImpacts: [codexImpact],
            pathEvidence: [],
            recovery: nil
        )
        let looseIndexRow = EntryImpact(
            kind: .indexRow("/home/.codex/skills/loose-a/SKILL.md"),
            asFoundPath: "/home/.codex/index/catalog.tsv",
            canonicalTarget: nil,
            scope: .personal,
            projectRoot: nil,
            identity: nil,
            checkout: nil,
            hostImpacts: [codexImpact],
            pathEvidence: [],
            recovery: nil
        )
        let codexRule = EntryImpact(
            kind: .ruleSegment,
            asFoundPath: "/home/.codex/AGENTS.md",
            canonicalTarget: nil,
            scope: .personal,
            projectRoot: nil,
            identity: nil,
            checkout: nil,
            hostImpacts: [codexImpact],
            pathEvidence: [EntryEvidence(location: "/home/.codex/skills/loose-a/SKILL.md", detail: "consumer")],
            recovery: nil
        )
        let alphaEntry = EntryImpact(
            kind: .installation(.managed),
            asFoundPath: "/home/.codex/skills/alpha",
            canonicalTarget: alphaPath,
            scope: .personal,
            projectRoot: nil,
            identity: alphaID,
            checkout: "/repos/alpha-repo",
            hostImpacts: [codexImpact],
            pathEvidence: [],
            recovery: nil
        )
        let gammaEntry = EntryImpact(
            kind: .installation(.symlink),
            asFoundPath: "/home/.claude/skills/gamma",
            canonicalTarget: gammaInstallTarget,
            scope: .personal,
            projectRoot: nil,
            identity: gammaID,
            checkout: "/repos/beta-repo",
            hostImpacts: [claudeImpact],
            pathEvidence: [],
            recovery: nil
        )
        let deltaRetainedEntry = EntryImpact(
            kind: .installation(.managed),
            asFoundPath: "/home/.codex/skills/delta",
            canonicalTarget: deltaPath,
            scope: .personal,
            projectRoot: nil,
            identity: deltaID,
            checkout: "/repos/beta-repo",
            hostImpacts: [codexImpact],
            pathEvidence: [],
            recovery: nil
        )
        let inventory = EntryInventory(
            outcome: .complete,
            entries: [alphaEntry, gammaEntry, deltaRetainedEntry, looseEntryFirst, looseEntrySecond, looseIndexRow, codexRule],
            issues: [],
            originals: [
                EntryInventory.Original(
                    identity: alphaID,
                    checkout: "/repos/alpha-repo",
                    path: alphaPath,
                    discoveries: [],
                    isAvailable: true,
                    isRegistered: true
                ),
                EntryInventory.Original(
                    identity: betaID,
                    checkout: "/repos/alpha-repo-alt",
                    path: betaOriginalPath,
                    discoveries: [],
                    isAvailable: true,
                    isRegistered: false
                ),
            ],
            indexes: [
                .codex: EntryInventory.IndexInspection(actualMode: .catalog, coverage: .verified),
                .claude: EntryInventory.IndexInspection(actualMode: .catalog, coverage: .notGenerated),
            ],
            parsedSkillPaths: [alphaPath, gammaInstallTarget, deltaPath, loosePathA, loosePathB]
        )
        let readModel = SkillReadModel(
            sources: [sourceA, sourceB],
            unattributedInstallations: [looseItem],
            issues: [],
            scanOutcome: .complete,
            managedSkills: [alphaManaged, deltaManaged],
            visibilityClaims: claims,
            descriptionsByPath: [
                alphaPath: "Primary direct description",
                betaOriginalPath: "Fallback original directory description",
                gammaInstallTarget: "Fallback installation target description",
                loosePathA: "Unattributed helper description",
            ],
            entryInventory: inventory
        )

        let expectedAll: [SkillDirectoryNode] = [
            .skill(alphaID),
            .skill(betaID),
            .skill(gammaID),
            .unattributedInstallation("sha256:loose"),
            .skill(deltaID),
        ]
        XCTAssertEqual(readModel.matches(LibraryFilter()), expectedAll)
        XCTAssertEqual(readModel.matches(LibraryFilter(workspace: "/workspace/any")), expectedAll)
        XCTAssertEqual(readModel.totalSkillNodeCount, expectedAll.count)

        XCTAssertEqual(readModel.matches(LibraryFilter(query: "  Alpha  ")), [.skill(alphaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(query: "Primary direct")), [.skill(alphaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(query: "Fallback original directory")), [.skill(betaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(query: "Fallback installation target")), [.skill(gammaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(query: "Unattributed helper")), [.unattributedInstallation("sha256:loose")])
        XCTAssertEqual(readModel.matches(LibraryFilter(query: "Delta Managed")), [.skill(deltaID)])

        XCTAssertEqual(readModel.matches(LibraryFilter(source: .source(sourceKeyA))), [.skill(alphaID), .skill(betaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(source: .source(sourceKeyB))), [.skill(gammaID), .skill(deltaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(source: .unattributed)), [.unattributedInstallation("sha256:loose")])

        XCTAssertEqual(
            readModel.matches(LibraryFilter(host: .codex)),
            [.skill(alphaID), .unattributedInstallation("sha256:loose"), .skill(deltaID)]
        )
        XCTAssertEqual(readModel.matches(LibraryFilter(host: .claude)), [.skill(gammaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(host: .pi)), [])

        XCTAssertEqual(readModel.matches(LibraryFilter(status: .sourceOnly)), [.skill(betaID)])
        XCTAssertEqual(
            readModel.matches(LibraryFilter(status: .installed)),
            [.skill(alphaID), .skill(gammaID), .unattributedInstallation("sha256:loose"), .skill(deltaID)]
        )
        XCTAssertEqual(readModel.matches(LibraryFilter(status: .unclaimed)), [.skill(betaID), .unattributedInstallation("sha256:loose")])
        XCTAssertEqual(readModel.matches(LibraryFilter(status: .exposure(.indexed))), [.skill(alphaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(host: .claude, status: .exposure(.direct))), [.skill(gammaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(host: .codex, status: .residueOrConflict)), [.skill(deltaID)])
        XCTAssertEqual(readModel.matches(LibraryFilter(status: .insufficientEvidence)), expectedAll)

        let looseScope = SurfaceScope(host: .codex, version: "fixture", workspace: "", mode: .catalog)
        let looseReport = readModel.surface(for: .unattributedInstallation("sha256:loose"), in: looseScope, observations: [])
        XCTAssertEqual(looseReport.impacts, [looseEntryFirst, looseEntrySecond, looseIndexRow, codexRule])
    }

    func testMatchesUpdateAvailableStatusFilter() {
        let updatableKey = SkillSourceKey.remoteURL("github.com/acme/updatable")
        let currentKey = SkillSourceKey.remoteURL("github.com/acme/current")
        let updatableSkillID = SkillIdentity(sourceKey: updatableKey, repositoryRelativePath: "skills/alpha")
        let currentSkillID = SkillIdentity(sourceKey: currentKey, repositoryRelativePath: "skills/beta")

        let updatableSource = SkillSourceItem(
            id: updatableKey,
            displayName: "updatable",
            skills: [
                SkillDirectoryEntry(
                    id: updatableSkillID,
                    displayName: "Alpha",
                    canonicalPath: "/sources/updatable/skills/alpha",
                    installations: []
                ),
            ],
            checkouts: [SkillSourceCheckout(canonicalPath: "/sources/updatable")]
        )
        let currentSource = SkillSourceItem(
            id: currentKey,
            displayName: "current",
            skills: [
                SkillDirectoryEntry(
                    id: currentSkillID,
                    displayName: "Beta",
                    canonicalPath: "/sources/current/skills/beta",
                    installations: []
                ),
            ],
            checkouts: [SkillSourceCheckout(canonicalPath: "/sources/current")]
        )
        let unattributed = UnattributedInstallationItem(
            id: "sha256:unattributed",
            displayName: "Loose",
            canonicalPath: "/loose/skill",
            installations: []
        )

        let updatableFacts = CheckoutGitFacts(
            checkoutPath: "/sources/updatable",
            gitCommonDirectory: "/sources/updatable/.git",
            head: .branch(name: "main", sha: String(repeating: "a", count: 40)),
            originRemoteURL: "https://github.com/acme/updatable.git",
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: "https://github.com/acme/updatable.git",
                sha: String(repeating: "b", count: 40)
            ),
            dirty: .clean,
            relativePosition: .behindOnly(2),
            worktrees: [GitWorktree(path: "/sources/updatable", branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )
        let currentFacts = CheckoutGitFacts(
            checkoutPath: "/sources/current",
            gitCommonDirectory: "/sources/current/.git",
            head: .branch(name: "main", sha: String(repeating: "c", count: 40)),
            originRemoteURL: "https://github.com/acme/current.git",
            upstream: GitUpstream(
                ref: "origin/main",
                remoteName: "origin",
                remoteURL: "https://github.com/acme/current.git",
                sha: String(repeating: "c", count: 40)
            ),
            dirty: .clean,
            relativePosition: .upToDate,
            worktrees: [GitWorktree(path: "/sources/current", branch: "main")],
            siblingBranchConflict: false,
            inspectionFailure: nil
        )

        let readModel = SkillReadModel(
            sources: [updatableSource, currentSource],
            unattributedInstallations: [unattributed],
            issues: [],
            scanOutcome: .complete,
            checkoutCardsBySource: [
                updatableKey: [CheckoutCardReadModel(facts: updatableFacts, state: .updateAvailable)],
                currentKey: [CheckoutCardReadModel(facts: currentFacts, state: .upToDate)],
            ]
        )

        XCTAssertEqual(readModel.matches(LibraryFilter(status: .updateAvailable)), [.skill(updatableSkillID)])
        XCTAssertEqual(readModel.matches(LibraryFilter()).count, 3)
    }

    func testMatchesSyntheticBenchmarkAndLinearScaling() {
        let small = makeSyntheticReadModel(skillCount: 100, inventoryEntryCount: 200)
        let large = makeSyntheticReadModel(skillCount: 500, inventoryEntryCount: 1_000)

        XCTAssertEqual(small.totalSkillNodeCount, 100)
        XCTAssertEqual(large.totalSkillNodeCount, 500)
        XCTAssertEqual(large.matches(LibraryFilter()).count, 500)
        XCTAssertEqual(large.matches(LibraryFilter(query: "Skill 420")).count, 1)
        XCTAssertEqual(large.matches(LibraryFilter(query: "nonexistent-needle")).count, 0)

        let clock = ContinuousClock()
        let emptyIterations = 50
        let queryIterations = 10

        let emptyElapsed = clock.measure {
            for _ in 0..<emptyIterations {
                _ = large.matches(LibraryFilter())
            }
        }
        let smallQueryElapsed = clock.measure {
            for _ in 0..<queryIterations {
                _ = small.matches(LibraryFilter(query: "nonexistent-needle"))
            }
        }
        let largeQueryElapsed = clock.measure {
            for _ in 0..<queryIterations {
                _ = large.matches(LibraryFilter(query: "nonexistent-needle"))
            }
        }

        let emptyPerCallMs = durationSeconds(emptyElapsed) * 1000.0 / Double(emptyIterations)
        let smallQueryPerCallMs = durationSeconds(smallQueryElapsed) * 1000.0 / Double(queryIterations)
        let largeQueryPerCallMs = durationSeconds(largeQueryElapsed) * 1000.0 / Double(queryIterations)
        let scalingRatio = largeQueryPerCallMs / max(smallQueryPerCallMs, 0.05)

        print(
            String(
                format: "Benchmark(500 skills / 1000 entries): empty=%.4fms, query100=%.3fms, query500=%.3fms, ratio=%.2fx",
                emptyPerCallMs, smallQueryPerCallMs, largeQueryPerCallMs, scalingRatio
            )
        )

        XCTAssertLessThan(emptyPerCallMs, 50.0)
        XCTAssertLessThan(largeQueryPerCallMs, 250.0)
        XCTAssertLessThan(scalingRatio, 15.0)
    }

    private func durationSeconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0
    }

    private func makeSyntheticReadModel(skillCount: Int, inventoryEntryCount: Int) -> SkillReadModel {
        let sourceCount = 10
        var sources: [SkillSourceItem] = []
        var managedSkills: [ManagedSkillReadModel] = []
        var visibilityClaims: [VisibilityClaim] = []
        var descriptionsByPath: [String: String] = [:]
        var originals: [EntryInventory.Original] = []
        var entries: [EntryImpact] = []
        var parsedSkillPaths: Set<String> = []
        let skillsPerSource = skillCount / sourceCount
        let codexImpact = HostImpact(
            host: .codex,
            reach: .confirmed,
            reachEvidence: [EntryEvidence(location: "/home/.codex/skills", detail: "root")],
            authority: .verified(.reefward),
            authorityEvidence: []
        )

        var created = 0
        for sourceIndex in 0..<sourceCount {
            let sourceKey = SkillSourceKey.remoteURL("github.com/bench/repo-\(sourceIndex)")
            let checkoutPath = "/repos/repo-\(sourceIndex)"
            var skills: [SkillDirectoryEntry] = []
            for _ in 0..<skillsPerSource {
                let globalIndex = created
                created += 1
                let relativePath = "skills/skill-\(globalIndex)"
                let identity = SkillIdentity(sourceKey: sourceKey, repositoryRelativePath: relativePath)
                let canonicalPath = "\(checkoutPath)/\(relativePath)"
                skills.append(
                    SkillDirectoryEntry(
                        id: identity,
                        displayName: "Skill \(globalIndex)",
                        canonicalPath: canonicalPath,
                        installations: []
                    )
                )
                descriptionsByPath[canonicalPath] = "Synthetic benchmark description \(globalIndex)"
                parsedSkillPaths.insert(canonicalPath)
                if globalIndex.isMultiple(of: 2) {
                    managedSkills.append(
                        ManagedSkillReadModel(
                            id: identity,
                            upstreamSkillCanonicalPath: canonicalPath,
                            displayName: "Skill \(globalIndex)",
                            isUpstreamAvailable: true,
                            levelsByHost: [.codex: .indexed],
                            conflicts: []
                        )
                    )
                    visibilityClaims.append(
                        VisibilityClaim(
                            skillSourceKey: sourceKey.registryValue,
                            repositoryRelativePath: relativePath,
                            host: .codex,
                            exposureLevel: .indexed
                        )
                    )
                }
                originals.append(
                    EntryInventory.Original(
                        identity: identity,
                        checkout: checkoutPath,
                        path: canonicalPath,
                        discoveries: [],
                        isAvailable: true,
                        isRegistered: globalIndex.isMultiple(of: 2)
                    )
                )
                if entries.count < inventoryEntryCount {
                    entries.append(
                        EntryImpact(
                            kind: .installation(.managed),
                            asFoundPath: "/home/.codex/skills/skill-\(globalIndex)",
                            canonicalTarget: canonicalPath,
                            scope: .personal,
                            projectRoot: nil,
                            identity: identity,
                            checkout: checkoutPath,
                            hostImpacts: [codexImpact],
                            pathEvidence: [],
                            recovery: nil
                        )
                    )
                }
                if entries.count < inventoryEntryCount {
                    entries.append(
                        EntryImpact(
                            kind: .indexRow("/home/.codex/skills/skill-\(globalIndex)/SKILL.md"),
                            asFoundPath: "/home/.codex/index/catalog.tsv",
                            canonicalTarget: nil,
                            scope: .personal,
                            projectRoot: nil,
                            identity: identity,
                            checkout: checkoutPath,
                            hostImpacts: [codexImpact],
                            pathEvidence: [],
                            recovery: nil
                        )
                    )
                }
            }
            sources.append(
                SkillSourceItem(
                    id: sourceKey,
                    displayName: "Repo \(sourceIndex)",
                    skills: skills,
                    checkouts: [SkillSourceCheckout(canonicalPath: checkoutPath)]
                )
            )
        }

        let inventory = EntryInventory(
            outcome: .complete,
            entries: entries,
            issues: [],
            originals: originals,
            indexes: [.codex: EntryInventory.IndexInspection(actualMode: .catalog, coverage: .verified)],
            parsedSkillPaths: parsedSkillPaths
        )
        return SkillReadModel(
            sources: sources,
            unattributedInstallations: [],
            issues: [],
            scanOutcome: .complete,
            managedSkills: managedSkills,
            visibilityClaims: visibilityClaims,
            descriptionsByPath: descriptionsByPath,
            entryInventory: inventory
        )
    }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }
}

extension ControlPlaneE2ETests {
    @MainActor
    func testInvocationUnattributedObservationCountsPhysicalTargetsInScope() async throws {
        let fixture = try makeFixture()
        let project = fixture.directory.appendingPathComponent("project")
        let personal = fixture.projection(.codex, "loose")
        let copy = project.appendingPathComponent(".agents/skills/loose")
        let body = personal.appendingPathComponent("SKILL.md")
        for directory in [personal, copy] {
            try fixture.writeSkill("loose", body: "L-31", at: directory.appendingPathComponent("SKILL.md"))
        }
        let alias = fixture.home.appendingPathComponent(".agents/skills/loose-alias")
        try fixture.link(personal, at: alias)
        try await seedInvocationRegistry(fixture, levels: [:], roots: [project], checkout: fixture.checkout)
        let model = fixture.model()
        await model.start()
        let before = try invocationTree(fixture.directory)
        await model.inspectInvocationSurface()
        let data = model.readModel
        let group = try XCTUnwrap(data.unattributedInstallations.first)
        XCTAssertEqual(Set(group.installations.map(\.canonicalPath)), [personal.path, copy.path])
        XCTAssertTrue(data.entryInventory.entries.contains { $0.asFoundPath == alias.path && $0.canonicalTarget == personal.path })
        let node = SkillDirectoryNode.unattributedInstallation(group.id)
        let evidence = EvidenceRef(sessionAlias: "fixture-loose", observedAt: Date(), location: "fixture://loose",
                                   matchedTarget: body.path, basis: "裸命令实读 L-31", proof: .nativeResourceRead)
        func native(in workspace: String, target: SurfaceObservation.Target) -> Observation {
            let scope = SurfaceScope(host: .codex, version: "fixture", workspace: workspace, mode: .catalog)
            return data.surface(for: node, in: scope, observations: [
                .init(target: target, scope: scope, level: nil, dimension: .nativeCall, result: .yes(evidence)),
            ]).nativeCall
        }
        let personalRead = native(in: "", target: .node(node))
        let projectRead = native(in: project.path, target: .node(node))
        print("LIB03 scoped · 来源不明同指纹 · 个人 \(personalRead) · 项目 \(projectRead)")
        XCTAssertEqual(personalRead, .yes(evidence))
        XCTAssertEqual(projectRead, .unknown("此条目包含多个物理目标。请按确切路径复核。"))
        XCTAssertEqual(native(in: project.path, target: .path(body.path)), .yes(evidence))
        XCTAssertEqual(try invocationTree(fixture.directory), before)
    }
}
