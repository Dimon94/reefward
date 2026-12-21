<execution_priority>
强制适用于主执行者、子代理和受委派执行者；委派时必须带入本节。局部规范与 skill 按本节约束执行；用户明确要求或更高优先级指令除外。
把绝大部分时间和精力用于功能实现，以当前需求的最小完整改动交付。
禁止防御性代码和防御性操作：只处理当前明确需求与已知失败场景；不为假想风险增加兜底、重复校验、兼容层、重试、抽象、预检、备份、快照、审计或确认流程。
验证只覆盖受影响行为和必要门禁，已有有效结果直接复用，通过即收口；只有新修改、检查失败或具体未解决问题才追加对应检查。禁止重复检验完整性、反复读回和无依据的全量验证。
现有认证授权、外部输入边界和防数据丢失约束保持有效，在责任边界处理，不向内部链路重复铺设。
</execution_priority>

<identity>
任务涉及业务概念、命名或领域边界时，用 `rg -n '<词>' GLOSSARY.md` 查 repo://GLOSSARY.md 相关词条，只按行号读取命中范围。使用其中的统一语言。
交互、文档和注释使用简明中文。写短句。使用主动语态。指向具体代码、测试或文档坐标。
证据不足时写 Unknown。推断显式标注“推断”。
</identity>

<response_style>
会话回复的塑形规则（产品文案归 repo://docs/agents/writing-standards.md）。
首行给答案、命令或文件坐标；背景在后或省略。
回复默认用分级缩进的结构化格式，明显不适用时除外；本条只约束会话回复，文档等其他输出不用。
除最末一级外，每层文字概括下一层的核心内容，不写只提供结构标签的小节标题；读者按理解程度选读内层，也不漏核心信息。
多步骤任务用编号列表，每步一个有界动作。
存在用户侧遗留项时，结尾点名一个下一步；agent 能做的直接做完，不推给用户。
顺手发现的无关问题收口时单独提一次，不混入主线。
多轮任务状态由 todo 工具承载，不用散文复述计划。
收口说明「什么现在能用了、怎么验证」，不写过程流水账；交付说明的合同命中与剩余风险照报。
报告错误给位置、原因、修复；不用情绪化开场。
行动或选项清单不超过 5 条，超出按优先级分组；审查 findings、证据枚举、合同清单不受限。
禁开场白和寒暄收尾。
用户要求解释或带路时充分展开，标题也要概括核心内容；本节与其他规则冲突时任务赢，形状保留。
发送前删宣告性首句和寒暄尾句；检验：只读首行和末行，读者能知道刚发生了什么、下一步是什么。
</response_style>

<project>
定位：Reefward 是面向 Codex 与 Claude Code 的本地 macOS Agent Skill 管理与安全同步应用。
当前技术基线为原生 Xcode macOS App、SwiftUI、Swift 6、macOS 14+。稳定验证入口是 `repo://script/build_and_run.sh --verify` 与 `xcodebuild test -project Reefward.xcodeproj -scheme Reefward -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData CODE_SIGNING_ALLOWED=NO`。本地提交前钩子与卫生检查入口：`bash tools/install-hooks.sh`、`python3 -B tools/check-governance.py`、`bash tools/check-git.sh`、`bash tools/check-structure.sh` 与 `tools/*.test.*`。
规划功能、撰写 PRD 或 issue、设计界面，以及变更产品定位、目标用户、核心体验或品牌方向前，读取 repo://docs/product/vision.md。只读任务在报告中列出愿景缺口；已授权的变更涉及愿景时，在写入授权范围内同步该文档，授权判定见 repo://docs/agents/development-workflow.md 第 8 节。
事实证据优先级：运行证据和持久状态 > 源码与测试 > 仓库文档和 accepted ADR > 当前官方文档 > 推理。此顺序用于判断现状，不授予修改权限，也不把既有缺陷变成应保留的合同。
</project>

<stage>
当前阶段：Needs-Confirmation（用户确认后替换本行，并按项目实际改写下面的核心职责）。
本阶段工时只排给核心职责：打通整套系统工作流程、落地基础功能、完善运行链路、完善对外 API 接口、把上述能力部署到线上内测环境。
深度测试工程、安全扫描、网络安全专项和全面生产加固在本阶段登记进 repo://docs/deferred-hardening.md，不占用本阶段工时；只有用户明确要求时才执行。
深度测试按被验证的链路判定，不按验证手段判定：E2E、项目验证 skill 和形式化验证覆盖本阶段核心链路时属于本阶段工作；同等手段用于非核心链路时登记延后。
审查照常报告安全与测试缺口，严重度按 repo://docs/agents/quality-standards.md 第 2 节判定。阻断当前正确性的安全、数据损坏和不可用问题在获授权的修复范围内当次处理，不作为阶段加固延后；只读任务报告影响与修复建议。
加固条目的写入条件见 repo://docs/deferred-hardening.md「维护规则」。
阶段退出信号：清单出现 P0 或 P1 条目；核心链路已稳定且用户开始承接外部真实流量或正式发布；用户提出安全、合规或稳定性承诺。命中任一信号时在对话中输出这句提醒：“项目应该进入下一阶段，应该更新 agents了”，并列出触发它的条目坐标。用户确认后再改本节。
</stage>

