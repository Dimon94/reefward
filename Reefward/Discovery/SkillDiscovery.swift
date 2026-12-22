import CryptoKit
import Darwin
import Foundation
import os

struct DiskDirectoryIdentity: Codable, Hashable, Sendable {
    let volume: UInt64
    let inode: UInt64
    let created: TimeInterval

    init?(_ path: String) {
        guard let metadata = try? FileManager.default.attributesOfItem(atPath: path),
              metadata[.type] as? FileAttributeType == .typeDirectory,
              let volume = (metadata[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (metadata[.systemFileNumber] as? NSNumber)?.uint64Value,
              let created = metadata[.creationDate] as? Date else { return nil }
        self.volume = volume
        self.inode = inode
        self.created = created.timeIntervalSinceReferenceDate
    }

    static func matches(_ lhs: String, _ rhs: String, allowingVacantLeaf: Bool) -> Bool {
        let left = DiskDirectoryIdentity(Discovery.resolveCanonical(lhs))
        let right = DiskDirectoryIdentity(Discovery.resolveCanonical(rhs))
        if let left { return left == right }
        guard allowingVacantLeaf, right == nil else { return false }

        let leftURL = URL(fileURLWithPath: lhs)
        let rightURL = URL(fileURLWithPath: rhs)
        let parent = leftURL.deletingLastPathComponent()
        let otherParent = rightURL.deletingLastPathComponent()
        let leaf = leftURL.lastPathComponent
        let otherLeaf = rightURL.lastPathComponent
        guard let directory = DiskDirectoryIdentity(Discovery.resolveCanonical(parent.path)),
              directory == DiskDirectoryIdentity(Discovery.resolveCanonical(otherParent.path)),
              leaf.caseInsensitiveCompare(otherLeaf) == .orderedSame else { return false }
        if leaf == otherLeaf { return true }
        let volume = try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return volume?.volumeSupportsCaseSensitiveNames != true
    }
}

/// Discovery Scan 的产物状态（#3 resolution §8）。
enum ScanOutcome: Sendable {
    case complete
    case partial
    case failed
}

/// 跳过的单项问题：不可读目录、断链、不可解析的 SKILL.md 等。
struct ScanIssue: Sendable, Equatable {
    let path: String
    let reason: String
}

enum DiscoveryOrigin: Sendable, Equatable {
    case personalSkillRoot
    case projectScanRoot
    case managedUpstream
}

enum ManagedArtifactKind: String, Codable, Hashable, Sendable {
    case skillProjection = "skill-projection"
    case skillIndex = "skill-index"
}

struct ManagedOwnershipMarker: Codable, Equatable, Hashable, Sendable {
    static let fileName = ".reefward-managed.json"
    static let skillIndexDirectoryName = "reefward-skill-index"
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let kind: ManagedArtifactKind
    let host: AgentHost
    let skillSourceKey: String?
    let repositoryRelativePath: String?
    let upstreamCheckoutCanonicalPath: String?
    var generatedBodySHA256: String? = nil


    var isStructurallyValid: Bool {
        guard schemaVersion == Self.currentSchemaVersion else { return false }
        switch kind {
        case .skillIndex:
            return skillSourceKey == nil && repositoryRelativePath == nil && upstreamCheckoutCanonicalPath == nil
        case .skillProjection:
            guard let sourceKey = skillSourceKey,
                  !sourceKey.isEmpty, sourceKey == sourceKey.trimmingCharacters(in: .whitespacesAndNewlines),
                  let relative = repositoryRelativePath,
                  relative.isEmpty || relative.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  let checkout = upstreamCheckoutCanonicalPath, checkout.hasPrefix("/") else { return false }
            return (checkout as NSString).standardizingPath == checkout
        }
    }
}

/// Discovery Scan 发现的一个候选 Skill（未归因，只产出事实）。
struct DiscoveredSkill: Sendable, Equatable {
    /// as-found 路径（展示用）。
    let asFoundPath: String
    /// 完全解析软链接后的绝对路径（归因与去重用）。
    let canonicalPath: String
    /// frontmatter `name`；缺失或空白时回退安装目录名（展示元数据，不参与身份）。
    let name: String
    let verifiedName: String?
    let description: String
    /// 发现入口。Identity 用它区分安装投影与纯来源 Skill。
    let origin: DiscoveryOrigin
    /// 包含 canonicalPath 的最内层 Git 工作树根的 canonical 路径；不在任何工作树内为 nil（复制投影）。
    let repositoryRootPath: String?
    /// Skill 目录的确定性内容指纹；nil = 已归因（不需要）或读取不完整（不可参与聚合）。
    /// 只用于复制投影之间的呈现聚合，永不用于来源归因。
    let contentFingerprint: String?
    let managedMarker: ManagedOwnershipMarker?

    init(
        asFoundPath: String,
        canonicalPath: String,
        name: String,
        description: String = "",
        origin: DiscoveryOrigin = .personalSkillRoot,
        repositoryRootPath: String? = nil,
        contentFingerprint: String? = nil,
        managedMarker: ManagedOwnershipMarker? = nil,
        verifiedName: String? = nil
    ) {
        self.asFoundPath = asFoundPath
        self.canonicalPath = canonicalPath
        self.name = name
        self.verifiedName = verifiedName
        self.description = description
        self.origin = origin
        self.repositoryRootPath = repositoryRootPath
        self.contentFingerprint = contentFingerprint
        self.managedMarker = managedMarker
    }
}

struct DiscoveredEntryPath: Equatable, Sendable {
    let asFoundPath: String
    let canonicalTarget: String?
    let origin: DiscoveryOrigin
    let scanRoot: String
    let projectRoot: String?
    let linkTarget: String?
}

/// Discovery Scan 的完整产出。
struct ScanResult: Sendable {
    let outcome: ScanOutcome
    let skills: [DiscoveredSkill]
    let issues: [ScanIssue]
    /// Discovery 只证明 `.git` 存在；remote 身份归后续 Git Fact seam。
    let candidateSourceRoots: Set<String>
    let projectCheckouts: Set<String>
    let entryPaths: [DiscoveredEntryPath]
    let entryPathIssues: [ScanIssue]

    init(
        outcome: ScanOutcome,
        skills: [DiscoveredSkill],
        issues: [ScanIssue],
        candidateSourceRoots: Set<String> = [], projectCheckouts: Set<String> = [],
        entryPaths: [DiscoveredEntryPath] = [], entryPathIssues: [ScanIssue] = []
    ) {
        self.outcome = outcome
        self.skills = skills
        self.issues = issues
        self.candidateSourceRoots = candidateSourceRoots
        self.projectCheckouts = projectCheckouts
        self.entryPaths = entryPaths
        self.entryPathIssues = entryPathIssues
    }
}

// MARK: - Discovery 扫描入口

enum Discovery {
    static let personalSkillRoots = HostProfiles.personalSkillRoots()

    private static let maximumProjectScanDepth = 10
    private static let projectScanDirectoryDenylist: Set<String> = [
        ".build", ".git", ".gradle", ".swiftpm", ".venv",
        "Carthage", "DerivedData", "Pods",
        "build", "dist", "node_modules", "out", "target", "vendor", "venv",
    ]

    static func scanPersonalRoots(_ roots: [String], discoverMarkerCheckouts: Bool = true) -> ScanResult {
        let scans = collectPersonalRootsConcurrently(roots, discoverMarkerCheckouts: discoverMarkerCheckouts)
        let evaluated = evaluatePendingSkills(in: scans)
        let results = scans.map { $0.finalize(with: evaluated) }
        return ScanResult(
            outcome: results.contains { $0.outcome == .partial } ? .partial : .complete,
            skills: results.flatMap(\.skills),
            issues: results.flatMap(\.issues),
            candidateSourceRoots: Set(results.flatMap(\.candidateSourceRoots)),
            entryPaths: results.flatMap(\.entryPaths), entryPathIssues: results.flatMap(\.entryPathIssues)
        )
    }

    private static func collectPersonalRootsConcurrently(
        _ roots: [String], discoverMarkerCheckouts: Bool
    ) -> [CollectedRoot] {
        guard roots.count > 1 else {
            return roots.map { collectRoot($0, origin: .personalSkillRoot, discoverMarkerCheckouts: discoverMarkerCheckouts) }
        }
        let storage = OSAllocatedUnfairLock(initialState: [CollectedRoot?](repeating: nil, count: roots.count))
        DispatchQueue.concurrentPerform(iterations: roots.count) { index in
            let collected = collectRoot(
                roots[index], origin: .personalSkillRoot, discoverMarkerCheckouts: discoverMarkerCheckouts
            )
            storage.withLock { $0[index] = collected }
        }
        return storage.withLock { $0.compactMap { $0 } }
    }

    static func scanProjectRoot(_ root: String) -> ScanResult {
        scanRoot(root, origin: .projectScanRoot)
    }

    static func scanPublicCheckout(_ root: String) -> ScanResult {
        scanRoot(root, origin: .projectScanRoot, discoverMarkerCheckouts: false, checkoutBoundary: root)
    }

    static func scanLocalFolder(_ root: String) -> ScanResult {
        scanRoot(root, origin: .projectScanRoot, discoverMarkerCheckouts: false, checkoutBoundary: root)
    }

    private struct EvaluatedSkill: Sendable {
        let metadata: (name: String?, description: String)?
        let repositoryRoot: String?
        let fingerprint: String?
    }

    private static func evaluatePendingSkills(in scans: [CollectedRoot]) -> [String: EvaluatedSkill] {
        var uniqueSpecs: [String: (needsRepoAndFingerprint: Bool, needsRepo: Bool)] = [:]
        var orderedPaths: [String] = []
        for scan in scans {
            for pending in scan.pendingSkills {
                let needsRepo = pending.recordContent && pending.marker == nil
                if let existing = uniqueSpecs[pending.canonicalPath] {
                    if needsRepo && !existing.needsRepo {
                        uniqueSpecs[pending.canonicalPath] = (needsRepo, needsRepo)
                    }
                } else {
                    uniqueSpecs[pending.canonicalPath] = (needsRepo, needsRepo)
                    orderedPaths.append(pending.canonicalPath)
                }
            }
        }
        guard !orderedPaths.isEmpty else { return [:] }
        let specs = uniqueSpecs
        let paths = orderedPaths
        let results = OSAllocatedUnfairLock(initialState: [String: EvaluatedSkill](minimumCapacity: paths.count))
        if paths.count == 1 {
            let canonical = paths[0]
            let evaluated = evaluateSingleSkill(at: canonical, needsRepoAndFingerprint: specs[canonical]?.needsRepo == true)
            return [canonical: evaluated]
        }
        DispatchQueue.concurrentPerform(iterations: paths.count) { index in
            let canonical = paths[index]
            let evaluated = evaluateSingleSkill(
                at: canonical,
                needsRepoAndFingerprint: specs[canonical]?.needsRepo == true
            )
            results.withLock { $0[canonical] = evaluated }
        }
        return results.withLock { $0 }
    }

    private static func evaluateSingleSkill(at canonical: String, needsRepoAndFingerprint: Bool) -> EvaluatedSkill {
        let metadata = readSkillMetadata(at: (canonical as NSString).appendingPathComponent("SKILL.md"))
        guard metadata != nil, needsRepoAndFingerprint else {
            return EvaluatedSkill(metadata: metadata, repositoryRoot: nil, fingerprint: nil)
        }
        let repoRoot = enclosingWorkTreeRoot(of: canonical)
        let fingerprint = repoRoot == nil ? contentFingerprint(ofSkillAtCanonicalPath: canonical) : nil
        return EvaluatedSkill(metadata: metadata, repositoryRoot: repoRoot, fingerprint: fingerprint)
    }

    private struct CollectedRoot: Sendable {
        let immediate: ScanResult?
        let scan: RootScan?
        var pendingSkills: [RootScan.PendingSkill] { scan?.pendingSkills ?? [] }

        func finalize(with evaluated: [String: EvaluatedSkill]) -> ScanResult {
            if let immediate { return immediate }
            guard var scan else {
                return ScanResult(outcome: .complete, skills: [], issues: [])
            }
            for pending in scan.pendingSkills {
                let eval = evaluated[pending.canonicalPath]
                guard let metadata = eval?.metadata else {
                    scan.recordIssue(
                        at: pending.asFoundPath,
                        reason: "SKILL.md 不可解析。请核对 frontmatter 的格式和描述后重新扫描。",
                        affectsContents: pending.recordContent
                    )
                    continue
                }
                guard pending.recordContent else { continue }
                let repositoryRoot = pending.marker == nil ? eval?.repositoryRoot : nil
                let fingerprint: String?
                if pending.marker == nil && repositoryRoot == nil {
                    fingerprint = eval?.fingerprint
                    if fingerprint == nil {
                        scan.recordIssue(
                            at: pending.asFoundPath,
                            reason: "Skill 内容读取不完整，无法计算内容指纹；该复制安装不参与聚合",
                            affectsContents: true
                        )
                    }
                } else {
                    fingerprint = nil
                }
                scan.skills.append(DiscoveredSkill(
                    asFoundPath: pending.asFoundPath,
                    canonicalPath: pending.canonicalPath,
                    name: metadata.name ?? (pending.asFoundPath as NSString).lastPathComponent,
                    description: metadata.description,
                    origin: scan.origin,
                    repositoryRootPath: repositoryRoot,
                    contentFingerprint: fingerprint,
                    managedMarker: pending.marker,
                    verifiedName: metadata.name
                ))
            }
            return ScanResult(
                outcome: scan.partial ? .partial : .complete,
                skills: scan.skills,
                issues: scan.issues,
                candidateSourceRoots: scan.candidateSourceRoots.union(scan.skills.compactMap(\.repositoryRootPath)),
                projectCheckouts: scan.projectCheckouts,
                entryPaths: scan.entryPaths, entryPathIssues: scan.entryPathIssues
            )
        }
    }

    private static func scanRoot(
        _ root: String, origin: DiscoveryOrigin, discoverMarkerCheckouts: Bool = true,
        selectedSkillOnly: Bool = false, checkoutBoundary: String? = nil
    ) -> ScanResult {
        let collected = collectRoot(
            root, origin: origin, discoverMarkerCheckouts: discoverMarkerCheckouts,
            selectedSkillOnly: selectedSkillOnly, checkoutBoundary: checkoutBoundary
        )
        let evaluated = evaluatePendingSkills(in: [collected])
        return collected.finalize(with: evaluated)
    }

    private static func collectRoot(
        _ root: String, origin: DiscoveryOrigin, discoverMarkerCheckouts: Bool = true,
        selectedSkillOnly: Bool = false, checkoutBoundary: String? = nil
    ) -> CollectedRoot {
        let fileManager = FileManager.default
        let link = readSymlinkTarget(at: root)
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: root, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            let isProject = origin == .projectScanRoot
            if !exists, let link {
                let issue = ScanIssue(path: root, reason: RootScan.brokenLinkReason)
                return CollectedRoot(immediate: ScanResult(
                    outcome: isProject ? .failed : .complete,
                    skills: [],
                    issues: isProject ? [issue] : [],
                    entryPaths: [DiscoveredEntryPath(
                        asFoundPath: root, canonicalTarget: nil, origin: origin,
                        scanRoot: root, projectRoot: isProject ? root : nil, linkTarget: link
                    )],
                    entryPathIssues: isProject ? [] : [issue]
                ), scan: nil)
            }
            return CollectedRoot(immediate: ScanResult(
                outcome: isProject ? .failed : .complete,
                skills: [],
                issues: isProject ? [ScanIssue(path: root, reason: "目录不存在或不可读")] : []
            ), scan: nil)
        }

        let canonical = resolveCanonical(root)
        var scan = RootScan(root: root, canonicalRoot: canonical, origin: origin, discoverMarkerCheckouts: discoverMarkerCheckouts,
                            selectedSkillOnly: selectedSkillOnly, checkoutBoundary: checkoutBoundary)
        scan.visit(root, canonical: canonical, depth: 0, linkTarget: link, contributesContent: true)
        return CollectedRoot(immediate: nil, scan: scan)
    }

    /// 一次完整 Discovery Scan：Personal Skill Root 与全部持久 Project Scan Root 共用同一产物。
    static func scanAll(
        personalRoots: [String], projectRoots: [String], discoverMarkerCheckouts: Bool = true,
        selectedSkillRoots: [String: String] = [:]
    ) -> ScanResult {
        let personalScans = collectPersonalRootsConcurrently(personalRoots, discoverMarkerCheckouts: discoverMarkerCheckouts)
        let projectScans = projectRoots.map {
            let checkout = selectedSkillRoots[$0]
            return collectRoot($0, origin: .projectScanRoot, discoverMarkerCheckouts: discoverMarkerCheckouts && checkout == nil,
                               selectedSkillOnly: checkout != nil, checkoutBoundary: checkout)
        }
        let evaluated = evaluatePendingSkills(in: personalScans + projectScans)
        let personalResults = personalScans.map { $0.finalize(with: evaluated) }
        let personalResult = ScanResult(
            outcome: personalResults.contains { $0.outcome == .partial } ? .partial : .complete,
            skills: personalResults.flatMap(\.skills),
            issues: personalResults.flatMap(\.issues),
            candidateSourceRoots: Set(personalResults.flatMap(\.candidateSourceRoots)),
            entryPaths: personalResults.flatMap(\.entryPaths),
            entryPathIssues: personalResults.flatMap(\.entryPathIssues)
        )
        let projectResults = projectScans.map { $0.finalize(with: evaluated) }
        let results = [personalResult] + projectResults
        let hasIncompleteResult = results.contains { result in
            switch result.outcome {
            case .complete: false
            case .partial, .failed: true
            }
        }
        let allProjectRootsFailed = !projectResults.isEmpty && projectResults.allSatisfy { result in
            if case .failed = result.outcome { return true }
            return false
        }
        let outcome: ScanOutcome = personalRoots.isEmpty && allProjectRootsFailed
            ? .failed
            : (hasIncompleteResult ? .partial : .complete)
        let skills = results.flatMap(\.skills)
        let candidateRoots = Set(results.flatMap(\.candidateSourceRoots))
        let upstreamSkills = discoverMarkerCheckouts ? managedUpstreamSkills(from: skills, candidateRoots: candidateRoots) : []
        return ScanResult(
            outcome: outcome,
            skills: skills + upstreamSkills,
            issues: results.flatMap(\.issues),
            candidateSourceRoots: candidateRoots, projectCheckouts: Set(projectResults.flatMap(\.projectCheckouts)),
            entryPaths: results.flatMap(\.entryPaths), entryPathIssues: results.flatMap(\.entryPathIssues)
        )
    }

    private struct RootScan: Sendable {
        static let brokenLinkReason = "软链接目标不存在或不可访问。请核对目标或修复链接后重新扫描。"

        struct PendingSkill: Sendable {
            let asFoundPath: String
            let canonicalPath: String
            let marker: ManagedOwnershipMarker?
            let recordContent: Bool
        }

        enum DirectoryContents: Sendable {
            case skill(marker: ManagedOwnershipMarker?)
            case children([String])
            case index
            case invalidMarker
            case unreadable(String)
        }

        let root: String
        let canonicalRoot: String
        let origin: DiscoveryOrigin
        let discoverMarkerCheckouts: Bool
        let selectedSkillOnly: Bool
        let checkoutBoundary: String?
        var skills: [DiscoveredSkill] = []
        var pendingSkills: [PendingSkill] = []
        var entryPaths: [DiscoveredEntryPath] = []
        var issues: [ScanIssue] = []
        var entryPathIssues: [ScanIssue] = []
        var candidateSourceRoots = Set<String>()
        var projectCheckouts = Set<String>()
        var partial = false

        private var ancestors = Set<String>()
        private var contentVisited = Set<String>()
        private var contentsByCanonical: [String: DirectoryContents] = [:]

        init(root: String, canonicalRoot: String, origin: DiscoveryOrigin, discoverMarkerCheckouts: Bool,
             selectedSkillOnly: Bool, checkoutBoundary: String?) {
            self.root = root
            self.canonicalRoot = canonicalRoot
            self.origin = origin
            self.discoverMarkerCheckouts = discoverMarkerCheckouts
            self.selectedSkillOnly = selectedSkillOnly
            self.checkoutBoundary = checkoutBoundary
        }

        mutating func visit(
            _ path: String,
            canonical: String,
            depth: Int,
            linkTarget: String?,
            contributesContent: Bool
        ) {
            if let checkoutBoundary, !Discovery.contains(canonical, inCheckout: checkoutBoundary) {
                recordIssue(at: path, reason: "链接指向检出范围以外。", affectsContents: contributesContent)
                return
            }
            ancestors.insert(canonical)
            defer { ancestors.remove(canonical) }
            let recordContent = contributesContent && contentVisited.insert(canonical).inserted
            let contents: DirectoryContents
            if let cached = contentsByCanonical[canonical] {
                contents = cached
            } else {
                contents = readDirectory(at: path)
                contentsByCanonical[canonical] = contents
            }

            switch contents {
            case .index where (path as NSString).lastPathComponent == ManagedOwnershipMarker.skillIndexDirectoryName:
                return
            case .invalidMarker, .index:
                recordEntry(at: path, canonical: canonical, linkTarget: linkTarget)
                recordIssue(at: (path as NSString).appendingPathComponent(ManagedOwnershipMarker.fileName),
                            reason: "受管所有权标记无效或不可读。请恢复有效标记后重新扫描。", affectsContents: recordContent)
                return
            default:
                break
            }

            if recordContent, Discovery.pathExists((path as NSString).appendingPathComponent(".git")) {
                candidateSourceRoots.insert(canonical)
                if origin == .projectScanRoot { projectCheckouts.insert(canonical) }
            }

            switch contents {
            case .skill(let marker):
                recordEntry(at: path, canonical: canonical, linkTarget: linkTarget)
                if discoverMarkerCheckouts, recordContent, let upstream = marker?.upstreamCheckoutCanonicalPath,
                   Discovery.pathExists((upstream as NSString).appendingPathComponent(".git")) {
                    candidateSourceRoots.insert(upstream)
                }
                pendingSkills.append(PendingSkill(
                    asFoundPath: path,
                    canonicalPath: canonical,
                    marker: marker,
                    recordContent: recordContent
                ))
            case .children(let children):
                if selectedSkillOnly { return }
                for child in children {
                    let childPath = path == "/" ? "/" + child : path + "/" + child
                    var lstatBuf = stat()
                    guard lstat(childPath, &lstatBuf) == 0 else { continue }
                    let isSymlink = (lstatBuf.st_mode & S_IFMT) == S_IFLNK
                    let isDir: Bool
                    let directLink: String?
                    if isSymlink {
                        directLink = Discovery.readSymlinkTarget(at: childPath)
                        var statBuf = stat()
                        if stat(childPath, &statBuf) != 0 {
                            if let brokenLink = directLink {
                                recordEntry(at: childPath, canonical: nil, linkTarget: brokenLink)
                                recordIssue(at: childPath, reason: Self.brokenLinkReason, affectsContents: recordContent)
                            }
                            continue
                        }
                        isDir = (statBuf.st_mode & S_IFMT) == S_IFDIR
                    } else {
                        directLink = nil
                        isDir = (lstatBuf.st_mode & S_IFMT) == S_IFDIR
                    }
                    guard isDir else { continue }

                    let childCanonical = isSymlink
                        ? Discovery.resolveCanonical(childPath)
                        : (canonical == "/" ? "/" + child : canonical + "/" + child)
                    guard !ancestors.contains(childCanonical) else { continue }

                    if origin == .projectScanRoot,
                       let deniedName = Discovery.deniedProjectDirectoryName(
                           asFoundName: child, canonicalPath: childCanonical, canonicalRoot: canonicalRoot
                       ) {
                        issues.append(ScanIssue(
                            path: childPath, reason: "Project Scan Root denylist 已跳过目录：\(deniedName)"
                        ))
                        continue
                    }
                    if origin == .projectScanRoot, depth == Discovery.maximumProjectScanDepth {
                        recordIssue(at: childPath, reason: "Project Scan Root 已达到 \(Discovery.maximumProjectScanDepth) 层深度上限",
                                    affectsContents: recordContent && !contentVisited.contains(childCanonical))
                        continue
                    }
                    if child == ".git" { continue }

                    visit(childPath, canonical: childCanonical, depth: depth + 1,
                          linkTarget: directLink ?? linkTarget, contributesContent: recordContent)
                }
            case .unreadable(let reason):
                recordIssue(at: path, reason: reason, affectsContents: recordContent)
            case .index, .invalidMarker:
                break
            }
        }

        private func readDirectory(at path: String) -> DirectoryContents {
            let markerPath = path == "/" ? "/" + ManagedOwnershipMarker.fileName : path + "/" + ManagedOwnershipMarker.fileName
            let skillMD = path == "/" ? "/SKILL.md" : path + "/SKILL.md"
            if let checkoutBoundary, [markerPath, skillMD].contains(where: {
                !Discovery.contains(Discovery.resolveCanonical($0), inCheckout: checkoutBoundary)
            }) {
                return .unreadable("标记或 SKILL.md 指向检出范围以外。")
            }
            let marker: ManagedOwnershipMarker?
            do {
                marker = try Discovery.readManagedMarker(at: markerPath)
            } catch {
                return .invalidMarker
            }
            if marker?.kind == .skillIndex { return .index }

            if marker != nil || Discovery.pathExists(skillMD) {
                return .skill(marker: marker)
            }
            do {
                return .children(try FileManager.default.contentsOfDirectory(atPath: path).sorted())
            } catch {
                return .unreadable("目录不可读：\(error.localizedDescription)")
            }
        }

        private mutating func recordEntry(at path: String, canonical: String?, linkTarget: String?) {
            entryPaths.append(DiscoveredEntryPath(
                asFoundPath: path, canonicalTarget: canonical, origin: origin,
                scanRoot: root, projectRoot: origin == .projectScanRoot ? root : nil, linkTarget: linkTarget
            ))
        }

        mutating func recordIssue(at path: String, reason: String, affectsContents: Bool) {
            let issue = ScanIssue(path: path, reason: reason)
            if affectsContents {
                issues.append(issue)
                partial = true
            } else {
                entryPathIssues.append(issue)
            }
        }
    }

    private static func pathExists(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0
    }

    private static func readSymlinkTarget(at path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = readlink(path, &buffer, buffer.count - 1)
        guard length >= 0 else { return nil }
        return String(decoding: buffer[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func readManagedMarker(at path: String) throws -> ManagedOwnershipMarker? {
        var st = stat()
        if lstat(path, &st) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw CocoaError(.fileReadCorruptFile)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let marker = try JSONDecoder().decode(ManagedOwnershipMarker.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        guard marker.isStructurallyValid else { throw CocoaError(.fileReadCorruptFile) }
        return marker
    }

    private static func managedUpstreamSkills(
        from skills: [DiscoveredSkill],
        candidateRoots: Set<String>
    ) -> [DiscoveredSkill] {
        var discoveredPaths = Set(skills.filter { $0.repositoryRootPath != nil }.map(\.canonicalPath))
        return skills.compactMap { skill in
            guard let checkout = skill.managedMarker?.upstreamCheckoutCanonicalPath,
                  let relative = skill.managedMarker?.repositoryRelativePath,
                  candidateRoots.contains(checkout) else {
                return nil
            }
            let path = (checkout as NSString).appendingPathComponent(relative)
            guard !discoveredPaths.contains(path), resolveCanonical(path) == path,
                  enclosingWorkTreeRoot(of: path) == checkout,
                  let metadata = readSkillMetadata(at: (path as NSString).appendingPathComponent("SKILL.md")) else {
                return nil
            }
            discoveredPaths.insert(path)
            return DiscoveredSkill(
                asFoundPath: path, canonicalPath: path,
                name: metadata.name ?? (path as NSString).lastPathComponent,
                description: metadata.description,
                origin: .managedUpstream, repositoryRootPath: checkout, verifiedName: metadata.name
            )
        }
    }

    private static func deniedProjectDirectoryName(
        asFoundName: String,
        canonicalPath: String,
        canonicalRoot: String
    ) -> String? {
        if projectScanDirectoryDenylist.contains(asFoundName) {
            return asFoundName
        }

        let rootComponents = (canonicalRoot as NSString).pathComponents
        let pathComponents = (canonicalPath as NSString).pathComponents
        let sharedPrefixCount = zip(rootComponents, pathComponents)
            .prefix { $0.0 == $0.1 }
            .count
        return pathComponents
            .dropFirst(sharedPrefixCount)
            .first { projectScanDirectoryDenylist.contains($0) }
    }

    // MARK: - Canonical Path

    /// `realpath` 完全解析软链接后的绝对路径；解析失败时回退到原始路径。
    static func resolveCanonical(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }

    // MARK: - Git 工作树根检测（文件系统事实；Git 子进程 seam 归 #19）

    /// 返回包含 canonicalPath 的最内层 Git 工作树根：自该路径向上找第一个含 `.git` 条目
    /// （目录或文件）的目录；不在任何工作树内返回 nil（复制投影，ADR-0001 §4）。
    /// 这是纯文件系统事实，不调用 git 子进程。
    static func enclosingWorkTreeRoot(of canonicalPath: String) -> String? {
        let fm = FileManager.default
        var dir = canonicalPath
        while true {
            if fm.fileExists(atPath: (dir as NSString).appendingPathComponent(".git")) {
                return dir
            }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir { return nil }
            dir = parent
        }
    }

    // MARK: - 内容指纹（复制投影聚合的事实基础；fail closed）

    /// 计算 Skill 目录的确定性内容指纹：覆盖目录内全部常规文件的相对路径与字节，
    /// 按相对路径排序后 SHA-256；软链接只记录链接目标字符串，绝不跟随（不读 Skill 目录外内容）。
    /// 任何条目读取失败或遇到非常规文件类型（socket/pipe/设备等）返回 nil——
    /// nil 表示内容未知，调用方记 Scan Issue 且该复制不参与聚合（fail closed）。
    static func contains(_ path: String, inCheckout checkout: String) -> Bool {
        path == checkout || path.hasPrefix(checkout + "/")
    }

    static func contentFingerprint(ofSkillAtCanonicalPath path: String, checkoutBoundary: String? = nil) -> String? {
        enum EntryPayload { case file(String), symlink(String) }
        var entries: [(relativePath: String, payload: EntryPayload)] = []
        var validatedSymlinkDirectories = Set<String>()

        func validateContainedDirectory(_ canonicalDirectory: String, boundary: String) -> Bool {
            if !validatedSymlinkDirectories.insert(canonicalDirectory).inserted { return true }
            guard let dir = opendir(canonicalDirectory) else { return false }
            defer { closedir(dir) }
            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                let fullPath = canonicalDirectory == "/" ? "/" + name : canonicalDirectory + "/" + name
                var st = stat()
                guard lstat(fullPath, &st) == 0 else { return false }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFDIR {
                    if !validateContainedDirectory(fullPath, boundary: boundary) { return false }
                } else if fileType == S_IFLNK {
                    guard pathExists(fullPath) else { return false }
                    let target = resolveCanonical(fullPath)
                    guard contains(target, inCheckout: boundary) else { return false }
                    var targetStat = stat()
                    guard stat(target, &targetStat) == 0 else { return false }
                    if (targetStat.st_mode & S_IFMT) == S_IFDIR,
                       !validateContainedDirectory(target, boundary: boundary) {
                        return false
                    }
                } else if fileType != S_IFREG {
                    return false
                }
            }
            return true
        }

        func walk(directory: String, relativePrefix: String) -> Bool {
            guard let dir = opendir(directory) else { return false }
            defer { closedir(dir) }
            while let entryPtr = readdir(dir) {
                let name = withUnsafePointer(to: entryPtr.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                if checkoutBoundary != nil, relativePrefix.isEmpty, name == ".git" { continue }

                let fullPath = directory == "/" ? "/" + name : directory + "/" + name
                let relPath = relativePrefix.isEmpty ? name : relativePrefix + "/" + name

                var st = stat()
                guard lstat(fullPath, &st) == 0 else { return false }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFDIR {
                    if !walk(directory: fullPath, relativePrefix: relPath) { return false }
                } else if fileType == S_IFLNK {
                    guard let dest = readSymlinkTarget(at: fullPath) else { return false }
                    if let checkoutBoundary {
                        guard pathExists(fullPath) else { return false }
                        let target = resolveCanonical(fullPath)
                        guard contains(target, inCheckout: checkoutBoundary) else { return false }
                        var targetStat = stat()
                        guard stat(target, &targetStat) == 0 else { return false }
                        if (targetStat.st_mode & S_IFMT) == S_IFDIR,
                           !validateContainedDirectory(target, boundary: checkoutBoundary) {
                            return false
                        }
                    }
                    entries.append((relPath, .symlink(dest)))
                } else if fileType == S_IFREG {
                    entries.append((relPath, .file(fullPath)))
                } else {
                    return false
                }
            }
            return true
        }

        guard walk(directory: path, relativePrefix: "") else { return nil }
        entries.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        let zeroByte: [UInt8] = [0x00]
        let fileTag: [UInt8] = [0x46] // 'F'
        let linkTag: [UInt8] = [0x4C] // 'L'
        var buffer = [UInt8](repeating: 0, count: 65_536)

        for entry in entries {
            entry.relativePath.utf8.withContiguousStorageIfAvailable { ptr in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(ptr))
            } ?? hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: zeroByte)
            switch entry.payload {
            case .file(let filePath):
                hasher.update(data: fileTag)
                let fd = open(filePath, O_RDONLY)
                guard fd >= 0 else { return nil }
                defer { close(fd) }
                while true {
                    let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
                        guard let base = raw.baseAddress else { return -1 }
                        return read(fd, base, raw.count)
                    }
                    if bytesRead > 0 {
                        buffer.withUnsafeBytes { raw in
                            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: raw.baseAddress, count: bytesRead))
                        }
                    } else if bytesRead == 0 {
                        break
                    } else {
                        return nil
                    }
                }
            case .symlink(let dest):
                hasher.update(data: linkTag)
                dest.utf8.withContiguousStorageIfAvailable { ptr in
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(ptr))
                } ?? hasher.update(data: Data(dest.utf8))
            }
            hasher.update(data: zeroByte)
        }
        let digest = hasher.finalize()
        let hex = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: - SKILL.md 原文读取

