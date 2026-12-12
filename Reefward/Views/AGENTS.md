# Views 模块合同（L2）

主窗口通过 AppModel 浏览、接管和调控技能。Skill Read Model 提供身份、安装、检出与宿主事实。视图持有选择、展开和阅读状态。磁盘、Git 和 Registry 的操作由 AppModel 编排。

## `ContentView.swift` 文件合同（L3）

主窗口承载分组卡片、阅读器、扫描范围、技能索引、来源绑定、更新和最近活动。「技能索引」位于扫描范围与最近活动之间，同窗展示逐宿主磁盘健康度与动作。Antigravity 单独展示所选请求的规则与裁剪观测，读取失败时显示原因。发起选择的面板拥有结果，关闭时释放。点击「完成」保留列表与搜索。更新入口绑定用户选定的检出，确认页展示精确版本与受影响的技能。受限恢复占据全窗口，退出交给 `AppModel.requestQuit()`。

## `SkillCards.swift` 文件合同（L3）

搜索、来源、宿主与状态筛选组成一个 `LibraryFilter`，列表只显示 `matches(_:)` 返回的技能行。状态在所选宿主内取交集，匹配数与总数采用相同技能行口径。失效映射与无身份入口缺口独立显示。已接管技能按来源聚合，逐检出显示更新资格和旧入口影响；未接管技能按身份或来源不明的安装组呈现。点击名称打开阅读器。每行「调用面」按当前宿主开启 `SkillSurfaceSheet`，关闭后保留筛选和原行焦点。来源不明的复制安装可按路径选定并绑定来源。

行内接管确认逐项展示 `pendingTakeoverPreview` 的目标档位、路径与旧链接影响。取消只调用 `cancelTakeover()`。已接管行按读模型显示逐宿主档位、冲突与恢复路径。点击档位统一设置已验证宿主，点击宿主可单独设置。缺项显示「启用」。首次为 Antigravity 保存按需档位前，行内披露规则路径、指引与撤销方式。上游缺失或异源时禁用改档，显示对应原因与重试入口。宿主芯片与单宿主「停用」档位走 `.disable(host)`，统一「停用」走 `.disableAll`，「解除管理…」走 `.release`；三者都先经 `previewExit` 在列表顶部展示 `ExitDisclosure`，取消或关闭后焦点回到各自发起控件，统一停用回统一「停用」；其他档位与首次短规则披露沿用原入口。解除入口只受在途运行约束，原件失联时仍可操作。旧版维护条仅在收到残留报告或操作错误时出现。

## `ExitDisclosure.swift` 文件合同（L3）

按 `exitPhase` 呈现退出预览、执行中、待处理和结果，不持有业务事实。预览按宿主一行汇总撤回、保留与阻断，完整路径在展开区可复制；列 `impact.scope.affected` 的全部关联入口与读者，不受列表筛选裁剪。读者按登记、实物目标、实际身份与可达依据分为自有未选入口、断链、同名副本、版本候选和已确认独立入口；只有已确认独立入口计入「仍可能调用」，候选单列且不计安装。停用说明仍接管与未选宿主档位；失联解除前写明失去的原件定位、自动维护和独立旧入口后果；旧授权分列将结束与保持。取消、重查、确认只调用 `cancelExit()`、`recheckExit()`、`confirmExit()`。结果按 `registration` 一句话说明：普通解除点名技能且原件已保留，失联解除写原件仍失联；已撤受管入口但仍有独立入口时提示可能仍被调用，不报实际生效。旧授权警告只依据 `report.handoffsMayStillRun`。残留、恢复动作与失联定位直接显示，档位、逐项撤回、读者、Pi 等宿主级旧线索和三项独立观测收在一个「详情」里。路径可选中、可复制。出现时读屏焦点落到标题；取消或关闭后焦点回到发起控件，Esc 等同取消或关闭。

## `SkillSurfaceSheet.swift` 文件合同（L3）

调用面详情在打开和「重查」时调用 `inspectInvocationSurface()`，关闭即取消重查。以所选宿主与工作区读取 `surface(for:in:observations:)`。分列已发现、宿主程序、有效安装、可见性主张、磁盘收录和三项独立观测。每格显示档位期望和缺证时的复核动作。入口与影响逐路径列实际目标、登记锚点与逐宿主依据，并按当前范围显示同名诊断。候选版本不计安装。点名命令与路径供复制。宿主级旧线索单列。Antigravity 选定记录经 `inspectAntigravityRequestResult(at:)` 解释规则与裁剪，失败显示原因；切换范围或关闭即释放。本面板不写磁盘、不调和、不接管。

## `SkillFileReader.swift` 文件合同（L3）

阅读器按所选身份调用 `skillFiles(for:)` 和 `readSkillFile(named:for:)`。以两列呈现 SKILL.md 文件头、完整来源与逐检出摘要，以排版正文呈现 Markdown。文件选择、复制路径与 Finder 使用同一份文件投影。维护详情提供安装位置、同名诊断、映射删除与逐检出事实。

## `DesignTokens.swift` 文件合同（L3）

统一品牌、间距、圆角、尺寸、字形、状态色和按压反馈。窗口跟随系统明暗外观。

## `MenuBarView.swift` 文件合同（L3）

状态栏提供打开主窗口和退出动作。

实际窗口验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testMainWindowSharedTakeoverAndHostControls`、repo://ReefwardTests/ExitWindowTests.swift 的 `testLIB09Window` 与 repo://ReefwardTests/SkillSurfaceWindowE2ETests.swift。主题与恢复入口见 repo://ReefwardTests/ReefwardTests.swift。
