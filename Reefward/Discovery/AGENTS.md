# Discovery 模块合同（L2）

模块职责: owns Discovery Scan：遍历 Scan Root、发现入口标注（DiscoveryOrigin）、Project Scan Root denylist 与 10 层深度保险、软链接解析、Canonical Path 去重防环、SKILL.md 解析校验（name 缺失/空白时回退安装目录名）与原文读取、Git 工作树根检测（`.git` 存在性，纯文件系统事实）、复制投影内容指纹（SHA-256、确定性、fail closed）、Scan Issue。默认 Personal Skill Root 从 HostProfile 读取。does not own 宿主规则与同名冲突诊断（归 HostProfile）、身份归因与指纹聚合（归 Identity）、Git 子进程（归 Git seam，#19）、持久化。

成员清单:
- `SkillDiscovery.swift`：`ScanOutcome`、`ScanIssue`、`DiscoveryOrigin`、`ManagedArtifactKind`、`ManagedOwnershipMarker`、`DiscoveredSkill`、`DiscoveredEntryPath`、`ScanResult` 值类型与 `Discovery` 命名空间。
- 公开入口：`Discovery.personalSkillRoots`（由 `HostProfiles.personalSkillRoots()` 派生）、`scanAll(personalRoots:projectRoots:)`、`scanPersonalRoots(_:)`、`scanProjectRoot(_:)`、`skillMarkdown(atCanonicalPath:)`、`contentFingerprint(ofSkillAtCanonicalPath:)`。
- 关键事实：`DiscoveredSkill.name` = frontmatter `name`，缺失或空白时回退 as-found 安装目录名（只作展示元数据）；`repositoryRootPath` = 最内层工作树根 canonical 路径（nil = 复制投影）；`ScanResult.candidateSourceRoots` 保留扫描中发现的 `.git` 工作树根，即使其 Skill 暂时为空；`contentFingerprint` 只为复制投影计算，覆盖全部常规文件的相对路径与字节，软链接只记目标字符串不跟随，读取不完整 = nil + Scan Issue（partial）；Project Scan Root 只扫描根下 10 层，集中排除 `.git`、依赖和构建产物目录，denylist 命中记 Scan Issue 但仍属 complete 的可信扫描几何，第 11 层截断另标记 partial；Personal Skill Root 不套用该 denylist 或深度上限，也不一刀切隐藏目录；root 不存在 = 正常空态。

反模式: 不调用 git 子进程；不把 Scan Issue 当 Skill；不用缓存或上次观察替代实时遍历；不在 Discovery 做身份归因或指纹聚合；内容指纹永不用于来源归因；读取不完整不得产出可合并指纹。

测试锚点: repo://ReefwardTests/DiscoveryTests.swift（扫描几何、软链接、Git 工作树根、内容指纹与 Scan Issue）；repo://ReefwardTests/DiscoveryPiRootsTests.swift（四宿主 scratch Home、静态索引、受管标记与 Git 上游保活）。

## `SkillDiscovery.swift` 文件合同（L3）

- `scanAll` 接收 Personal Skill Root 与 Project Scan Root 列表，返回 Skill、候选检出根、Scan Issue 和扫描完整度。`SkillMarkdown` 为发现与静态索引解析同一份 `SKILL.md` frontmatter，展开多行描述。受管投影用同一解析结果设置指定 frontmatter 键。
- Discovery 跳过合法静态索引的整个目录，为合法受管投影保留 `managedMarker`。标记无效或不可读时跳过目录，记录 Scan Issue，并标记扫描为 partial。
- `scanAll` 将受管投影锚定的有效 Git 工作树加入 `candidateSourceRoots`，只补查仍在该检出内的对应仓内路径。`.managedUpstream` 只提供来源事实。
- `ScanResult.entryPaths` 单列原见路径、发现根、项目范围、可读链接文本与已核实目标。当前扫描留空，#89 接入入口采集。空值只表示尚未采集。现有 `skills` 继续按 Canonical Path 在同根去重和防环。
