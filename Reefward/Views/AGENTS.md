# Views 模块合同（L2）

主窗口通过 AppModel 浏览、接管和调控技能。Skill Read Model 提供身份、安装、检出与宿主事实。视图持有选择、展开和阅读状态。磁盘、Git 和 Registry 的操作由 AppModel 编排。

## `ContentView.swift` 文件合同（L3）

主窗口承载分组卡片、阅读器、扫描范围、技能索引、来源绑定、更新和最近活动。「技能索引」位于扫描范围与最近活动之间，同窗展示逐宿主磁盘健康度与动作。Antigravity 单独展示所选会话的请求观测。发起选择的面板拥有结果，关闭时释放。点击「完成」保留列表与搜索。更新入口绑定用户选定的检出，确认页展示精确版本与受影响的技能。受限恢复占据全窗口，退出交给 `AppModel.requestQuit()`。

## `SkillCards.swift` 文件合同（L3）

搜索、来源、宿主与状态筛选组成一个 `LibraryFilter`，列表只显示 `matches(_:)` 返回的行；状态在所选宿主内取交集，筛选栏显示匹配数与总数并可一键清空。顶部计数覆盖完整集合。已接管技能按来源聚合，逐检出显示更新资格；未接管技能按身份或来源不明的安装组呈现。点击名称打开阅读器；每行另有「调用面」入口打开 `SkillSurfaceSheet`，关闭后保留筛选并把焦点还给原行入口。来源不明的复制安装可按路径选定并绑定来源。

行内接管确认逐项展示 `pendingTakeoverPreview` 的目标档位、路径与旧链接影响。取消只调用 `cancelTakeover()`。已接管行按读模型显示逐宿主档位、冲突与恢复路径。点击档位统一设置已验证宿主，点击宿主可单独设置。缺项显示「启用」。首次为 Antigravity 保存按需档位前，行内披露规则路径、指引与撤销方式。上游缺失或异源时禁用改档，显示对应原因与重试入口。旧版维护条仅在收到残留报告或操作错误时出现。

## `SkillSurfaceSheet.swift` 文件合同（L3）

调用面详情在打开和「重查」时调用 `inspectInvocationSurface()`，以所选宿主与工作区构造 `SurfaceScope` 读取 `surface(for:in:observations:)`。分列已发现、已安装（仅 confirmed）、可见性主张、磁盘收录和三项独立观测；索引不可读只显示未知与下一步。点名命令与路径只供复制，不执行。入口与影响逐路径列实际目标、范围与逐宿主归属依据，所选宿主与未选消费者分开，候选版本不计安装。宿主级旧线索单列，不归属单个技能。Antigravity 选定记录经 `inspectAntigravityRequestResult(at:)` 只解释规则与裁剪，失败显示原因且不沿用旧记录；切换宿主、工作区或关闭即释放。本面板不写磁盘、不调和、不接管。

## `SkillFileReader.swift` 文件合同（L3）

阅读器按所选身份调用 `skillFiles(for:)` 和 `readSkillFile(named:for:)`。以两列呈现 SKILL.md 文件头、完整来源与逐检出摘要，以排版正文呈现 Markdown。文件选择、复制路径与 Finder 使用同一份文件投影。维护详情提供安装位置、同名诊断、映射删除与逐检出事实。

## `DesignTokens.swift` 文件合同（L3）

统一品牌、间距、圆角、尺寸、字形、状态色和按压反馈。窗口跟随系统明暗外观。

## `MenuBarView.swift` 文件合同（L3）

状态栏提供打开主窗口和退出动作。

实际窗口验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testMainWindowSharedTakeoverAndHostControls` 与 repo://ReefwardTests/SkillSurfaceWindowE2ETests.swift。主题与恢复入口见 repo://ReefwardTests/ReefwardTests.swift。
