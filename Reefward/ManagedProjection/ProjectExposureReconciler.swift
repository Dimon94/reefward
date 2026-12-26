import CryptoKit
import Foundation

struct ProjectSkillTarget: Equatable, Hashable, Sendable {
    let projectRoot: String
    let canonicalSkillPath: String
    let skillMarkdownPath: String
    let name: String
    let description: String
    let hosts: Set<AgentHost>
}

struct ProjectReconcileReport: Equatable, Sendable {
    let writeOperationsCount: Int
    let warnings: [String]
}

enum ProjectExposureReconcileError: LocalizedError, Equatable, Sendable {
    case unsupportedHostOrLevel(host: AgentHost, level: ExposureLevel, reason: String)
    case codexConfigExternallyModified
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedHostOrLevel(_, _, let reason):
            return reason
        case .codexConfigExternallyModified:
            return "Codex 配置文件（~/.codex/config.toml）在写入前发生变化，已停止写入以避免覆盖你的修改。请重试。"
        case .writeFailed(let detail):
            return detail
        }
    }
}

protocol ProjectExposureReconciling: Sendable {
    func reconcile(
        claims: [ProjectVisibilityClaim],
        projectSkills: [ProjectSkillTarget],
        homeDirectory: URL,
        supportDirectory: URL
    ) async throws -> ProjectReconcileReport
}

