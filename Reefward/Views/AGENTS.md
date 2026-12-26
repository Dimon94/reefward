# Views 模块合同（L2）

主窗口通过 AppModel 浏览、接管和调控技能。Skill Read Model 提供身份、安装、检出与宿主事实。视图持有筛选、展开和阅读状态。磁盘、Git 和 Registry 的操作由 AppModel 编排。被取代的逐个 Magpie 迁移界面（`MagpiePreview*.swift`、`MagpieHandoffSheet.swift`、`MagpieExportPanel.swift`）已随 #142 一键接管移除。

## `ContentView.swift` 文件合同（L3）

主窗口承载分组卡片、阅读器、扫描范围/设置页（含「接管其他工具的技能」Magpie 与 CC Switch 双行及「项目里的技能」）、技能索引、来源绑定、更新和操作记录（含一键接管备份位置）。设置页仅在工具无待接管技能且无活跃账本时隐藏对应操作按钮。更新 sheet 绑定 AppModel 当前确认。受限恢复占据全窗口，退出交给 `AppModel.requestQuit()`。

## `AntigravityRequestObserverView.swift` 文件合同（L3）

供 `ContentView.swift` 的技能索引面板与 `SkillSurfaceSheet.swift` 复用的 Antigravity 会话记录只读观测视图。经 `.fileImporter` 选择记录并以每次独立 UUID 驱动 `.task(id:)`，在读取前后配对调用 `startAccessingSecurityScopedResource()` 与 `stopAccessingSecurityScopedResource()`，调用 `AppModel.inspectAntigravityRequestResult(at:)` 并在写回结果前检查 `Task.isCancelled`。通过显式参数适配标题、空态与加载文案、请求时间、完整路径或文件名以及底部说明；`resetKey` 变化或宿主面板关闭时立即清空状态并取消进行中的读取。

## `SkillSourceList.swift` 文件合同（L3）

按来源分组列出技能，在行内改档。来源行显示公开 GitHub 所有者头像或首字母徽章。只渲染 AppModel 投影，不另存档位。未接管技能按发现到的入口显示，被宿主读取即「常驻自动」。启用的宿主档位不一致时显示「不一致」，停用的宿主不计入。共用入口先在行内问一次。由 Magpie 或 CC Switch 分发的技能在列表顶部和设置页按工具提供「一键接管」（含进度、中断恢复「继续接管 / 撤销」与完成后的「撤销」toast）。缺少 Apple 命令行工具或已安装宿主技能索引异常时在顶部提示并提供安装或修复。本机个人技能目录中的无来源技能自动列出，支持绑定来源；每行次级菜单（`⋯`）提供查看内容、使用位置（打开 `SkillSurfaceSheet`，关闭后恢复原行焦点）与移除。失效映射、无身份入口缺口、读取问题与旧版残留仅在非空时收于底部「需要处理」折叠区。

## `LoadReportViews.swift` 文件合同（L3）

- 「少加载」入口行在近 30 天无数据时隐藏，不留占位。点开报表 sheet，展示合计、比例、每天柱图和每个 AI 的每次启动加载；档位菜单标出每档占用。视图只渲染 AppModel 投影，不自行读取会话或快照。

## `ExitDisclosure.swift` 文件合同（L3）

按 `exitPhase` 呈现退出预览、执行中、待处理和结果，不持有业务事实。预览按宿主一行汇总撤回、保留与阻断，完整路径在展开区可复制；列 `impact.scope.affected` 的全部关联入口与读者，不受列表筛选裁剪。仅实际所见计入入口数，预期宿主和不同项目工作区分别披露。读者按登记、实物目标、实际身份与可达依据分为自有未选入口、断链、同名副本、版本候选和已确认独立入口；只有已确认独立入口计入「仍可能调用」，候选单列且不计安装。停用说明仍接管与未选宿主档位；失联解除前写明失去的原件定位、自动维护和独立旧入口后果；旧授权分列将结束与保持。取消、重查、确认只调用 `cancelExit()`、`recheckExit()`、`confirmExit()`。结果按 `registration` 一句话说明：普通解除点名技能且原件已保留，失联解除写原件仍失联；已撤受管入口但仍有独立入口时提示可能仍被调用，不报实际生效。旧授权警告只依据 `report.handoffsMayStillRun`。残留、恢复动作与失联定位直接显示，档位、逐项撤回、读者、Pi 等宿主级旧线索和三项独立观测收在一个「详情」里。路径可选中、可复制。出现时读屏焦点落到标题；取消或关闭后焦点回到发起控件，Esc 等同取消或关闭。

## `SkillSurfaceSheet.swift` 文件合同（L3）

