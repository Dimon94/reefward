# AppModel 模块合同（L2）

`AppModel` 是 @MainActor composition root。它编排 Registry、Discovery、Identity、ManagedProjection、LegacyResidue、Git 和 Runs，发布 Skill Read Model。发现扫描、投影调和、四宿主盘点与旧残留检查及卸载经后台 actor `DiscoveryIOCoordinator.swift` 串行执行，避免阻塞主线程；`AppModel` 用单调刷新令牌、`isTerminating` 与取消检查丢弃过期轮次结果。Registry 持有接管记录、可见性主张与索引偏好。HostProfile 持有宿主写入资格。ManagedProjection 持有投影写入与所有权裁决。

读取与归因合同见 repo://Reefward/MagpieImport/AGENTS.md。

## `MagpiePreviewState.swift` 文件合同（L3）

- `MigrationState` 只有库、读取中、预览和失败四态。`MigrationPreview` 只存本轮内存：分组、逐记录逐宿主标记与建议、搜索、筛选、折叠、选择和调整。不持久化，不写外部事实。
- 只有已核实原件按来源分组：Git 按来源键，本地目录按根。其余记录逐项进入「原件待核实」，不按名称或线索合并。
- 宿主标记取逐记录的入口和旧规则。仅有旧规则的宿主可筛选和查看。版本候选和共读者不产生建议。经核实的原件明确仅手动，或该宿主有明确仅手动的主张时锁定，保留路由残留提示并计入冲突。`direct` 只表示直接分发。禁隐式、常驻与路由互斥或含义不清为歧义，默认仅手动。其余启用项按需搜索，单纯位置历史只供查看。本机关闭保持停用，证据不足为 Unknown。
- 宿主组合标记：全部未出现为无；只有共读与未出现为共读；其余不同标记混合为部分。
- 建议、行内调整、批调与逐入口影响共用逐记录的启用分发资格。调整只落在已选、可见、该宿主有歧义的记录上。折叠、筛掉和未选项不跟改，取消勾选撤销该项调整，退出选择清空全部。默认浏览可行内改档，选中该项并仅调整对应宿主。进入选择模式后，行内只读，按底栏批调。逐入口影响随当前选择、可见性、资格和建议派生。

## `AppModel.swift` 的 Magpie 预览入口（L3）

- `previewMagpie(_:)` 是迁移预览的唯一意图入口。打开时冻结读取范围：个人根、通过护栏的项目根、匹配扫描范围的完整项目检出集合、来源映射和接管记录。重核沿用同一范围。读取经注入的 `MagpieReading`，原件裁决经注入的 `SkillDirectory.original(for:)`。
- 打开时先发令牌，再异步取得范围。`previewMagpieScope` 只允许替换预览打开时的主 actor 范围读取，默认调用 `magpieScope()`。LIB-01 安装直接调用 `magpieScope()`。取范围后和读库后均核对令牌。预览可重核，失败可另选或关闭。重核和关闭清空选择与调整。
- 已有主张按已核实的 Skill Identity 和接管记录的物理原件取 Registry 逐宿主档位。已核实的目录原件可用 `Record.managedFolderOriginal` 关联主张，仍按目录分组。逐宿主入口事实决定分发归属，并作为调整资格的前提。无法关联接管记录时主张为 Unknown。`detectedHosts` 只记录宿主独占个人根的顶层配置目录是否存在，共享根不计。安装和启用另行核实。

## `AppModel.swift` 文件合同（L3）

