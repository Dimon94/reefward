# Takeover 模块合同（L2）

本模块持有跨工具一键接管的共享状态机、校验和与 CC Switch 接管提供方实现。Magpie 提供方仍留在 `Reefward/MagpieImport/MagpieOneClickTakeover.swift`。

## 成员与调用合同（L3–L6）

- `TakeoverEngine.swift` 定义 `TakeoverProviderID`、`TakeoverProvider` 协议、`TakeoverError`、`TakeoverHostEntryTopology`、`TakeoverHostEntryRecord`、`TakeoverSkippedSkill`、`TakeoverSkillRecord`、`TakeoverBatchJournal`、`TakeoverDetectedInventory`、`TakeoverContentHash` 及按提供方分账本持久化的 `TakeoverBatchEngine`（Magpie 用 `magpie-takeover-journal.json`，CC Switch 用 `cc-switch-takeover-journal.json`）。
- 写入前先记录宿主入口拓扑和原始目录 SHA-256，备份至 `TakeoverBackups/<batchID>/` 并按需迁入 `TakeoverSources/`，经四个 `TakeoverCheckpoint` 边界持久推进，支持中断恢复与整批撤销。
- `CCSwitchTakeoverProvider.swift` 只读扫描 `~/.cc-switch/skills/` 与已安装的四个受支持宿主目录（`~/.claude/skills/`、`~/.codex/skills/`、`~/.pi/agent/skills/`、`~/.gemini/config/skills/`）：软链接必须解析到 `~/.cc-switch/skills/` 内，复制目录（如 Antigravity）必须与原件 SHA-256 完全一致；外部软链接或内容不一致的同名目录一律跳过并在 `skippedSkills` 中记录原因。
- CC Switch 接管绝不改动 `~/.cc-switch/skills/` 原件、`~/.cc-switch/skill-backups/`、CC Switch SQLite/JSON 配置及四个已安装受支持宿主之外的目录；撤销时撤回 Reefward 投影、删除迁出副本，并按原软链接目标或经校验的备份副本恢复已撤销宿主入口。
- 端到端验收见 repo://ReefwardTests/CCSwitchOneClickTakeoverE2ETests.swift 与 repo://ReefwardTests/MagpieOneClickTakeoverE2ETests.swift。