技能使用检查弹窗在打开和「重查」时调用 `inspectInvocationSurface()`，关闭即取消重查。详情重查与 AppModel 使用同一盘点准入。互斥占用期间打开详情，仍打开的面板在可盘点时自动重查一次。关闭面板即取消等待和该面板的只读盘点。以所选宿主、工作区和选中时的原见路径读取 `surface(for:selectedPaths:in:)`。首屏采用与 #139 一致的极简白话结构：顶部展示技能名与「使用检查」、AI 宿主与检查范围切换及「重查 / 关闭」；核心状态卡展示一句话大白话结论（可用 / 重复安装或冲突 / 尚未安装 / 检查受阻）与大号一键复制调用命令芯片（实际名称未核实时只标「命令格式」并提示先核对真实技能名，不提供复制）；仅在存在真实问题时展示白话提醒与下一步建议（含可复制路径）；精简摘要卡片仅展示「生效范围」「当前用法」「当前状态」三个自然语言维度，不在首屏默认展开工程术语表和观测矩阵。底层排错真相（宿主程序、有效安装、可见性主张、磁盘收录、原路径收录、原件、三项独立宿主观测、实际入口与软链接去向、逐宿主影响与归属依据、登记的预期路径、检查受阻路径、同名入口、宿主级旧线索与 Antigravity 选定会话记录观测）全部收纳在默认折叠的「查看技术详情」区域中，按需展开可读可复制。盘点不完整且无关联入口时，按 fail-close 报告「检查受阻，暂时无法确认是否可用」，展开技术详情后逐范围列出当前范围的无身份缺口与指引。本面板不写磁盘、不调和、不接管。

逐入口复核提示紧跟宿主影响和分发归属。共享链接、实际故障和项目副本优先用各自的提示。多个同名诊断引用同一待复核入口时，完整提示只显示一次，其余引用保留路径。切回个人范围时，项目路径与提示一起退出。问题摘要只保留既有问题与恢复提示。窗口验收见 repo://ReefwardTests/SkillSurfaceRepairWindowE2ETests.swift、repo://ReefwardTests/SkillSurfaceProjectCopyWindowE2ETests.swift、repo://ReefwardTests/SkillSurfaceDetailGapsWindowE2ETests.swift 和 repo://ReefwardTests/SkillSurfacePartialGapWindowE2ETests.swift。

调用面标题随本轮读模型更新。带来源的条目按 Skill Identity 查本轮发现和登记，原件失联时仍显示登记与诊断；选中时的安装入口在本轮变为无身份缺口时保留详情，显示盘点不完整与缺口。来源不明的详情记住选中时盘点的原见路径，涵盖普通项目正文及只有版本候选的入口。以当前唯一匹配节点刷新标题和详情，关闭时用该节点恢复原行焦点。选中时的原见路径变为无身份缺口时，按当前宿主与工作区展示精确匹配的磁盘索引原行。原行关联的个人规则段在入口区提供归属、冲突、恢复及其他消费者依据。缺段沿用预期路径区。节点仍可定位时，状态区单列「原路径收录」，当前节点的安装、磁盘收录、点名命令及观测各自沿用当前证据。仅剩原路径缺口时，状态区的磁盘收录指该原路径，安装和三项会话观测保持 Unknown，关闭后无对应行焦点。节点和原路径缺口都无法定位时，提示关闭后重新选择。停用后专属路径已无实物的登记投影单列「登记的预期路径 · 未见实物」，不计入口数、消费者或可达；启用中专属目录缺失的登记投影同列此区，标「登记路径缺失」并保留恢复方向，问题摘要同步列出，不写成停用。按需宿主缺受管规则段时，规则文件路径同列此区，标「缺受管规则段」，逐条显示规则文件、索引入口和当前索引行依据及恢复方向，问题摘要同步列出，不计入口、消费者或可达，不写成文件丢失或停用；恢复段后重查即清除。父路径不是普通目录时，其下登记投影与规则段不进「登记的预期路径」，另列「检查受阻 · 其下路径未核实」，按实际父路径分组显示宿主、未核实子项完整路径，问题摘要标「检查受阻」并给出父路径与恢复方向，不计入口、消费者或可达，不写成缺件或停用；恢复目录后重查即清除。只带预期宿主的路径按盘点原因呈现，无法核实但未确认缺失的路径标「登记路径未核实」。仍有有效入口时，选中时原见路径中已成无身份缺口的路径按当前范围另列「选中时所见路径已成无身份缺口 · 不计入口」，显示逐宿主影响与恢复方向，问题摘要标「无身份缺口」，不计入口、消费者或身份。所选工作区在重查后消失时，范围菜单保留一个「范围已消失 · 目录名」项承接当前选择，并说明结果仍按该范围计算，改选后此项消失。点名命令仍以当前宿主和工作区的已核实名称生成。来源改名与只读盘点的主窗验收见 repo://ReefwardTests/InvocationRepairE2ETests.swift。