- `start()` 和 `rescan()` 只读检查旧残留，并且只对 Registry 已接管的 Skill 调和同步。按目标路径报告逐宿主冲突，公开本次调和写操作数。Registry 受限时阻断业务。
- `refreshIndexHealth()` 只读检查每个宿主，从 Registry 的同一份接管期望态判断该宿主是否有按需主张。`setIndexMode(_:for:)` 先保存选择，`repairIndex(for:)` 沿用所选模式。两者经同一调和入口执行并读回。所有调和及接管传完整期望态与逐宿主偏好。
- 调和前读取 Registry 锚定检出的实时 Git 事实，将规范化来源键交给 ManagedProjection。发布发现复用同一份本地 Git 事实。
- 接管预览绑定 Skill Identity、实际原件、一个宿主、档位和专属目标。普通接管确认先重查原件和旧入口，再保存 Registry v3 并执行限定调和。取消清空预览。
- 现有接管记录中的旧共享链接授权仍由对应历史记录裁定。新接管保留共享旧入口。
- 切档只接受已接管且上游可用的 Skill。逐宿主切档、启停和全已验证宿主切档持久化目标档位后调和同步。启用缺项或停用的宿主时采用「按需搜索」。首次为 Antigravity 保存按需主张前，接管或切档预览披露个人规则，取消零写。结果按受影响宿主报告。
- `activeRun` 串行化检查、更新与调和。选中项按物理检出路径去重。单项和批量共用准备入口，确认与取消只消费当前确认 UUID。准备、取消、执行与批末刷新期间维持互斥。退出后停止派发。
- 每项轮到时重查相同检出的 Git 和已披露的技能、宿主及投影正文影响。已知冲突先排除入口。新增冲突改变影响时终止该项。批末取已确认且复核成功的入口集合，带完整 Registry 期望集限定调和，再执行完整发现。原页分列 Git 结果、宿主冲突、索引与扫描。post-verify 事实仅在同次刷新且仍匹配实时状态时使用。取消或失败的检出通过新的成功检查解锁旧观察。
- `uninstallLegacyPiExtension()` 委派 LegacyResidue 实时核实并卸载 Pi 独占文件，发布剩余残留或具体失败。来源映射仍只绑定用户选定的复制 Installation。
- AppModel 同时持有 Project Scan Root、审计历史和受限恢复入口。`RegistryResetting` 由生产 `AppRegistry` 实现。重置成功发布保留的原文件路径。
- `changeExposure(_:sharedEntryApproved:)` 是列表改档入口。请求按先后排队，等 `activeRun` 空闲后执行。未接管技能首次改档即登记并接管所选宿主。任一共用入口未获同意时，整批零写并返回 `needsSharedEntryApproval`。未接管技能有入口直接链到默认位置的 Magpie 库时，该技能零写并列入 `distributedByMagpie`，由用户走交接。停用现有入口时先按现状接管，再走停用撤回。重新启用取停用主张的 `previousLevel`，没有原档则用默认档。
- `checkNow()` 是唯一检查入口，调用时冻结范围，运行瞬态不持久。`checkIfDue()` 在开窗时调用它：有可检查的检出，且从未检查或距上次检查超过 24 小时，才检查一次。`needsDeveloperTools` 为真时停用检查与更新，改档不受影响。
- `SourceAvatarStore.swift`、`SourceAvatarController` 与 `loadAvatarIfNeeded(for:)` 仅对在 `readModel` 刷新时预计算确认的公开 GitHub 来源匿名读取所有者头像，在 `avatar-cache` 按所有者本地缓存 7 天，并按所有者隔离 `@Observable` 槽位与单次 `NSImage` 解码；私有、无法确认公开或非 GitHub 来源零请求。
- `inspectInvocationSurface()` 与详情共用 `canInspectInvocationSurface`，在 Registry 就绪且 `activeRun` 空闲时占用互斥，以本地 Git 事实、发现路径、完整逐宿主期望集及本轮旧残留替换盘点。扫描范围外只读取已登记原件。停用项仍进入磁盘检查，单宿主读错保留具体问题。取消时放弃发布。盘点差异保留在当前读模型和完整清单。`projectionConflicts` 记录实际调和失败，供行内同步恢复使用。写入和调和意图继续走各自入口。
- `unscannedAntigravityPersonalRoutes` 将盘点使用的 Home 和个人扫描根传给 HostProfile。详情单列该覆盖缺口。
- `previewExit`、`cancelExit`、`confirmExit`、`recheckExit` 共用 `exitPhase`。预览保留完整 `EntryInventory`、关联入口、全部旧主张、计划及精确交接差异。阻断附路径和恢复方向。取消使当前确认失效。
- 退出与调和、索引、检查和更新共用 `activeRun`。确认在首写前重建同范围计划并核对登记字节。限定撤回全部读回通过才一次提交。失败保留逐项撤回与登记结果。重查重新披露现存差异。登记待核实时先读取确切结果，已落盘时只发布结果。
- `ExitReport` 分列登记结果、档位、实物和只读清单。原件失联可披露原锚点及仅去登记的选择。保留入口及宿主级旧版线索来自清单。实际调用沿用 `surface(for:in:observations:)` 的独立观测。原行消失后仍可显示本次结果。

