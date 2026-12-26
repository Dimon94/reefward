# Current System Map

Status: 主窗口采用按来源分组的极简单一列表，支持顶部「个人 / 项目」切换与双层分组搜索、自动列出 Claude Code/Codex 项目记录并归并工作树、项目技能本机档位控制（Pi 4 档、Codex 2 档、Claude Code/Antigravity 显式说明不支持）、首次改档即接管、四宿主发现与只显已安装宿主、开窗 24 小时自动检查、行内与全部安全更新、公开 GitHub 头像缓存、单输入框添加来源、极简设置页、技能索引异常提示与只读文件阅读。

本文件描述当前可验证的系统边界。产品动机、目标用户与目标体验见 repo://docs/product/vision.md。规划中的 Skill 扫描和更新能力不冒充现状。

## 当前事实

- 产品：KitMesh，本地 macOS Agent Skill 管理与安全同步应用。
- 当前阶段：扫描五个个人根与已注册项目根，覆盖 Claude Code、Codex、Pi 与 Antigravity。主窗口提供逐检出 Git 状态、手动 Check Run、安全 Update Run、来源映射、受限恢复与审计历史。接管、切档和旧版维护均经 AppModel intent，阅读器从 AppModel 按需取文件。
- 技术栈：原生 Xcode macOS App、SwiftUI、Swift 6、macOS 14+。
- 运行入口：`KitMesh/App/KitMeshApp.swift`；稳定本地入口为 `script/build_and_run.sh`。
- 分发：本地构建；App Sandbox 关闭。签名、公证和 GitHub Releases 尚未实现。
- 持久状态：Persistence actor 读写 `~/Library/Application Support/com.dimon.kitmesh/registry.json` 与独立的 `audit-history.json`。Registry v3 持有扫描根、所选本地原件的物理锚点、来源映射、逐检出观察、接管记录及可选的 Magpie 交接事实、四档主张与逐宿主索引偏好。v1/v2 校验后保留一次迁移前原字节并原子写入 v3，迁移时接管记录为空。运行、确认计划和当次检出选择为瞬态。
- 外部系统：通过唯一 Git seam 调用本机 `git`，全部命令非交互、屏蔽仓库 hooks，本地命令默认 3 秒超时、联网命令（`fetch`、`stagePublicRepository`）使用独立 30 秒超时；Check Run 只顺序 fetch，Update Run 只 fetch 单 upstream 并对被选工作树执行 `merge --ff-only <精确 SHA>`。App 退出时通过同一 seam 尽力终止在途 Git 子进程；重启不恢复 run。公开 GitHub 来源头像匿名拉取并本地缓存 7 天，私有与非 GitHub 来源零请求。公开 GitHub 仓库只用于 Issues；本地代码尚未推送。

- 旧版迁移：首次启动前使用 repo://script/migrate_to_kitmesh.py，默认只读，显式传入 `--apply` 后迁移旧登记库、接管目录和受管宿主入口。常规启动只读取 KitMesh 数据目录。

## Go 桌面 MCP 个人配置

主窗口在 MCP 分区调用 repo://internal/mcp/panel/view.go 的 `View(loc)`。该入口复用窗口传入的个人目录，独立于技能搜索和扫描。面板、公共窗口接线与 Claude Code 新会话调用分别验收。

- repo://internal/mcp/panel/ 通过 Signals 展示读回、草稿和确认。提交只走 `Panel.Submit`，重新核对走 `Reload`。
- repo://internal/mcp/library/ 保存定义、分配、版本、待办和关联登记，决定可用动作。技能登记保持独立。
- repo://internal/mcp/projection/ 独占 Claude Code 个人配置中受管入口的写入、回执和恢复。归属不明时保留现场。范围与检查见 repo://internal/mcp/AGENTS.md。

## Go 桌面读合同

`go.mod` 和 `go.sum` 锁定共享模块和 MyGo 依赖。跨包签名与隔离样本见 repo://internal/AGENTS.md。运行 `go version`、`go list -m github.com/egoist/mygo` 和 `go test ./...` 核对版本与样本。样本通过只证明隔离目录和本地 Git 历史可用。

