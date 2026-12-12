import Darwin
import Foundation

struct DiscoveryRuleImpact: Equatable, Sendable {
    let file: URL
    let indexEntry: URL
    let instruction: String

    init?(profile: HostProfile, home: URL) {
        guard let rule = profile.discoveryRuleRelativePath,
              let root = profile.verificationStatus.managedTargetRootRelativePath else { return nil }
        file = home.appendingPathComponent(rule)
        indexEntry = home.appendingPathComponent(root)
            .appendingPathComponent(ManagedOwnershipMarker.skillIndexDirectoryName).appendingPathComponent("SKILL.md")
        instruction = "需要为当前任务查找已有技能时，先读取\(indexEntry.path)，再按索引查找。"
    }
}

enum DiscoveryRule {
    struct Conflict: Error {}

    private enum Origin {
        case created
        case appended(userLineFeeds: Int?)

        var opening: String {
            let name = switch self {
            case .created: "created"
            case .appended(nil): "appended"
            case .appended(let count?): "appended:\(count)"
            }
            return "\(DiscoveryRule.openingPrefix)\(name) -->"
        }

        init?(opening: String) {
            guard opening.hasPrefix(DiscoveryRule.openingPrefix), opening.hasSuffix(" -->") else { return nil }
            let name = opening.dropFirst(DiscoveryRule.openingPrefix.count).dropLast(4)
            switch name {
            case "created": self = .created
            case "appended": self = .appended(userLineFeeds: nil)
            default:
                let prefix = "appended:"
                guard name.hasPrefix(prefix), let count = Int(name.dropFirst(prefix.count)), count >= 0 else { return nil }
                self = .appended(userLineFeeds: count)
            }
        }

        func managedSeparatorLength(in prefix: Data) -> Int {
            guard case .appended(let userLineFeeds?) = self else { return 0 }
            let present = prefix.reversed().prefix { $0 == 10 }.count
            return min(2, max(0, present - userLineFeeds))
        }
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let owner: uid_t
        let group: gid_t
        let flags: UInt32
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ value: stat) throws {
            guard value.st_mode & S_IFMT == S_IFREG else { throw Conflict() }
            device = value.st_dev
            inode = value.st_ino
            mode = value.st_mode & 0o7777
            owner = value.st_uid
            group = value.st_gid
            flags = value.st_flags
            changedSeconds = value.st_ctimespec.tv_sec
            changedNanoseconds = value.st_ctimespec.tv_nsec
        }

