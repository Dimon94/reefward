# MagpieImport 模块合同（L2）

本模块持有所选 Magpie 旧库的只读输入、旧记录、原件证据和逐入口事实合同。原件裁决归 Identity。预览状态和操作归 AppModel。

## 成员与调用合同（L3–L6）

- `MagpieImport.swift` 提供 `MagpieReading.read(root:scope:) async throws -> MagpieImport.Facts`。单次读取的 `root` 指向用户选定的旧库，`Scope` 冻结本轮允许读取的个人根、项目根、当前项目检出发现结果，以及 Registry 的来源映射和接管记录快照。已登记的原件仅授权对应仓内路径。选择旧库仅授权该库内的读取。范围外链接保留原见路径和链接文本，目标保持 Unknown。
- `MagpieLibraryAccess` 管理目录选择器返回的短期 security scope。迁移页和安装来源会话各自持有本轮访问，释放时结束授权。
- `MagpieImportReader.swift` 解码所选库的 `library.json`，编排库位、宿主入口和历史线索的盘点。个人入口由 HostProfile 按 `Scope.homeDirectory` 归因，读取仍受所选范围约束。有效空库返回空清单。缺清单、不可读和格式错误分别抛出 `ReadProblem`。单个坏记录、重复库位、未知宿主和旧规则缺口进入 `Facts.gaps`，其余记录照常返回。
- `MagpieScopedDisk.swift` 在每次读取前核对范围。遇到软链接时先取得链接文本，再核对解析后路径。个人范围来自 `HostProfiles.personalSkillRoots`。检出的 Git 来源只读精确的 `.git/config`，此权限不延伸到同检出的其他原件。
- `MagpieHostDirectories.swift` 保存未支持宿主的默认技能目录证据。裁决只覆盖宿主默认配置的家目录相对路径；证据不完整或无证据的宿主一律保留待核实。`Record.unsupportedReaders` 按入口路径给出会读取、待核实和不受影响三组名单宿主。
  - 全部证据于 2026-12-21 核对，仅覆盖宿主默认配置，路径为家目录相对路径。
  - Copilot CLI 读 `.copilot/skills`、`.agents/skills`：来源 https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference 的 Skill locations 一节；`.claude/skills` 被列为项目级位置，家目录本身即项目时无法证实，保留待核实。
  - Craft Agents 读 `.agents/skills`、`.claude/skills`：来源 craft-ai-agents/craft-agents-oss@cfe64f4919981e02c31b4c0b875936828b98c981 的 packages/shared/src/skills/storage.ts 与 agent/claude-agent.ts；settingSources 缺省，按 https://code.claude.com/docs/en/agent-sdk/skills 该 SDK 加载 ~/.claude/skills。
  - Hermes Agent 读 `.hermes/skills`：来源 NousResearch/hermes-agent@14954c7c649788c883d2da572e0ed39c121da035 的 agent/skill_utils.py 与 hermes_cli/config_defaults.py；skills.external_dirs 默认为空，可信项目可追加 `.agents/skills`，该目录保留待核实。
  - Droid 读 `.factory/skills`、`.agents/skills`、`.agent/skills`：来源 Factory Droid skills 文档（docs.factory.ai）的技能位置表。
  - OpenCode 读 `.config/opencode/skills`、`.claude/skills`、`.agents/skills`：来源 https://opencode.ai/docs/skills/。
  - Grok Build 读 `.grok/skills`、`.agents/skills`、`.claude/skills`、`.codex/skills`：来源 https://docs.grok.com/build/agents-window/skills；证据不完整，不证伪其他目录。
  - Alma 读 `.config/alma/skills`、`.agents/skills`、`.claude/skills`、`.codex/skills`：来源 Magpie d6f224b544d2d48613c9e9dcd8c6a7697589e0ce 的 src/internal/library/targets.go；证据不完整，不证伪其他目录。
  - Cursor 无读取证据：Cursor skills 文档现重定向到 docs.grok.com，正文只提 Grok Build，没有 Cursor 的直接证据，一律保留待核实。
