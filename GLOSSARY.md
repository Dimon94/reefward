# KitMesh Glossary

本文件保存 KitMesh 的统一语言。代码、测试、issue 和文档使用以下 canonical term。

## 已确认词汇

**KitMesh**
: 面向 Codex、Claude Code、Antigravity 与 Pi 的本地 macOS Agent Skill 管理、安全同步与调用面调控应用，同时管理 Claude Code 个人范围的本地 MCP 服务器。当前实现状态以 repo://docs/architecture/current-system-map.md 为准。

**Agent Host**
: 加载并运行 **Skill** 的宿主环境（即 **数据面**）。受支持宿主为 Codex、Claude Code、Antigravity（反重力）与 Pi。
_Avoid_: 把 `.agents`、`.claude`、`.codex`、`.gemini` 或 `.pi` 目录本身当成 Agent；Harness。

**本地 MCP 服务器（Local Server）**
: MCP 资源库中由稳定 ID 标识的一份 stdio 定义，包含名称、命令、独立参数、环境变量引用、总开关和分配。改名保留 ID。

**MCP 分配（Assignment）**
: 用户希望使用该服务器的 Agent Host。当前仅支持 Claude Code 个人范围。启用且已分配时才需要个人入口。暂停保留分配，撤回保留定义。
_Avoid_: 把配置读回当成新会话调用成功。

**Skill**
: **Skill Source** 内由 **Skill Identity** 标识的内容单元。一个 **Skill** 在列表中聚合其全部 **Skill Installation**，也可以尚未安装到任何 **Agent Host**。
_Avoid_: 把单个 Skill Installation 或安装目录当成 Skill 本身。

**Skill Source**
: 保存一个或多个 **Skill** 原件的 Git 仓库或用户明确指定的本地非 Git 目录。每个 **Skill** 以该来源的内容为准，只有 Git 来源有 **Skill Source Checkout**。
_Avoid_: 把扫描到的目录或 **Skill Installation** 自动认作来源、按安装位置猜远程仓库。

**导入来源（Import Source）**
: 一次导入中提供既有 **Skill** 清单、安装记录或分发规则的外部工具或系统。它说明记录从哪里迁入，**Skill Source** 说明原件由哪个仓库或目录维护。
_Avoid_: 仅凭**导入来源**判定 **Skill Identity** 或当前的**分发归属**。

**Skill Source Key**
: **Skill Source** 的稳定标识。有 `origin` 的 Git 仓库使用规范化远程 URL（忽略协议和认证方式，去掉 `.git` 尾缀，主机名转小写，保留路径大小写），无远程的 Git 仓库和用户明确指定的本地非 Git 目录使用各自来源根的 **Canonical Path**。
_Avoid_: 把未规范化的远程 URL 原文当键、按安装目录反推来源、把 fork 合并为同一来源。

**Skill Source Checkout**
: 一个 Skill Source Key 在本机的一个物理 Git 工作树，以其工作树根的 Canonical Path 标识。独立 clone 与 Git worktree 链接工作树都是 Skill Source Checkout；多个检出是否共享同一 Git 仓库由 Git 事实派生。重叠 Scan Root 命中同一工作树根，只产生同一检出的多个 as-found 入口。
_Avoid_: 副本、拷贝；用 Worktree 统称全部物理检出。

**Skill Installation**
: Agent Host 可读取的 Skill 投影。形态包括软链接、复制、仓库本体与受管投影。
_Avoid_: 把安装投影反向当成 Skill Source、覆盖同名异源内容。

**分发归属（Management Authority）**
: 有权为指定 **Agent Host** 建立、维护和撤下某个 **Skill** 入口的用户或管理工具。同一 **Skill** 在不同宿主或同一宿主的不同入口可以有不同的管理者。
_Avoid_: 仅凭 **Skill Source**、**导入来源**或安装位置推断**分发归属**。

**Projection Type**
: Skill Installation 的形态分类。软链接解析到来源，复制投影由有效来源映射归因，仓库本体的安装路径即工作树，受管投影通过 KitMesh 所有权标记和接管记录关联上游。

**Unattributed Installation**
: 无法唯一归因到 Skill Source 的 Skill Installation（界面标注「来源不明」）：软链接目标不在任何已发现 Skill Source 内，或复制投影没有有效的来源映射。不可更新，维护有效来源映射后获得身份。内容完全一致的多个复制安装（完整内容指纹相同）自动聚合为一个只读呈现组：一个条目聚合全部安装位置与 Agent Host 槽位；内容不同或读取不完整时各自单列。聚合仅是呈现，不推断 Skill Source 或更新目标。
_Avoid_: 用内容哈希或相似度启发式把复制投影归因到 Skill Source（MVP 1.0 不做）；只按名称合并复制投影。

