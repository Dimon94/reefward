# Identity 模块合同（L2）

模块职责: owns Skill Source Key 规范化、Projection Type 派生、人工来源映射重验证、按 Skill Identity 聚合 Installation、按 Skill Source 分组目录、同一 Source Key 多检出保留、复制投影按内容指纹聚合呈现组。它消费 HostProfile 的宿主归因，并在逐 Installation 上保留 Personal/Project scope。全部纯函数、零副作用。does not own 宿主规则或同名冲突诊断（归 HostProfile）、文件系统遍历（归 Discovery）、Registry 写入、Git 子进程、Checkout Git State 或 UI 呈现。

成员清单:
- `SkillIdentity.swift`：`SkillSourceKey`、`SkillIdentity`、`SourceMappingEvaluator`。
- `SkillDirectoryEntry.swift`：`ProjectionType`、`SkillInstallation`（含逐安装 canonicalPath 与 Personal/Project scope）、`SkillDirectoryEntry`、`SkillSourceCheckout`、`CheckoutSkillInventory`、`SkillSourceItem`、`UnattributedInstallationItem`、`SkillDirectoryContents`。
- `SkillDirectory.swift`：`SkillDirectory.contents(from:gitFactsByCheckoutPath:mappings:managedRecords:)` 是分组与映射投影入口。
- `OriginalEvidence.swift` 提供 `SkillDirectory.original(for:)`。它接收 `MagpieImport.OriginalEvidence`，返回带物理锚点的已核实原件、仅存旧库、缺失、冲突或 Unknown。当前桩返回带未实现原因的 Unknown。#96 在此实现纯值裁决。输入合同见 repo://Reefward/MagpieImport/AGENTS.md。

反模式: 不读文件系统、不调用 Git；不复制 HostProfile 归因规则；frontmatter `name`、安装目录名与同名共存组不参与身份；复制投影不做启发式自动归因；人工映射键只能是具体 Installation canonical path，不能是名称、内容指纹或呈现组；失效记录不静默删除，部分扫描不判失效；复制投影只按内容指纹聚合呈现组——禁止只按名称合并，指纹缺失（读取不完整）不合并，零安装的纯来源发现永不合并（ADR-0001 §4，#16 修正；安装产生规则归 #18：Personal Root 入口或带宿主归因才产生 Installation）。

测试锚点: repo://ReefwardTests/IdentityTests.swift（Source Key 规范化、目录分组与指纹聚合）；repo://ReefwardTests/DiscoveryPiRootsTests.swift（四宿主、受管投影归因与来源映射转换）。

## `SkillDirectory.swift` 文件合同（L3）

- `contents` 接收 Scan Result、实时 Git Fact、来源映射与 Registry 接管记录，返回 `SkillDirectoryContents` 供 Skill Read Model 消费。Git Fact 只参与确定 Skill Source Key。有效来源映射只为复制安装关联既有 Skill Identity。
- 受管投影按标记匹配同一物理检出下已发现的 Skill。上游缺失或异源时，匹配接管记录身份、检出锚点和个人宿主槽位的投影归入已有受管状态，未接管与同名诊断只计入其余真实安装。仅由受管锚点补查的异源上游不生成未接管条目。

## `SkillDirectoryEntry.swift` 文件合同（L3）

- `SkillInstallation.projectionType` 根据扫描到的 `skill-projection` 所有权标记呈现 `.managed`。`SkillDirectoryEntry.managedRecord` 来自 Registry 的逐 Skill 接管记录。
- `SkillSourceItem` 按 Skill Source 分组，并为每个物理检出保留独立的 Skill 成员清单。`UnattributedInstallationItem` 呈现无法归因的安装。