struct FileSystemProjectExposureReconciler: ProjectExposureReconciling {
    func reconcile(
        claims: [ProjectVisibilityClaim],
        projectSkills: [ProjectSkillTarget],
        homeDirectory: URL,
        supportDirectory: URL
    ) async throws -> ProjectReconcileReport {
        for claim in claims {
            let support = HostProfiles.profile(for: claim.host).projectExposureSupport
            if !support.supports(claim.exposureLevel) {
                throw ProjectExposureReconcileError.unsupportedHostOrLevel(
                    host: claim.host,
                    level: claim.exposureLevel,
                    reason: support.unsupportedReason(for: claim.exposureLevel)
                        ?? "\(claim.host.displayName) 不支持该项目技能档位。"
                )
            }
        }

        let skillsByPath = Dictionary(
            projectSkills.map { (Discovery.resolveCanonical($0.canonicalSkillPath), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var totalWrites = 0
        let warnings: [String] = []

        let piClaims = claims.filter { $0.host == .pi }
        if !piClaims.isEmpty {
            totalWrites += try PiProjectExtensionAdapter.reconcile(
                claims: piClaims,
                skillsByPath: skillsByPath,
                homeDirectory: homeDirectory,
                supportDirectory: supportDirectory
            )
        }

        let codexClaims = claims.filter { $0.host == .codex }
        if !codexClaims.isEmpty {
            totalWrites += try CodexProjectConfigAdapter.reconcile(
                claims: codexClaims,
                skillsByPath: skillsByPath,
                homeDirectory: homeDirectory
            )
        }

        return ProjectReconcileReport(writeOperationsCount: totalWrites, warnings: warnings)
    }
}

private enum PiProjectExtensionAdapter {
    private struct ExtensionConfig: Codable {
        struct SkillMeta: Codable {
            let name: String
            let projectRoot: String
        }
        struct ProjectIndexEntry: Codable {
            let name: String
            let description: String
            let filePath: String
            let baseDir: String
        }

        let skills: [String: String]
        let skillMeta: [String: SkillMeta]
        let projectIndexes: [String: ProjectIndexEntry]
    }

    static let extensionSource = """
// Reefward managed Pi extension for project-scoped skill exposure (schema v1).
import fs from "node:fs";
import path from "node:path";

export default function (pi: any) {
  const agentDir = process.env.PI_CODING_AGENT_DIR || path.join(process.env.HOME || "", ".pi", "agent");
  const cfgPath = path.join(agentDir, "reefward-project-skills.json");

  function loadCfg(): any {
    try {
      return JSON.parse(fs.readFileSync(cfgPath, "utf8"));
    } catch {
      return { skills: {}, skillMeta: {}, projectIndexes: {} };
    }
  }

  function real(p: string): string {
    try {
      return fs.realpathSync(p);
    } catch {
      return path.resolve(p);
    }
  }

  pi.on("before_agent_start", async (event: any, ctx: any) => {
    const cfg = loadCfg();
    const opts = event.systemPromptOptions;
    if (!opts || !Array.isArray(opts.skills)) return;
    const cwd = real(opts.cwd || ctx.cwd || process.cwd());
    const hidden = new Set<string>();
    for (const [skillPath, level] of Object.entries(cfg.skills || {})) {
      if (level === "indexed" || level === "manualOnly" || level === "disabled") {
        hidden.add(real(skillPath));
      }
    }
    opts.skills = opts.skills.filter((s: any) => !hidden.has(real(s.filePath || "")));
    for (const [projRoot, idxSkill] of Object.entries(cfg.projectIndexes || {})) {
      const rRoot = real(projRoot);
      if (cwd === rRoot || cwd.startsWith(rRoot + path.sep)) {
        opts.skills.push(idxSkill);
      }
    }
  });

  pi.on("input", async (event: any, ctx: any) => {
    const text = (event.text || "").trim();
    if (!text.startsWith("/skill:")) return { action: "continue" };
    const name = text.slice("/skill:".length).split(/\\s+/)[0];
    const cfg = loadCfg();
    const cwd = real(ctx.cwd || process.cwd());
    for (const [skillPath, level] of Object.entries(cfg.skills || {})) {
      if (level !== "disabled") continue;
      const meta = (cfg.skillMeta || {})[skillPath];
      if (!meta || meta.name !== name) continue;
      const rRoot = real(meta.projectRoot);
      if (cwd === rRoot || cwd.startsWith(rRoot + path.sep)) {
        return { action: "handled" };
      }
    }
    return { action: "continue" };
  });
}
"""

    static func reconcile(
        claims: [ProjectVisibilityClaim],
        skillsByPath: [String: ProjectSkillTarget],
        homeDirectory: URL,
        supportDirectory: URL
    ) throws -> Int {
        let nonDirect = claims.filter { $0.exposureLevel != .direct }
        let agentDir = homeDirectory.appendingPathComponent(".pi/agent", isDirectory: true)
        let extFile = agentDir
            .appendingPathComponent("extensions/reefward-project-skills/index.ts")
        let cfgFile = agentDir.appendingPathComponent("reefward-project-skills.json")
        let indexRoot = supportDirectory.appendingPathComponent("project-indexes/pi", isDirectory: true)

        var writes = 0
        if nonDirect.isEmpty {
            if FileManager.default.fileExists(atPath: cfgFile.path) {
                let empty = ExtensionConfig(skills: [:], skillMeta: [:], projectIndexes: [:])
                writes += try writeJSONIfChanged(empty, to: cfgFile)
            }
            return writes
        }

        writes += try writeStringIfChanged(extensionSource, to: extFile)

        var skillLevels: [String: String] = [:]
        var skillMeta: [String: ExtensionConfig.SkillMeta] = [:]
        var indexedByProject: [String: [ProjectSkillTarget]] = [:]

        for claim in nonDirect {
            let canonicalDir = Discovery.resolveCanonical(claim.canonicalSkillPath)
            let target = skillsByPath[canonicalDir]
            let skillMd = target?.skillMarkdownPath
                ?? URL(fileURLWithPath: canonicalDir).appendingPathComponent("SKILL.md").path
            let name = target?.name ?? URL(fileURLWithPath: canonicalDir).lastPathComponent
            let projectRoot = target?.projectRoot ?? URL(fileURLWithPath: canonicalDir).deletingLastPathComponent().path
            skillLevels[skillMd] = claim.exposureLevel.rawValue
            skillMeta[skillMd] = ExtensionConfig.SkillMeta(name: name, projectRoot: projectRoot)
            if claim.exposureLevel == .indexed, let target {
                indexedByProject[projectRoot, default: []].append(target)
            }
        }

        var projectIndexes: [String: ExtensionConfig.ProjectIndexEntry] = [:]
        for (projectRoot, targets) in indexedByProject.sorted(by: { $0.key < $1.key }) {
            let sortedTargets = targets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let hash = SHA256.hash(data: Data(projectRoot.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            let projIdxDir = indexRoot.appendingPathComponent(hash, isDirectory: true)
            let catalogURL = projIdxDir.appendingPathComponent("catalog.tsv")
            let skillMdURL = projIdxDir.appendingPathComponent("SKILL.md")

            let rows = sortedTargets.map { t -> String in
                let cleanName = sanitizeTSV(t.name)
                let cleanDesc = sanitizeTSV(t.description)
                let cleanPath = sanitizeTSV(t.skillMarkdownPath)
                return "\(cleanName)\t\(cleanDesc)\t\(cleanPath)"
            }
            let catalogContent = "name\tdescription\tskill_md_path\n" + rows.joined(separator: "\n") + "\n"
            let projectName = sanitizeTSV(URL(fileURLWithPath: projectRoot).lastPathComponent)
            let indexDesc = "On-demand index for \(projectName) project skills (\(sortedTargets.count) skills). Read catalog.tsv to find matching project skills."
            let skillMdContent = """
---
name: reefward-project-index
description: \(yamlDoubleQuoted(indexDesc))
---

# Project Skill Index (\(projectName))

Read `\(catalogURL.path)` to search project skills by name and description, then read the matched `skill_md_path` directly.
"""
            writes += try writeStringIfChanged(catalogContent, to: catalogURL)
            writes += try writeStringIfChanged(skillMdContent, to: skillMdURL)
            projectIndexes[projectRoot] = ExtensionConfig.ProjectIndexEntry(
                name: "reefward-project-index",
                description: indexDesc,
                filePath: skillMdURL.path,
                baseDir: projIdxDir.path
            )
        }

        let config = ExtensionConfig(skills: skillLevels, skillMeta: skillMeta, projectIndexes: projectIndexes)
        writes += try writeJSONIfChanged(config, to: cfgFile)
        return writes
    }

    private static func sanitizeTSV(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        var previousWasCR = false
        for scalar in value.unicodeScalars {
            if scalar.value == 0x0D {
                result.append(" ")
                previousWasCR = true
                continue
            }
            if scalar.value == 0x0A {
                if !previousWasCR {
                    result.append(" ")
                }
                previousWasCR = false
                continue
            }
            previousWasCR = false
            switch scalar.value {
            case 0x09, 0x85, 0x2028, 0x2029:
                result.append(" ")
            case 0x00...0x1F, 0x7F:
                continue
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func yamlDoubleQuoted(_ value: String) -> String {
        var result = "\""
        result.reserveCapacity(value.utf8.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22:
                result.append("\\\"")
            case 0x5C:
                result.append("\\\\")
            case 0x08:
                result.append("\\b")
            case 0x09:
                result.append("\\t")
            case 0x0A:
                result.append("\\n")
            case 0x0C:
                result.append("\\f")
            case 0x0D:
                result.append("\\r")
            case 0x00...0x1F, 0x7F:
                result.append(String(format: "\\u%04X", scalar.value))
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result.append("\"")
        return result
    }
}

enum CodexProjectConfigAdapter {
    static let ownedHeader = "[[skills.config]] # reefward-project-skills"

    static func reconcile(
        claims: [ProjectVisibilityClaim],
        skillsByPath: [String: ProjectSkillTarget],
        homeDirectory: URL
    ) throws -> Int {
        let configURL = homeDirectory.appendingPathComponent(".codex/config.toml")
        let disk = FileManager.default
        let existed = disk.fileExists(atPath: configURL.path)
        let originalData = existed ? try Data(contentsOf: configURL) : nil
        guard let originalText = String(data: originalData ?? Data(), encoding: .utf8) else {
            throw ProjectExposureReconcileError.writeFailed("Codex 配置文件（~/.codex/config.toml）不是 UTF-8 文本，已停止写入。请修复该文件后重试。")
        }

        var desiredBySkillMd: [String: ExposureLevel] = [:]
        for claim in claims {
            let canonicalDir = Discovery.resolveCanonical(claim.canonicalSkillPath)
            let skillMd = skillsByPath[canonicalDir]?.skillMarkdownPath
                ?? URL(fileURLWithPath: canonicalDir).appendingPathComponent("SKILL.md").path
            desiredBySkillMd[skillMd] = claim.exposureLevel
        }

        let updatedText = mergeSkillsConfig(originalText, desiredBySkillMd: desiredBySkillMd)
        guard updatedText != originalText else { return 0 }
        guard existed || desiredBySkillMd.values.contains(.disabled) else { return 0 }

        let currentData = disk.fileExists(atPath: configURL.path) ? (try? Data(contentsOf: configURL)) : nil
        guard currentData == originalData else {
            throw ProjectExposureReconcileError.codexConfigExternallyModified
        }

        try disk.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let backupURL = configURL.appendingPathExtension("reefward-project-backup")
        let missingMarkerURL = configURL.appendingPathExtension("reefward-project-backup-missing")
        if !disk.fileExists(atPath: backupURL.path) && !disk.fileExists(atPath: missingMarkerURL.path) {
            if let originalData {
                try originalData.write(to: backupURL, options: .atomic)
            } else {
                try Data().write(to: missingMarkerURL, options: .atomic)
            }
        }

        guard let newData = updatedText.data(using: .utf8) else {
            throw ProjectExposureReconcileError.writeFailed("无法编码 Codex 配置文件。")
        }
        try newData.write(to: configURL, options: .atomic)
        return 1
    }

    static func mergeSkillsConfig(_ original: String, desiredBySkillMd: [String: ExposureLevel]) -> String {
        let lines = original.isEmpty ? [] : original.components(separatedBy: "\n")
        var output: [String] = []
        var handledPaths = Set<String>()
        var i = 0

        while i < lines.count {
            let header = lines[i].prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if header == "[[skills.config]]" {
                var blockEnd = i + 1
                while blockEnd < lines.count {
                    let nextTrimmed = lines[blockEnd].trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.hasPrefix("[") {
                        break
                    }
                    blockEnd += 1
                }
                let blockLines = Array(lines[i..<blockEnd])
                if let matchedPath = extractPath(from: blockLines),
                   let desired = desiredBySkillMd[matchedPath] {
                    handledPaths.insert(matchedPath)
                    if desired == .disabled {
                        output.append(contentsOf: updateEnabled(in: blockLines, enabled: false))
                    } else if Array(blockLines.prefix(3)) == ownedEntry(for: matchedPath),
                              !blockLines.dropFirst(3).contains(where: isTomlKeyLine) {
                        if output.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                            output.removeLast()
                        }
                        output.append(contentsOf: blockLines.dropFirst(3))
                    } else {
                        output.append(contentsOf: updateEnabled(in: blockLines, enabled: true))
                    }
                } else {
                    output.append(contentsOf: blockLines)
                }
                i = blockEnd
            } else {
                output.append(lines[i])
                i += 1
            }
        }

        let toAppend = desiredBySkillMd
            .filter { $0.value == .disabled && !handledPaths.contains($0.key) }
            .keys
            .sorted()

        if !toAppend.isEmpty {
            while let last = output.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                output.removeLast()
            }
            for skillMd in toAppend {
                if !output.isEmpty {
                    output.append("")
                }
                output.append(contentsOf: ownedEntry(for: skillMd))
            }
        }

        let joined = output.joined(separator: "\n")
        if joined.isEmpty { return "" }
        return joined.hasSuffix("\n") ? joined : joined + "\n"
    }

    private static func ownedEntry(for skillMd: String) -> [String] {
        [ownedHeader, "path = \"\(escapeTomlString(skillMd))\"", "enabled = false"]
    }

    private static func isTomlKeyLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && !trimmed.hasPrefix("#")
    }

    private static func extractPath(from blockLines: [String]) -> String? {
        for line in blockLines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("path") else { continue }
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let lhs = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            guard lhs == "path" else { continue }
            let rhs = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if rhs.hasPrefix("\""), let body = extractBasicStringBody(from: rhs) {
                return unescapeTomlString(body)
            }
            if rhs.hasPrefix("'"), let end = rhs.dropFirst().firstIndex(of: "'") {
                return String(rhs[rhs.index(after: rhs.startIndex)..<end])
            }
        }
        return nil
    }

    private static func updateEnabled(in blockLines: [String], enabled: Bool) -> [String] {
        var result: [String] = []
        var replaced = false
        for line in blockLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !replaced, trimmed.hasPrefix("enabled"),
               let eq = trimmed.firstIndex(of: "="),
               trimmed[..<eq].trimmingCharacters(in: .whitespaces) == "enabled" {
                let comment = trimmed[eq...].firstIndex(of: "#").map { " " + trimmed[$0...] } ?? ""
                result.append("enabled = \(enabled)" + comment)
                replaced = true
            } else {
                result.append(line)
            }
        }
        if !replaced, !enabled {
            result.insert("enabled = false", at: 1)
        }
        return result
    }

    private static func extractBasicStringBody(from rhs: String) -> String? {
        let scalars = rhs.unicodeScalars
        guard scalars.first == "\"" else { return nil }
        var index = scalars.index(after: scalars.startIndex)
        let contentStart = index
        var escaped = false
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if escaped {
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else if scalar == "\"" {
                let remainder = String(rhs[scalars.index(after: index)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard remainder.isEmpty || remainder.hasPrefix("#") else { return nil }
                return String(rhs[contentStart..<index])
            }
            index = scalars.index(after: index)
        }
        return nil
    }

    private static func escapeTomlString(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x08:
                result.append("\\b")
            case 0x09:
                result.append("\\t")
            case 0x0A:
                result.append("\\n")
            case 0x0C:
                result.append("\\f")
            case 0x0D:
                result.append("\\r")
            case 0x22:
                result.append("\\\"")
            case 0x5C:
                result.append("\\\\")
            case 0x00...0x1F, 0x7F:
                result.append(String(format: "\\u%04X", scalar.value))
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func unescapeTomlString(_ value: String) -> String? {
        let scalars = value.unicodeScalars
        var result = ""
        result.reserveCapacity(value.utf8.count)
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar != "\\" {
                result.unicodeScalars.append(scalar)
                index = scalars.index(after: index)
                continue
            }
            let nextIndex = scalars.index(after: index)
            guard nextIndex < scalars.endIndex else { return nil }
            let esc = scalars[nextIndex]
            switch esc {
            case "\\":
                result.append("\\")
                index = scalars.index(after: nextIndex)
            case "\"":
                result.append("\"")
                index = scalars.index(after: nextIndex)
            case "b":
                result.append("\u{08}")
                index = scalars.index(after: nextIndex)
            case "t":
                result.append("\t")
                index = scalars.index(after: nextIndex)
            case "n":
                result.append("\n")
                index = scalars.index(after: nextIndex)
            case "f":
                result.append("\u{0C}")
                index = scalars.index(after: nextIndex)
            case "r":
                result.append("\r")
                index = scalars.index(after: nextIndex)
            case "u", "U":
                let hexLength = (esc == "u") ? 4 : 8
                let hexStart = scalars.index(after: nextIndex)
                guard let hexEnd = scalars.index(hexStart, offsetBy: hexLength, limitedBy: scalars.endIndex) else {
                    return nil
                }
                let hexSlice = String(value[hexStart..<hexEnd])
                guard hexSlice.unicodeScalars.allSatisfy(isAsciiHexDigit),
                      let codePoint = UInt32(hexSlice, radix: 16),
                      let decoded = Unicode.Scalar(codePoint) else {
                    return nil
                }
                result.unicodeScalars.append(decoded)
                index = hexEnd
            default:
                return nil
            }
        }
        return result
    }

    private static func isAsciiHexDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x30...0x39, 0x41...0x46, 0x61...0x66:
            return true
        default:
            return false
        }
    }
}

private func writeStringIfChanged(_ text: String, to url: URL) throws -> Int {
    guard let data = text.data(using: .utf8) else {
        throw ProjectExposureReconcileError.writeFailed("无法编码文件 \(url.lastPathComponent)。")
    }
    return try writeDataIfChanged(data, to: url)
}

private func writeJSONIfChanged<T: Encodable>(_ value: T, to url: URL) throws -> Int {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    return try writeDataIfChanged(data, to: url)
}

private func writeDataIfChanged(_ data: Data, to url: URL) throws -> Int {
    let disk = FileManager.default
    if let existing = try? Data(contentsOf: url), existing == data {
        return 0
    }
    try disk.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
    return 1
}
