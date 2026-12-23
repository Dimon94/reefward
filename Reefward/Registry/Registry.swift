import Foundation

struct ProjectScanRoot: Identifiable, Equatable, Sendable {
    var id: String { canonicalPath }

    let canonicalPath: String
    let asFoundPath: String
    let passesGuardrails: Bool
    let isAvailable: Bool
    let unavailableReason: String?
    var localSkillDirectory: DiskDirectoryIdentity? = nil
}

enum ProjectScanRootError: Error, Equatable, Sendable {
    case fileSystemRoot
    case homeDirectory
    case personalSkillRoot
    case personalSkillRootAncestor
    case unavailable
    case duplicate
    case notLoaded
    case persistence(PersistenceError)

    var reason: String {
        switch self {
        case .fileSystemRoot:
            return "不能选择文件系统根目录。请选择更具体的项目父目录。"
        case .homeDirectory:
            return "不能选择 Home 目录。请选择 Home 下更具体的项目父目录。"
        case .personalSkillRoot:
            return "不能选择 Personal Skill Root 本身。该目录已由 Reefward 自动扫描。"
        case .personalSkillRootAncestor:
            return "不能选择 Personal Skill Root 的祖先目录。请选择不会覆盖 Personal Skill Root 的项目父目录。"
        case .unavailable:
            return "所选路径不是可用目录。请重新选择现有目录。"
        case .duplicate:
            return "该 Project Scan Root 已添加。请选择其他目录。"
        case .notLoaded:
            return "App Registry 尚未载入。请稍后重试。"
        case .persistence(.writeFailed):
            return "Registry 写入失败。请检查磁盘空间与目录权限后重试。"
        case .persistence(.externallyModified):
            return "Registry 已被外部修改。请退出并重新打开 Reefward 后重试。"
        case .persistence(.recoveryRequired):
            return "App Registry 需要恢复。请先按页面指引恢复。"
        case .persistence(.notLoaded), .persistence(.invalidDocument):
            return "Registry 无法保存该主张。请退出并重新打开 Reefward 后重试。"
        case .persistence(.resetConfirmationRequired):
            return "重置前需要显式确认。"
        }
    }
}

enum SourceMappingError: Error, Equatable, Sendable {
    case notLoaded
    case alreadyMapped
    case installationUnavailable
    case targetUnavailable
    case persistence(PersistenceError)

    var reason: String {
        switch self {
        case .notLoaded:
            return "App Registry 尚未载入。请稍后重试。"
        case .alreadyMapped:
            return "该 Skill Installation 已有来源映射。请先显式删除原映射。"
        case .installationUnavailable:
            return "该来源不明 Installation 已不在当前扫描结果中。请重新扫描后再试。"
        case .targetUnavailable:
            return "所选 Skill 已不在当前扫描结果中。请重新选择来源。"
        case .persistence(.writeFailed):
            return "Registry 写入失败。请检查磁盘空间与目录权限后重试。"
        case .persistence(.externallyModified):
            return "Registry 已被外部修改。请退出并重新打开 Reefward 后重试。"
        case .persistence(.recoveryRequired):
            return "App Registry 需要恢复。请先按页面指引恢复。"
        case .persistence(.notLoaded), .persistence(.invalidDocument):
            return "Registry 无法保存该来源映射。请退出并重新打开 Reefward 后重试。"
        case .persistence(.resetConfirmationRequired):
            return "该动作不应触发 Registry 重置。"
        }
    }
}

enum ManagementChange: Equatable, Sendable {
    case disable(Set<AgentHost>, ending: Set<ManagedSkillRecord.ConfirmedSharedLink>)
    case release
}

enum ManagementExitError: LocalizedError {
    case registrationChanged
    case selectionChanged

    var errorDescription: String? {
        switch self {
        case .registrationChanged:
            return "接管记录或档位已变化。请重新查看退出影响。"
        case .selectionChanged:
            return "所选档位或旧链接授权已不在当前登记中。请重新查看退出影响。"
        }
    }
}