repo://cmd/kitmesh/main.go 从系统用户目录启动 MyGo Native UI。repo://internal/app/app.go 独占查询、展开项和扫描模型。打开与重扫依次调用 Registry、Discovery 和 Identity。登记受限时仅发布错误。Discovery 和 Identity 共用 repo://internal/pathmatch/directory.go 核对登记、库和接管进度中的目录拼写。repo://internal/readmodel/browse.go 从同一份 Catalog 派生分组和计数。repo://cmd/kitmesh/window.go 订阅 Signals，按行 ID 定位技能。

repo://script/build_desktop.sh 使用 `mygo_nowebview` 构建主窗口。以下命令生成 `.build/desktop/<目标>/kitmesh`，Windows 文件带 `.exe`。每条命令追加 `--deps` 可单独编译共享合同和 MyGo Native UI 依赖。交叉构建、实机启动和窗口交互分别取证。

```sh
script/build_desktop.sh darwin/arm64
script/build_desktop.sh windows/amd64
script/build_desktop.sh linux/amd64
```

用 repo://script/verify_desktop.py 在有图形桌面的目标机验证分组、搜索、同名行原文、滚动与切换文件、读取失败恢复、关闭后保留查询和展开项、重扫和登记恢复。macOS、Linux 用 Unix 域套接字，Windows 用回环 TCP。仅 `--automation` 产物包含 MyGo 自动化插件，窗口和业务入口与常规构建共用。以 macOS 为例，另两端替换构建目标。

```sh
binary=$(script/build_desktop.sh darwin/arm64 --automation)
python3 -B script/verify_desktop.py "$binary" "$(mktemp -d)"
```

## 当前链路

    Codex Run / shell
      -> script/build_and_run.sh
      -> xcodebuild
      -> KitMesh.app
      -> Persistence.loadRegistry
      -> 缺文件为空 v3 / 合法 v1/v2 保留迁移前证据并迁移 / 正常 v3 继续 / 受限恢复全窗口阻断
      -> Registry 投影 Project Scan Root 可用性
      -> HostProfile 提供五个 Personal Skill Root、逐路径归因与受管写入资格
      -> Git 先读取已接管检出事实 → 校验实际来源键 → 调和受管投影和索引
      -> Discovery 扫描 Personal + Project Scan Root
      -> Git 对其余候选检出执行 local-only inspection
      -> Identity 以 Git origin 规范化 Source Key，聚合 Skill、保留全部物理检出与 Personal/Project scope，并重验证来源映射
      -> Registry 读观察单槽；Eligibility 校验身份与新鲜度
      -> 新鲜成功观察触发 after-successful-check inspection 并按固定 precedence 裁决
      -> Registry durable 来源映射/观察单槽 + Audit best-effort 映射与 Check Run terminal 证据
      -> HostProfile 纯函数按规范化名称产生同名共存组/逐宿主诊断，并提供调用面能力矩阵
      -> Skill Read Model 发布全库同名共存组徽标和逐宿主诊断，Claude Code 阅读器诊断按工作区汇总
      -> Skill Read Model 发布逐态目录短语与需要处理 → 可更新 → 尚未检查 → 无需更新 → 仅本地
      -> 来源卡片按物理检出当次选择，单项更新走同一入口
      -> AppModel 占用唯一运行互斥，Runs 逐检出 fetch 重查；已最新、受阻与失败直接入结果
      -> AppModel 读取全部成员、宿主影响和既有正文，冻结合格项的精确 SHA 与刷新范围
      -> 取消消费本次确认并记录逐项 cancelled，旧观察须由成功检查重新解锁
      -> 确认只消费一次。每个检出轮到时重读身份与资格、重取同一 upstream 并复核正文与入口
      -> 仅按已确认 SHA 执行 ff-only，复核并发布逐项 Git 结果；失败后继续独立项
      -> 以完整期望集保留索引旧行，仅写已确认且复核成功的既有投影；批末一次完整扫描
      -> 原页分列 Git、投影、索引和扫描结果；post-verify 事实只在本轮使用
      -> WindowGroup + MenuBarExtra
      -> ContentView 按来源聚合已接管技能，「未接管」分组包含仅来源条目
      -> 我的 Skill → 公开 Git 预览 → 确认一条 Skill 和一个宿主或仅入库
      -> Git 同卷移动已确认检出 → Registry v3 原子登记所选目录和可选主张
      -> ManagedProjection 按已确认入口调和 → 只读扫描和磁盘回读 → 安装完成或待修复
      -> 技能索引 → 读取各宿主磁盘状态和已接管的按需主张 → 显式选择先保存，修复沿用偏好 → 调和目标专属根并读回
      -> 本地文件夹 → 扫描所选范围 → 单项登记原位置与目录锚点 → 重开后按相同锚点读取
      -> 行内接管预览 → 选定实际原件与单个宿主 → 普通接管复核目标并登记 → 限定调和，保留共享入口
          -> Magpie 一键接管 → 确认披露范围 → 库内原件复制并核对 → 官方 CLI 撤销已安装宿主分发 → 确认名单与空路径 → 限定安装并读回 → 登记并读回 → 逐技能进度持久化
      -> 批量设档 → 可见已接管技能、宿主默认档位与逐项覆盖 → 确认有效目标 → 限定调和或按退出合同撤回
      -> 技能名称 → 居中只读文件阅读器；MenuBarView 打开主窗口