## `AntigravityRequest.swift` 文件合同（L3–L6）

- `inspectAntigravityRequest(at:)` 只读打开用户所选原生会话 SQLite 文件。按请求序号倒序，选最近一条含完整技能段的系统提示，向调用方返回来源路径、请求序号、时间与规则和索引的独立观测。
- 需要显示失败和恢复方向时，调用 `inspectAntigravityRequestResult(at:)`。它沿同一只读路径区分不可读、活动数据库、格式不符、缺完整技能段和读取期间变化。结果供当前面板解释短规则与裁剪。
- 原生请求按 `gen_metadata` 的 protobuf 系统指令字段 `1.1` 解析。仅在主库版本稳定且无 WAL、SHM 伴随文件时按不可变数据库读取。存在伴随文件、读取期间主库变化或无法识别格式时返回空结果。历史用户输入与工具结果不参与判断。发起选择的面板持有摘要，关闭时释放。AppModel 和 Registry 均不保存会话观测。

## `SkillReadModel.swift` 文件合同（L3）

- `indexHealthByHost` 提供各宿主的所选模式、磁盘事实、未知或零值，以及锁定原因。
- 目录、来源映射、逐检出卡片和同名诊断来自发现与 Git 事实。受管状态与逐宿主档位来自 Registry。行内冲突显示当轮盘点或调和的逐路径事实。全部宿主停用时，Registry 锚点继续保活精确上游 Skill。上游缺失或来源变化时保留受管条目并锁定改档和上游阅读。
- `nameCollisionBadge(for:)` 按全库成员数提供同名共存组徽标。阅读器的同名详情复用该组和盘点中的 Claude Code 诊断。按个人范围和每个项目工作区分别判断，并汇总当前条目在这些范围内的诊断。同一诊断文案只显示一次。
- `librarySources` 按来源键合并已发现来源与已接管条目，供主窗来源筛选及分组共用标题。
- 阅读器以当前 `SkillDirectoryNode` 调用 `AppModel.skillFiles(for:)` 和 `readSkillFile(named:for:)`。列出 Skill 根内的 `SKILL.md` 和直接相邻的常规文本文件，返回文件名和本地路径。读取受管 Skill 时使用 Registry 锚定的上游。内容按需读取 UTF-8。缺失、非文本或无法读取时返回空列表或 `nil`。

## `LoadReport.swift` 文件合同（L3）

- 职责：少加载计算、启动扫描、用法快照。`StartupScanner` 只读扫描 Claude/Codex/Pi 会话启动；`LoadHistory` 把每个 AI 的用法快照存入 Application Support 的 `load-history.json`；`LoadReport` 按 repo://GLOSSARY.md「少加载」口径计算近 30 天合计、比例、每天柱图与逐次启动加载。
- 统计窗口从本地日历 29 天前的零点到刷新时刻，含今天。扫描、快照有效期和每日柱图共用首日。少加载合计等于每日少加载之和。
- `LoadHistory.append` 只对窗口内同一宿主的上一条相同用法去重。快照过期后，相同用法从再次观测时起生效。
- 不变量：会话正文不落盘不打印；Antigravity 不扫描；只存快照；TokenEstimate 与技能索引共用。
- 验收：repo://ReefwardTests/LoadReportTests.swift、repo://ReefwardTests/LoadReportRefreshTests.swift。

## 调用面盘点合同（L3–L6）

- `InvocationSurface.swift` 的 `installationEntryPaths(for:)` 返回带身份节点本轮实际安装入口的原见路径，供详情在入口断链成无身份缺口后继续定位。
- `InvocationSurface.swift` 的 `unattributedNode(at:)` 以选中时盘点的原见路径查询本轮来源不明条目，涵盖普通项目正文和只有版本候选的入口。原见路径的已解析目标唯一匹配一个组时返回其当前节点。匹配零组或多组时返回空。
- `surface(for:selectedPaths:in:)` 按选中时的安装及来源不明原见路径与本轮无身份缺口的交集查索引。无论节点能否定位，都按所选宿主、工作区和完整 `SKILL.md` 路径呈现清单原行。沿用索引实际模式、完整性、逐行依据和恢复方向。同一原行只呈现一次。节点相关行与选中原行共用 `EntryInventory.relatedRules` 的同宿主、完整行目标匹配。规则段及其消费者依据只呈现一次。已见段保留实际归属或冲突，缺段列入预期路径。其他消费者仍是规则段的依据，索引收录只取各自匹配的行。节点可定位时单列原路径收录，节点的安装、磁盘收录、点名命令和三项会话观测使用节点自身证据。节点无法定位时，详情保留原路径收录和缺口，安装和三项会话观测为 Unknown，命令仅显示格式。