**Skill Identity**
: **Skill** 的身份由 **Skill Source Key** 和技能目录在来源根下的相对路径共同确定。同一来源下不同路径的同名技能各有独立身份。
_Avoid_: 用 frontmatter `name`、安装目录名或安装位置作去重主键。

**Personal Skill Root**
: KitMesh 自动发现个人 Skill Installation 的受支持根目录。Claude Code 使用 `~/.claude/skills`，Codex 使用 `~/.codex/skills`，Pi 使用 `~/.pi/agent/skills`，Antigravity 使用 `~/.gemini/config/skills`。Codex、Pi 与 Antigravity 共读 `~/.agents/skills`。

**Project Scan Root**
: 由 Claude Code（`~/.claude.json`）与 Codex（`~/.codex/config.toml`）项目记录自动发现、或由用户在设置页手动添加的项目目录。KitMesh 只在这些目录内发现含 SKILL.md 的项目技能并按 Git 仓库归并多个工作树，不遍历整个 Home。保存与自动采纳时均校验：不得为文件系统根、Home 目录、Personal Skill Root 本身或其祖先。

**Scan Root**
: Personal Skill Root 与 Project Scan Root 的统称。KitMesh 的全部发现动作只发生在 Scan Root 内。

**Discovery Scan**
: 遍历全部 Scan Root 发现 Skill 与 Skill Installation 的动作。它跟随软链接并以 Canonical Path 去重，产出 Scan Result。
_Avoid_: 用缓存或上次观察结果替代实时遍历。

**Scan Result**
: 一次 Discovery Scan 的产物，分完整、部分、失败三态。部分或失败结果不得充当完整真相参与更新资格裁决。

**Scan Issue**
: Discovery Scan 中跳过的单项问题（不可读目录、断链、不可解析的 SKILL.md 等），含路径与原因。它不计为 Skill，不参与去重与裁决。
_Avoid_: 把 Scan Issue 当成 Skill 状态。

**Canonical Path**
: 完全解析软链接后的绝对路径。归因、去重与无远程 Skill Source Key 使用 Canonical Path；界面展示使用 as-found 路径。
_Avoid_: 用 as-found 路径做归因或去重。

**来源映射**
: 用户为复制投影维护的归因主张：Skill Installation 的 Canonical Path 指向一个 Skill Identity。只对 Unattributed Installation 开放，一个 Installation 至多一条；软链接与仓库本体的自动归因不可覆盖。映射目标必须是当前已发现的 Skill。它是主张而非事实：每次完整 Discovery Scan 重验证，当前文件系统与 Git 事实优先。
_Avoid_: 人工覆盖软链接或仓库本体的归因、把映射指向未发现的来源、用映射记录反推磁盘事实。

**失效映射**
: **来源映射**在完整 **Scan Result** 中失去归因依据的状态，包括原安装不再是复制投影、目标 **Skill Source Key** 未被发现或来源根下的技能相对路径不存在。失去归因的安装归入 **Unattributed Installation**，映射保留失效原因，依赖事实恢复后自动生效，只有用户能显式删除映射。
_Avoid_: 静默删除失效记录、用部分或失败 Scan Result 判定失效、引入人工确认复活中间态。

**App Registry**
: KitMesh 在 Application Support 中保存的单个本地 JSON。v3 持有 Project Scan Root、来源映射、逐检出单槽观察、接管记录与已验证宿主的可见性主张。审计证据保存在独立文件。持久合同见 repo://docs/adr/0008-app-registry-persistence-contract.md 与 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md。
_Avoid_: 把派生状态、运行中状态、调用面文件事实或审计历史当作 Registry 内容；把检查计划当作持久字段。

**Git Fact**
: 对单个 Skill Source Checkout 实时只读检查得到的正交原始事实，是 Checkout Git State 裁决的唯一输入。缓存、日志、UI 与 App Registry 不得充当 Git Fact。
_Avoid_: 用上次观察结果或 UI 投影替代实时 Git 事实。

**Check Run**
: 一次手动触发、对启动时刻完整 Scan Result 快照中全部应检查 Skill Source Checkout 执行检查的过程。瞬态不持久，scope 在启动时冻结；run 中身份变化的检出在发布校验时丢弃其观察，不错绑到另一个物理检出。
_Avoid_: 单检出或局部检查入口（MVP 1.0 只有全量）、持久化 run 聚合状态。

**Checkout Observation**
: Check Run 对单个 Skill Source Checkout 的完成结果：成功（含远端 tip sha 证据）或失败，附完成时间与身份摘要。App Registry 只持久逐检出单槽的上次观察结果；有效性由实时身份摘要与 remote-tracking ref 比对完全派生，无 TTL，永不充当当前 Git 真相。
_Avoid_: 用上次观察结果替代实时 Git Fact、持久化 Checkout Git State 或 Eligible 结论、引入 TTL 过期字段或有效/失效标志位。

