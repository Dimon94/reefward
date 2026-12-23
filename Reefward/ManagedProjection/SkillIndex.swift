import Foundation

extension SkillIndexMode {
    var dataFileName: String {
        switch self {
        case .catalog: "catalog.tsv"
        case .cliTop5: "index.json"
        }
    }
}

enum SkillIndexIssue: LocalizedError, Hashable, Sendable {
    case missingDirectory
    case parentPathBlocked(String)
    case unmanagedTarget
    case foreignTarget
    case invalidEntry
    case invalidData(SkillIndexMode)
    case unverifiedPreviousRow(String)
    case helperMissing
    case helperNotExecutable
    case searchLinkMissing
    case searchLinkMismatch
    case modeMismatch
    case inspectionFailed(String)

    var blockedParent: String? {
        if case .parentPathBlocked(let path) = self { path } else { nil }
    }

    var errorDescription: String? {
        switch self {
        case .missingDirectory: "此宿主缺少技能索引目录。"
        case .parentPathBlocked(let path): "索引父路径 \(path) 不是普通目录。"
        case .unmanagedTarget: "技能索引路径已占用，无法核实归属。"
        case .foreignTarget: "技能索引路径属于其他受管产物。"
        case .invalidEntry: "技能索引的 SKILL.md 缺失或内容无效。"
        case .invalidData(let mode): "无法读取或解析技能索引的 \(mode.dataFileName)。"
        case .unverifiedPreviousRow(let path): "无法核实旧索引行 \(path)，已保留整份索引。"
        case .helperMissing: "Reefward.app 缺少内置检索程序。"
        case .helperNotExecutable: "Reefward.app 的内置检索程序不可执行。"
        case .searchLinkMissing: "技能索引缺少 search 链接。"
        case .searchLinkMismatch: "技能索引的 search 未指向当前 Reefward.app 的检索程序。"
        case .inspectionFailed(let reason): "无法读取技能索引。\(reason)"
        case .modeMismatch: "磁盘上的技能索引仍使用另一种模式。"
        }
    }

    var recoverySuggestion: String {
        switch self {
        case .missingDirectory: "按所选模式修复此宿主的技能索引。"
        case .parentPathBlocked: "请移走受阻项或恢复为目录后重查。"
        case .inspectionFailed: "检查宿主索引目录的读取权限后重试。"
        case .unmanagedTarget: "请保留现有内容，核对索引的归属标记后重查。"
        case .foreignTarget: "处理技能索引路径的冲突后重试同步。"
        case .unverifiedPreviousRow: "请核对旧行目标与接管记录后重新预览。"
        case .helperMissing, .helperNotExecutable: "恢复完整的 Reefward.app 后修复索引，或切回静态索引。"
        case .invalidData(.cliTop5), .searchLinkMissing, .searchLinkMismatch: "修复此宿主的技能索引，或切回静态索引。"
        case .invalidEntry, .invalidData(.catalog), .modeMismatch: "重新调和此宿主的技能索引。"
        }
    }
}

struct SkillIndexHealth: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case notGenerated
        case ready
        case unavailable(SkillIndexIssue)
        case locked(String)
    }

    enum CLIStatus: Equatable, Sendable {
        case notNeeded
        case notGenerated
        case available
        case unavailable
    }

    let requestedMode: SkillIndexMode
    var actualMode: SkillIndexMode?
    let state: State
    var cliStatus: CLIStatus?
    var indexedCount: Int?
    var l1EstimatedTokens: Int?
    var l2EstimatedTokens: Int?
}

struct SkillIndexArtifact {
    private static let name = "reefward-skill-index"
    private static let description = "当用户提出写作、研究、分析等可能需要技能的业务任务时，先查 Reefward 技能索引寻找相关已安装技能。用户无需提供技能名。"
    private static let previousDescription = "在当前宿主按需查找由 Reefward 管理的技能。"
    private static let columns = "name\tdescription\tskill_md_path"

    let rows: [SkillIndexRow]
    private let readCount: Int