## 当前模块

LIB-01 使用 AppModel 保存一次性来源确认。Git 通过同一非交互 runner 在 Application Support 暂存匿名 HTTPS 检出，确认后无覆盖地移入 `Sources`。Registry 只登记所选目录。安装限定实际来源、物理检出、宿主和入口，索引根据完整主张保留可核实的旧行。索引损失风险阻断整表替换。确认区可选 Magpie 库，AppModel 用 MagpieImport 的范围内事实补充已见入口的分发披露。普通启动、重扫和限定安装共用正文生成摘要判定。回读分开记录投影、索引和个人规则。隔离验收入口是 `python3 script/verify_lib01.py S1 --output .build/lib01-s1`，原生宿主新会话另行取证。

LIB-03 从 `AppModel.inspectInvocationSurface()` 发布本轮只读盘点。Discovery 提供原见路径，HostProfile 提供逐宿主归因、版本候选与同名诊断，ManagedProjection 核实磁盘产物与个人规则段，并为未见或未核实的登记路径保留预期宿主，LegacyResidue 提供宿主级历史线索和配置检查缺口。SkillReadModel 提供完整清单、交集筛选和按宿主及工作区判定的三项独立观测。筛选和详情共用安装判定。筛选、收录和索引观测共用当前工作区发现路径与宿主索引行的关联。同时保留同一 Claude Code 组的同范围歧义与跨范围遮蔽。界面接入和参数合同见 repo://KitMesh/AppModel/AGENTS.md「调用面盘点合同」。主窗 `SkillSourceList` 在行内次级菜单（`⋯`）开放「使用位置」，打开 `SkillSurfaceSheet` 并在关闭后恢复原行焦点。`SkillSurfaceSheet` 按所选范围展示本轮标题和详情。来源条目按本轮身份、登记或选中时入口已成的无身份缺口定位，来源不明条目按原见路径定位。选中时原见路径已成无身份缺口时，读模型按当前宿主、工作区和完整正文路径独立核实索引原行。详情沿原行关联同宿主的个人规则段及其消费者依据。有效节点保留自身安装、索引和观测证据。原选择无法定位时提示重新选择，见 repo://KitMesh/Views/AGENTS.md。

Antigravity 的旧 CLI 路由覆盖缺口由 HostProfile 按 AppModel 提供的个人扫描根派生，随宿主选择单独显示。来源不明安装的详情由 SkillReadModel 用原见路径定位本轮节点，标题和点名命令沿用该节点。

个人清单和安装归因按 HostProfile 的 Home 相对根判定宿主。项目清单按逐路由工作区保留宿主影响，同一路径可以属于多个工作区。

