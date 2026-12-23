import Darwin
import Foundation

struct LegacyResidueReport: Equatable, Sendable {
    struct VerifiedPiArtifact: Equatable, Sendable {
        enum Owner: String, Sendable { case reefward, pagugu }

        let path: String
        let owner: Owner
        let markerPath: String
    }
    struct SharedConfigHint: Equatable, Sendable, Identifiable {
        let id: String
        let host: AgentHost
        let path: String
        let manualCleanupSteps: String
    }
    struct SharedConfigIssue: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case readFailed, permissionDenied, invalidJSON, invalidEncoding

            var message: String {
                switch self {
                case .readFailed: "文件读取失败。"
                case .permissionDenied: "缺少文件读取权限。"
                case .invalidJSON: "JSON 格式不符合预期。"
                case .invalidEncoding: "文件无法按 UTF-8 读取。"
                }
            }

            var recovery: String {
                switch self {
                case .readFailed: "请核对路径、文件类型和读取权限，再返回重查。"
                case .permissionDenied: "请恢复该文件的读取权限，再返回重查。"
                case .invalidJSON: "请修正为有效的 JSON 对象，再返回重查。"
                case .invalidEncoding: "请核对文件编码，保存为 UTF-8 后返回重查。"
                }
            }
        }

        let host: AgentHost
        let path: String
        let reason: Reason
    }

    let verifiedPiArtifacts: [VerifiedPiArtifact]
    let unrecognizedPiExtensionPath: String?
    let sharedConfigHints: [SharedConfigHint]
    let sharedConfigIssues: [SharedConfigIssue]

    var hasRemovablePiArtifacts: Bool { !verifiedPiArtifacts.isEmpty }
    var removablePiPaths: [String] { verifiedPiArtifacts.map(\.path) }

    var hasResidue: Bool {
        hasRemovablePiArtifacts || unrecognizedPiExtensionPath != nil || !sharedConfigHints.isEmpty
    }
    var isEmpty: Bool { !hasResidue && sharedConfigIssues.isEmpty }
}

protocol LegacyResidueHandling: Sendable {
    func inspect(homeDirectory: URL) -> LegacyResidueReport
    func uninstallLegacyPiArtifacts(homeDirectory: URL) throws -> LegacyResidueReport
}

struct FileSystemLegacyResidueHandler: LegacyResidueHandling {
    func inspect(homeDirectory: URL) -> LegacyResidueReport {
        let home = homeDirectory.standardizedFileURL.resolvingSymlinksInPath()
        var artifacts: [LegacyResidueReport.VerifiedPiArtifact] = []
        var unrecognizedPiExtensionPath: String?
        let (configHints, issues) = inspectSharedConfiguration(home: home)
        var hints = configHints

        for (name, marker) in [
            ("reefward", "REEFWARD_PI_EXTENSION_VERSION"),
            ("pagugu", "PAGUGU_PI_EXTENSION_VERSION"),
        ] {
            let script = home.appendingPathComponent(".pi/agent/extensions/\(name)-visibility/index.ts")
            let visibility = home.appendingPathComponent(".pi/agent/\(name)/visibility.json")
            let verified = isRegularFileInPlace(script) && hasVersionMarker(marker, in: script)
            let owner: LegacyResidueReport.VerifiedPiArtifact.Owner = name == "reefward" ? .reefward : .pagugu
            if !verified, exists(script) {
                if unrecognizedPiExtensionPath == nil {
                    unrecognizedPiExtensionPath = script.path
                } else {
                    hints.append(hint(.pi, script, "无法核实扩展归属。请核对扩展来源，再手动处理。"))
                }
            }
            let visibilityFiles = [visibility].filter(exists) + backups(for: visibility).filter {
                $0.lastPathComponent == "visibility.json.reefward-backup" ||
                    $0.lastPathComponent == "visibility.json.reefward-backup-missing"
            }
            for file in visibilityFiles {
                if verified && isRegularFileInPlace(file) {
                    artifacts.append(.init(path: file.path, owner: owner, markerPath: script.path))
                } else {
                    hints.append(hint(.pi, file, "无法核实旧版 Pi 配置归属。请核对文件来源，再手动处理。"))
                }
            }
            if verified { artifacts.append(.init(path: script.path, owner: owner, markerPath: script.path)) }
        }

        return LegacyResidueReport(
            verifiedPiArtifacts: artifacts,
            unrecognizedPiExtensionPath: unrecognizedPiExtensionPath,
            sharedConfigHints: hints,
            sharedConfigIssues: issues
        )
    }

