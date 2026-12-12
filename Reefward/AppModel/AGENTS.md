# AppModel 模块合同（L2）

`AppModel` 是 @MainActor composition root。它编排 Registry、Discovery、Identity、ManagedProjection、LegacyResidue、Git 和 Runs，发布 Skill Read Model。Registry 持有接管记录、可见性主张与索引偏好。HostProfile 持有宿主写入资格。ManagedProjection 持有投影写入与所有权裁决。

读取与归因合同见 repo://Reefward/MagpieImport/AGENTS.md。

## `MagpiePreviewState.swift` 文件合同（L3）

- `MigrationState` 只有库、读取中、预览和失败四态。`MigrationPreview` 只存本轮内存：分组、逐记录逐宿主标记与建议、搜索、筛选、折叠、选择和调整。不持久化，不写外部事实。
- 只有已核实原件按来源分组：Git 按来源键，本地目录按根。其余记录逐项进入「原件待核实」，不按名称或线索合并。
- 宿主标记取逐记录的入口和旧规则。仅有旧规则的宿主可筛选和查看。版本候选和共读者不产生建议。经核实的原件明确仅手动，或该宿主有明确仅手动的主张时锁定，保留路由残留提示并计入冲突。`direct` 只表示直接分发。禁隐式、常驻与路由互斥或含义不清为歧义，默认仅手动。其余启用项按需搜索，单纯位置历史只供查看。本机关闭保持停用，证据不足为 Unknown。
- 宿主组合标记：全部未出现为无；只有共读与未出现为共读；其余不同标记混合为部分。
- 建议、行内调整、批调与逐入口影响共用逐记录的启用分发资格。调整只落在已选、可见、该宿主有歧义的记录上。折叠、筛掉和未选项不跟改，取消勾选撤销该项调整，退出选择清空全部。默认浏览可行内改档，选中该项并仅调整对应宿主。进入选择模式后，行内只读，按底栏批调。逐入口影响随当前选择、可见性、资格和建议派生。

## `AppModel.swift` 的 Magpie 预览入口（L3）

- `previewMagpie(_:)` 是唯一意图入口。打开时冻结读取范围：个人根、通过护栏的项目根、匹配扫描范围的完整项目检出集合、来源映射和接管记录。重核沿用同一范围。读取经注入的 `MagpieReading`，原件裁决经注入的 `SkillDirectory.original(for:)`。
- 打开时先发令牌，再异步取得范围。取范围后和读库后均核对令牌。预览可重核，失败可另选或关闭。重核和关闭清空选择与调整。
- 已有主张按已核实的 Skill Identity 和接管记录的物理原件取 Registry 逐宿主档位。已核实的目录原件可用 `Record.managedFolderOriginal` 关联主张，仍按目录分组。逐宿主入口事实决定分发归属，并作为调整资格的前提。无法关联接管记录时主张为 Unknown。`detectedHosts` 只记录宿主独占个人根的顶层配置目录是否存在，共享根不计。安装和启用另行核实。

## `AppModel.swift` 文件合同（L3）

- `start()` 和 `rescan()` 只读检查旧残留，并且只对 Registry 已接管的 Skill 调和同步。按目标路径报告逐宿主冲突，公开本次调和写操作数。Registry 受限时阻断业务。
- `refreshIndexHealth()` 只读检查每个宿主，从 Registry 的同一份接管期望态判断该宿主是否有按需主张。`setIndexMode(_:for:)` 先保存选择，`repairIndex(for:)` 沿用所选模式。两者经同一调和入口执行并读回。所有调和及接管传完整期望态与逐宿主偏好。
- 调和前读取 Registry 锚定检出的实时 Git 事实，将规范化来源键交给 ManagedProjection。发布发现复用同一份本地 Git 事实。
- `requestTakeover(for:initialLevel:)` 接收当前可接管的 Skill Identity。预览披露档位、专属目标和已归因个人软链接的影响。取消清空预览。确认消费当前预览，先保存 Registry v3 记录和档位，再执行接管并刷新发现。持久化失败通过 `projectionError` 呈现，逐宿主冲突通过 `projectionConflicts` 呈现。
- 首次确认随接管记录保存预览中已核实的共享旧链接。重扫和重启复用这次确认，待冲突消除后完成替换。
- 切档只接受已接管且上游可用的 Skill。逐宿主切档、启停和全已验证宿主切档持久化目标档位后调和同步。启用缺项或停用的宿主时采用「按需搜索」。首次为 Antigravity 保存按需主张前，接管或切档预览披露个人规则，取消零写。结果按受影响宿主报告。
- `activeRun` 串行化 Check Run、Update Run 和调和同步。更新成功后保留结果，立即使用最新检出调和，再发布发现。post-verify 事实仅在同次刷新且仍匹配实时 Git 身份与状态时使用。更新取消或失败后，目标检出须重新检查。Git 结果与投影冲突分别呈现。
- `uninstallLegacyPiExtension()` 委派 LegacyResidue 实时核实并卸载 Pi 独占文件，发布剩余残留或具体失败。来源映射仍只绑定用户选定的复制 Installation。
- AppModel 同时持有 Project Scan Root、审计历史和受限恢复入口。`RegistryResetting` 由生产 `AppRegistry` 实现。重置成功发布保留的原文件路径。

## `AntigravityRequest.swift` 文件合同（L3–L6）

- `inspectAntigravityRequest(at:)` 只读打开用户所选原生会话 SQLite 文件。按请求序号倒序，选最近一条含完整技能段的系统提示，向调用方返回来源路径、请求序号、时间与规则和索引的独立观测。
- 原生请求按 `gen_metadata` 的 protobuf 系统指令字段 `1.1` 解析。仅在主库版本稳定且无 WAL、SHM 伴随文件时按不可变数据库读取。存在伴随文件、读取期间主库变化或无法识别格式时返回空结果。历史用户输入与工具结果不参与判断。发起选择的面板持有摘要，关闭时释放。AppModel 和 Registry 均不保存会话观测。

## `SkillReadModel.swift` 文件合同（L3）

- `indexHealthByHost` 提供各宿主的所选模式、磁盘事实、未知或零值，以及锁定原因。
- 目录、来源映射、逐检出卡片和同名诊断来自发现与 Git 事实。受管状态、逐宿主档位和冲突来自 Registry 与调和报告。全部宿主停用时，Registry 锚点继续保活精确上游 Skill。上游缺失或来源变化时保留受管条目与恢复入口，并锁定改档和上游阅读。
- 阅读器以当前 `SkillDirectoryNode` 调用 `AppModel.skillFiles(for:)` 和 `readSkillFile(named:for:)`。列出 Skill 根内的 `SKILL.md` 和直接相邻的常规文本文件，返回文件名和本地路径。读取受管 Skill 时使用 Registry 锚定的上游。内容按需读取 UTF-8。缺失、非文本或无法读取时返回空列表或 `nil`。

端到端验收见 repo://ReefwardTests/ControlPlaneE2ETests.swift。既有发现、映射和运行入口见 repo://ReefwardTests/AppModelTests.swift、repo://ReefwardTests/AppModelCollisionTests.swift。