LIB-07 由一键接管处理 Magpie 管理的技能，取代被取代的逐个迁移预览与逐个交接界面。检测到 Magpie 管理的技能时列表顶部显示提示，设置页显示「接管其他工具的技能」；点击「一键接管」即授权本次披露的范围，替代逐个技能、逐个宿主的确认，用户全程不需要打开 Magpie 或 CC Switch。接管只处理本机已安装的 Claude Code、Codex、Pi、Antigravity。MagpieImport 提供范围内事实与原件证据；仅存在于 Magpie 库内的原件先复制到 KitMesh 管理的位置并核对哈希，再撤销旧分发。KitMesh 通过 Magpie 官方命令行执行撤销与恢复，不直接改写其数据文件；仍分发给未支持工具的技能保留在 Magpie 中且文件逐字节不变，不再分发给任何工具时才从 Magpie 移除。确认旧入口消失后，ManagedProjection 只向已撤销的空路径安装 KitMesh 投影并保存登记，默认档位为「按需搜索」，原来只能手动调用的技能保持「仅手动」。失败以技能为单位隔离，找不到原件的不接管并在结果中列出名称和原因。逐技能进度持久化，应用中途退出后重开可看出每个技能停在哪里并可继续或撤销；接管后可整批撤销恢复 Magpie 分发和原入口，备份位置在「操作记录」可查。交接事实用于卡片展示和复扫冲突提示。隔离回归覆盖撤销复核、再同步冲突与旧库离线对照，见 repo://KitMeshTests/MagpieHandoffE2ETests.swift。真实 Magpie 命令行行为与宿主新会话调用仍为 Unknown。

LIB-09 退出由 AppModel 串起同轮完整调用面盘点、确认复核、限定撤回和登记读回。ManagedProjection 持有每次撤回的计划及逐项结果。Registry 一次提交接管关系和旧主张差异。Persistence 在退出首写前核对已知登记字节，直接读盘核实本次落盘结果。AppModel 保留结果及实际差异重查。主窗 `ExitDisclosure` 在列表级呈现预览与结果，三个退出入口共用确认；真实窗口观察嵌入对应 S 场景，`testLIB09Window` 另验隔离宿主目录、焦点与零写。隔离验收见 repo://KitMeshTests/ExitScenarioTests.swift，`python3 script/verify_lib09.py S1` 至 `S13` 各选择一个 XCTest 并导出实际读回。