**Checkout Git State**
: 由 Git Fact 与检查结果确定性派生的单个 Skill Source Checkout 互斥主状态。共 12 态，按固定 precedence 取主恢复方向：inspection-failed > no-remote > detached > no-upstream > upstream-mismatch > sibling-conflict > check-unknown > dirty > diverged > ahead-only > update-available > up-to-date。每个阻断态配一句人工恢复方向；全部 Git Fact 仍逐检出保留。
_Avoid_: 把 UI 投影、Scan Issue 或检查结果当作检出状态；用组合状态枚举替代互斥主状态。

**Eligible Update**
: 针对单个 Skill Source Checkout 裁决的更新资格：Scan Result 完整、归因与 Skill 身份成立、按既定规则选定检出后，该检出的 Checkout Git State 为 update-available 是唯一充要条件。其余 11 态均不可更新，各配人工恢复方向。同一 Skill Source Key 下其他检出的状态不影响本检出的资格。同名异源本身不阻断更新，只在展示层要求消歧呈现。
_Avoid_: 用 Installation 层状态或多检出聚合状态充当更新资格。

**Update Run**
: 对一份或多份 Eligible Update 的一次用户动作。按物理检出去重并逐项重查，一次确认全部精确目标 SHA。执行前逐项重取上游，串行快进并回读结果。批末按授权刷新已成功的受管投影及索引，再执行完整扫描。过程瞬态，退出后不重放。Checkout Observation 不授予执行许可。
_Avoid_: 持久化 run 记录或更新结果、把上次观察结果当执行许可、自动 reset/force 回滚。

**审计证据（Audit Evidence）**
: KitMesh 为手动检查、更新与来源映射维护保留的最小历史证据整体。它只回答「用户做过什么、结果是什么、下一步怎么办」；永不充当当前 Git 状态、Eligible Update、Checkout Observation freshness、执行许可或自动恢复依据。
_Avoid_: 用审计证据推断当前状态或驱动副作用；日志、遥测。

**审计记录（Audit Record）**
: 审计证据中的单条记录：一次用户发起动作（Check Run、Update Run、来源映射创建或删除）的历史证据。append-only，写入后永不更新、合并或改写；Update Run 由确认绑定时刻的开始记录与 terminal 记录两段构成；只有开始没有 terminal 的记录呈现为结果未知（已中断），永不解释为正在运行。
_Avoid_: 记录派生状态变化或原始命令输出；可改写历史。

**Skill Read Model**
: KitMesh 从 Skill Source、Skill Installation 与 Git 状态生成的只读 UI 投影。可更新性在 Skill Source Checkout 层逐检出裁决，Skill Installation 层只有归因状态。它不能反向成为第二真相。

**同名共存组（Name Collision Group）**
: 按归一化 frontmatter `name`（trim 并大小写折叠；缺失或无效时回退安装目录名）聚合的展示与诊断分组。它与 Skill Identity 正交，不参与身份判定。
_Avoid_: 用同名共存组做去重主键或归因依据。

**调用面（Invocation Surface）**
: 一个 **Skill** 在一个 **Agent Host** 上的发现与调用方式，包括 Agent 通过**隐式曝光**或**技能索引**发现，以及人通过原生入口**显式调用**。

**隐式曝光（Implicit Exposure）**
: Agent Host 把 Skill 的 name/description 注入模型上下文，模型可自主决定调用。

**显式调用（Explicit Invocation）**
: 人通过 `/name`、`$name` 等入口主动触发 Skill，不依赖模型自主决策。

**调用面档位（Exposure Level）**
: 已接管 Skill 对已验证宿主的四种离散状态。常驻自动允许宿主隐式发现及人类显式调用。按需搜索默认隐藏隐式曝光并保留技能索引发现及人类显式调用。仅手动只保留人类显式调用。停用移除该宿主的受管投影。
_Avoid_: 用宿主不支持的名义档位冒充实际生效档位。

**宿主规则档案（Host Profile）**
: 单个 Agent Host 的发现根、同名规则与受管写入资格。Claude Code、Codex、Pi 与 Antigravity 各有专属受管目标根。Antigravity 档案还指定个人规则文件，用短指引将按需任务引到技能索引。
_Avoid_: 把某一宿主的规则当作所有宿主的默认。

**可见性主张（Visibility Claim）**
: 用户为一个 **Skill** 在一个已验证的 **Agent Host** 上选择的**调用面档位**，表达期望的**调用面**。

