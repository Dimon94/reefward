# 一次确认多份检出的安全更新

Status: accepted

Related: Dimon94/reefward#86、Dimon94/reefward#106（签版 v7、实现对比 v8）、Dimon94/reefward#110、repo://docs/adr/0006-update-run-execution-and-recovery.md、repo://docs/adr/0003-skill-source-checkout-update-target.md、repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md

## Context

LIB-10 已合入 `8725f2ea11d03c4aef0b8db6d87fa103f98d0020`。用户可选一份或多份物理检出，一次确认后得到逐项结果。ADR 0006 的确认、执行和刷新合同以一个检出为单位，ADR 0003 §7 把批量更新列为范围外。本记录明确批次如何复用逐检出的安全合同，以及成功项可以刷新哪些既有宿主入口。下文源码行号以该落地提交为准。验收基准为 #106 v7 的 S1–S14，独立 Verifier 通过且无未结 P0/P1。

## Decision

### 1. 按物理检出去重，一次确认

AppModel 按 Skill Source Checkout 的 Canonical Path 去重。同一物理检出的多个成员和路径别名合为一项，同源的不同检出仍各自裁定。单项和批次走同一条路径。只有完整扫描、Registry 可用且通过既有 Eligible Update 裁定的检出才进入核对。

核对先对每个检出的同一上游取数，再重读 Git 和入口事实。已最新、受阻或核对失败的项单列。没有可执行项时直接显示结果。确认冻结可执行的检出、身份、branch、upstream、当前 HEAD、精确目标 SHA、成员及宿主影响。在极简主窗口中，点击行内「更新」或顶部「全部更新」即视为对当前披露目标的一次确认，不再另弹确认面板，仍严格冻结目标 SHA、逐项重查、只做安全快进且不自动重试。AppModel 只消费一次当次确认。取消时不改写检出 HEAD、Registry 观察槽或宿主，确认前已完成的 fetch 可以移动对应跟踪引用。已核对的待执行项要重新检查才能再用。

证据：repo://Reefward/AppModel/AppModel.swift:1367、repo://Reefward/AppModel/AppModel.swift:1401、repo://Reefward/AppModel/AppModel.swift:1524，S1–S4。

### 2. 同一互斥内串行执行，逐项重取上游

AppModel 持有从核对、确认到执行和收尾的单一互斥及瞬态批次结果。Runs 负责逐检出执行。每项轮到时重读身份、HEAD、分支、上游和本地资格，再 fetch 同一上游，核对当前 tip 与冻结目标 SHA。AppModel 对照成员、实际宿主入口及应保留的投影。身份、资格、目标或影响漂移时，该项阻断，展示原因并要求重新核对。不会改用新 tip，也不会自动扩大目标集合。

Runs 仅执行 `git merge --ff-only <完整目标 SHA>`，继续使用非交互 Git 并屏蔽更新 hook。成功须以执行后实物为准，核对 HEAD、上游、身份、干净状态和无进行中操作。命令返回零但回读不符时报告验证失败。每项独立终结，某项失败后，后续独立项继续。保留已成功项。用户主动重试会重新核对和确认。对未选检出不执行快进，Git 共享跟踪引用的既有副作用边界仍按 ADR 0003 §6 处理。

拒绝逐项另开确认，因为它无法冻结一次用户动作的完整范围。也拒绝把整个批次当作 Git 事务，因为跨检出回滚会覆盖后来产生的本地状态。证据：repo://Reefward/Runs/CheckRun.swift:532、repo://Reefward/Runs/CheckRun.swift:606、repo://Reefward/AppModel/AppModel.swift:1468，S5–S7、S11。

### 3. 成功集合授权写入，完整期望集合用于索引

批次收尾合并已确认且通过 Git 复核的既有投影目标。AppModel 用这组目标请求 ManagedProjection 按 `.authorized(..., purpose: .refreshExisting)` 调和。ManagedProjection 在实际写点复核实物归属、正文和索引。确认前已披露的手改项保留；执行前发现影响变化时阻断该检出；快进后、写入前出现手改时保留对应正文和标记，符合条件的其他入口继续刷新。缺可信摘要时，仅当前正文与期望字节一致的情况可保持原位零写；异值交用户核对及恢复。缺失的入口由正常扫描流程按既有发现依据处理。

索引以宿主完整期望集合核对，只替换本次实际更新的行，保留可核实的未选、失败、跳过和被保护项的旧行。静态表和 CLI Top-5 都保留既有模式。不能安全合成时保留整个旧索引，单列错误。未授权宿主零写。成功后只进行一次完整收尾扫描。Git、投影、索引和扫描分别报告，后续阶段失败不会抹掉已验证的 Git 结果。

拒绝只按成功集合重建索引，因为这会遗漏本次没有授权写入的可核实旧行。证据：repo://Reefward/AppModel/AppModel.swift:1210、repo://Reefward/AppModel/AppModel.swift:1501、repo://Reefward/ManagedProjection/ProjectionDisk.swift:304，S8、S9、S12–S14。

### 4. 退出后按实际磁盘状态恢复

结束或退出时停止后续派发，尽力终止运行中的 Git 子进程。批次、确认和写入集合只存在于当前进程。重启重读磁盘事实，已经完成的快进保留，未完成的项不重放。仅有 started 的审计记录显示结果未知，审计只记录证据。沿用 ADR 0006 的零自动重试、零回滚和非交互恢复边界。

证据：repo://Reefward/AppModel/AppModel.swift:1556、repo://Reefward/AppModel/AppModel.swift:1598，S4、S10。

## Consequences

### 正面

用户可一次确认多份检出，各项保留自己的精确目标、失败原因和恢复动作。M10 同头验收已验证 S5 混合批次和精确 SHA，S8 两种模式下保留未授权范围及旧索引行，S13 写入前手改保留且其他入口更新。S13 的隔离 Codex 原生显式新会话分别读到更新前后的正文。

### 负面 / 成本

逐项再次 fetch，并在执行前复核影响，会增加批次耗时。部分成功需要按检出及 Git、投影、索引、扫描分别显示结果。云端模型执行、自动触发和其他宿主新会话仍为 Unknown。

### 边界

本文替代 ADR 0006 的批次相关合同。§2、§4、§5 的单项确认材料升级为批次确认并增加执行前取证；§7、§10 的互斥和失败语义明确为批次互斥与逐项终态；§12 的刷新授权以本文为准。保留 ADR 0006 原文及逐检出资格、失败分类、精确快进、非交互、退出恢复和审计边界。ADR 0003 §7 的每次快进只作用于一份明确选定检出的规则继续适用于批次内每项；“批量更新范围外”由本文替代。ADR 0003 的其他小节、ADR 0012 的所有权与正文保护规则继续有效。

产品愿景继续区分安全同步能力和 MVP 1.0 的发布范围。产品上线按独立发布授权执行。