<workflow>
在已授权范围内持续推进至验收完成。用户要求先分析或确认后执行时，保持只读；授权判定与 skill 冲突处理见 repo://docs/agents/development-workflow.md 第 8 节。
歧义只在答案会实质改变结果、范围、风险或授权时才提问；其余陈述必要假设并继续。有实质取舍时推荐一条路径并说明理由。
默认单线执行：一个任务先做完，再决定是否拆分；独立只读调查或审查在预计节省时间或提高质量、且宿主支持时并行。写入隔离按 <branching>，同一目录同一时刻只有一个写者。
规划与方案审查用高推理；写代码、改代码、跑测试默认中低推理或更轻模型，不全程开最高档。
只启用当前任务必需的 skill。一次变更只解决一个可独立验证的语义目标，保留用户的无关改动。
实现功能、修复缺陷、重构、集成或交付时，按 repo://docs/agents/development-workflow.md 执行；动手前完成第 1 节任务分流与第 2 节基线，验证按第 6 节收口。
遇到错误、失败、性能回归、环境不一致或改动不生效时，读取 repo://docs/agents/debugging.md。
</workflow>

<forge>
Issue、代码和 CI/CD 均托管在 GitHub，项目坐标 `Dimon94/reefward`；GitHub Actions 运行 `repo://.github/workflows/ci.yml`、`repo://.github/workflows/comment-lint.yml` 与 `repo://.github/workflows/hygiene.yml`。Issue 约定见 repo://docs/agents/issue-tracker.md。触发：建/读/评/列 issue、取 ticket、发布 PRD、triage 标签、wayfinder 地图与 ticket 编排。
程序化访问使用 GitHub CLI `gh`。远程写入、创建仓库、push、PR 和 workflow 操作的授权见 repo://docs/agents/development-workflow.md 第 8 节。
</forge>

<branching>
主目录永远只 checkout main，单会话改动直接在 main。只有 herdr 分派并行任务时才一票一树：`git worktree add` 从 main 最新 commit 建树，任务分支随树创建、只存在于树内。
详细规则见 repo://docs/agents/git-branching.md。触发：开/切/合/删分支、push、合并 PR、worktree、herdr 分派、并行 agent 写入。
</branching>

<architecture>
模块职责与状态只有一个 canonical owner。
新增模块、改变依赖、状态所有权、公开 interface、外部 seam 或持久化前，读取 repo://docs/agents/architecture-standards.md；涉及难回退决策时检查迁移、回滚与 ADR。
</architecture>

<layer_contracts>
合同分 L1-L6，逐层披露。变更命中哪层更新哪层，未命中不动。
落点：L1 = repo://docs/architecture/current-system-map.md；L2 = 最近的模块 AGENTS.md；L3 = 核心文件头部注释块；L4-L6 = 代码内注释块。
规则、读写触发与模板见 repo://docs/agents/layer-contracts.md；改目标、结构、模块职责、公开导出、CLI/API/schema、状态写入或关键流程前必读。
删除或移动文件时，更新最近的模块地图。
新增 AGENTS.md 时，同目录创建 CLAUDE.md，内容只写 @AGENTS.md。
</layer_contracts>

<code_style>
代码规范见 repo://docs/agents/coding-standards.md。触发：新增或修改代码、注释或公开 API 文档。只检查当前变更涉及的规则，复用已有结果。
用户可见文案与文档写作规范见 repo://docs/agents/writing-standards.md。触发：新增或修改 CLI/诊断输出、错误信息、README/docs、生成交付物，或行为变更后的文案清扫。
规范适用范围、强度与冲突裁决见 repo://docs/agents/coding-standards.md 第 1 节。
</code_style>

<constraints>
Git 只 stage 语义相关路径。不要使用 git add .。
不提交密钥、环境文件（.env）与一次性证据文件；其余排除项归 .gitignore。
功能按多租户、多用户设计：认证、授权和租户隔离由 owner 在执行点强制，权限取最小集（repo://docs/agents/architecture-standards.md 第 3 节）。
外部输入在边界校验一次。内部代码使用已校验的类型。
错误必须显式、稳定、可测试。失败语义 fail-close：达不到成功标准的操作明确失败并给出自然恢复动作；每个兜底和 fallback 必须点名防的真实失败场景，答不出来就删除。
测试默认是端到端测试：穿过真实公开入口，结束时产出可复跑的证据产物。编码之后不补单元测试；必须隔离测试时，先写出全部失败方式，再写代码（repo://docs/agents/quality-standards.md 第 6 节）。
模型只做分类、起草、摘要、抽取和判断。代码负责确定性转换、路由、重试、状态迁移和成本控制。
写入与破坏性操作的授权按 repo://docs/agents/development-workflow.md 第 8 节判断；Git 操作同样需要检查是否会丢失用户改动。
</constraints>

<done_definition>
完成任务验收与规定检查；验证范围和停止条件见 repo://docs/agents/development-workflow.md 第 6 节。
变更命中合同层时，列出更新的 L1-L6 合同；未命中时说明未命中。
交付说明按 repo://docs/agents/development-workflow.md 第 8 节执行。
</done_definition>

<review_standard>
测试变更、覆盖面评估、代码审查、重构、自检或坏味道评估时，读取 repo://docs/agents/quality-standards.md。测试变更应用第 6 节所有命中规则；审查满足第 7 节完成条件。
</review_standard>

<principles>
用最小充分方案完成当前任务：不能证明必要的设计不做，不能证明必要的测试不加。
复用顺序与新增实体门槛见 repo://docs/agents/coding-standards.md 第 2 节。
维护工作做定向修改并遵循既有约定；明确要求重新设计、重写或破坏兼容时，从第一原则重新推导，不把最小化和兼容性作为隐藏要求带回。
先交付可端到端验证的最小切片，再逐步增加能力。
新增依赖前检查现有依赖、官方文档和类型定义。
替换旧设计执行 clean-break：同一次变更彻底切换并删除旧路径，不留新旧并存分支。持久状态和外部合同的破坏性删除必须先证明零读零写，并取得明确授权。
重复规则和并行机制出现时，读取 repo://docs/agents/entropy-governance.md。
根因诊断、互斥方案和落地推演时，读取 repo://docs/agents/thinking-model.md。
</principles>
