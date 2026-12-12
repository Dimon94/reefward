# ManagedProjection 模块合同（L2）

- `ProjectionReconciling` 提供接管预览、确认接管、调和同步、索引诊断及逐宿主只读盘点。生产入口由 `FileSystemProjectionReconciler` 实现。HostProfile 决定写入资格，调用方传入完整的接管期望态和逐宿主技能索引模式。
- `planWithdrawal(in:desired:modes:homeDirectory:)` 和 `withdraw(_:homeDirectory:)` 共用限定撤回合同。调用方传目标全部旧主张、相关入口及其检查覆盖度，以及所有宿主消费者与磁盘实际索引模式。撤回仅使用计划中的差异和现场依据。
- 上游检出只读。调和只增删改本宿主的同身份受管投影和归属明确的索引。接管先完成投影、索引和适用的个人短规则，再移除预览中确认且仍指向同一上游的个人根软链接。
- 按需搜索与仅手动同时生成 frontmatter 和逐技能 `agents/openai.yaml` 隔离标记。两种索引模式共用合格的按需搜索行。上游来源无法确认时，仅沿用仍有按需搜索主张且对应投影归属已核实的旧行。
- 约束见 repo://docs/adr/0012-unified-managed-projection-and-static-skill-index.md。验收入口见 repo://ReefwardTests/SkillIndexProjectionTests.swift 与 repo://ReefwardTests/ManagedProjectionTests.swift。

## 文件合同（L3）

- `ManagedProjection.swift` 定义接管、调和和检查入口及冲突报告。调和、确认接管都接收 `[AgentHost: SkillIndexMode]`，缺省的宿主项使用 `.catalog`。诊断动作以 `limitingTo` 限定目标专属根，其余宿主和共享旧链接留给完整调和。
- `inspectEntries(for:desired:requested:homeDirectory:)` 接收该宿主的完整期望集，返回本次磁盘事实。投影用专属路径、标记种类与宿主、身份及检出锚点核实归属。缺件保留登记身份和检出；`canonicalTarget` 为空时没有核实到安装实物。对照原件、生成策略和资源链接报告实物差异。已有一致的另一档生成内容不单独判为用户修改。已确认旧链逐路保留宿主影响，其他共享和项目入口由 Discovery 提供。
- `WithdrawalScope` 绑定接管记录、退出意图、已有主张、所选宿主和盘点证据。`WithdrawalPlan` 按宿主列出逐项差异及待结束的共享旧链授权。`WithdrawalReport` 按宿主回报已撤、保留、确证缺失、失败与未执行项。
- `EntryImpact.swift` 定义逐路径共享值。`EntryKind.indexRow` 携带行的目标路径。`identity` 与 `checkout` 对应实际目标。`registrations` 保留该路径对应的全部接管锚点，包括缺件及冲突的登记。`HostImpact` 按宿主及可达依据区分已确认和版本候选，并记录分发归属与证据。所有字段只供盘点和执行前复核。
- `ProjectionDisk.swift` 按精确检出锚点、标记、原件和实际内容裁决写入。正文以渲染字节或上次生成摘要核实。同路径接管复核旧链接后原子交换。正常接管只移除已确认且身份未变的旧链接。限定退出只披露可独立结束的旧交接授权。相同文件字节、链接目标和目录成员对应零写入。
- `SkillIndex.swift` 生成固定元技能名称与描述，按模式写出三列 `catalog.tsv` 或 `index.json`，原样写入合格的技能路径。诊断返回所选模式与磁盘实际模式、状态、CLI 健康、条数及分层估算。
- `DiscoveryRule.swift` 从宿主档案派生规则路径和固定指引，按成对标记维护 Reefward 归属段。
- `SkillIndexRow.swift` 定义 App 与内置查询工具共用的索引行。CLI 进程合同见 repo://Reefward/CLI/AGENTS.md。

## 索引与个人规则合同（L4–L6）

- 规则写入跟随 Antigravity 的按需条目。先生成可用索引，再写个人规则。当前规则有外链、受管段变动或归属不明时，报告实际规则路径的冲突，保留旧链接。
- 调和保留段外原字节及文件元数据，包括属主、属组、权限、ACL 与扩展属性。原子替换前从已打开的原文件复制元数据，并核对文件身份和变化时间。复制失败时保留原文件。追加时记录用户正文末尾的换行数。撤销完整标记段时，只清理仍存在的受管分隔换行。早期标记缺少计数时保留段前换行。无标记而存在相同指引时报告归属冲突。相同内容返回零写入。只有短段独占且带 Reefward 创建标记的规则文件才删除，用户的空文件保留。

- 不能原样写入两种格式的技能路径只触发该技能的冲突。其余合格行照常生成。
- `inspectIndex(for:requested:expectsIndex:homeDirectory:)` 只检查 Home 内本宿主的索引、入口与当前 App 的 helper。缺失索引目录且仍有已接管的按需主张时，返回不可用及修复说明，条数和预算为未知。缺失目录且无此类主张时，返回未生成和零。文件系统阻止归属检查时抛出错误。
- 逐入口盘点复用索引解析。用 `health.actualMode` 解释已读的模式，用 `indexCoverage` 判断完整性。仅在 `.verified` 下按 `.indexRow(目标路径)` 的完整路径判断本次磁盘收录。行的 `asFoundPath` 是索引数据文件。行目标单独对照登记投影；表的标记只证明表的归属。索引缺失、入口失效或归属或解析不足时，收录保持 Unknown，并附恢复指引。CLI 健康和磁盘收录独立，盘点只读 helper 元数据。
- 规则段盘点保留所在文件、行位置和索引行的目标路径。核实的段仅代表该宿主对应的固定指引；段外内容独立。将 `entries` 和 `conflicts` 按宿主及路径合并到当轮清单，保留全体消费者。重查使用本次结果。盘点只读，写入时分别按其入口复核权限和实物。
- 撤回按宿主逐步移除规则段、目标索引行和投影。余下可核实旧行按实际模式原样保留。保留其他消费者依赖的规则，并在每步前与完成时复核现场。读失败、共享依赖或正文缺证会阻断所涉撤回。失联解除仅在全部已有主张停用且确证无相关产物和待交接时给出零写计划。任一宿主的静态表或 CLI Top-5 行精确指向失联原件正文时，预览与重查报出索引文件及行目标，阻断解除并保留登记与整表。
- 已选宿主在同一专属个人受管投影上的版本候选随该入口披露并比较。写资格取自同路径、实物、身份和检出均一致的已确认归属。独立候选、其他宿主或其他路径引用待撤物时阻断。
- 预算采用字符数除以 4 后向上取整。L1 计固定名称、一个换行和描述。L2 计入口正文与静态表，或 CLI 最长的五条路径及行末换行。命中技能正文另计。
- CLI 的 `search` 链接由索引调和写入。链接缺失时，诊断保留可读的条数和 L1，L2 为未知。helper 缺失或不可执行时，调和报告 `.indexUnavailable`，诊断保留可读的数据事实。恢复 App 后用原模式调和即可修复。明确选择 `.catalog` 后通过同一入口生成静态表。