**实际调用面（Effective Invocation Surface）**
: 一个 **Skill** 在指定 **Agent Host**、工作区和会话中，经所有有效入口呈现的**调用面**。Agent 能否在首轮看到、能否按需搜到、人能否**显式调用**是三个独立结果，缺少证据的结果为 Unknown。
_Avoid_: 用**可见性主张**、单个安装位置或一份索引推断全部入口的生效结果。

**控制面 / 数据面（Control Plane / Data Plane）**
: 架构职责边界：KitMesh 作为本地 **控制面** 持有 **Skill Source** 策略与 **可见性主张** 并编译投影产物；各 **Agent Host** 作为 **数据面** 只消费编译后的目录与索引，不反向充当策略真相。
_Avoid_: 把宿主运行时进程或外部配置文件当作策略唯一真相。

**受管投影（Managed Projection）**
: KitMesh 在已验证宿主专属个人根生成的技能安装目录，带有所有权标记并关联只读上游。薄 SKILL.md 与逐技能 openai.yaml 控制调用面，兄弟资源通过软链接访问。
_Avoid_: 直接编辑上游仓库内的 `SKILL.md`、把生成产物反向当成内容真相。

**交给 KitMesh 接管（Takeover）**
: 用户首次在主窗口对未接管 **Skill** 改档或启停宿主，即授权 KitMesh 依据已确认的 **Skill Source**，管理该 **Skill** 在所改 **Agent Host** 上的**受管投影**和**技能索引**。遇到与其他工具共用的入口时先在行内询问一次，同意前零写；入口直接链到 Magpie 分发库时改为走交接流程。

**调和同步（Reconciliation）**
: 比较期望状态（**Skill Source** + **可见性主张**）与各 **Agent Host** 磁盘实际状态，产出最小差异补丁并幂等收敛到期望态的过程；只操作 KitMesh 声明所有权的 **受管投影**。
_Avoid_: 清空整个宿主目录或非幂等盲目覆写。

**双视图调用面（Split-Horizon Surface）**
: 同一批 **Skill** 在一个 **Agent Host** 上分别面向 Agent 和人的两个视图。Agent 直接发现「常驻自动」项、通过**技能索引**发现「按需搜索」项，「仅手动」项排除在所有自动发现入口之外，人可通过原生入口**显式调用**这三档技能。
_Avoid_: 仅靠 system prompt 软约束劝阻模型不使用某个 Skill。

**渐进式披露（Progressive Disclosure）**
: 分层按需加载 **Skill** 的信息组织方式：首轮仅常驻极短的 L1 路由摘要，任务命中后按需读取 L2 完整 `SKILL.md` 与 L3 附带脚本，控制上下文预算与缓存稳定性。
_Avoid_: 启动时把全部 Skill 正文一次性注入系统提示词。

**技能索引（Skill Index）**
: KitMesh 为有「按需搜索」条目的已验证宿主生成的元 Skill。名称与描述固定。默认静态表 `catalog.tsv` 收录该宿主的按需条目。用户可逐宿主选择 CLI Top-5，Agent 以关键词查询并取得最多五个可读的技能路径。
_Avoid_: 在索引中混入业务执行指令或暴露仅人类调用的 Skill。

**少加载**
: 近 30 天里，AI 每次启动时，KitMesh 管理的技能实际加载的 token 与「全部设为常驻自动」时的差额之和。只算启动时那一次技能清单，不算会话内再读；只算 KitMesh 管理的技能，不含插件和 AI 自带技能；按每次启动当时的用法计算，没有当时快照的启动不计；token 用字符数除以四的同一估算，界面前缀「约」；Antigravity 读不到启动次数，只显示每次启动的差额，不计入合计。

## 品牌策略词汇

**Category Entry Points（CEP，品类进入点）**
: 目标开发者在真实工作场景中联想到本产品品类的触发线索，用于校准品牌命名、定位文案与心智可用性。
_Avoid_: 泛泛的功能清单、脱离使用触发场景的口号。

**Distinctive Brand Assets（DBA，独特品牌资产）**
: 除产品名称外，能让用户在无文字辅助下识别本品牌的感官识别元素（如折带 K 的轮廓与两道斜向留白、群青蓝与米白色的组合，以及克制的原生黑白 UI 画布）。它可与产品主名解耦留用。
_Avoid_: 把视觉 IP 与产品名称强绑定而限制命名空间。

**Brand Architecture（品牌架构）**
: 产品主名与品类描述词（Descriptor）之间的分工结构：主名承担独特性、口碑传播与搜索独占，紧随其后的短 Descriptor 承担秒懂定位与 SEO。
_Avoid_: 把功能关键词硬塞进主名导致失去品牌区隔。

## 仍为 Unknown

- 托管插件来源的首批支持范围。
- 签名、公证与 GitHub Releases 发布流程。
- 专业商标可用性。
