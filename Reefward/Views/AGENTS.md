# Views 模块合同（L2）

主窗口通过 AppModel 浏览、接管和调控技能。Skill Read Model 提供身份、安装、检出与宿主事实。视图持有选择、展开和阅读状态。磁盘、Git 和 Registry 的操作由 AppModel 编排。

## `ContentView.swift` 文件合同（L3）

主窗口承载分组卡片、阅读器、扫描范围、技能索引、来源绑定、更新和最近活动。「技能索引」位于扫描范围与最近活动之间，同窗展示逐宿主磁盘健康度与动作。Antigravity 单独展示所选请求的规则与裁剪观测，读取失败时显示原因。发起选择的面板拥有结果，关闭时释放。点击「完成」保留列表与搜索。更新入口绑定用户选定的检出，确认页展示精确版本与受影响的技能。受限恢复占据全窗口，退出交给 `AppModel.requestQuit()`。

## `SkillCards.swift` 文件合同（L3）

搜索、来源、宿主与状态筛选组成一个 `LibraryFilter`，列表只显示 `matches(_:)` 返回的技能行。来源菜单和已接管分组共用读模型的来源标题，唯一检出失联时仍可选择已登记来源。状态在所选宿主内取交集，匹配数与总数采用相同技能行口径；仅筛选生效时显示匹配数与「清空筛选」。失效映射与无身份入口缺口独立显示。已接管技能按来源聚合，逐检出显示更新资格和旧入口影响；未接管技能按身份或来源不明的安装组呈现。点击名称打开阅读器。每行「调用面」按当前宿主开启 `SkillSurfaceSheet`；旧入口提示的「查看」直接以残留宿主开启同一面板。关闭后保留筛选和原行焦点。来源不明的复制安装可按路径选定并绑定来源。

行内接管确认逐项展示 `pendingTakeoverPreview` 的目标档位、路径与旧链接影响。取消只调用 `cancelTakeover()`。已接管行按读模型显示逐宿主档位、冲突与恢复路径。点击档位统一设置已验证宿主，点击宿主可单独设置。缺项显示「启用」。首次为 Antigravity 保存按需档位前，行内披露规则路径、指引与撤销方式。上游缺失或异源时禁用改档，显示对应原因与重试入口。旧版维护条仅在收到残留报告或操作错误时出现。

已接管行、接管确认与宿主档位控件在 `SkillCardControls.swift`，由列表传入原阅读和调用面入口。

## `SkillSurfaceSheet.swift` 文件合同（L3）

调用面详情在打开和「重查」时调用 `inspectInvocationSurface()`，关闭即取消重查。详情重查与 AppModel 使用同一盘点准入。互斥占用期间打开详情，仍打开的面板在可盘点时自动重查一次。关闭面板即取消等待和该面板的只读盘点。以所选宿主与工作区读取 `surface(for:in:observations:)`。首屏结论回答所选宿主与范围是否有已确认入口、逐项问题与紧邻恢复、下一步点名命令。实际名称未核实时只标「命令格式」并提示先核对真实技能名，不提供复制，原生点名复核也不引导照输占位符。完整扫描未发现已确认安装时，首行按当前宿主与范围报告未发现安装；该宿主有版本候选时提示待核实。状态区分列宿主程序、有效安装、可见性主张、磁盘收录、原件和三项独立观测。完整路径、归属依据与发现位置收在一层 `DisclosureGroup`，默认显示简短路径与消费者摘要。每格显示档位期望和缺证时的复核动作。入口与影响逐路径列实际目标、登记锚点与逐宿主依据，并按当前范围显示同名诊断。独立同名目标保留各自的逐宿主影响与依据。候选版本不计安装。点名命令与路径供复制。缺正文时可展开实际索引行并复制完整目标路径。宿主级旧线索单列。Antigravity 选定记录经 `inspectAntigravityRequestResult(at:)` 解释规则与裁剪，失败显示原因；切换范围或关闭即释放。本面板不写磁盘、不调和、不接管。

`SkillSurfaceResults.swift` 展示详情的结论、磁盘事实和三项观测。冲突格显示 Unknown 和复核提示，同格展示合格会话的目标和依据，结论保留已核实的偏差。仅手动项仍在有效索引中时，结论说明索引发现风险，并指向该宿主的「技能索引」。无按需项时的索引未生成以中性事实呈现。索引故障仅报收录未知，提供实际路径供复制，并指向已有「技能索引」及返回重查。

## `SkillFileReader.swift` 文件合同（L3）

阅读器按所选身份调用 `skillFiles(for:)` 和 `readSkillFile(named:for:)`。以两列呈现 SKILL.md 文件头、完整来源与逐检出摘要，以排版正文呈现 Markdown。文件选择、复制路径与 Finder 使用同一份文件投影。维护详情提供安装位置、同名诊断、映射删除与逐检出事实。

## `DesignTokens.swift` 文件合同（L3）

统一品牌、间距、圆角、尺寸、字形、状态色和按压反馈。窗口跟随系统明暗外观。

## `MenuBarView.swift` 文件合同（L3）

状态栏提供打开主窗口和退出动作。

实际窗口验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testMainWindowSharedTakeoverAndHostControls` 与 repo://ReefwardTests/SkillSurfaceWindowE2ETests.swift。改档同步期间打开调用面和登记原件索引行的窗口验收见 repo://ReefwardTests/SkillSurfaceInspectionWindowE2ETests.swift。主题与恢复入口见 repo://ReefwardTests/ReefwardTests.swift。