    /// 读取指定 canonical 路径下的 SKILL.md 原文（只读展示用）；读取失败返回 nil。
    static func skillMarkdown(atCanonicalPath path: String) -> String? {
        try? String(
            contentsOfFile: (path as NSString).appendingPathComponent("SKILL.md"),
            encoding: .utf8
        )
    }

    // MARK: - SKILL.md frontmatter 解析

    private static func readSkillMetadata(at path: String) -> (name: String?, description: String)? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var chunk = [UInt8](repeating: 0, count: 4096)
        let bytesRead = chunk.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return read(fd, base, raw.count)
        }
        guard bytesRead > 0 else { return nil }
        let isEOF = bytesRead < chunk.count
        if !isEOF, let closingEnd = findFrontmatterClosingEnd(in: chunk, count: bytesRead) {
            let prefix = Data(chunk[0..<closingEnd])
            if let content = String(data: prefix, encoding: .utf8),
               let markdown = try? SkillMarkdown(content: content, path: URL(fileURLWithPath: path)) {
                return (markdown.name.flatMap { $0.isEmpty ? nil : $0 }, markdown.description)
            }
        } else if isEOF {
            let data = Data(chunk[0..<bytesRead])
            guard let content = String(data: data, encoding: .utf8),
                  let markdown = try? SkillMarkdown(content: content, path: URL(fileURLWithPath: path)) else { return nil }
            return (markdown.name.flatMap { $0.isEmpty ? nil : $0 }, markdown.description)
        }
        guard let markdown = try? SkillMarkdown(at: URL(fileURLWithPath: path)) else { return nil }
        return (markdown.name.flatMap { $0.isEmpty ? nil : $0 }, markdown.description)
    }

    private static func findFrontmatterClosingEnd(in bytes: [UInt8], count: Int) -> Int? {
        var i = 0
        var lineIndex = 0
        while i < count {
            let lineStart = i
            while i < count && bytes[i] != 0x0A && bytes[i] != 0x0D { i += 1 }
            var trimmedStart = lineStart
            var trimmedEnd = i
            while trimmedStart < trimmedEnd && (bytes[trimmedStart] == 0x20 || bytes[trimmedStart] == 0x09) { trimmedStart += 1 }
            while trimmedEnd > trimmedStart && (bytes[trimmedEnd - 1] == 0x20 || bytes[trimmedEnd - 1] == 0x09) { trimmedEnd -= 1 }
            let isDelimiter = (trimmedEnd - trimmedStart) == 3
                && bytes[trimmedStart] == 0x2D && bytes[trimmedStart + 1] == 0x2D && bytes[trimmedStart + 2] == 0x2D
            if i < count {
                if bytes[i] == 0x0D && i + 1 < count && bytes[i + 1] == 0x0A {
                    i += 2
                } else {
                    i += 1
                }
            }
            if lineIndex == 0 {
                guard isDelimiter else { return nil }
            } else if isDelimiter {
                return i
            }
            lineIndex += 1
        }
        return nil
    }
}

