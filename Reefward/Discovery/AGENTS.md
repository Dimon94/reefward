# Discovery 模块合同（L2）

模块职责: owns Discovery Scan：遍历 Scan Root、发现入口标注（DiscoveryOrigin）、Project Scan Root denylist 与 10 层深度保险、软链接解析、Canonical Path 去重防环、SKILL.md 解析校验（name 缺失/空白时回退安装目录名）与原文读取、Git 工作树根检测（`.git` 存在性，纯文件系统事实）、复制投影内容指纹（SHA-256、确定性、fail closed）、Scan Issue。默认 Personal Skill Root 从 HostProfile 读取。does not own 宿主规则与同名冲突诊断（归 HostProfile）、身份归因与指纹聚合（归 Identity）、Git 子进程（归 Git seam，#19）、持久化。

成员清单:
- `SkillDiscovery.swift`：`ScanOutcome`、`ScanIssue`、`DiscoveryOrigin`、`ManagedArtifactKind`、`ManagedOwnershipMarker`、`DiscoveredSkill`、`DiscoveredEntryPath`、`ScanResult` 值类型与 `Discovery` 命名空间。
- 公开入口：`Discovery.personalSkillRoots`（由 `HostProfiles.personalSkillRoots()` 派生）、`scanAll(personalRoots:projectRoots:)`、`scanPersonalRoots(_:)`、`scanProjectRoot(_:)`、`skillMarkdown(atCanonicalPath:)`、`contentFingerprint(ofSkillAtCanonicalPath:)`。
- `DiskDirectoryIdentity.matches` 比较现存目录物理身份。校验尚未创建的末级目录时，只有父目录确为同一物理目录才按末级名称比较。卷不区分大小写或无法核实该能力时，大小写变体按可能相同处理。
- 关键事实：`DiscoveredSkill.name` = frontmatter `name`，缺失或空白时回退 as-found 安装目录名（只作展示元数据）；`repositoryRootPath` = 最内层工作树根 canonical 路径（nil = 复制投影）；`ScanResult.candidateSourceRoots` 保留扫描中发现的 `.git` 工作树根，即使其 Skill 暂时为空；`contentFingerprint` 只为复制投影计算，覆盖全部常规文件的相对路径与字节，软链接只记目标字符串不跟随，读取不完整 = nil + Scan Issue（partial）；Project Scan Root 只扫描根下 10 层，集中排除 `.git`、依赖和构建产物目录，denylist 命中记 Scan Issue 但仍属 complete 的可信扫描几何，第 11 层截断另标记 partial；Personal Skill Root 不套用该 denylist 或深度上限，也不一刀切隐藏目录；root 不存在 = 正常空态。

反模式: 不调用 git 子进程；不把 Scan Issue 当 Skill；不用缓存或上次观察替代实时遍历；不在 Discovery 做身份归因或指纹聚合；内容指纹永不用于来源归因；读取不完整不得产出可合并指纹。

测试锚点: repo://ReefwardTests/DiscoveryTests.swift（扫描几何、软链接、Git 工作树根、内容指纹与 Scan Issue）；repo://ReefwardTests/DiscoveryPiRootsTests.swift（四宿主 scratch Home、静态索引、受管标记与 Git 上游保活）。

## `SkillDiscovery.swift` 文件合同（L3）