| Module | Owns | Does not own | Public interface | Depends on | Verification |
| --- | --- | --- | --- | --- | --- |
| KitMeshApp | 应用生命周期、自适应明暗主窗口、正式 AppIcon 与可着色状态栏窗口场景 | Skill 扫描、Git 状态、持久化 | macOS App 入口 | SwiftUI、AppKit、Assets.xcassets | `script/build_and_run.sh --verify` |
| ContentView / SkillSourceList / SettingsView | 极简来源分组列表（含四档菜单、已安装宿主 logo、行内/全部更新、公开 GitHub 头像、行内次级菜单、技能索引与命令行工具顶部提示、本机个人技能、只读项目分组与底部「需要处理」折叠区）、单输入框添加来源、设置页、一键接管入口与撤销、只读文件阅读、操作记录与受限恢复、少加载入口行与报表 | 状态裁决与 IO | SwiftUI `View`（`SkillSourceList.swift`、`ExposureControls.swift`、`ContentView.swift`、`LoadReportViews.swift`） | SwiftUI、AppKit、AppModel、DesignTokens | `SkillSourceListWindowE2ETests.swift`、`ControlPlaneE2ETests.swift`、`KitMeshTests.swift`、`LoadReportTests.swift` |
| MenuBarView | 状态栏窗口内的打开主窗口与退出动作 | 更新状态和后台调度 | SwiftUI `View` | SwiftUI、AppKit、DesignTokens | App build + launch |
| DesignTokens | app-owned 界面视觉令牌（品牌与系统明暗画布、间距、圆角、尺寸、字号、语义状态色、表面材质、按压反馈） | 业务状态裁决、ChunUI、IA 语义 | `DesignTokens` enum、`PressFeedbackButtonStyle` | SwiftUI | `KitMeshTests` 令牌不变量 |
| AppIdentity | 产品展示名、Bundle ID、主窗口 ID | 用户配置 | 静态常量 | Swift 标准库 | `KitMeshTests.testProductIdentity` |
| HostProfile | 四宿主标识、发现根、同名诊断、四档与受管写入资格 | 扫描、身份和 UI | `HostProfiles.personalSkillRoots()`、`hosts(for:scope:homeDirectory:)`、`HostVerificationStatus`、`NameCollisionEngine.groups(from:)` | Foundation | `DiscoveryPiRootsTests.swift`、`NameCollisionTests.swift` |
| ManagedProjection | 接管预览、受管投影与两种索引调和、项目技能本机调和（Pi 独占扩展+按项目索引、Codex `config.toml` 结构化合并写与单槽备份/漂移检测）、磁盘健康检查及逐宿主冲突报告 | 上游写入、项目目录写入、接管主张持久化 | `ProjectionReconciling`、`FileSystemProjectionReconciler`、`ProjectExposureReconciling`、`FileSystemProjectExposureReconciler` | HostProfile、Identity、Persistence 值类型 | `ManagedProjectionTests.swift`、`ControlPlaneE2ETests.swift`、`ProjectSkillsE2ETests.swift` |
| 技能索引 CLI | App 内置工具，只读打开当前目录内的常规文件 `index.json`，按关键词返回最多五条技能路径 | 宿主筛选、索引调和 | `Contents/MacOS/kitmesh-skill-search` | Darwin、Foundation、ManagedProjection 的 `SkillIndexRow` | `SkillSearchE2ETests.swift` |
| LegacyResidue | 旧残留报告、只读检查与 Pi 独占文件卸载 | 共享配置写入 | `LegacyResidueHandling`、`FileSystemLegacyResidueHandler` | HostProfile 值类型、Foundation | `LegacyResidueTests.swift` |
| MagpieImport | 所选旧库的盘点、范围内读取、原件证据与逐宿主入口事实，以及显式确认的单原件独立复制 | 原件裁决、预览状态、登记写入、旧库和宿主写入 | `MagpieImportReader.swift` 实现 `MagpieReading.read(root:scope:)`。范围读取归 `MagpieScopedDisk.swift`，入口取证归 `MagpieImportEntries.swift`，未支持宿主的默认目录证据归 `MagpieHostDirectories.swift`，原件证据归 `MagpieImportOriginals.swift` | HostProfile、Identity、Registry 与 Discovery 值类型、`SkillMarkdown` 根字段解析 | repo://KitMesh/MagpieImport/AGENTS.md |
| Discovery | Discovery Scan：遍历全部 Scan Root、发现入口标注；Project Scan Root 集中排除 `.git`、依赖与构建产物目录并设 10 层深度保险，denylist 命中记 Scan Issue 但仍为 complete，第 11 层截断记 Issue/partial；软链接解析、Canonical Path 去重防环、SKILL.md 解析校验（name 缺失/空白时回退安装目录名）与原文读取、Git 工作树根检测（`.git` 存在性）、复制投影内容指纹（SHA-256，fail closed）、受管标记与描述值类型 | 宿主规则与冲突诊断（归 HostProfile）、身份归因与指纹聚合（归 Identity）、Git 子进程 | `Discovery.personalSkillRoots`、`scanAll(personalRoots:projectRoots:)`、`scanPersonalRoots(_:)`、`scanProjectRoot(_:)`、`skillMarkdown(atCanonicalPath:)`、`contentFingerprint(ofSkillAtCanonicalPath:)` | Foundation、CryptoKit、HostProfile | `KitMeshTests/DiscoveryTests.swift`、`DiscoveryPiRootsTests.swift` |
| Identity | Skill Source Key 规范化、人工映射重验证、消费 HostProfile 归因并保留逐 Installation scope、按身份聚合、Skill Source Checkout、同一 remote 多检出及逐检出 Skill 成员清单（全部纯函数） | 宿主规则与冲突诊断、文件系统遍历、Git 调用、状态裁决与主张写入 | `SkillSourceKey.normalize(remoteURL:)`、`SkillDirectory.contents(from:homeDirectory:gitFactsByCheckoutPath:mappings:managedRecords:)`、`OriginalEvidence.swift` 的 `SkillDirectory.original(for:)` | Foundation、HostProfile/Discovery/Git/Persistence 值类型 | `KitMeshTests/IdentityTests.swift`、`AppModelTests.swift`、`OriginalEvidenceTests.swift` |
| Git | 唯一 Git 子进程 seam；非交互环境、timeout、exit/stderr 与锁冲突原语归一化；实时正交 Checkout Git Fact、单 upstream fetch、精确 SHA ff-only、在途进程尽力终止 | Checkout Git State、失败九类与 Eligible Update 裁决、检查/更新编排 | `GitInspecting.inspectCheckout(at:scope:)`、`GitExecuting.fetch(remote:upstreamRef:at:)`、`fastForward(to:at:)`、`terminateInFlight()` | Foundation、OS、本机 git | `KitMeshTests/GitEligibilityTests.swift` |
| Eligibility | 12 态固定 precedence、观察身份摘要匹配与 freshness 裁决（纯函数） | Git 调用、持久化、UI | `evaluate(facts:sourceKey:)`、`identityDigest(facts:sourceKey:)`、`observationMatchesIdentity`、`observationIsFresh` | Git/Identity/Persistence 值类型 | `KitMeshTests/GitEligibilityTests.swift`、`CheckRunTests.swift` |
| Registry | 扫描根、来源映射、逐检出观察的串行变更和接管记录、可见性主张及宿主索引偏好的持久化 | 物理 IO、宿主文件写入 | 扫描根和映射 CRUD、`recordCheckoutObservation(_:)`、`managedSkills()`、`visibilityClaims()`、`upsertManagedSkill`、`setVisibilityClaims` 与 `setIndexMode` | Persistence、Audit、Foundation | `RegistryTests.swift` |
| Persistence | Registry v3 与 Audit v1 物理 IO、主张校验、v1/v2 迁移与受限恢复、双 fsync 原子写、quarantine、外部修改检测 | 主张语义、宿主投影、Git 和扫描 | Registry load/save/reset、Audit load/append/clear | Foundation、Darwin、HostProfile | `PersistenceTests.swift` |
| Audit | 来源映射、Check Run terminal 与 Update Run started/success/cancelled/failed terminal 的窄 append 语义入口；写入/读取失败 fail-open；呈现投影派生（两段折叠、孤儿 interrupted-unknown、「历史不可用」） | 文件 IO、当前主张、恢复、执行许可 | `recordSourceMapping(...)`、`recordCheckRun(...)`、`recordUpdateStarted(...)`、`recordUpdateSucceeded(...)`、`recordUpdateCancelled(...)`、`recordUpdateFailed(...)`、`history()`、`clearHistory()`、`AuditPresentation.project(_:)` | Persistence、Foundation | `KitMeshTests/RegistryTests.swift`、`CheckRunTests.swift`、`AppModelTests.swift` |
| Runs | Check Run 编排；Update Run fetch 重查、精确计划、确认取消、漂移比对、ff-only、post-verify、九类失败归一化与 terminal 审计；run 瞬态 | Git/观察物理 IO、UI 投影、第二把互斥锁 | `CheckRunner.startCheck(scope:)`、`UpdateRunner.prepareUpdate(request:)`、`cancelPrepared(_:)`、`executeConfirmed(_:)` | Git、Eligibility、Registry、Audit | `KitMeshTests/CheckRunTests.swift` |
| AppModel | @MainActor composition root，发布发现、接管、改档和退出预览、一键接管编排（原件复制核对、官方 CLI 撤销、逐技能进度持久化与撤销）与本地登记编排（本轮内存态）、宿主档位、索引选择与磁盘健康度、投影冲突、旧残留和运行结果，编排互斥检查、更新与调和；LoadReport 计算少加载，StartupScanner 只读扫描 Claude/Codex/Pi 会话启动，LoadHistory 存用法快照 load-history.json | 业务裁决与物理 IO | 启动/重扫、接管、切档、退出、卸载、文件阅读、检查/更新、映射、扫描根和审计 intent | Discovery、Identity、HostProfile、ManagedProjection、LegacyResidue、Registry、Git、Eligibility、Runs、Audit | `AppModelTests.swift`、`AppModelCollisionTests.swift` |
| build_and_run.sh | kill、build、launch、进程验证 | 签名、公证、发布 | `run|--debug|--logs|--telemetry|--verify` | `xcodebuild`、macOS CLI | `--verify` |

