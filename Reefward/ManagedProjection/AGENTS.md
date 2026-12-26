# ManagedProjection 模块合同（L2）

- `ProjectionReconciling` 提供接管预览、确认接管、调和同步、索引诊断及逐宿主只读盘点。生产入口由 `FileSystemProjectionReconciler` 实现。HostProfile 决定写入资格，调用方传入完整的接管期望态和逐宿主技能索引模式。
- `planWithdrawal(in:desired:modes:homeDirectory:)` 和 `withdraw(_:homeDirectory:)` 共用限定撤回合同。调用方传目标全部旧主张、相关入口及其检查覆盖度，以及所有宿主消费者与磁盘实际索引模式。撤回仅使用计划中的差异和现场依据。
- 上游检出只读。调和只增删改本宿主的同身份受管投影和归属明确的索引。新接管只在单个宿主的专属路径上替换已确认的同身份旧链接。仍保留历史记录中明确确认的旧链接授权。
- 按需搜索与仅手动同时生成 frontmatter 和逐技能 `agents/openai.yaml` 隔离标记。两种索引模式共用合格的按需搜索行。上游来源无法确认时，仅沿用仍有按需搜索主张且对应投影归属已核实的旧行。
- 约束见 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md。验收入口见 repo://ReefwardTests/SkillIndexProjectionTests.swift 与 repo://ReefwardTests/ManagedProjectionTests.swift。只读检查见 repo://ReefwardTests/SkillIndexInspectionTests.swift 与 repo://ReefwardTests/ManagedProjectionInspectionTests.swift。

## 文件合同（L3）

- `ManagedProjection.swift` 定义接管、调和和检查入口及冲突报告。`externalEntryReturned` 用于交接后外部占位的冲突提示，不改变写入资格。调和、确认接管都接收 `[AgentHost: SkillIndexMode]`，缺省的宿主项使用 `.catalog`。诊断动作以 `.host` 限定目标专属根，其余宿主和共享旧链接留给完整调和。
- `inspectEntries(for:desired:requested:homeDirectory:)` 接收该宿主的完整期望集，返回本次磁盘事实。投影用专属路径、标记种类与宿主、身份及检出锚点核实归属。缺件保留登记身份和检出。目录已见但缺正文时，保留宿主归因和目录证据，目标为空。启用中的投影按当前宿主档位和同一生成规则核对正文、策略文件与资源链接。已确认旧链逐路保留宿主影响，其他共享和项目入口由 Discovery 提供。
- `EntryImpact.swift` 定义逐路径共享值。`locationID` 组合个人或项目范围、项目工作区与原见路径，供安装入口列表区分同路径的不同范围。`EntryKind.indexRow` 携带行的目标路径。`identity` 与 `checkout` 对应实际目标。`registrations` 保留该路径对应的全部接管锚点，包括缺件及冲突的登记。`HostImpact` 按宿主及可达依据区分已确认和版本候选，并记录分发归属与证据。未见或未核实的登记投影和规则段由盘点填 `expectedHosts`，保留路径依据及恢复方向。投影按实际路径判定，规则按已见段判定。所有字段只供盘点和执行前复核。
- `ProjectionDisk.swift` 按目标标记和实际上游来源键裁决写入。同路径接管复核旧链接后原子交换。共享根只移除已确认且身份未变的旧链接。索引移除仅作用于当前宿主拥有的目录。相同文件字节、链接目标和目录成员对应零写入。
- `ProjectionInspection.swift` 保留 `ProjectionDisk` 的逐投影、索引、共享旧链与规则段只读检查，共用磁盘解析与归属判断。投影盘点复用 `ManagedOwnershipMarker.isStructurallyValid`，仅用结构有效的标记比较身份及检出锚点。父路径存在但不是普通目录时，投影与规则报告 `.parentPathBlocked(实际父路径)`，索引报告 `.indexUnavailable(.parentPathBlocked(实际父路径))`，子路径保持未核实；写入路径的 `checkDirectoryPath` 仍报 `.unmanagedTargetExists`。
- `WithdrawalScope` 绑定接管记录、退出意图、已有主张、所选宿主和盘点证据。`WithdrawalPlan` 按宿主列出逐项差异及待结束的共享旧链授权。`WithdrawalReport` 按宿主回报已撤、保留、确证缺失、失败与未执行项。
- `SkillIndex.swift` 生成固定元技能名称与描述，按模式写出三列 `catalog.tsv` 或 `index.json`，原样写入合格的技能路径。诊断返回所选模式与磁盘实际模式、状态、CLI 健康、条数及分层估算。
- `DiscoveryRule.swift` 从宿主档案派生规则路径和固定指引，按成对标记维护 Reefward 归属段。
- `SkillIndexRow.swift` 定义 App 与内置查询工具共用的索引行。CLI 进程合同见 repo://Reefward/CLI/AGENTS.md。

