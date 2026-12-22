import CryptoKit
import Foundation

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
        let results = roots.map { scanRoot($0, origin: .personalSkillRoot, discoverMarkerCheckouts: discoverMarkerCheckouts) }
        return ScanResult(
            outcome: results.contains { $0.outcome == .partial } ? .partial : .complete,
            skills: results.flatMap(\.skills),
            issues: results.flatMap(\.issues),
            candidateSourceRoots: Set(results.flatMap(\.candidateSourceRoots)),
            entryPaths: results.flatMap(\.entryPaths), entryPathIssues: results.flatMap(\.entryPathIssues)
        )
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

    private static func scanRoot(
        _ root: String, origin: DiscoveryOrigin, discoverMarkerCheckouts: Bool = true,
        selectedSkillOnly: Bool = false, checkoutBoundary: String? = nil
    ) -> ScanResult {
        let fileManager = FileManager.default
        let link = try? fileManager.destinationOfSymbolicLink(atPath: root)
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: root, isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            let isProject = origin == .projectScanRoot
            if !exists, let link {
                let issue = ScanIssue(path: root, reason: RootScan.brokenLinkReason)
                return ScanResult(
                    outcome: isProject ? .failed : .complete,
                    skills: [],
                    issues: isProject ? [issue] : [],
                    entryPaths: [DiscoveredEntryPath(
                        asFoundPath: root, canonicalTarget: nil, origin: origin,
                        scanRoot: root, projectRoot: isProject ? root : nil, linkTarget: link
                    )],
                    entryPathIssues: isProject ? [] : [issue]
                )
            }
            return ScanResult(
                outcome: isProject ? .failed : .complete,
                skills: [],
                issues: isProject ? [ScanIssue(path: root, reason: "目录不存在或不可读")] : []
            )
        }

        let canonical = resolveCanonical(root)
        var scan = RootScan(root: root, canonicalRoot: canonical, origin: origin, discoverMarkerCheckouts: discoverMarkerCheckouts,
                            selectedSkillOnly: selectedSkillOnly, checkoutBoundary: checkoutBoundary)
        scan.visit(root, canonical: canonical, depth: 0, linkTarget: link, contributesContent: true)
        return ScanResult(
            outcome: scan.partial ? .partial : .complete,
            skills: scan.skills,
            issues: scan.issues,
            candidateSourceRoots: scan.candidateSourceRoots.union(scan.skills.compactMap(\.repositoryRootPath)),
            projectCheckouts: scan.projectCheckouts,
            entryPaths: scan.entryPaths, entryPathIssues: scan.entryPathIssues
        )
    }

    /// 一次完整 Discovery Scan：Personal Skill Root 与全部持久 Project Scan Root 共用同一产物。
    static func scanAll(
        personalRoots: [String], projectRoots: [String], discoverMarkerCheckouts: Bool = true,
        selectedSkillRoots: [String: String] = [:]
    ) -> ScanResult {
        let personalResult = scanPersonalRoots(personalRoots, discoverMarkerCheckouts: discoverMarkerCheckouts)
        let projectResults = projectRoots.map {
            let checkout = selectedSkillRoots[$0]
            return scanRoot($0, origin: .projectScanRoot, discoverMarkerCheckouts: discoverMarkerCheckouts && checkout == nil,
                            selectedSkillOnly: checkout != nil, checkoutBoundary: checkout)
        }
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

    private struct RootScan {
        static let brokenLinkReason = "软链接目标不存在或不可访问。请核对目标或修复链接后重新扫描。"

        enum DirectoryContents {
            case skill(metadata: (name: String?, description: String)?, marker: ManagedOwnershipMarker?)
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
        var entryPaths: [DiscoveredEntryPath] = []
        var issues: [ScanIssue] = []
        var entryPathIssues: [ScanIssue] = []
        var candidateSourceRoots = Set<String>()
        var projectCheckouts = Set<String>()
        var partial = false

        private let fileManager = FileManager.default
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

            if recordContent, fileManager.fileExists(atPath: (path as NSString).appendingPathComponent(".git")) {
                candidateSourceRoots.insert(canonical)
                if origin == .projectScanRoot { projectCheckouts.insert(canonical) }
            }

            switch contents {
            case .skill(let metadata, let marker):
                recordEntry(at: path, canonical: canonical, linkTarget: linkTarget)
                if discoverMarkerCheckouts, recordContent, let upstream = marker?.upstreamCheckoutCanonicalPath,
                   fileManager.fileExists(atPath: (upstream as NSString).appendingPathComponent(".git")) {
                    candidateSourceRoots.insert(upstream)
                }
                guard let metadata else {
                    recordIssue(at: path, reason: "SKILL.md 不可解析。请核对 frontmatter 的格式和描述后重新扫描。",
                                affectsContents: recordContent)
                    return
                }
                guard recordContent else { return }
                let repositoryRoot = marker == nil ? Discovery.enclosingWorkTreeRoot(of: canonical) : nil
                var fingerprint: String?
                if marker == nil && repositoryRoot == nil {
                    fingerprint = Discovery.contentFingerprint(ofSkillAtCanonicalPath: canonical)
                    if fingerprint == nil {
                        recordIssue(at: path, reason: "Skill 内容读取不完整，无法计算内容指纹；该复制安装不参与聚合",
                                    affectsContents: recordContent)
                    }
                }
                skills.append(DiscoveredSkill(
                    asFoundPath: path,
                    canonicalPath: canonical,
                    name: metadata.name ?? (path as NSString).lastPathComponent,
                    description: metadata.description,
                    origin: origin,
                    repositoryRootPath: repositoryRoot,
                    contentFingerprint: fingerprint,
                    managedMarker: marker, verifiedName: metadata.name
                ))
            case .children(let children):
                if selectedSkillOnly { return }
                for child in children {
                    let childPath = (path as NSString).appendingPathComponent(child)
                    let childCanonical = Discovery.resolveCanonical(childPath)
                    guard !ancestors.contains(childCanonical) else { continue }

                    var isDirectory: ObjCBool = false
                    let exists = fileManager.fileExists(atPath: childPath, isDirectory: &isDirectory)
                    guard exists, isDirectory.boolValue else {
                        if !exists, let brokenLink = try? fileManager.destinationOfSymbolicLink(atPath: childPath) {
                            recordEntry(at: childPath, canonical: nil, linkTarget: brokenLink)
                            recordIssue(at: childPath, reason: Self.brokenLinkReason, affectsContents: recordContent)
                        }
                        continue
                    }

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

                    let directLink = try? fileManager.destinationOfSymbolicLink(atPath: childPath)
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
            let markerPath = (path as NSString).appendingPathComponent(ManagedOwnershipMarker.fileName)
            let skillMD = (path as NSString).appendingPathComponent("SKILL.md")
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

            if marker != nil || fileManager.fileExists(atPath: skillMD) {
                return .skill(metadata: Discovery.readSkillMetadata(at: skillMD), marker: marker)
            }
            do {
                return .children(try fileManager.contentsOfDirectory(atPath: path).sorted())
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

        private mutating func recordIssue(at path: String, reason: String, affectsContents: Bool) {
            let issue = ScanIssue(path: path, reason: reason)
            if affectsContents {
                issues.append(issue)
                partial = true
            } else {
                entryPathIssues.append(issue)
            }
        }
    }

    private static func readManagedMarker(at path: String) throws -> ManagedOwnershipMarker? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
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
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: path, isDirectory: true)
        // .producesRelativePathURLs：枚举器会把根解析到真实路径（/tmp→/private/tmp 等），
        // 相对路径只能由枚举器自身给出，不能用字符串前缀自算。
        var readFailed = false
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.producesRelativePathURLs],
            errorHandler: { _, _ in
                readFailed = true
                return false
            }
        ) else { return nil }

        enum EntryPayload { case file(Data), symlink(String) }
        var entries: [(relativePath: String, payload: EntryPayload)] = []

        for case let url as URL in enumerator {
            let values: URLResourceValues
            do {
                values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            } catch {
                return nil
            }
            // 目录不贡献字节（其存在由文件相对路径隐含）；其余类型分支落空即 fail closed
            if checkoutBoundary != nil, url.lastPathComponent == ".git" {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true { continue }
            let relativePath = url.relativePath

            if values.isSymbolicLink == true {
                // 只记录链接目标字符串，绝不解析跟随
                guard let dest = try? fm.destinationOfSymbolicLink(atPath: url.path) else { return nil }
                if let checkoutBoundary, !fm.fileExists(atPath: url.path) || !contains(resolveCanonical(url.path), inCheckout: checkoutBoundary) { return nil }
                entries.append((relativePath, .symlink(dest)))
            } else if values.isRegularFile == true {
                guard let data = try? Data(contentsOf: url) else { return nil }
                entries.append((relativePath, .file(data)))
            } else {
                return nil // 非常规或未知文件类型：内容未知
            }
        }

        guard !readFailed else { return nil }
        entries.sort { $0.relativePath < $1.relativePath }

        var hasher = SHA256()
        for entry in entries {
            hasher.update(data: Data(entry.relativePath.utf8))
            hasher.update(data: Data([0x00]))
            switch entry.payload {
            case .file(let data):
                hasher.update(data: Data([0x46])) // 'F'
                hasher.update(data: data)
            case .symlink(let dest):
                hasher.update(data: Data([0x4C])) // 'L'
                hasher.update(data: Data(dest.utf8))
            }
            hasher.update(data: Data([0x00]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
        guard let markdown = try? SkillMarkdown(at: URL(fileURLWithPath: path)) else { return nil }
        return (markdown.name.flatMap { $0.isEmpty ? nil : $0 }, markdown.description)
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
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let delimiter: (Substring) -> Bool = { $0.trimmingCharacters(in: .whitespaces) == "---" }
        guard let first = lines.first, delimiter(first), let closing = lines.dropFirst().firstIndex(where: delimiter) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: path.path])
        }
        let header = lines[1..<closing].map(String.init)
        let fields = header.enumerated().compactMap { offset, line in
            line.wholeMatch(of: #/^( *)([a-zA-Z0-9_-]+|"[^"]+"|'[^']+') *: *(.*)$/#).map {
                (offset: offset, indent: String($0.1), key: $0.2.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")), value: String($0.3))
            }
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
        body = content[lines[closing].endIndex...]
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