- `MagpieImportEntries.swift` 核实现有入口与逐宿主分发归属。当前入口与配置吻合时才记录 Magpie 分发归属。Reefward 所有权标记、接管记录和宿主槽位吻合时保留物理归属与依据。逐条旧记录只有核实相同来源键、仓内路径与物理检出后才记录 Reefward 分发归属。异源时记录冲突，原件未核实时保留 Unknown。项目名单独立于个人本机关闭。版本候选只描述已见路径。范围外的旧命令路径留在历史证据和范围缺口中。
- `RecordID` 在一次库快照内唯一，连接旧记录、`OriginalEvidence.recordID` 和 `Entry.recordIDs`。显示名称、历史位置和来源线索均不建立 Skill Identity。
- `Location` 保留原见路径、范围、重叠项目根、入口种类和行或段。相同位置只保留一条物理入口。`Entry.hostsByRecord` 按记录和宿主保存名单、启用、归属和冲突。不同原见路径分别保留。整条入口的 `sharedConstraint` 保留共读和聚合路由的约束。名单上未支持的宿主按 `HostSkillDirectories` 证据裁决：证实读取入口目录的宿主保持联动，证据未核实或不完整的宿主保持待核实并点名，逐一证实不读时才判独立。宿主默认目录本身是软链接或无法核实类型、或目录内的链接穿越此入口或其父目录、或链接结构无法核实时，该宿主保持待核实；直达原件的链接不计入。遍历覆盖全部嵌套目录和链接到的目录，每个目录只走一次。该项检查只读名称、类型和链接文本，跟随链接可能走出个人根，不读文件内容。路由成员保留共用路由和其他已见成员路径。逐宿主的 `control` 仅表示已有名单的控制粒度。
- `HostFact` 分别保留触达依据、原宿主标识、名单、启用、分发归属、控制粒度和证据。`physicalAuthority` 保留已核实的 Reefward 入口所有权，`authority` 保留该记录的分发归属。`hasEnabledDistribution` 要求该记录的档案归因、名单、启用与分发归属均已核实，共读者只列影响。明确仅手动、单一禁隐式标志和直接分发分别保存在 `Record.rules`。单纯地址写入 `Record.historicalLocations`，只供查看。
- `MagpieImportOriginals.swift` 生成旧库存本、范围内候选、缺口与已核实不存在的路径证据。库位和可读正文均独立落在旧库内时才记 `legacyCopy.known(true)`。库位内正文指向范围内的库外文件时记 `legacyCopy.known(false)`，在 `legacyBodyDependency` 保留链接位置、正文落点与补证动作。来源映射独立复验。确认库位或授权范围内的链接目标不存在，且没有其他缺口时，传 `known(false)`、空候选和空缺口。路径与原因在 `OriginalEvidence.absence`。未核实提示、部分文件、范围外或不可读继续保留证据缺口。候选保留物理锚点、引用，以及来源、相对路径和正文的核对结果。来源映射复用当前完整 Discovery Scan 的项目检出集合，逐候选核实。扫描有缺口时保留 Unknown。正文最终指回旧库的路径保留为依赖证据。调用限制使用 Discovery 的根字段解析。
- 已核实的目录原件命中接管记录的原件路径时，在本轮范围内复验 Git 来源键、仓内相对路径与具体检出。匹配的锚点存于 `Record.managedFolderOriginal`，供预览关联已有主张。该核对独立于宿主入口和分发别名，与受管投影归属复用同一原件匹配规则。
- 所有返回值只描述观察和缺口。读取与归因不得写旧库、原件、Reefward 持久库或宿主，不触发同步或停发。

## 一键接管（#142）

- `MagpieOneClickTakeover.swift` 定义 `MagpieCLIExecuting`（生产实现 `LiveMagpieCLIExecutor` 仅调用 `magpie library skill agents` / `rm` / `take-over`，绝不直接改写 `~/.config/magpie/library.json`）、`MagpieTakeoverProvider`（实现 `Reefward/Takeover/TakeoverEngine.swift` 的 `TakeoverProvider` 协议）及兼容包装 `MagpieOneClickTakeoverEngine`（委托给 `TakeoverBatchEngine` 执行、中断恢复与整批撤销，账本仍为 `magpie-takeover-journal.json`）。
- 仅处理本机已安装的四个受支持宿主（Claude Code、Codex、Pi、Antigravity），未适配或未安装工具的技能目录与分发名单保持逐字节不变。
- 端到端验收见 repo://ReefwardTests/MagpieOneClickTakeoverE2ETests.swift（隔离 HOME + 真实 Magpie CLI 覆盖 S1–S7，含全部 4 个写入检查点中断恢复）。

## LIB-05 测试入口

- repo://ReefwardTests/MagpieImportReaderTests.swift、repo://ReefwardTests/OriginalEvidenceTests.swift 与 repo://ReefwardTests/MagpieImportContractTests.swift 覆盖范围边界、原件裁决与只读契约。

从工作树运行读取与共享合同的聚焦测试。测试宿主、构建结果和测试报告使用同一临时目录。

```sh
reefward_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/reefward-lib05.XXXXXX")"
mkdir "$reefward_test_dir/home"
CFFIXED_USER_HOME="$reefward_test_dir/home" TEST_RUNNER_CFFIXED_USER_HOME="$reefward_test_dir/home" \
  xcodebuild test -project Reefward.xcodeproj -scheme Reefward \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$reefward_test_dir/DerivedData" \
  -resultBundlePath "$reefward_test_dir/focused.xcresult" \
  CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO \
  -only-testing:ReefwardTests/MagpieImportContractTests \
  -only-testing:ReefwardTests/MagpieImportReaderTests -only-testing:ReefwardTests/OriginalEvidenceTests \
  -only-testing:ReefwardTests/MagpiePreviewTests -only-testing:ReefwardTests/DiscoveryTests
```

## LIB-08 原件迁出

- `OriginalEvidence.legacyDirectory` 只随完整旧库存本返回。AppModel 再次核实唯一记录与原件后调用 `MagpieExport`。旧库和宿主仍只读。
- `MagpieExport` 持有本次复制的路径、目录身份和文件清单。仅复制用户选中的旧库 Skill，保留文件与权限和可独立解析的内部相对链接。目的地位于旧库、个人宿主根或项目宿主路由时阻断。依据实际目录认出大小写变体和路径别名。迁出及补登记共用只读文件树证据，记录目录和常规文件权限以及链接自身的目标文字。外链、不可读或不支持的内容阻断。半成品留在临时位置，完成核对后用排他移动发布，不覆盖目标。
- 本地来源登记由 AppRegistry 按新目录身份写入。失败保留完整新目录。逐宿主交接仍由 AppModel 通过原复核与确认路径执行。
