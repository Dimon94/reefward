import CryptoKit
import Darwin
import Foundation

struct MagpieExport: Equatable, Sendable {
    let recordID: MagpieImport.RecordID
    let library: URL
    let source: URL
    let destination: URL
    let original: DiskDirectoryIdentity
    let parent: DiskDirectoryIdentity
    let manifest: [String: Item]

    enum Item: Equatable, Sendable {
        case directory(Int)
        case file(Int, SHA256.Digest)
        case link(String)
    }

    enum Failure: LocalizedError {
        case originalChanged
        case invalidDestination(String)
        case occupied(String)
        case invalidItem(String)
        case legacyDependency(String)
        case incompleteCopy

        var errorDescription: String? {
            switch self {
            case .originalChanged: "旧库记录或原件已变化。请重新核实后再迁出。"
            case .invalidDestination(let path): "请选择旧库和宿主目录之外的本地文件夹：\(path)"
            case .occupied(let path): "目标已存在。请另选位置，已有文件会保留：\(path)"
            case .invalidItem(let path): "无法完整读取此项。请处理后重新预览：\(path)"
            case .legacyDependency(let path): "此链接无法随原件独立迁出。请先补齐独立资源：\(path)"
            case .incompleteCopy: "复制结果与预览不符。请重新核实原件和目标位置。"
            }
        }
    }

    init(recordID: MagpieImport.RecordID, library: URL, source: URL, folder: URL,
         protectedRoots: [URL]) throws {
        self.recordID = recordID
        self.library = library
        self.source = Self.canonicalURL(source)
        let base = Self.canonicalURL(folder)
        let target = base.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        destination = target
        let requestedTarget = folder.standardizedFileURL.appendingPathComponent(target.lastPathComponent)
        let reserved = [library] + protectedRoots
        guard [target, requestedTarget].allSatisfy({ path in
                  !HostProfiles.all.contains { !$0.projectEntryImpacts(at: path.path, matchingFilesystem: true).isEmpty } &&
                  !reserved.contains { Self.isInside(path, root: $0) || Self.isInside(path, root: Self.canonicalURL($0)) }
              }), let parent = DiskDirectoryIdentity(base.path),
              Discovery.enclosingWorkTreeRoot(of: base.path) == nil else {
            throw Failure.invalidDestination(base.path)
        }
        self.parent = parent
        try Self.requireVacant(target)
        guard let original = DiskDirectoryIdentity(self.source.path) else { throw Failure.originalChanged }
        self.original = original
        manifest = try Self.contents(self.source)
    }

    func sourceMatches(_ evidence: MagpieImport.OriginalEvidence) -> Bool {
        evidence.recordID == recordID && evidence.legacyDirectory.map(Self.canonicalURL) == source &&
            SkillDirectory.original(for: evidence) == .legacyOnly &&
            DiskDirectoryIdentity(source.path) == original &&
            (try? Self.contents(source)) == manifest
    }

    func publish() throws -> DiskDirectoryIdentity {
        let folder = destination.deletingLastPathComponent()
        guard DiskDirectoryIdentity(folder.path) == parent,
              Self.canonicalURL(folder).path == folder.path else {
            throw Failure.invalidDestination(folder.path)
        }
        try Self.requireVacant(destination)
        let fm = FileManager.default
        let staged = folder.appendingPathComponent(".reefward-migration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staged, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staged) }
        let copy = staged.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        try fm.copyItem(at: source, to: copy)
        guard let identity = DiskDirectoryIdentity(copy.path),
              DiskDirectoryIdentity(source.path) == original,
              try Self.contents(copy) == manifest, try Self.contents(source) == manifest else {
            throw Failure.incompleteCopy
        }
        guard DiskDirectoryIdentity(folder.path) == parent else { throw Failure.invalidDestination(folder.path) }
        if renamex_np(copy.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            let error = errno
            if error == EEXIST { throw Failure.occupied(destination.path) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error), userInfo: [NSFilePathErrorKey: destination.path])
        }
        return identity
    }

    func destinationMatches(_ identity: DiskDirectoryIdentity) -> Bool {
        DiskDirectoryIdentity(destination.path) == identity && (try? Self.contents(destination)) == manifest
    }

    static func canonicalURL(_ url: URL) -> URL {
        URL(fileURLWithPath: Discovery.resolveCanonical(url.path), isDirectory: true)
    }

    private static func requireVacant(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 { throw Failure.occupied(url.path) }
        if errno != ENOENT { throw Failure.invalidDestination(url.path) }
    }

    private static func isInside(_ path: URL, root: URL) -> Bool {
        let components = root.standardizedFileURL.pathComponents
        let prefix = path.pathComponents.prefix(components.count)
        guard prefix.count == components.count else { return false }
        if prefix.elementsEqual(components) { return true }
        guard zip(prefix, components).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else {
            return false
        }
        let ancestor = Discovery.resolveCanonical(NSString.path(withComponents: Array(prefix)))
        guard let identity = DiskDirectoryIdentity(ancestor) else { return false }
        return identity == DiskDirectoryIdentity(Discovery.resolveCanonical(root.path))
    }

    static func tree(at root: URL, independent: Bool = false) throws -> [String: Item] {
        let fm = FileManager.default
        var pending: [(url: URL, relative: String)] = [(root, "")]
        var items: [String: Item] = [:]
        while let (entry, relative) = pending.popLast() {
            let path = entry.path
            let metadata = try fm.attributesOfItem(atPath: path)
            guard let mode = metadata[.posixPermissions] as? Int,
                  !independent || relative.isEmpty ||
                    (entry.lastPathComponent != ".git" && entry.lastPathComponent != ManagedOwnershipMarker.fileName)
            else { throw Failure.invalidItem(path) }
            switch metadata[.type] as? FileAttributeType {
            case .typeDirectory:
                items[relative] = .directory(mode)
                let prefix = relative.isEmpty ? "" : relative + "/"
                pending += try fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)
                    .map { ($0, prefix + $0.lastPathComponent) }
            case .typeRegular:
                items[relative] = .file(mode, SHA256.hash(data: try Data(contentsOf: entry)))
            case .typeSymbolicLink:
                let link = try fm.destinationOfSymbolicLink(atPath: path)
                if independent {
                    let lexical = entry.deletingLastPathComponent().appendingPathComponent(link).standardizedFileURL
                    guard !link.hasPrefix("/"), Discovery.contains(lexical.path, inCheckout: root.path),
                          Discovery.contains(Discovery.resolveCanonical(path), inCheckout: root.path),
                          fm.fileExists(atPath: path) else { throw Failure.legacyDependency(path) }
                }
                items[relative] = .link(link)
            default:
                throw Failure.invalidItem(path)
            }
        }
        return items
    }

    private static func contents(_ root: URL) throws -> [String: Item] {
        var items = try tree(at: root, independent: true)
        items.removeValue(forKey: "")
        let body = root.appendingPathComponent("SKILL.md")
        guard items["SKILL.md"] != nil, let text = try? String(contentsOf: body, encoding: .utf8),
              (try? SkillMarkdown(content: text, path: body)) != nil else {
            throw Failure.invalidItem(body.path)
        }
        return items
    }
}

struct MagpieExportReceipt: Equatable, Sendable {
    let export: MagpieExport
    let directory: DiskDirectoryIdentity
    var registered = false
    var registrationProblem: String?

    var identity: SkillIdentity {
        SkillIdentity(sourceKey: .localPath(export.destination.path), repositoryRelativePath: "")
    }
}