- 关闭调用面取消本轮只读检查。当前 Git 调用返回后不启动后续检出检查，丢弃取消的结果，并释放检查与更新互斥。
- 每次盘点以本轮 `LegacyResidueReport.sharedConfigIssues` 替换旧配置检查缺口，和其他检查结果一起发布。完整清单单列宿主级缺口，入口、归属、安装与动作资格均按各自已核实的证据判断。
- AppModel 为安装目录和未裁剪清单传入同一 Home。个人入口用原见路径匹配 Home 下的宿主根，保留 Discovery 提供的扫描根和链接依据。
- `InvocationInventory.swift` 汇总未筛选的 `entryInventory`。项目入口按 HostProfile 为每项影响匹配的工作区分条。同一范围、工作区、原见路径与种类的重复发现合并，保留各扫描根、索引完整目标路径和逐宿主、逐版本依据。合并保留 `expectedHosts`，供接管与退出管理定位未见或未核实的路径。清单保留所见链接和标记供退出核对。读取已确认影响时直接取 `hostImpacts` 中的 `confirmed`。原件列表保留各物理检出，同路径冲突保留实际占位和全部登记锚点。缺正文时目标为空。正文不可解析时保留已核实的实物目标、归属、冲突、登记与索引行。Discovery 已解析的目录可单独列为 `pathEvidence`，保留原见路径、链接原文和问题，有效安装仍须核实正文。`entryPathIssues` 只影响盘点完整度。旧配置与无身份条目在清单全局可查。普通项目正文的原见路径、解析目标和工作区单独供索引匹配及重查定位。LIB-04、LIB-09 消费同一份清单，执行前按各自合同复核。
- 清单逐路径保留 `.projectionLevelMismatch`、恢复提示和已核实的分发归属。该冲突供「残留或冲突」筛选和详情定位。索引行保留目标投影的依据与恢复提示。调用面档位、三项会话观测与执行授权各自核实。重查用当轮实物替换差异。
- `EntryImpact.unattributedInstallationReview` 从逐入口事实派生复核提示。可读安装入口存在分发方 Unknown 且无专门恢复提示时，指引保留入口并按实际去向核对原件。项目副本指引回对应项目核对来源和原件。
- `InvocationSurface.swift` 的 `matches(_:)` 返回命中的技能行。宿主与状态在同一宿主上取交集，跟行提示共用已核实的旧入口消费者。有效安装需要 Discovery 已解析正文及已核实的宿主范围。声明、候选、索引行和旧配置均不充当安装。筛选和详情共用 HostProfile 的同名诊断。已确认的同名冲突和待核实的同名入口均匹配残留或冲突，含来源不明的候选副本。单独的候选入口没有同名证据时不匹配此条件。无宿主依据的可读纯原件在完整盘点下同时匹配仅来源、未设档和证据不足。「仅来源」要求原件可读、盘点完整，且关联宿主都未发现安装，使用与详情相同的安装状态判定。限定宿主时须有该宿主的主张、入口、候选或预期路径依据。列表未收到会话观测，符合来源、搜索和宿主条件的条目均可匹配证据不足，盘点缺口仍在详情单列。筛选工作区为 `nil` 时查全部范围，为 `""` 时查个人范围，项目传 `invocationWorkspaces` 的绝对路径。查全部范围时按个人和各项目分别判断同名冲突。详情按所选范围限制项目入口和原件发现路径，保留各入口的全部消费者。
- `surface(for:in:observations:)` 分列有效安装、主张、磁盘收录、档位期望和三项会话观测。当前宿主没有有效入口且盘点不完整或有受阻子项时，安装为 Unknown。`expectedPaths` 取盘点中只有 `expectedHosts` 的项，保留登记、冲突、索引行目标及恢复依据。`impacts` 保留已见的改写规则段、断链、停用残留和缺正文的目录。受阻子项的父路径由 `EntryInventory.blockedParent(of:)` 从冲突读取。无主张时无档位期望。无按需项且索引未生成时显示中性状态。索引读取失败保留可定位路径。索引父路径受阻时，以实际父路径和恢复方向报告收录 Unknown。同名分组在当前宿主与范围内从正文已解析的入口取名，缺 frontmatter 名称时用该入口的安装目录名。同名组按已解析正文的实际目标区分成员。同一 Claude Code 组可逐条返回同范围歧义及跨范围遮蔽，每条关联相应的原见入口及全部消费者。组内任一入口的详情保留本组全部诊断，筛选按相应入口命中。已确认入口用于诊断，有候选影响的入口在同名区保留待核实依据。实际名称缺证时显示宿主命令格式。导入来源缺证时显示 Unknown。
- 磁盘收录须有完整索引与实际模式。按身份和完整 `SKILL.md` 路径关联原件行。原件须本轮可读，并有登记锚点或当前范围内的发现路径。各检出的真实路径及其在范围内核实的链接分别可匹配。无身份索引行可精确匹配本轮工作区发现的来源不明普通项目正文。来源不明安装入口的实物正文须有该索引宿主的入口归因或版本候选。筛选、磁盘收录和索引观测共用这些行的关联依据。行保留原始目标、逐宿主证据与分发归属。仅手动残留由详情和筛选共用。登记处缺正文，或正文存在但本轮未解析为安装且实物无身份、分发方为 Unknown 时，按唯一登记、同宿主与完整正文路径关联实际索引行。行保留原有身份、归属与依据。登记路径只用于展示和磁盘收录，安装与观测路由仍须核实实物。个人规则段接收同宿主按需主张或该宿主已关联的索引行目标，保留规则段的冲突及其他消费者。
- `InvocationObservations.swift` 按维度验证读模型的会话证据。`SurfaceObservation` 只有在宿主、版本、工作区、模式、档位和精确目标匹配时才参与判断。观测只纳入本轮可读且已登记或在当前工作区可见的原件。条目级消歧按这些原件的物理路径计数；来源不明组按当前工作区已解析的普通项目正文及实际安装目标计数。同一物理路径的软链接别名只计一次。索引观测可用本轮已核实的当前宿主路径与原件物理路径。索引行提供的路径须经本轮发现或原件记录解析，并与当前宿主完整索引中的行目标一致。版本候选的链接和实物各按实际收录路径提供证据。普通项目正文、候选实物及额外别名通过该索引关联只参与检索和首轮索引平铺。索引正证还须有完整检索和独有资源实读。工具前完整首请求的平铺正证与有正对照的否证共用本宿主已收录且核实的索引行路径及解析目标。观测路径与匹配路径按同一物理目标核对。否证可以省略匹配路径。其余首轮证据和原生点名继续按各自的路由要求核对。磁盘收录独立于三项会话观测。调用方提供符合维度的 `EvidenceRef.Proof` 和独立会话别名。用 `validUntil` 标注已知有效期。过期、错范围或重复会话的证据不参与合并。合格正反证并存时，该格为 Unknown 并提示复核。`SurfaceReport.conflictingEvidence` 保留两方独立会话的目标和证据，`deviations` 仍标记其中与档位期望不符的格。调用方在切换范围时释放旧证据。
- #87 的 AppModel 场景见 repo://ReefwardTests/InvocationInventoryE2ETests.swift、repo://ReefwardTests/InvocationRecoveryE2ETests.swift、repo://ReefwardTests/InvocationIndexTargetsE2ETests.swift、repo://ReefwardTests/InvocationIndexAliasesE2ETests.swift、repo://ReefwardTests/InvocationProjectPathsE2ETests.swift 和 repo://ReefwardTests/InvocationRepairE2ETests.swift。Antigravity 所选请求的只读样本见 repo://ReefwardTests/ControlPlaneE2ETests.swift 的 `testSelectedAntigravityNativeRequestSeparatesRuleAndTrimmedIndex`。详情和筛选界面由 #92 接入。