        static func at(_ file: URL) throws -> Self? {
            var value = stat()
            guard lstat(file.path, &value) == 0 else {
                if errno == ENOENT { return nil }
                throw posixError()
            }
            return try Self(value)
        }
    }

    private static let marker = Data("<!-- reefward:skill-discovery".utf8)
    private static let openingPrefix = "<!-- reefward:skill-discovery:"
    private static let closing = "<!-- reefward:skill-discovery:end -->"

    private enum Segment {
        case absent
        case unmarked(line: Int)
        case modified(line: Int)
        case managed(Origin, Range<Data.Index>)
    }

    static func inspect(_ impact: DiscoveryRuleImpact) throws -> (authority: Authority, line: Int?)? {
        guard let stamp = try Stamp.at(impact.file) else { return nil }
        let input = try openRule(impact.file, matching: stamp)
        defer { try? input.close() }
        let bytes = try input.readToEnd() ?? Data()
        switch segment(in: bytes, impact: impact) {
        case .absent:
            return nil
        case .unmarked(let line):
            return (.unknown("相同指引缺少 Reefward 段标记。"), line)
        case .modified(let line):
            return (.conflict("规则段与 Reefward 的固定指引或成对标记不一致。"), line)
        case .managed(_, let range):
            return (.verified(.reefward), lineNumber(in: bytes, at: range.lowerBound))
        }
    }

    static func withdrawnContents(_ impact: DiscoveryRuleImpact) throws -> Data? {
        guard let stamp = try Stamp.at(impact.file) else { throw Conflict() }
        let input = try openRule(impact.file, matching: stamp)
        defer { try? input.close() }
        let bytes = try input.readToEnd() ?? Data()
        guard case .managed(let origin, let range) = segment(in: bytes, impact: impact) else { throw Conflict() }
        return removingSegment(from: bytes, origin: origin, range: range)
    }

    private static func removingSegment(from bytes: Data, origin: Origin, range: Range<Data.Index>) -> Data? {
        var body = bytes
        let start = range.lowerBound - origin.managedSeparatorLength(in: bytes[..<range.lowerBound])
        body.removeSubrange(start..<range.upperBound)
        if case .created = origin, body.isEmpty { return nil }
        return body
    }

    static func reconcile(_ impact: DiscoveryRuleImpact, wantsRule: Bool) throws -> Bool {
        let file = impact.file
        let stamp = try Stamp.at(file)
        let input = try stamp.map { try openRule(file, matching: $0) }
        defer { try? input?.close() }
        let original = try input?.readToEnd() ?? Data()
        let replacement: Data?
        switch segment(in: original, impact: impact) {
        case .managed(let origin, let range):
            if wantsRule {
                guard try Stamp.at(file) == stamp else { throw Conflict() }
                return false
            }
            replacement = removingSegment(from: original, origin: origin, range: range)
        case .modified, .unmarked:
            throw Conflict()
        case .absent:
            guard wantsRule else { return false }
            if stamp == nil {
                replacement = block(impact, origin: .created)
            } else {
                let userLineFeeds = original.reversed().prefix { $0 == 10 }.count
                replacement = original + Data("\n\n".utf8) + block(impact, origin: .appended(userLineFeeds: userLineFeeds))
            }
        }

        if let replacement {
            let staging = file.deletingLastPathComponent().appendingPathComponent(".reefward-\(UUID().uuidString)")
            let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw posixError() }
            defer { try? FileManager.default.removeItem(at: staging) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: replacement)
            if let input, let stamp {
                guard fcopyfile(input.fileDescriptor, fd, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw posixError() }
                var metadata = stat()
                guard fstat(fd, &metadata) == 0 else { throw posixError() }
                guard metadata.st_uid == stamp.owner, metadata.st_gid == stamp.group,
                      metadata.st_mode & 0o7777 == stamp.mode, metadata.st_flags == stamp.flags
                else { throw CocoaError(.fileWriteNoPermission) }
            }
            guard try Stamp.at(file) == stamp else { throw Conflict() }
            let flags = stamp == nil ? UInt32(RENAME_EXCL) : 0
            guard renamex_np(staging.path, file.path, flags) == 0 else {
                if errno == EEXIST { throw Conflict() }
                throw posixError()
            }
        } else {
            guard try Stamp.at(file) == stamp else { throw Conflict() }
            guard unlink(file.path) == 0 else { throw posixError() }
        }
        return true
    }

    private static func segment(in original: Data, impact: DiscoveryRuleImpact) -> Segment {
        guard let first = original.range(of: marker) else {
            guard let instruction = original.range(of: Data(impact.instruction.utf8)) else { return .absent }
            return .unmarked(line: lineNumber(in: original, at: instruction.lowerBound))
        }
        let start = first.lowerBound
        let opening = String(decoding: original[start...].prefix { $0 != 10 }, as: UTF8.self)
        if let origin = Origin(opening: opening) {
            let managed = block(impact, origin: origin)
            let end = start + managed.count
            if original[start...].starts(with: managed), original[end...].range(of: marker) == nil {
                return .managed(origin, start..<end)
            }
        }
        return .modified(line: lineNumber(in: original, at: start))
    }

    private static func lineNumber(in bytes: Data, at index: Data.Index) -> Int {
        bytes[..<index].count(where: { $0 == 10 }) + 1
    }

    private static func block(_ impact: DiscoveryRuleImpact, origin: Origin) -> Data {
        Data("\(origin.opening)\n\(impact.instruction)\n\(closing)\n".utf8)
    }

    private static func openRule(_ file: URL, matching expected: Stamp) throws -> FileHandle {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT || errno == ELOOP { throw Conflict() }
            throw posixError()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw posixError() }
        guard try Stamp(value) == expected else { throw Conflict() }
        return handle
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