    func uninstallLegacyPiArtifacts(homeDirectory: URL) throws -> LegacyResidueReport {
        let report = inspect(homeDirectory: homeDirectory)
        for path in report.removablePiPaths {
            guard unlink(path) == 0 else { throw UninstallFailure(path: path, code: errno) }
        }
        let directories = Set(report.removablePiPaths.map { ($0 as NSString).deletingLastPathComponent })
        for path in directories.sorted() {
            if rmdir(path) != 0 && errno != ENOTEMPTY {
                throw UninstallFailure(path: path, code: errno)
            }
        }
        return inspect(homeDirectory: homeDirectory)
    }

    private func inspectSharedConfiguration(home: URL) -> (
        [LegacyResidueReport.SharedConfigHint], [LegacyResidueReport.SharedConfigIssue]
    ) {
        let settings = home.appendingPathComponent(".claude/settings.json")
        let codexConfig = home.appendingPathComponent(".codex/config.toml")
        let codexPolicy = home.appendingPathComponent(".codex/agents/openai.yaml")
        var hints: [LegacyResidueReport.SharedConfigHint] = []
        var issues: [LegacyResidueReport.SharedConfigIssue] = []
        func check(_ host: AgentHost, _ file: URL, _ steps: String, containsLegacySetting: () throws -> Bool) {
            do {
                if try containsLegacySetting() { hints.append(hint(host, file, steps)) }
            } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                if exists(file) { issues.append(.init(host: host, path: file.path, reason: .readFailed)) }
            } catch {
                let reason: LegacyResidueReport.SharedConfigIssue.Reason = switch error {
                case is DecodingError: .invalidJSON
                case CocoaError.fileReadCorruptFile where host == .codex: .invalidEncoding
                case CocoaError.fileReadInapplicableStringEncoding: .invalidEncoding
                case CocoaError.fileReadNoPermission: .permissionDenied
                default: .readFailed
                }
                issues.append(.init(host: host, path: file.path, reason: reason))
            }
        }

        check(.claude, settings, "打开 settings.json。检查 skillOverrides，只移除由旧版 Reefward 添加的条目。") {
            try JSONDecoder().decode(ClaudeSettings.self, from: Data(contentsOf: settings)).hasSkillOverrides
        }
        check(.codex, codexConfig, "打开 config.toml。检查 [[skills.config]]，只移除由旧版 Reefward 添加的条目。") {
            let contents = try String(contentsOf: codexConfig, encoding: .utf8)
            return contents.replacingOccurrences(of: CodexProjectConfigAdapter.ownedHeader, with: "")
                .range(of: #"(?m)^[ \t]*\[\[skills\.config\]\][ \t]*(?:#.*)?\r?$"#, options: .regularExpression) != nil
        }
        if exists(codexPolicy) {
            hints.append(hint(.codex, codexPolicy, "打开全局 openai.yaml。检查 policy.allow_implicit_invocation，只移除由旧版 Reefward 添加的设置。"))
        }
        let configFiles: [(AgentHost, URL)] = [(.claude, settings), (.codex, codexConfig), (.codex, codexPolicy)]
        for (host, file) in configFiles {
            hints += backups(for: file).map {
                hint(host, $0, "核对备份和当前配置。确认无需恢复后，可手动移除此备份。")
            }
        }
        return (hints, issues)
    }

    private func hint(_ host: AgentHost, _ file: URL, _ steps: String) -> LegacyResidueReport.SharedConfigHint {
        LegacyResidueReport.SharedConfigHint(id: file.path, host: host, path: file.path, manualCleanupSteps: steps)
    }

    private func backups(for file: URL) -> [URL] {
        let directory = file.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let prefix = file.lastPathComponent + ".reefward-backup"
        return names.filter { $0.hasPrefix(prefix) }.sorted().map { directory.appendingPathComponent($0) }
    }

    private func exists(_ file: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: file.path)) != nil
    }

    private func isRegularFileInPlace(_ file: URL) -> Bool {
        file.resolvingSymlinksInPath().path == file.path &&
            (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func hasVersionMarker(_ marker: String, in file: URL) -> Bool {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return false }
        let declaration = #"(?m)^[ \t]*(?:export[ \t]+)?const[ \t]+\#(marker)[ \t]*=[ \t]*(?:"[0-9]+"|'[0-9]+')[ \t]*;?[ \t]*\r?$"#
        return source.range(of: declaration, options: .regularExpression) != nil
    }

    private struct ClaudeSettings: Decodable {
        private enum CodingKeys: String, CodingKey { case skillOverrides }
        let hasSkillOverrides: Bool

        init(from decoder: Decoder) throws {
            hasSkillOverrides = try decoder.container(keyedBy: CodingKeys.self).contains(.skillOverrides)
        }
    }

    private struct UninstallFailure: LocalizedError {
        let path: String
        let code: Int32

        var errorDescription: String? { "无法移除旧 Pi 产物 \(path)（系统错误 \(code)）。请检查权限后重试。" }
    }
}