struct SkillMarkdown {
    let name: String?
    let description: String
    let disablesModelInvocation: Bool
    let userInvocable: Bool
    private let frontmatter: [String]
    private let rootFieldOffsets: [(key: String, offset: Int)]
    private let descriptionOffsetToQuote: Int?
    private let body: Substring
    private let indent: String
    init(at path: URL) throws {
        try self.init(content: String(contentsOf: path, encoding: .utf8), path: path)
    }

    init(content: String, path: URL) throws {
        var header: [String] = []
        var cursor = content.startIndex
        let end = content.endIndex
        var lineIndex = 0
        var closingEndIndex: String.Index?

        while cursor < end {
            let lineStart = cursor
            while cursor < end && !content[cursor].isNewline {
                cursor = content.index(after: cursor)
            }
            let line = content[lineStart..<cursor]
            let lineEnd = cursor
            if cursor < end {
                cursor = content.index(after: cursor)
            }
            let isDelimiter = line.trimmingCharacters(in: .whitespaces) == "---"
            if lineIndex == 0 {
                guard isDelimiter else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
                }
            } else if isDelimiter {
                closingEndIndex = lineEnd
                break
            } else {
                header.append(String(line))
            }
            lineIndex += 1
        }

        guard let closingEnd = closingEndIndex else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        }

        let fields = header.enumerated().compactMap { offset, line -> (offset: Int, indent: String, key: String, value: String)? in
            guard let parsed = Self.parseFrontmatterLine(line) else { return nil }
            return (offset: offset, indent: parsed.indent, key: parsed.key, value: parsed.value)
        }
        let indent = fields.map(\.indent).min() ?? ""
        self.indent = indent
        let rootFields = fields.filter { $0.indent == indent }
        func scalar(_ key: String) -> String? {
            guard let field = rootFields.first(where: { $0.key == key }) else { return nil }
            let value = field.value.trimmingCharacters(in: .whitespaces)
            if value.first == ">" || value.first == "|" {
                return header[(field.offset + 1)...].prefix { $0.hasPrefix(indent + " ") }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            if value.first == "'", value.last == "'" {
                return value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            }
            if value.first == "\"", let quoted = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) { return quoted }
            return value.isEmpty ? nil : value.components(separatedBy: " #")[0]
        }
        name = scalar("name")
        guard let description = scalar("description"), !description.isEmpty else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        }
        self.description = description
        if let field = rootFields.first(where: { $0.key == "description" }),
           let first = field.value.trimmingCharacters(in: .whitespaces).first,
           !"\"'|>[{!&*#".contains(first), description.contains(/:[ \t]/) {
            descriptionOffsetToQuote = field.offset
        } else {
            descriptionOffsetToQuote = nil
        }
        disablesModelInvocation = scalar("disable-model-invocation")?.trimmingCharacters(in: .whitespaces) == "true"
        userInvocable = scalar("user-invocable")?.trimmingCharacters(in: .whitespaces) == "true"
        frontmatter = header
        rootFieldOffsets = rootFields.map { ($0.key, $0.offset) }
        body = content[closingEnd...]
    }

    private static func parseFrontmatterLine(_ line: String) -> (indent: String, key: String, value: String)? {
        let utf8 = line.utf8
        var i = utf8.startIndex
        let end = utf8.endIndex
        while i < end && utf8[i] == 0x20 { i = utf8.index(after: i) }
        let indentEnd = i
        guard i < end else { return nil }

        let key: String
        let firstByte = utf8[i]
        if firstByte == 0x22 || firstByte == 0x27 {
            let quote = firstByte
            i = utf8.index(after: i)
            let keyStart = i
            while i < end && utf8[i] != quote { i = utf8.index(after: i) }
            guard i < end, i > keyStart else { return nil }
            key = String(decoding: utf8[keyStart..<i], as: UTF8.self)
            i = utf8.index(after: i)
        } else {
            let keyStart = i
            while i < end {
                let b = utf8[i]
                let isKeyChar = (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A)
                    || (b >= 0x30 && b <= 0x39) || b == 0x5F || b == 0x2D
                if !isKeyChar { break }
                i = utf8.index(after: i)
            }
            guard i > keyStart else { return nil }
            key = String(decoding: utf8[keyStart..<i], as: UTF8.self)
        }
        while i < end && utf8[i] == 0x20 { i = utf8.index(after: i) }
        guard i < end && utf8[i] == 0x3A else { return nil }
        i = utf8.index(after: i)
        while i < end && utf8[i] == 0x20 { i = utf8.index(after: i) }
        let indent = String(decoding: utf8[utf8.startIndex..<indentEnd], as: UTF8.self)
        let value = String(decoding: utf8[i..<end], as: UTF8.self)
        return (indent, key, value)
    }

    func rendered(setting key: String, to value: String?, forManagedProjection: Bool = false) -> Data {
        var excluded = IndexSet()
        for field in rootFieldOffsets where field.key == key {
            let end = frontmatter[(field.offset + 1)...].prefix { $0.hasPrefix(indent + " ") }.endIndex
            excluded.insert(integersIn: field.offset..<end)
        }
        var header = frontmatter.enumerated().compactMap { offset, line -> String? in
            guard !excluded.contains(offset) else { return nil }
            if forManagedProjection, offset == descriptionOffsetToQuote {
                let escaped = description.replacingOccurrences(of: "'", with: "''")
                return indent + "description: '" + escaped + "'"
            }
            return line
        }
        if let value { header.append(indent + key + ": " + value) }
        return Data(("---\n" + header.joined(separator: "\n") + "\n---" + body).utf8)
    }
}