端到端验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift。既有发现、映射和运行入口见 repo://ReefwardTests/AppModelTests.swift、repo://ReefwardTests/AppModelCollisionTests.swift。

## 公开 Git 首装

- 公开 Git 首装由 `previewSource`、`previewRetainedSource`、`preview`、`cancelPreview` 和 `confirm` 驱动。确认取走一次性预览并与 Check/Update 串行。复核同一检出、HEAD、原件、宿主安装事实与已披露影响。落位后保存失败留原件供重选。一次登记成功后只做限定调和和只读回查，发布已入库、已安装或待修复。
- `checkMagpieDistribution(at:for:)` 接收用户为当前安装预览选的库。来源会话持有短期授权，用现有 `magpieScope()` 和 Reader 逐次读取，改选替换授权和旧确认。确认消耗授权并在首写前重读，披露变化走原确认失效机制。退出来源会话释放授权。读取失败展示原因并沿用原盘点。
- `InstallMagpieReview.swift` 为安装披露和接管共用入口匹配与归属裁决。复用原件裁决及已核实的目录原件检出。按原见路径、范围、工作区、入口种类、链接文本、物理原件、Skill Identity 和宿主匹配已见入口。比对时沿用旧库读取器的 macOS 系统路径别名规则，保留盘点的原见路径。只补有据且无冲突的 Unknown 归属。已确认的安装计划、阻断和持久状态仍使用原始盘点。

