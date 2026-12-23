<module>
模块职责：Persistence 是 registry.json 与 audit-history.json 的唯一物理 IO owner。它拥有持久记录类型、schema 校验、兼容分发、v1/v2 → v3 迁移、原子写、quarantine 与 Registry 外部修改检测。
不拥有：Project Scan Root、来源映射、Checkout Observation、Managed Skill Record、Visibility Claim 与审计记录的业务语义；Git、Discovery、Eligibility、宿主配置或 UI 规则。
公开入口：Registry load/save/reset，退出首写校验与结果核实；Audit load/append/clear（`loadAuditDocument()` 损坏返回 nil，`loadAuditEvidence()` fail-open 返回空）。测试通过构造器注入临时目录。
依赖：Foundation、Darwin，以及 HostProfile 拥有的 `AgentHost` / `ExposureLevel` canonical 值类型与 `HostVerificationStatus`；可见性主张只接受已验证宿主，不依赖 Git、扫描或 UI。AppModel 只消费 typed 结果，不解析错误字符串。
成员：`Persistence.swift` 保存 Registry 与 Audit schema、受限恢复结果与唯一 durable 写入实现。
反模式：禁止 Registry/Audit 第二写路径、文件锁、watcher、内存 fallback、静默覆写未来版本、把派生状态或宿主文件事实写入 Registry；Audit 损坏或写失败不得阻断主动作。
测试锚点：repo://ReefwardTests/PersistenceTests.swift、repo://ReefwardTests/RegistryV3Tests.swift。
</module>

## `Persistence.swift` 文件合同（L3）

- `Persistence` 使用 Application Support 或注入目录。`loadRegistry()` 首次读取建立进程内字节基线。缺文件返回空态。schema 版本使用 JSON 整数。可读但损坏的文档转存，未来版本保持原位，两者均进入阻断式受限恢复。Registry v3 持久化显式接管记录、已验证宿主的四档主张与逐宿主索引偏好。旧 v3 缺少 `indexModes` 时按空表读取。已有接管记录缺少 Antigravity 主张时保留缺项。`VisibilityClaim.previousLevel` 是可选的停用前档位，只允许随停用主张出现，自身不能是停用。旧 v3 缺少该字段时按无原档读取，schema 版本不变。非法键或值进入原有受限恢复。
- `ManagedSkillRecord.externalHandoff` 是可选的单宿主历史事实。旧 v3 缺字段按无交接读取。校验绝对路径与非空标识。交接保存后用 `checkRegistryBytes()` 核对本次落盘字节。
- `ManagedSkillRecord` 可保存用户确认的共享旧链接绝对路径和原链接文件身份。缺少该字段的 v3 记录照常读入，指向零条已确认共享旧链接。
- `loadRegistry()` 按来源版本校验 v1/v2 文档。按 repo://docs/adr/0008-app-registry-persistence-contract.md §6，v2 接受 Claude Code 的四档和 Codex 除 `nameOnly` 外的三档。违规主张随原文件转存并进入 `corrupt` 受限恢复。校验通过后按 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md §4 转换档位，接管记录为空。先保留单份 `registry.v<版本>.pre-migration-*.json` 原字节快照，再原子替换。替换前发现外部漂移时保留外部字节并进入 `externallyModified` 受限恢复。快照或替换失败时进入 `writeFailed` 受限恢复。
- Audit v1 按 FIFO 保留最近 200 条。记录以 action 区分来源映射、Check Run terminal 与 Update Run。Update started 无 outcome，success、cancelled、failed 为 terminal，以同一 run ID 关联。failed reason 只接受 schema 自有的九个稳定 wire code，测试锁定该集合与 Runs 的 `UpdateRunFailureReason.rawValue` 一致。确认前失败保存 target 快照，确认后记录保存冻结计划。

- 退出使用 `checkRegistryBytes()` 对照已知字节，并在原子替换前用同一基线检测漂移。`verifyExitSave(_:)` 直接读盘，只接受与本次完整 v3 编码相同的结果。读取路径零文件写入，旧字节与不同外部字节分别返回。

## 公开 Git 首装

- `directoryURL` 供 AppModel 定位同卷 Git 暂存与保留目录。检出由 Git 原子落位。Registry 仍走 v3 的单一原子保存。

本地 Skill 扫描根可带可选物理目录锚点，旧 v3 无此字段时仍按普通扫描根解码。目录创建时间按原精度保存。

## 项目技能档位

- Registry v3 的 `projectVisibilityClaims` 按技能规范路径与宿主各存一条非默认档位。缺字段按空表读取。键重复、路径不是规范绝对路径或档位不受宿主支持时，文档按损坏处理。
