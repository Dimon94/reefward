# 项目技能自动列出与本机生效的档位控制

Status: accepted

Related: [Spec #143](https://github.com/Dimon94/reefward/issues/143)、repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md、repo://docs/adr/0008-app-registry-persistence-contract.md

## Context

项目目录中的 Skill 原先只能由用户手动添加项目文件夹后只读查看。用户要求：

1. 用 AI 打开过的项目自动列出（只列出仍存在且含技能的项目，同一仓库的多个 worktree 归并为一项），未列出的可在设置页手动添加；
2. 个人和项目两层各自保留原有层级，同名技能不合并；
3. 项目技能的文件必须留在项目目录内，任何档位调整都不得修改项目目录中的文件或污染 Git 状态，也不得串扰其他项目或个人技能。

2026-12-22 对本机四个目标宿主执行了隔离 HOME + 本地 mock endpoint 的可复跑实测（证据见 [Issue #143 评论](https://github.com/Dimon94/reefward/issues/143#issuecomment-7973456625)），得出逐宿主能力事实：

- **Pi (`1.11.0`)**：支持全部 4 档（`direct` / `indexed` / `manualOnly` / `disabled`）。
- **Codex (`0.179.0`)**：支持 2 档（`direct` / `disabled`）；`[[skills.config]]` 仅支持 `enabled` 布尔值，不支持 `allow_implicit_invocation`，也不支持按项目挂载独立索引或仅手动投影。
- **Claude Code (`2.1.356`)**：不支持（0 档）；`~/.claude/settings.json` 的 `skillOverrides` 按名称全局生效会串扰其他项目和个人同名技能，`~/.claude.json` 项目记录与 `~/.claude/projects/<encoded>/settings.json` 均被忽略；按项目隔离须写项目内 `.claude/settings.local.json`，违反零项目写入约束。
- **Antigravity (`1.5.25`)**：不支持（0 档）；工作区发现优先级高于全局配置，`skills.json` 的 `exclude` 不过滤自动发现的工作区技能，`--settings` 拒绝所有 skill 覆盖键。

## Decision

### 1. 自动发现与工作树归并

- `HostProjectRecordReader` 只读解析 Claude Code 的 `~/.claude.json`（`projects`）与 Codex 的 `~/.codex/config.toml`（`[projects.*]`），过滤掉不存在、非目录或违反 `ProjectScanRoot` 安全护栏的路径。
- 通过唯一非交互 Git seam（`GitInspecting.commonGitDir(at:)`）将同一 Git 仓库的主目录与多个 worktree 按仓内相对路径归并为一项展示（优先保留主工作树，同一仓库的不同子目录各列一项）。
- 记录文件缺失或格式损坏时返回明确提示文案，不阻断设置页手动添加的项目目录。

### 2. 项目技能档位能力矩阵与 fail-close 约束

- `HostProfile.projectExposureSupport` 是项目级宿主支持能力的唯一真相源：Pi 支持 4 档，Codex 仅支持 `direct` 与 `disabled`，Claude Code 与 Antigravity 返回空集与明确原因。
- Registry、Reconciler 与 UI 共用同一能力矩阵：不支持的宿主与档位在 UI 中显式不可操作并直接说明原因（不显示假控制），写入通道与持久化层均 fail-close 拒绝不受支持的主张。

### 3. 本机调和与持久化归属

- `AppRegistry` 新增 `projectVisibilityClaims`（以 `canonicalSkillPath × AgentHost` 为键，向后兼容既有 v3 缺字段文档），仅记录非默认或受控的项目技能主张，零时间戳。
- `ProjectExposureReconciler` 封装双真实 Adapter，全部写入严格位于用户目录与 Application Support，项目目录零写入：
  - **Pi (`PiProjectExtensionAdapter`)**：维护用户级 Reefward 独占扩展（`~/.pi/agent/extensions/reefward-project-skills/index.ts`）、独占 JSON 配置（`~/.pi/agent/reefward-project-skills.json`）及位于 Application Support 的按项目静态索引（`project-indexes/pi/<hash>/`）。`before_agent_start` 按绝对路径过滤 `systemPromptOptions.skills` 并仅在 `cwd` 命中该项目时注入项目索引；`input` 按项目与名称拦截 `disabled` 项的 `/skill:<name>`。
  - **Codex (`CodexProjectConfigAdapter`)**：对 `~/.codex/config.toml` 执行结构化 `[[skills.config]]` 合并（按绝对 `path` 写 `enabled = false` 停用，恢复 `direct` 时只移除与 Reefward 写入内容一致的条目，其余条目只改 `enabled`），保留其余全部用户配置；新增条目的表头带 `# reefward-project-skills` 标记，旧版残留检查据此跳过；首次写入前落盘单槽备份（`.reefward-project-backup` / `.reefward-project-backup-missing`，与旧版备份区分），原子替换前校验原字节未漂移，漂移即 fail-close。

## Consequences

- 项目目录在任何操作前后保持全文件 SHA-256 与 `git status --porcelain` 零变化。
- Pi 获得完整四档、Codex 获得按路径严格隔离的常驻自动/停用两档；Claude Code 与 Antigravity 诚实呈现平台限制，后续宿主官方新增项目外按路径覆盖通道时可按加法扩展 Adapter 并更新本 ADR。