`SkillSurfaceResults.swift` 展示详情的结论、磁盘事实和三项观测。冲突格显示 Unknown 和复核提示，同格展示合格会话的目标和依据，结论保留已核实的偏差。仅手动项仍在有效索引中时，结论说明索引发现风险，并指向该宿主的「技能索引」。问题摘要用可区分的短路径定位入口与索引行，同尾路径逐段延长至可区分，比对集合取同屏入口、预期路径与无身份缺口的完整路径；列表身份取完整路径，索引行另带行目标，多宿主索引行指向同一目标时摘要另标各自宿主，分发方冲突另带宿主。同名问题摘要按组名、诊断及其范围区分，多条诊断各自显示组名。无按需项时的索引未生成以中性事实呈现。索引故障报收录未知，提供实际路径供复制。父路径受阻时指向该父路径并提示恢复目录后重查。其余索引故障指向「技能索引」及返回重查。

Antigravity 的项目与个人范围都含个人盘点。存在未覆盖个人旧路由时，首屏结论写暂时无法确认是否可用，状态写待核对。提醒单列 Antigravity CLI 的这些路由，显示影响 Unknown，并指引在原工具核对配置和实际目标。项目入口照其实际路径展示 App 或 ACP 版本候选。

结论区按所选宿主显示旧配置检查失败，提供可复制的完整路径、原因和恢复方向。成功读取的旧配置线索显示在宿主级线索区。重查以本轮结果替换缺口。

## `SkillFileReader.swift` 文件合同（L3）

阅读器按所选身份调用 `skillFiles(for:)` 和 `readSkillFile(named:for:)`。以两列呈现 SKILL.md 文件头、完整来源与逐检出摘要，以排版正文呈现 Markdown。文件选择、复制路径与 Finder 使用同一份文件投影。维护详情提供安装位置、同名诊断、映射删除与逐检出事实。Claude Code 同名诊断由读模型按实际工作区汇总。徽标显示全库同名成员数。

## `DesignTokens.swift` 文件合同（L3）

统一品牌、间距、圆角、尺寸、字形、状态色和按压反馈。窗口跟随系统明暗外观。

## `MenuBarView.swift` 文件合同（L3）

状态栏提供打开主窗口和退出动作。

实际窗口验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testMainWindowSharedTakeoverAndHostControls` 与 repo://ReefwardTests/SkillSurfaceWindowE2ETests.swift。改档同步期间打开调用面和登记原件索引行的窗口验收见 repo://ReefwardTests/SkillSurfaceInspectionWindowE2ETests.swift。阅读器跨工作区同名诊断、未接管分组及来源筛选见 repo://ReefwardTests/SkillSurfaceRepairWindowE2ETests.swift。主题与恢复入口见 repo://ReefwardTests/ReefwardTests.swift。一键接管验收见 repo://ReefwardTests/MagpieOneClickTakeoverE2ETests.swift 与 repo://ReefwardTests/CCSwitchOneClickTakeoverE2ETests.swift。主窗退出验收见 repo://ReefwardTests/ExitWindowTests.swift 的 `testLIB09Window`。

## 公开 Git 首装

- `ContentView.swift` 的空库和工具栏打开同一公开仓库预览。每次选择一条 Skill 和一个宿主或仅入库。确认区披露目标、旧入口、原件与版本。待修复状态分报投影、索引和个人规则。所保留原件可从库行重新安装。
- 确认区有旧入口时显示「核对 Magpie 分发…」。同一目录选择器允许另选库，AppModel 发布逐入口披露和读取结果。

## `UpdateDisclosure.swift` 文件合同（L3）

来源卡片逐物理检出选择或直接核对单项。同源的已接管和未接管技能共用一张卡片。筛选保留选择并提示未显示数量。确认只计合格项，默认披露新提交数、技能、宿主和保留原因。完整 SHA、入口路径和恢复步骤按需展开。取消与 Esc 走同一个确认 UUID。结果回到原页，逐项显示 Git 状态，单列投影、索引和扫描。宿主实际调用缺证标为 Unknown。

## 本地入库、接管和批量设档

「添加来源」选择本地文件夹后沿用单技能预览。接管行同时披露原件、一个宿主及旧入口的读者和归属。批量选择只作用于可见的已接管行，隐藏项在选择栏提示。设置面板预览每个技能与宿主的最终档位、规则和撤回路径，再应用合格项。

## 一键接管

`ContentView.swift` 的设置页（「接管其他工具的技能」）与 `SkillSourceList.swift` 顶部提示条复用 `AppModel` 的一键接管状态机，执行后通过底部 toast 报告结果并支持整批撤销，备份位置可在「操作记录」中查看。

## `ProjectSkillCard.swift` 文件合同（L3）

按项目列出技能，在项目行或技能行改本机档位，只有一个技能的项目合成一行。`SkillSourceList.swift` 顶部提供「个人 / 项目」切换，搜索时两层分组显示，同名技能不合并。没有个人技能而有项目技能时自动停在「项目」，页签高亮同步。宿主项目记录的读取说明显示在「项目」顶部。不支持的宿主与档位显示原因，不提供控制。验收见 repo://ReefwardTests/ProjectSkillsE2ETests.swift 与 repo://ReefwardTests/SkillSourceListWindowE2ETests.swift。
