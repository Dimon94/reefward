# Views 模块合同（L2）

主窗口通过 AppModel 浏览、接管和调控技能。Skill Read Model 提供身份、安装、检出与宿主事实。视图持有选择、展开和阅读状态。磁盘、Git 和 Registry 的操作由 AppModel 编排。

## `MagpiePreview.swift` 文件合同（L3）

预览从顶部「添加来源 → 预览 Magpie 迁移…」打开主窗口 sheet。预览页头显示库名、计数、只读状态、重核和关闭。读取失败提供另选目录和关闭。四宿主列报告是否检测到配置目录。重核或另选时清空搜索与详情。空库、全部记录不可读、读取错误与筛选空结果各有说明与恢复入口。全部交互经 `AppModel.previewMagpie(_:)`。

## `MagpiePreviewRows.swift` 文件合同（L3）

来源组可折叠。组内计数、宿主小结和组选采用筛选后的成员。「原件待核实」只能逐条选择。实心图块表示列名启用，橙色描边表示状态不一或未确认，虚线表示仅共读。默认浏览隐藏勾选框。浏览时，矛盾项可在行内改对应宿主的建议并选中该项。「选择」开启批调，行内建议改为只读。底栏显示可见、已选、对应宿主的矛盾项，另报被筛掉或折叠的已选数量。

## `MagpiePreviewDetail.swift` 文件合同（L3）

点击宿主图块查看逐入口证据。行详情保留原件锚点、缺失核实路径、冲突候选和旧位置线索。每个物理入口列一次路径、范围、种类、目标或未核实链接文本、共享约束和恢复动作。组头展开该宿主涉及的记录和入口依据。逐记录、逐宿主列触达、名单、启用、归属、控制粒度、依据和本次影响。版本候选另列相同事实。实际调用按宿主和工作区列出首轮曝光、索引发现与显式调用，各自缺证时显示「未知」。

## `ContentView.swift` 文件合同（L3）

主窗口承载分组卡片、阅读器、「添加来源」菜单（预览 Magpie 迁移）、扫描范围（添加 Project Scan Root）、技能索引、来源绑定、更新和最近活动。「技能索引」位于扫描范围与最近活动之间，同窗展示逐宿主磁盘健康度与动作。Antigravity 单独展示所选会话的请求观测。发起选择的面板拥有结果，关闭时释放。点击「完成」保留列表与搜索。更新入口绑定用户选定的检出，确认页展示精确版本与受影响的技能。受限恢复占据全窗口，退出交给 `AppModel.requestQuit()`。

## `SkillCards.swift` 文件合同（L3）

搜索按技能名称或 Discovery 解析后的描述正文过滤，顶部计数覆盖完整集合。已接管技能按来源聚合，逐检出显示更新资格；未接管技能按身份或来源不明的安装组呈现。点击名称打开阅读器。来源不明的复制安装可按路径选定并绑定来源。

行内接管确认逐项展示 `pendingTakeoverPreview` 的目标档位、路径与旧链接影响。取消只调用 `cancelTakeover()`。已接管行按读模型显示逐宿主档位、冲突与恢复路径。点击档位统一设置已验证宿主，点击宿主可单独设置。缺项显示「启用」。首次为 Antigravity 保存按需档位前，行内披露规则路径、指引与撤销方式。上游缺失或异源时禁用改档，显示对应原因与重试入口。旧版维护条仅在收到残留报告或操作错误时出现。

## `SkillFileReader.swift` 文件合同（L3）

阅读器按所选身份调用 `skillFiles(for:)` 和 `readSkillFile(named:for:)`。以两列呈现 SKILL.md 文件头、完整来源与逐检出摘要，以排版正文呈现 Markdown。文件选择、复制路径与 Finder 使用同一份文件投影。维护详情提供安装位置、同名诊断、映射删除与逐检出事实。

## `DesignTokens.swift` 文件合同（L3）

统一品牌、间距、圆角、尺寸、字形、状态色和按压反馈。窗口跟随系统明暗外观。

## `MenuBarView.swift` 文件合同（L3）

状态栏提供打开主窗口和退出动作。

实际窗口验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testMainWindowSharedTakeoverAndHostControls`。主题与恢复入口见 repo://ReefwardTests/ReefwardTests.swift。Magpie 预览原生旅程见 repo://ReefwardTests/MagpieProductionPreviewTests.swift，筛选与批调交互见 repo://ReefwardTests/MagpiePreviewTests.swift。