actor AppRegistry {
    private let persistence: Persistence
    private let audit: AuditEvidence
    private let homeCanonicalPath: String
    private let personalRootAsFoundPaths: [String]
    private let personalRootCanonicalPaths: [String]
    private var document: RegistryDocument?
    private var expectedExitDocument: RegistryDocument?
    private var mutationInProgress = false
    private var mutationWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        persistence: Persistence = .live,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        personalRoots: [String] = Discovery.personalSkillRoots
    ) {
        self.persistence = persistence
        self.audit = AuditEvidence(persistence: persistence)
        self.homeCanonicalPath = Self.canonicalPath(homeDirectory.path)
        self.personalRootAsFoundPaths = personalRoots.map(Self.standardizedPath)
        self.personalRootCanonicalPaths = personalRoots.map(Self.canonicalPath)
    }

    func load() async -> RegistryLoadResult {
        await beginMutation()
        defer { endMutation() }
        let result = await persistence.loadRegistry()
        if case .ready(let document) = result {
            self.document = document
        } else {
            document = nil
        }
        return result
    }

    /// L4 IN: url 来自系统目录选择器。边界统一规范化并按 canonical 路径校验。
    /// OUT: durable write 成功后才提交内存投影；数组顺序保持添加顺序。
    /// FAIL: 非法选择和写失败均零主张变更，并返回稳定中文恢复方向。
    func addProjectScanRoot(_ url: URL) async throws {
        await beginMutation()
        defer { endMutation() }
        guard let document else {
            throw ProjectScanRootError.notLoaded
        }

        let asFoundPath = url.standardizedFileURL.path
        let canonicalPath = Self.canonicalPath(asFoundPath)
        try validate(canonicalPath: canonicalPath, asFoundPath: asFoundPath)
        guard !document.projectScanRoots.contains(where: { $0.canonicalPath == canonicalPath }) else {
            throw ProjectScanRootError.duplicate
        }

        let record = ProjectScanRootRecord(
            canonicalPath: canonicalPath,
            asFoundPath: asFoundPath
        )
        try await save(documentWithRoots: document.projectScanRoots + [record])
    }

    /// 只删除 Project Scan Root 主张。来源映射、观察槽与用户目录保持不动。
    func removeProjectScanRoot(canonicalPath: String) async throws {
        await beginMutation()
        defer { endMutation() }
        guard let document else {
            throw ProjectScanRootError.notLoaded
        }
        let roots = document.projectScanRoots.filter { $0.canonicalPath != canonicalPath }
        guard roots.count != document.projectScanRoots.count else { return }
        try await save(documentWithRoots: roots)
    }

    func projectScanRoots() -> [ProjectScanRoot] {
        document?.projectScanRoots.map { record in
            let guardrailError = guardrailError(
                canonicalPath: record.canonicalPath,
                asFoundPath: record.asFoundPath
            )
            let directoryReplaced = record.localSkillDirectory.map {
                DiskDirectoryIdentity(record.canonicalPath) != $0
            } ?? false
            let isAvailable = guardrailError == nil && !directoryReplaced && Self.isAvailableDirectory(record.canonicalPath)
            return ProjectScanRoot(
                canonicalPath: record.canonicalPath,
                asFoundPath: record.asFoundPath,
                passesGuardrails: guardrailError == nil,
                isAvailable: isAvailable,
                unavailableReason: guardrailError?.reason ?? (isAvailable ? nil : "目录不可用。请恢复登记的原件后重查。"),
                localSkillDirectory: record.localSkillDirectory
            )
        } ?? []
    }

    func checkoutObservations() -> [String: CheckoutObservation] {
        document?.checkoutObservations ?? [:]
    }

    /// 逐检出单槽替换。durable write 成功后才提交内存投影。
    func recordCheckoutObservation(_ observation: CheckoutObservation) async throws {
        await beginMutation()
        defer { endMutation() }
        guard let document else { throw PersistenceError.notLoaded }
        var observations = document.checkoutObservations
        observations[observation.identityDigest.checkoutCanonicalPath] = observation
        var updated = document
        updated.checkoutObservations = observations
        try await persistence.saveRegistry(updated)
        self.document = updated
    }

    func visibilityClaims() -> [VisibilityClaim] {
        document?.visibilityClaims ?? []
    }

    func indexModes() -> [AgentHost: SkillIndexMode] {
        document?.indexModes ?? [:]
    }

    func indexMode(for host: AgentHost) -> SkillIndexMode {
        document?.indexModes[host] ?? .catalog
    }

    func setIndexMode(_ mode: SkillIndexMode, for host: AgentHost) async throws {
        await beginMutation()
        defer { endMutation() }
        guard var updated = document else { throw PersistenceError.notLoaded }
        guard HostProfiles.all.contains(where: { $0.host == host && $0.verificationStatus.isWritable })
        else { throw PersistenceError.invalidDocument }
        guard indexMode(for: host) != mode else { return }
        updated.indexModes[host] = mode
        try await persistence.saveRegistry(updated)
        document = updated
    }

    func managedSkills() -> [ManagedSkillRecord] {
        document?.managedSkills ?? []
    }

    enum Registration: Equatable, Sendable {
        case libraryOnly
        case managed(ManagedSkillRecord, [VisibilityClaim])
    }

    struct RegistrationItem: Equatable, Sendable {
        let skillRoot: URL
        let registration: Registration
        let localDirectory: DiskDirectoryIdentity?

        init(skillRoot: URL, as registration: Registration, localDirectory: DiskDirectoryIdentity? = nil) {
            self.skillRoot = skillRoot
            self.registration = registration
            self.localDirectory = localDirectory
        }
    }

    func validateLocalFolder(_ url: URL) throws {
        try validate(canonicalPath: Self.canonicalPath(url.path), asFoundPath: url.standardizedFileURL.path)
    }

    func register(
        skillRoot: URL, as registration: Registration, localDirectory: DiskDirectoryIdentity? = nil
    ) async throws {
        try await register([RegistrationItem(skillRoot: skillRoot, as: registration, localDirectory: localDirectory)])
    }

    func register(_ items: [RegistrationItem]) async throws {
        await beginMutation()
        defer { endMutation() }
        guard var updated = document else { throw ProjectScanRootError.notLoaded }
        for item in items {
            let asFound = item.skillRoot.standardizedFileURL.path
            let canonical = Self.canonicalPath(asFound)
            try validate(canonicalPath: canonical, asFoundPath: asFound)
            if let localDirectory = item.localDirectory, DiskDirectoryIdentity(canonical) != localDirectory {
                throw ProjectScanRootError.unavailable
            }
            if let index = updated.projectScanRoots.firstIndex(where: { $0.canonicalPath == canonical }) {
                if let registered = updated.projectScanRoots[index].localSkillDirectory, registered != item.localDirectory {
                    throw ProjectScanRootError.unavailable
                }
                if let localDirectory = item.localDirectory {
                    updated.projectScanRoots[index].localSkillDirectory = localDirectory
                }
            } else {
                updated.projectScanRoots.append(
                    .init(canonicalPath: canonical, asFoundPath: asFound, localSkillDirectory: item.localDirectory)
                )
            }
            if case .managed(let record, let claims) = item.registration {
                let original = (record.upstreamCheckoutCanonicalPath as NSString).appendingPathComponent(record.repositoryRelativePath)
                guard original == canonical, !claims.isEmpty,
                      claims.allSatisfy({ $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath }) else {
                    throw PersistenceError.invalidDocument
                }
                if let existing = updated.managedSkills.first(where: {
                    $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath
                }) {
                    guard existing == record else { throw PersistenceError.invalidDocument }
                } else {
                    updated.managedSkills.append(record)
                }
                for claim in claims {
                    let slot = VisibilityClaimKey(claim)
                    updated.visibilityClaims.removeAll { VisibilityClaimKey($0) == slot }
                    updated.visibilityClaims.append(claim)
                }
            }
        }
        guard updated != document else { return }
        try await save(updated, as: ProjectScanRootError.self)
    }

    func upsertManagedSkill(
        _ record: ManagedSkillRecord,
        initialClaims: [VisibilityClaim]
    ) async throws {
        await beginMutation()
        defer { endMutation() }
        guard let document else { throw PersistenceError.notLoaded }
        guard initialClaims.allSatisfy({
            $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath
        }) else {
            throw PersistenceError.invalidDocument
        }

        var records = document.managedSkills
        if let index = records.firstIndex(where: {
            $0.skillSourceKey == record.skillSourceKey && $0.repositoryRelativePath == record.repositoryRelativePath
        }) {
            records[index] = record
            try await saveManagedState(from: document, records: records, replacingClaims: [])
        } else {
            records.append(record)
            try await saveManagedState(from: document, records: records, replacingClaims: initialClaims)
        }
    }

    func setVisibilityClaims(_ claims: [VisibilityClaim]) async throws {
        await beginMutation()
        defer { endMutation() }
        guard let document else { throw PersistenceError.notLoaded }
        try await saveManagedState(from: document, records: document.managedSkills, replacingClaims: claims)
    }

    func checkRegistryBytes() async throws {
        try await persistence.checkRegistryBytes()
    }

    func commitExit(for expected: ManagedSkillRecord, claims: [VisibilityClaim], change: ManagementChange) async throws {
        await beginMutation()
        defer { endMutation() }
        expectedExitDocument = nil
        guard var updated = document else { throw PersistenceError.notLoaded }
        let belongsToTarget: (VisibilityClaim) -> Bool = {
            $0.skillSourceKey == expected.skillSourceKey && $0.repositoryRelativePath == expected.repositoryRelativePath
        }
        let currentClaims = updated.visibilityClaims.filter(belongsToTarget)
        guard let recordIndex = updated.managedSkills.firstIndex(of: expected),
              currentClaims.count == claims.count, Set(currentClaims) == Set(claims) else {
            throw ManagementExitError.registrationChanged
        }

        switch change {
        case .disable(let hosts, let ending):
            let confirmedLinks = expected.confirmedSharedLinks ?? []
            guard !hosts.isEmpty, hosts.isSubset(of: Set(currentClaims.map(\.host))),
                  ending.isSubset(of: Set(confirmedLinks)) else {
                throw ManagementExitError.selectionChanged
            }
            updated.visibilityClaims = updated.visibilityClaims.map { claim in
                guard belongsToTarget(claim), hosts.contains(claim.host) else { return claim }
                return claim.disabled()
            }
            if !ending.isEmpty {
                updated.managedSkills[recordIndex].confirmedSharedLinks = confirmedLinks.filter { !ending.contains($0) }
            }
        case .release:
            updated.managedSkills.remove(at: recordIndex)
            updated.visibilityClaims.removeAll(where: belongsToTarget)
        }
        expectedExitDocument = updated
        try await persistence.saveRegistry(updated, committingExit: true)
        document = updated
    }

    func verifyExitCommit() async throws -> Bool {
        await beginMutation()
        defer { endMutation() }
        guard let expectedExitDocument else { return false }
        let committed = try await persistence.verifyExitSave(expectedExitDocument)
        if committed { document = expectedExitDocument }
        self.expectedExitDocument = nil
        return committed
    }

    func sourceMappings() -> [String: SourceMappingRecord] {
        document?.sourceMappings ?? [:]
    }

    /// L4 IN: AppModel 已确认 Installation 当前为来源不明复制投影，目标身份当前存在。
    /// OUT: durable write 成功后提交主张，再 best-effort 写 created 审计；相同记录为 no-op。
    func createSourceMapping(
        installationCanonicalPath: String,
        target: SourceMappingRecord
    ) async throws -> Bool {
        await beginMutation()
        defer { endMutation() }
        guard let document else { throw SourceMappingError.notLoaded }
        if let existing = document.sourceMappings[installationCanonicalPath] {
            guard existing != target else { return false }
            throw SourceMappingError.alreadyMapped
        }

        var mappings = document.sourceMappings
        mappings[installationCanonicalPath] = target
        var updated = document
        updated.sourceMappings = mappings
        try await save(updated, as: SourceMappingError.self)
        await audit.recordSourceMapping(
            outcome: .created,
            installationCanonicalPath: installationCanonicalPath,
            target: target
        )
        return true
    }

    /// 只删除映射主张。Installation、Skill Source 与 Git 工作树保持不动。
    func deleteSourceMapping(installationCanonicalPath: String) async throws -> Bool {
        await beginMutation()
        defer { endMutation() }
        guard let document else { throw SourceMappingError.notLoaded }
        guard let removed = document.sourceMappings[installationCanonicalPath] else { return false }

        var mappings = document.sourceMappings
        mappings.removeValue(forKey: installationCanonicalPath)
        var updated = document
        updated.sourceMappings = mappings
        try await save(updated, as: SourceMappingError.self)
        await audit.recordSourceMapping(
            outcome: .deleted,
            installationCanonicalPath: installationCanonicalPath,
            target: removed
        )
        return true
    }

    func reset(confirmed: Bool) async throws -> URL? {
        await beginMutation()
        defer { endMutation() }
        do {
            let evidenceURL = try await persistence.resetRegistry(confirmed: confirmed)
            document = .empty
            return evidenceURL
        } catch let error as PersistenceError {
            throw ProjectScanRootError.persistence(error)
        }
    }

    private func validate(canonicalPath: String, asFoundPath: String) throws {
        if let error = guardrailError(canonicalPath: canonicalPath, asFoundPath: asFoundPath) {
            throw error
        }
        guard Self.isAvailableDirectory(canonicalPath) else {
            throw ProjectScanRootError.unavailable
        }
    }

    private func guardrailError(
        canonicalPath: String,
        asFoundPath: String
    ) -> ProjectScanRootError? {
        if canonicalPath == "/" { return .fileSystemRoot }
        if canonicalPath == homeCanonicalPath { return .homeDirectory }
        let candidatePaths = [canonicalPath, asFoundPath]
        let personalRootPaths = personalRootCanonicalPaths + personalRootAsFoundPaths
        if candidatePaths.contains(where: personalRootPaths.contains) {
            return .personalSkillRoot
        }
        if candidatePaths.contains(where: { candidate in
            personalRootPaths.contains(where: { Self.isAncestor(candidate, of: $0) })
        }) {
            return .personalSkillRootAncestor
        }
        return nil
    }

    private func beginMutation() async {
        if !mutationInProgress {
            mutationInProgress = true
            return
        }
        await withCheckedContinuation { continuation in
            mutationWaiters.append(continuation)
        }
    }

    private func endMutation() {
        guard !mutationWaiters.isEmpty else {
            mutationInProgress = false
            return
        }
        mutationWaiters.removeFirst().resume()
    }

    private func saveManagedState(
        from current: RegistryDocument,
        records: [ManagedSkillRecord],
        replacingClaims claims: [VisibilityClaim]
    ) async throws {
        let replacedSlots = Set(claims.map(VisibilityClaimKey.init))
        let retainedClaims = current.visibilityClaims.filter { !replacedSlots.contains(VisibilityClaimKey($0)) }
        let previous = Dictionary(uniqueKeysWithValues: current.visibilityClaims.map { (VisibilityClaimKey($0), $0) })
        let claims = claims.map { claim in
            claim.exposureLevel == .disabled ? previous[VisibilityClaimKey(claim)]?.disabled() ?? claim : claim
        }
        var updated = current
        updated.managedSkills = records
        updated.visibilityClaims = retainedClaims + claims
        guard updated != current else { return }
        try await persistence.saveRegistry(updated)
        document = updated
    }

    func projectVisibilityClaims() -> [ProjectVisibilityClaim] {
        document?.projectVisibilityClaims ?? []
    }

    @discardableResult
    func setProjectVisibilityClaims(
        _ updates: [ProjectVisibilityClaim],
        removing keys: Set<ProjectVisibilityClaimKey> = []
    ) async throws -> [ProjectVisibilityClaim] {
        await beginMutation()
        defer { endMutation() }
        guard let current = document else {
            throw PersistenceError.notLoaded
        }
        guard updates.allSatisfy(\.isSupportedByHost) else {
            throw PersistenceError.invalidDocument
        }
        let replaced = Set(updates.map(ProjectVisibilityClaimKey.init)).union(keys)
        var retained = current.projectVisibilityClaims.filter { !replaced.contains(ProjectVisibilityClaimKey($0)) }
        retained.append(contentsOf: updates)
        retained.sort {
            if $0.canonicalSkillPath != $1.canonicalSkillPath {
                return $0.canonicalSkillPath < $1.canonicalSkillPath
            }
            return $0.host < $1.host
        }
        var updated = current
        updated.projectVisibilityClaims = retained
        guard updated != current else { return retained }
        try await persistence.saveRegistry(updated)
        document = updated
        return retained
    }

    private func save(documentWithRoots roots: [ProjectScanRootRecord]) async throws {
        guard let document else {
            throw ProjectScanRootError.notLoaded
        }
        var updated = document
        updated.projectScanRoots = roots
        try await save(updated, as: ProjectScanRootError.self)
    }

    private func save(_ updated: RegistryDocument, as _: ProjectScanRootError.Type) async throws {
        do {
            try await persistence.saveRegistry(updated)
            document = updated
        } catch let error as PersistenceError {
            throw ProjectScanRootError.persistence(error)
        }
    }

    private func save(_ updated: RegistryDocument, as _: SourceMappingError.Type) async throws {
        do {
            try await persistence.saveRegistry(updated)
            document = updated
        } catch let error as PersistenceError {
            throw SourceMappingError.persistence(error)
        }
    }

    private static func canonicalPath(_ path: String) -> String {
        let resolved = (path as NSString).resolvingSymlinksInPath
        return URL(fileURLWithPath: resolved).standardizedFileURL.path
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private static func isAncestor(_ ancestor: String, of path: String) -> Bool {
        path != ancestor && path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
    }

    private static func isAvailableDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) &&
            isDirectory.boolValue && FileManager.default.isReadableFile(atPath: path)
    }
}
