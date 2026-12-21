# 延后加固清单

用途：登记当前阶段不执行的加固工作，让延后成为可检查的记录。阶段定义、延后边界和退出提醒归根 repo://AGENTS.md `<stage>`，本文件只承载条目。

## 维护规则

- 仅在当前任务授权写入，且有新增条目或既有条目的证据、严重度、状态变化时更新；授权判定见 repo://docs/agents/development-workflow.md 第 8 节。无变化时保持文件不变；只读任务把待登记项留在报告里。
- 一条条目只登记一个可独立执行的加固动作。“补测试”“做安全审计”这类整体愿望必须拆开。
- 严重度用 repo://docs/agents/quality-standards.md 第 2 节的 P0-P3，由影响和可触发性决定。
- 证据坐标写文件加可搜索符号，或可复跑的命令与运行证据。没有证据时写 Unknown，不写猜测影响。
- 条目在本阶段被用户要求执行后，状态改 Done 并写验证命令；判定为不需要时改 Dropped 并写理由。两种都不删行。
- 清单出现 P0 或 P1 条目是阶段退出信号，按根 repo://AGENTS.md `<stage>` 处理。

## 类别

深度测试、安全扫描、网络安全、生产加固、性能与容量、可观测性、合规。类别之外的延后项先确认它是否属于本清单职责，不扩表。

## 条目

| 日期 | 条目 | 类别 | 触发场景与影响 | 证据坐标 | 严重度 | 状态 |
| --- | --- | --- | --- | --- | --- | --- |
| 2026-08-27 | 无新增 | — | 本次只落地品牌资产、AppIcon 与主题色，未发现需延后加固的问题。 | repo://Reefward/Assets.xcassets、repo://Reefward/Views/DesignTokens.swift | — | — |
| 2026-08-27 | 无新增 | — | 本次修复暖米白主题全域覆盖，未发现需延后加固的问题。 | repo://Reefward/Views/ContentView.swift、repo://Reefward/Views/MenuBarView.swift | — | — |
| 2026-08-28 | 无新增 | — | 本次为调用面调控设计收敛，只改文档（vision、CONTEXT、ADR-0010、ADR-0011），未触及运行代码，未发现需延后加固的问题。 | repo://docs/product/vision.md、repo://GLOSSARY.md、repo://docs/adr/0010-invocation-surface-write-channel-and-host-config-ownership.md、repo://docs/adr/0011-reefward-owned-pi-extension.md | — | — |
| 2026-08-30 | 无新增 | — | 本次落地 Pi/共享根发现、三宿主 HostProfile 与同名共存只读诊断，未发现需延后加固的问题。 | repo://Reefward/HostProfile、repo://Reefward/AppModel/SkillReadModel.swift、repo://Reefward/Views/ContentView.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次落地三宿主调用面配置实时只读投影、Unsupported 与读取失败呈现，未发现需延后加固的问题。 | repo://Reefward/HostConfig、repo://ReefwardTests/HostConfigReaderTests.swift、repo://ReefwardTests/AppModelSurfaceTests.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次落地 Registry v2、v1→v2 无损迁移与通用 JSON HostConfigWriter headless 核心，未发现需延后加固的问题。 | repo://Reefward/Persistence/Persistence.swift、repo://Reefward/Registry/Registry.swift、repo://Reefward/HostConfig/HostConfigWriter.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次落地 Claude Code 四档切换、主张分歧解决与单槽配置恢复，未发现需延后加固的问题。 | repo://Reefward/HostConfig/ClaudeConfigWriter.swift、repo://Reefward/AppModel/AppModel.swift、repo://Reefward/Views/ContentView.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次落地 Codex TOML/YAML 行级保格式三档写入、逐文件备份恢复与冲突解决，未发现需延后加固的问题。 | repo://Reefward/HostConfig/CodexConfigWriter.swift、repo://ReefwardTests/CodexConfigWriterTests.swift、repo://ReefwardTests/AppModelCodexTests.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次落地 Reefward 自带 Pi 扩展、独占配置三档原子写、扩展健康/幂等升级与 reload 提示，未发现需延后加固的问题。 | repo://Reefward/PiExtension、repo://Reefward/HostConfig/PiVisibilityWriter.swift、repo://ReefwardTests/PiExtensionHealthTests.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次修复调用面备份恢复、Claude 完整事实校验、读取失败写入护栏与 Registry 迁移漂移检测，未发现需延后加固的问题。 | repo://Reefward/HostConfig、repo://Reefward/Persistence/Persistence.swift、repo://Reefward/Views/ContentView.swift | — | — |
| 2026-08-30 | 无新增 | — | 本次修复 JSON 删除缺失路径零写入、Pi 恢复健康门与调用面测试证据，未发现需延后加固的问题。 | repo://Reefward/HostConfig/HostConfigWriter.swift、repo://Reefward/AppModel/AppModel.swift、repo://Reefward/Views/ContentView.swift | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 S10 搜索零结果与 F1 焦点合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 S11 查询生命周期与窗口隔离合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O01 四类可见类型词与 AX 类型语义合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O02 主目录唯一 Source → Skill 父子层级与根级同辈合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O03 Agent Host 紧凑屏幕内短语、事实归属与 AX 语义合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O04 Skill Source 逐 Checkout 完整状态计数摘要、负向语言与 AX 语义合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O05 Skill 行 inventory-filtered 相关 Checkout 状态向量、complete Scan gate、Eligible candidate 对齐与 AX 语义合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O06 Source Key 详情技术证据、远程与本地标签、失效映射限定语和键盘/AX 复制合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只冻结 Map #57 / issue #59 的 O07 Unattributed warning、Reefward 维护后果、逐 Installation 映射授权与 projection-aware 恢复合同，未触及运行代码，未发现需延后加固的问题。 | issue #59、<https://github.com/Dimon94/reefward/issues/59#issuecomment-5473402603> | — | — |
| 2026-09-01 | 无新增 | — | 本次只登记 Map #57 / issue #59 的 O07-R1 左侧主目录顺序补充约束，等待 C2C 与用户决策；未触及运行代码，未发现需延后加固的问题。 | issue #59、repo://docs/product/vision.md | — | — |
| 2026-09-05 | 无新增 | — | 本次冻结 O14 未归因详情次级动作、中性来源说明与多路径聚合说明，并同步产品愿景；未触及运行代码。 | issue #59（O14）、repo://docs/product/vision.md | — | — |
| 2026-09-05 | 无新增 | — | 本次冻结 O15 自建声明明确替代旧失效绑定、撤销不恢复旧绑定，并同步产品愿景；未触及应用数据或运行代码。 | issue #59（O15）、repo://docs/product/vision.md | — | — |
| 2026-09-05 | 无新增 | — | 本次冻结 O16 全部来源绑定候选、组内规范化同名优先与无预选边界；只更新决策记录与愿景，未触及应用数据或运行代码。 | issue #59（O16）、repo://docs/product/vision.md | — | — |
| 2026-09-05 | 无新增 | — | 本次冻结 O17 中性名称差异提示、绑定一次确认与取消零写入；只更新决策记录与愿景，未触及应用数据或运行代码。 | issue #59（O17）、repo://docs/product/vision.md | — | — |