## 盘点、索引与个人规则合同（L4–L6）

- 已登记投影的实物带有结构无效的标记时，沿用未核实归属结果，报告分发方 Unknown。保留实际路径、标记依据、登记锚点和已确认消费者，提示保留入口并核对实际目标与分发方。结构有效但身份或检出锚点不符时报告相应冲突。
- 实物完整匹配另一档的生成内容时，以 `.projectionLevelMismatch` 逐路径报告与当前档位的差异并提示复核，保留已核实的 Reefward 分发归属。按需搜索与仅手动共用隔离内容，磁盘收录另查索引。任意改写仍报 `.projectionModified`，停用实物继续按残留处理。盘点用 `inspectionReview` 给出保留与复核方向，调和失败用 `recoverySuggestion` 给出同步恢复方向。实际会话调用和执行权限各自核实。

- 规则写入跟随 Antigravity 的按需条目。先生成可用索引，再写个人规则。当前规则有外链、受管段变动或归属不明时，报告实际规则路径的冲突，保留旧链接。
- 调和保留段外原字节及文件元数据，包括属主、属组、权限、ACL 与扩展属性。原子替换前从已打开的原文件复制元数据，并核对文件身份和变化时间。复制失败时保留原文件。追加时记录用户正文末尾的换行数。撤销完整标记段时，只清理仍存在的受管分隔换行。早期标记缺少计数时保留段前换行。无标记而存在相同指引时报告归属冲突。相同内容返回零写入。只有短段独占且带 Reefward 创建标记的规则文件才删除，用户的空文件保留。

- 不能原样写入两种格式的技能路径只触发该技能的冲突。其余合格行照常生成。
- 两种索引入口都用业务任务触发检索。命中按需搜索条目后，直接读取候选正文和正文引用的必要资源。候选的 `disable-model-invocation` 约束宿主原生自动调用。盘点、限定调和与撤回复用 `SkillIndexArtifact.matchingBody`，按模式用完整字节核实当前生成入口和已交付的旧入口。限定调和沿用归属和旧行核验，诊断按磁盘实际入口估算预算。
- `inspectIndex(for:requested:expectsIndex:homeDirectory:)` 只检查 Home 内本宿主的索引、入口与当前 App 的 helper。缺失索引目录且仍有已接管的按需主张时，返回不可用及修复说明，条数和预算为未知。缺失目录且无此类主张时，返回未生成和零。父路径存在但非普通目录时，返回不可用及实际父路径。索引归属判断先按 Discovery 的标记结构判据核实版本和字段组合，再比较标记的归属。索引路径已占用但标记缺失、不可解码或字段组合无效时，报告 `.unmanagedTarget`，提示保留内容并核对标记。有效标记指向其他受管产物时报告 `.foreignTarget`。文件系统读取错误可抛出。
- 逐入口盘点复用索引解析。用 `health.actualMode` 解释已读的模式，用 `indexCoverage` 判断完整性。仅在 `.verified` 下按 `.indexRow(目标路径)` 的完整路径判断本次磁盘收录。行的 `asFoundPath` 是索引数据文件。行目标单独对照登记投影；表的标记只证明表的归属。无按需项且未创建索引时，盘点覆盖为 `.notGenerated`。预期索引缺失、入口失效或归属或解析不足时，收录保持 Unknown，并保留可定位的实际文件或目录路径。CLI 健康和磁盘收录独立，盘点只读 helper 元数据。
- 规则段盘点保留所在文件、行位置、指引的预期索引路径及已读索引行的目标。规则段和索引入口均核实后才填写 `canonicalTarget`。索引未生成而受管段仍在时，保留段归属并提示在原宿主复核，实际目标为空。无规则残留时，未生成保持中性。将 `entries` 和 `conflicts` 按宿主及路径合并到当轮清单，保留全体消费者。重查使用本次结果。盘点只读，写入时分别按其入口复核权限和实物。
- 撤回按宿主逐步移除规则段、目标索引行和投影。余下可核实旧行按实际模式原样保留。保留其他消费者依赖的规则，并在每步前与完成时复核现场。读失败、共享依赖或正文缺证会阻断所涉撤回。失联解除仅在全部已有主张停用且确证无相关产物和待交接时给出零写计划。任一宿主的静态表或 CLI Top-5 行精确指向失联原件正文时，预览与重查报出索引文件及行目标，阻断解除并保留登记与整表。
- 已选宿主在同一专属个人受管投影上的版本候选随该入口披露并比较。写资格取自同路径、实物、身份和检出均一致的已确认归属。独立候选、其他宿主或其他路径引用待撤物时阻断。
- 预算采用字符数除以 4 后向上取整。L1 计固定名称、一个换行和描述。L2 计入口正文与静态表，或 CLI 最长的五条路径及行末换行。命中技能正文另计。
- CLI 的 `search` 链接由索引调和写入。链接缺失时，诊断保留可读的条数和 L1，L2 为未知。helper 缺失或不可执行时，调和报告 `.indexUnavailable`，诊断保留可读的数据事实。恢复 App 后用原模式调和即可修复。明确选择 `.catalog` 后通过同一入口生成静态表。