## 产品不变量

- Skill Source 的原件由 Git 仓库或用户明确指定的本地非 Git 目录维护。Skill Installation 是宿主入口。
- LIB-08 库内原件的复制在一键接管内完成：复制到 KitMesh 管理的位置并核对哈希一致后才撤销旧分发；不再分发给任何工具时才经官方命令行从 Magpie 移除，其他情形旧库保留。新目录身份由 AppRegistry 登记，逐宿主复用 LIB-07 的实物、归属与撤销复核。
- 只有 Checkout Git State 为 update-available 的 Skill Source Checkout 才允许更新：inspection 成功、upstream 身份与 Skill Source Key 一致、无兄弟 worktree 冲突、严格干净、存在成功检查结果且 behind-only。每次快进只作用于一份明确选定的物理检出。同来源的不同 clone 与 worktree 各自入选，在同一批次确认后独立执行。
- 其余 11 个 Checkout Git State（inspection-failed、no-remote、detached、no-upstream、upstream-mismatch、sibling-conflict、check-unknown、dirty、diverged、ahead-only、up-to-date），以及 Unattributed Installation、失效映射与不完整 Scan Result，必须 fail closed，各配人工恢复方向；同一 Skill Source Key 下其他检出的状态本身不阻断更新。
- 同名诊断以规范化 frontmatter 名称聚合，缺失时用安装目录名。诊断独立于 Skill Identity 与更新资格。Claude Code 的同名个人安装遮蔽项目安装，同范围的不同目标报告歧义共存。Codex、Pi、Antigravity 报告歧义共存。个人 `~/.agents/skills` 由 Codex、Pi、Antigravity 共读，项目 `.agents/skills` 由 Codex 与 Antigravity 共读。
- KitMesh 不直接覆盖未知所有权的安装目录。
- UI、缓存、日志和 App Registry 均不能成为 Skill 内容或 Git 状态的第二真相；Checkout Git State 由实时 Git Fact 确定性派生，上次观察结果不充当当前 Git 事实。
- 审计证据（Audit Evidence）是 append-only 历史证据集合，只记录用户发起的 Update Run、Check Run 与来源映射维护动作及其终态结果；它永不充当当前 Git 状态、Eligible Update、Checkout Observation freshness、执行许可、自动恢复、自动重试或回滚依据（repo://docs/adr/0007-audit-evidence-and-recovery-presentation.md）。
- App Registry v3 持有扫描范围、来源映射、观察槽、接管记录、可见性主张和逐宿主索引模式。可见性主张接受四个已验证宿主。Antigravity 的按需投影、索引和个人受管短规则由 ManagedProjection 调和。AppModel 返回所选宿主请求的规则与索引观测。发起选择的面板独占结果。迁移、所有权和旧残留退出以 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md 为准。
- 人工来源映射是对文件系统与 Git 事实的主张：每次完整 Discovery Scan 重验证，事实优先；失效不静默删除，只能由用户显式删除。
- Update Run 瞬态不持久。每份检出独立绑定确认时的完整目标 SHA，执行前重取同一 upstream，按目标执行 ff-only。命令成功后核实 HEAD、工作树、身份、上游和 Git 状态。退出中断后续派发，启动按磁盘恢复显示。九类失败保留人工恢复方向。
- 批末只刷新已确认且复核成功的既有受管投影，随后执行一次完整扫描。旧正文触发保护时保留文件与可核实的旧索引行。索引或扫描失败独立于 Git 结果。未受管复制安装、未选检出、失败和跳过项留在原位。
- LIB-10 验收入口见 repo://KitMeshTests/UpdateBatchE2ETests.swift。批量确认、互斥、部分成功和批末调和由 repo://docs/adr/0013-batch-update-confirmation-and-reconciliation.md 定义。

## 明确未实现

- `SKILL.md` frontmatter 的完整 Agent Skills 规范校验（name/description 字段违规标注）。
- 签名、公证与发布。

## 验证

``bash
xcodebuild test \
  -project KitMesh.xcodeproj \
  -scheme KitMesh \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  CODE_SIGNING_ALLOWED=NO

./script/build_and_run.sh --verify
``

`.github/workflows/ci.yml` 已配置相同测试入口。已读回的通过证据是 head `7807b98e6740f14ffbc248a30c06cd62b89b4822`、CI run `50732504330`，执行 388 项测试且 0 失败；当前 main head `6a80083caaf4b7f31a25b9bfa115eb7da1b43066` 的 CI run `50780158346` 仍排队，后续提交按对应 head 读回。Comment lint 与 Hygiene 的结果同样按对应提交读取。

## PROTOCOL

产品意图变化时先更新 repo://docs/product/vision.md。根合同变化时同步更新 repo://GLOSSARY.md、repo://AGENTS.md 与命中模块的 L2-L6 合同。难回退且存在真实取舍的决定才写 accepted ADR。