## `MagpieHandoff.swift` 与接管入口（L3–L6）

- `LibrarySelection.swift` 给出选定原件的物理目录身份、目标路径与单宿主期望态。本地目录沿用已登记锚点。`ExternalHandoffPreview.original` 接收已核实的独立目录或 Git 原件。
- `reviewMagpieHandoff(at:)` 只读用户所选库和当前范围。按原件、实际链接和宿主核实个人名单控制。多个受支持宿主共读、归属不明、实际读者未知、旧库存本、项目、路由和命令入口均阻断。仅因未支持宿主会读取或待核实时，`MagpieHandoff.readers` 分组披露；停发后由 `approveMagpieHandoff(_:)` 记录本次确认。确认绑定当前 `EntryReadback`，不落盘；写入前名单或读者变化即以 `.readersChanged` 作废，须复核停发并重新确认。取消释放库访问，改选使旧复核失效。
- `recheckMagpieStop()` 从记录核对名单，从磁盘核对路径。仅已停发可确认。`confirmTakeover()` 再读原件身份与内容、旧库和目标，重新登记回到等待停发，其余漂移阻断。仅向空路径执行限定安装。读回投影与索引后登记并核对字节，失败保留入口级原因和已落盘实物。
- `SkillReadModel.swift` 传递历史交接事实与当前冲突。外部入口重现时优先展示冲突。隔离验收见 repo://ReefwardTests/MagpieHandoffE2ETests.swift。

## LIB-08 迁出旧库原件

- `prepareMagpieExport`、`confirmMagpieExport` 从当前迁移预览绑定记录、独立目标与文件清单。确认一次消费。迁出完成后用新目录的物理身份按本地来源登记；登记失败保留完整目录，重试只写登记。
- `reviewExportedMagpieHandoff` 独立复验旧记录的专属入口和新原件。只有原见宿主、唯一旧记录、实际 Magpie 分发和单宿主停发均核实才使用同一 `ExternalHandoffPreview`、兼容读者确认、`recheckMagpieStop` 和 `confirmTakeover`。受支持宿主共享、项目和归属未知的入口保留，不转用旧入口写权。
- 复核时仍在分发可再次读取同一入口。迁出后的接管已写入投影及索引但登记失败时，当前预览保留已核实的停发和投影证据。重试核对原件、名单、投影物理身份、文件树及模式、索引和 Registry，完全一致时只补登记。
- 隔离验收见 repo://ReefwardTests/MagpieExportE2ETests.swift 的 `testLIB08` 系列。

## 本地来源、单宿主接管与批量设档

- 本地来源沿用公开首装的来源会话。确认只登记选中目录和物理锚点，候选列表不扩展扫描范围。
- 接管按完整清单选择实际原件和一个宿主。确认前重查目录锚点、旧入口和选定目标。保留共享入口和未选宿主。
- 批量预览持有最终档位、受影响项与阻断原因。确认重查同一范围，启用项批量提交主张并限定调和，停用项复用已核实撤回和登记读回。

## 项目技能

- `rescan()` 合并手动目录与宿主项目记录中归并后的项目，并把读取说明与项目档位发布到 Skill Read Model。
- `setProjectExposure(skillCanonicalPaths:hosts:level:)` 是项目技能改档的唯一意图入口，单个技能与整个项目共用。一批只调和一次，只写实际读取该技能的宿主。先调和宿主配置，成功后保存主张并重扫，失败返回可展示的原因。