## 公开 Git 首装

- `previewInstallation` 披露专属投影、索引模式、相关旧入口和适用个人规则。`.authorized` 逐目标匹配身份、物理检出、宿主、入口和档位。安装可新增获准投影及必要规则，`.refreshExisting` 只刷新既有受管入口。限定调和读完整主张，沿用可核实旧行。归属缺证时保留整表并单报索引。正文不同且有可证明的上次生成摘要才替换，旧标记同值零写。

## 限定更新

- `inspectRefresh(_:homeDirectory:)` 对指定检出的启用主张逐目标只读核实。返回可刷新入口及其目录身份，并列出须保留的路径、宿主与原因。确认前及轮到该检出时共用 `verifyProjection`。实际调和仍在写入路径复核归属与正文。
- `.authorized(... purpose: .refreshExisting)` 接收已确认且成功的既有入口集合。索引计算读取完整期望集与实际模式，沿用可核实旧行。索引只改行数据，保留入口正文、标记与查询工具。未选宿主不写。失败逐目标报告。基线缺失且正文等值时保留原标记。

## 单宿主接管与批量设档

主窗口接管只把已选宿主的目标交给限定调和。仅当专属目标的旧链接仍指向已确认原件，且链接身份未变时才允许原位替换。批量启用及改档接受已确认的目标集合，索引读取完整原行并仅替换获准的行。手改正文、身份不符或索引证据不足时保留实物。批量停用沿用退出计划。

## `ProjectExposureReconciler.swift` 文件合同（L3）

- `ProjectExposureReconciling.reconcile(claims:projectSkills:homeDirectory:supportDirectory:)` 只调和本次改档命中的宿主。调用方传入这些宿主的完整主张，含本次恢复自动的 `direct`。先按 `HostProfile.projectExposureSupport` 校验全部主张，不支持即失败且零写入。只写用户级宿主配置，跳过无主张的宿主。
- Pi 使用 Reefward 独占的扩展、JSON 配置和按项目静态索引。Codex 只按绝对 `SKILL.md` 路径改写 `~/.codex/config.toml` 的 `[[skills.config]]`，新增条目的表头带 `# reefward-project-skills` 标记，首次写入前留单槽备份 `config.toml.reefward-project-backup`（原文件缺失时为 `-missing`），替换前核对原字节。恢复 `direct` 时只移除与 Reefward 写入内容一致的条目，其余条目只改 `enabled`，附加键与注释保留。配置不可读、不是 UTF-8 或已被外部修改时停止写入。没有主张的技能不改动用户自有配置。
- 决策见 repo://docs/adr/0014-project-skills-discovery-and-local-exposure.md，验收见 repo://ReefwardTests/ProjectSkillsE2ETests.swift。
