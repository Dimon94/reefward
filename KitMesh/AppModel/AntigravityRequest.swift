import Darwin
import Foundation
import SQLite3

enum AntigravityRequestFailure: LocalizedError, Equatable, Sendable {
    case unreadable, activeDatabase, unsupportedDatabase, missingSkillSection, changedDuringRead

    var errorDescription: String? {
        switch self {
        case .unreadable: "无法读取所选记录。请核对文件和读取权限。"
        case .activeDatabase: "所选记录仍有数据库伴随文件。请关闭对应会话后重查。"
        case .unsupportedDatabase: "无法解析所选记录。请选择 Antigravity 原生会话数据库。"
        case .missingSkillSection: "所选记录没有完整技能段。请核对记录或选择包含完整请求的文件。"
        case .changedDuringRead: "记录在读取期间发生变化。请等文件稳定后重查。"
        }
    }
}

struct AntigravityRequestObservation: Equatable, Sendable {
    enum IndexStatus: Equatable, Sendable {
        case included, trimmed, notListed
    }

    let source: URL
    let requestIndex: Int
    let requestedAt: Date?
    let rulePresent: Bool
    let indexStatus: IndexStatus

    static func read(from source: URL, rule: String) -> Result<Self, AntigravityRequestFailure> {
        let file = source.resolvingSymlinksInPath()
        let initial: stat
        switch closedDatabase(at: file.path) {
        case .success(let value): initial = value
        case .failure(let error): return .failure(error)
        }
        let uri = file.absoluteString + "?mode=ro&immutable=1"
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(uri, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer { sqlite3_close(connection) }
        guard opened == SQLITE_OK else { return .failure(.unreadable) }
        var statement: OpaquePointer?
        let query = """
        SELECT request.idx, request.data, step.metadata
        FROM gen_metadata AS request
        LEFT JOIN steps AS step USING (idx)
        ORDER BY request.idx DESC
        """
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else {
            return .failure(.unsupportedDatabase)
        }
        defer { sqlite3_finalize(statement) }

        while true {
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW else {
                return .failure(step == SQLITE_DONE ? .missingSkillSection : .unsupportedDatabase)
            }
            guard let record = blob(statement, column: 1),
                  let request = Wire(record).bytes(1),
                  let promptBytes = Wire(request).bytes(1),
                  let prompt = String(bytes: promptBytes, encoding: .utf8),
                  let skills = section("skills", in: prompt[...]) else { continue }

            let name = ManagedOwnershipMarker.skillIndexDirectoryName
            let prefix = "The following items were excluded due to context budget limits: "
            let lines = skills.split(separator: "\n")
            let trimmed = lines.contains { line in
                line.hasPrefix(prefix) && line.dropFirst(prefix.count).split(separator: ",").contains {
                    $0.trimmingCharacters(in: .whitespaces) == name
                }
            }
            let included = lines.contains {
                $0.hasPrefix("- \(name) (") && $0.contains("/config/skills/\(name)/SKILL.md)")
            }
            let personalRules = section("user_rules", in: prompt[...])
                .flatMap { section("RULE[user_global]", in: $0) }
            let requestedAt = blob(statement, column: 2)
                .flatMap { Wire($0).bytes(1) }.flatMap { Wire($0).integer(1) }
                .map { Date(timeIntervalSince1970: TimeInterval($0)) }
            guard case .success(let current) = closedDatabase(at: file.path), initial.st_ino == current.st_ino,
                  initial.st_dev == current.st_dev, initial.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
                  initial.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else { return .failure(.changedDuringRead) }
            return .success(Self(source: source, requestIndex: Int(sqlite3_column_int64(statement, 0)),
                                 requestedAt: requestedAt, rulePresent: personalRules?.contains(rule) == true,
                                 indexStatus: trimmed ? .trimmed : included ? .included : .notListed))
        }
    }

    private static func closedDatabase(at path: String) -> Result<stat, AntigravityRequestFailure> {
        var file = stat()
        guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return .failure(.unreadable) }
        var sidecar = stat()
        for suffix in ["-wal", "-shm"] {
            if lstat(path + suffix, &sidecar) == 0 { return .failure(.activeDatabase) }
            if errno != ENOENT { return .failure(.unreadable) }
        }
        return .success(file)
    }

    private static func section(_ name: String, in text: Substring) -> Substring? {
        guard let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else { return nil }
        return text[start.upperBound..<end.lowerBound]
    }

    private static func blob(_ statement: OpaquePointer?, column: Int32) -> Data? {
        guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
    }
}

private struct Wire {
    private enum Field {
        case bytes(Data.SubSequence), integer(UInt64), skipped
    }

    private let data: Data

    init(_ data: Data) { self.data = data }

    func bytes(_ number: UInt64) -> Data? {
        guard case .bytes(let bytes) = field(number) else { return nil }
        return bytes
    }

    func integer(_ number: UInt64) -> UInt64? {
        guard case .integer(let value) = field(number) else { return nil }
        return value
    }

    private func field(_ number: UInt64) -> Field? {
        var index = data.startIndex
        while index < data.endIndex {
            guard let key = varint(at: &index), key >> 3 > 0 else { return nil }
            let field: Field
            switch key & 7 {
            case 0:
                guard let value = varint(at: &index) else { return nil }
                field = .integer(value)
            case 2:
                guard let size = varint(at: &index), size <= data.endIndex - index else { return nil }
                let end = index + Int(size)
                field = .bytes(data[index..<end])
                index = end
            case 1, 5:
                let size = key & 7 == 1 ? 8 : 4
                guard size <= data.endIndex - index else { return nil }
                index += size
                field = .skipped
            default: return nil
            }
            if key >> 3 == number { return field }
        }
        return nil
    }

    private func varint(at index: inout Int) -> UInt64? {
        var result: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard index < data.endIndex else { return nil }
            let byte = data[index]
            guard shift < 63 || byte <= 1 else { return nil }
            index += 1
            result |= UInt64(byte & 127) << shift
            if byte < 128 { return result }
        }
        return nil
    }
}
