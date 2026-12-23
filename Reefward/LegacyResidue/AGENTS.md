# LegacyResidue 模块合同（L2）

- 模块拥有旧版宿主残留的只读检查与用户发起的 Pi 独占产物卸载。归属边界见 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md §4。
- 测试入口为 repo://ReefwardTests/LegacyResidueTests.swift。共享配置读错和重查见 repo://ReefwardTests/InvocationRecoveryE2ETests.swift 的主窗验收。

## `LegacyResidue.swift` 文件合同（L3）

- `LegacyResidueHandling` 接收注入的 Home。`inspect(homeDirectory:)` 返回旧 Pi 扩展、独占配置及备份的残留报告，列出未核实的路径，并为 Claude Code 与 Codex 共享配置提供手动清理步骤。Pi 备份仅识别历史写入器的两个精确文件名 `visibility.json.reefward-backup` 和 `visibility.json.reefward-backup-missing`。近似命名的文件、共享配置及其备份保留原字节。
- `settings.json` 与 `config.toml` 缺失或读到无旧配置线索时正常结束。命中既有语法时记录宿主级线索；带 `# reefward-project-skills` 标记的 Codex 条目由项目技能功能写入，不算残留。读取或解码失败时单列 `sharedConfigIssues`，仅提供宿主、路径、原因和恢复方向，其他线索继续返回。卸载资格仍只依据已核实的 Pi 独占产物。
- `verifiedPiArtifacts` 给出每个已核实旧产物的路径、独占扩展归属和标记路径。该依据适用于对应宿主级产物。
- `uninstallLegacyPiArtifacts(homeDirectory:)` 重新核实 Reefward 或 Pagugu 版本标识，只移除对应的 Pi 独占文件与腾空目录，成功后返回剩余残留。先删每个旧扩展的独占配置及备份，再删带归属标识的扩展脚本，使前序删除失败后仍可核实归属并重试。