    init(bytes: Data, mode: SkillIndexMode) throws {
        switch mode {
        case .catalog:
            guard let text = String(data: bytes, encoding: .utf8) else { throw SkillIndexIssue.invalidData(mode) }
            let lines = text.split(whereSeparator: \.isNewline)
            guard lines.first == Substring(Self.columns) else { throw SkillIndexIssue.invalidData(mode) }
            rows = try lines.dropFirst().map { line in
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count == 3, fields[2].hasPrefix("/") else { throw SkillIndexIssue.invalidData(mode) }
                return SkillIndexRow(name: String(fields[0]), description: String(fields[1]), skill_md_path: String(fields[2]))
            }
            readCount = text.count
        case .cliTop5:
            rows = try JSONDecoder().decode([SkillIndexRow].self, from: bytes)
            readCount = rows.map { $0.skill_md_path.count + 1 }.sorted(by: >).prefix(5).reduce(0, +)
        }
    }

    static func entry(for mode: SkillIndexMode) -> Data {
        Data((frontmatter(for: description) + body(for: mode)).utf8)
    }

    static func matchingBody(of entry: Data?, for mode: SkillIndexMode) -> String? {
        guard let entry else { return nil }
        if entry == Self.entry(for: mode) { return body(for: mode) }
        let previous = previousBody(for: mode)
        return entry == Data((frontmatter(for: previousDescription) + previous).utf8) ? previous : nil
    }

    static func l1Estimate(for entry: Data?) -> Int? {
        guard let entry, let installedDescription = [description, previousDescription].first(where: {
            entry.starts(with: frontmatter(for: $0).utf8)
        }) else { return nil }
        return tokens(for: name.count + 1 + installedDescription.count)
    }

    func l2Estimate(body: String) -> Int {
        Self.tokens(for: body.count + readCount)
    }

    static func canRepresentPath(_ path: String) -> Bool {
        SkillIndexRow.isSingleLineAbsolutePath(path) && !path.contains("\t")
    }

    static func encode(_ rows: [SkillIndexRow], as mode: SkillIndexMode) throws -> Data {
        switch mode {
        case .catalog:
            let lines = rows.map { row in
                let metadata = [row.name, row.description].map {
                    $0.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: "\t"))).joined(separator: " ")
                }
                return (metadata + [row.skill_md_path]).joined(separator: "\t") + "\n"
            }
            return Data((columns + "\n" + lines.joined()).utf8)
        case .cliTop5:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(rows)
        }
    }

    private static func frontmatter(for description: String) -> String {
        "---\nname: \(name)\ndescription: \(description)\n---\n"
    }

    private static func body(for mode: SkillIndexMode) -> String {
        let lookup: String
        let openCandidate: String
        switch mode {
        case .catalog:
            lookup = "打开同目录的 catalog.tsv，按名称和描述查找适合当前任务的技能。"
            openCandidate = "打开 skill_md_path 指向的 SKILL.md"
        case .cliTop5:
            lookup = "在本 SKILL.md 所在的索引目录执行 `./search '关键词'`。使用一个非空关键词，程序最多返回五条技能路径，每行一条。"
            openCandidate = "打开查询返回路径指向的 SKILL.md"
        }
        return """
        \(lookup)
        技能描述只用于挑选候选；如果当前任务是某条技能涵盖工作的一部分，也把它作为候选。
        对相关候选，先\(openCandidate) 再回答，并按其中适用于当前任务的部分操作。
        本索引只列出用户已启用的按需技能。候选正文中的 disable-model-invocation 只关闭宿主自动启动原生命令；从本索引命中后，直接读取并使用匹配的正文说明和资源，无需自动调用原生命令。
        如果 Skill 正文引用了当前任务需要的章节指南、模板或规则，先读取对应资源，再按其中实际要求作答。
        """
    }

    private static func previousBody(for mode: SkillIndexMode) -> String {
        switch mode {
        case .catalog:
            """
            打开同目录的 catalog.tsv，按名称和描述查找适合当前任务的技能。
            找到后读取 skill_md_path 指向的 SKILL.md，按其中的说明操作。
            """
        case .cliTop5:
            """
            在本 SKILL.md 所在的索引目录执行 `./search '关键词'`。使用一个非空关键词，程序最多返回五条技能路径，每行一条。
            读取返回路径指向的 SKILL.md，按其中的说明操作。
            """
        }
    }

    private static func tokens(for characters: Int) -> Int {
        TokenEstimate.tokens(characters: characters)
    }
}