- `scanAll` 接收 Personal Skill Root 与 Project Scan Root 列表，返回 Skill、候选检出根、Scan Issue 和扫描完整度。`projectCheckouts` 只记录项目扫描在范围、排除规则和深度内实际到达的含 `.git` 目录或文件的检出。`SkillMarkdown` 为发现与静态索引解析同一份 `SKILL.md` frontmatter，展开多行描述，并允许限定读取的原文直接复用根字段解析。`DiscoveredSkill.verifiedName` 只保留已读到的 frontmatter 名称。受管投影用同一解析结果设置指定 frontmatter 键。
- `SkillMarkdown.rendered` 在 `forManagedProjection` 模式下将单行未加引号且含冒号后接空格或制表符的 `description` 输出为 YAML 单引号字符串，保留已解析的值。投影生成与盘点共用该模式，已安装正文的隔离比较沿用默认渲染。
- Discovery 跳过合法静态索引的整个目录，为合法受管投影保留 `managedMarker`。标记无效或不可读时跳过目录，记录 Scan Issue，并标记扫描为 partial。
- `ManagedOwnershipMarker.isStructurallyValid` 校验 schema 版本及各产物标记的字段组合。Discovery、登记投影只读盘点和磁盘索引归属共用此判据。
- 投影标记可带 `generatedBodySHA256`。旧标记继续解码。ManagedProjection 用摘要核实上次生成的正文；Discovery 的发现与归属仍取标记的身份字段。
- `scanAll` 将受管投影锚定的有效 Git 工作树加入 `candidateSourceRoots`，只补查仍在该检出内的对应仓内路径。`.managedUpstream` 只提供来源事实。
- `ScanResult.entryPaths` 保留每个扫描根下的原见入口。同目标的多个链接和目录别名各有一条记录。重叠根保留各自依据。汇总影响时，同一范围和原见路径的宿主只计一次。`skills` 与候选检出根沿用原有内容遍历口径。
- `entryPathIssues` 保留只影响入口盘点的缺口，包括别名入口缺口和 Personal Skill Root 自身的断链。`outcome` 表示内容扫描完整度，为来源映射和更新资格提供依据。Project Scan Root 失效和内容遍历中的根内断链继续计入内容扫描结果。只读调用面传 `discoverMarkerCheckouts: false`，在盘点入口内仅由扫描范围与登记原件确定检出。
- `linkTarget` 保存原见路径上最近一条已扫描软链接的原始文本。断链的 `canonicalTarget` 为空。无效标记的入口保留已核实的目录目标，`issues` 给出标记路径和原因。重查使用本轮文件系统事实。受管上游与合法静态索引走各自的来源和索引检查入口。

## `RootScan.visit` 遍历合同（L4、L6）

- 别名复用本轮读到的相对目录成员，从各自原见扫描根计算深度，分别套用原见路径和 Canonical Path 的排除规则。祖先 Canonical Path 阻止环展开，首次经过 Canonical Path 的内容路径继续决定 `skills` 和候选检出根。测试见 repo://ReefwardTests/DiscoveryTests.swift 的 `testProjectDirectoryAliasesObserveTheirOwnDepthAndExclusions`。

## 公开 Git 首装

- `scanPublicCheckout` 在临时检出内找原件，外部链接受检出边界限制。受保留的所选根只读本目录的 Skill，保持原件的物理检出身份。扫描和正文指纹都报告读取失败。投影标记的可选生成摘要不参与归属。

- 本地文件夹预览沿用有界扫描。候选只提供所选范围内的目录事实。应用只为已登记且目录锚点仍一致的本地原件启用单技能扫描。

## `HostProjectRecords.swift` 文件合同（L3）

- `HostProjectRecordReader.read` 只读解析 `~/.claude.json` 的 `projects` 与 `~/.codex/config.toml` 的 `[projects.*]`，返回仍存在、通过护栏且含项目技能根的目录，并在 `HostProjectRecordScan.skillRootsByProject` 中保留当轮发现的技能根路径供单次复用。记录损坏、不可读或全部缺失时返回可直接展示的说明，不阻断手动目录。
- `deduplicateWorktrees` 按公共 Git 目录与仓内相对路径归并工作树，优先保留主工作树；链接工作树的 `commonGitDir` 查询经有界并发（上限 6）执行并响应取消，保持确定性输出顺序。同一仓库的不同子目录各列一项。Git 查询由调用方经 Git seam 注入。
- 验收见 repo://ReefwardTests/ProjectSkillsE2ETests.swift。
