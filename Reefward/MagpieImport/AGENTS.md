# MagpieImport 模块合同（L2）

本模块持有所选 Magpie 旧库的只读输入、旧记录、原件证据和逐入口事实合同。原件裁决归 Identity。预览状态和操作归 AppModel。

## 成员与调用合同（L3–L6）

- `MagpieImport.swift` 提供 `MagpieReading.read(root:scope:) async throws -> MagpieImport.Facts`。单次读取的 `root` 指向用户选定的旧库，`Scope` 冻结本轮允许读取的个人根、项目根和已登记原件，以及 Registry 的来源映射和接管记录快照。选择旧库仅授权该库内的读取。范围外链接保留原见路径和链接文本，目标保持 Unknown。
- `MagpieImportReader.swift` 读取所选库的 `library.json`、`library/skills` 和 `skill-router`。有效空库返回空清单。缺清单、不可读和格式错误分别抛出 `ReadProblem`。单个坏记录、重复库位、未知宿主和旧规则缺口进入 `Facts.gaps`，其余记录照常返回。
- 逐路径核对读取范围。遇到软链接时先取得链接文本，再检查目标是否受本轮范围授权。历史位置、旧分发记录和项目放置规则只提供线索。当前入口与配置吻合时才记录 Magpie 分发归属。项目名单独立于个人本机关闭。版本候选只描述已见路径。
- `RecordID` 在一次库快照内唯一，连接旧记录、`OriginalEvidence.recordID` 和 `Entry.recordIDs`。显示名称、历史位置和来源线索均不建立 Skill Identity。
- `Location` 保留原见路径、范围、重叠项目根、入口种类和行或段。相同位置的多个读者放入同一条 `Entry.byHost`。不同原见路径分别保留。整条入口的 `sharedConstraint` 包含受影响路径与依据，逐宿主的 `control` 仅表示已有名单的控制粒度。
- `HostFact` 分别保留触达依据、原宿主标识、名单、启用、分发归属、控制粒度和证据。未列名可与共读同时成立。规则证据单独保存在 `Record.rules`。明确仅手动、单一禁隐式标志和直接分发分别表达。
- `OriginalEvidence` 保留旧库存本、范围内候选和相关缺口。完整且独立位于旧库内的可读实体记 `legacyCopy.known(true)`，已核实不存在时记 `known(false)`，不能确认时记 `unknown`。候选保留观察到的物理锚点、当前库链接或来源映射，以及来源、相对路径和正文各自的核对结果。候选为空时用 `gaps` 区分已查清和证据不足。
- 所有返回值只描述观察和缺口。读取与归因不得写旧库、原件、Reefward 持久库或宿主，不触发同步或停发。

## LIB-05 后续写入与测试入口

应用和测试目标已登记下列文件。后续票复用现有 Xcode 登记。共享合同、合成样本和聚焦验收留在 #94。

| 票 | 实现及文档归属 | 测试入口 | 父 Spec 场景 |
| --- | --- | --- | --- |
| #95 | `MagpieImportReader.swift`、本页的读取实现合同 | repo://ReefwardTests/MagpieImportReaderTests.swift | S1、S2、S3、S7、S9、S10、S11 |
| #96 | repo://Reefward/Identity/OriginalEvidence.swift、repo://Reefward/Identity/AGENTS.md | repo://ReefwardTests/OriginalEvidenceTests.swift | S1、S2、S8、S10 |
| #97 | repo://Reefward/AppModel/AppModel.swift、repo://Reefward/AppModel/MagpiePreviewState.swift、repo://Reefward/Views/ContentView.swift、repo://Reefward/Views/MagpiePreview.swift、对应模块合同、愿景和系统地图 | repo://ReefwardTests/MagpiePreviewTests.swift | S1–S11 |

repo://ReefwardTests/MagpiePreviewFixtures.swift 的 `Reader(response:)` 实现同一读取合同。可以注入完成、延迟或失败的响应。默认 `reader` 返回一条共享入口，Codex 列名且启用，Pi 仅共读，原件证据有范围外缺口。repo://ReefwardTests/MagpieImportContractTests.swift 核对宿主事实和原件须保持 Unknown。

从工作树运行读取与共享合同的聚焦测试。测试宿主、构建结果和测试报告使用同一临时目录。

```sh
reefward_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/reefward-95.XXXXXX")"
mkdir "$reefward_test_dir/home"
CFFIXED_USER_HOME="$reefward_test_dir/home" TEST_RUNNER_CFFIXED_USER_HOME="$reefward_test_dir/home" \
  xcodebuild test -project Reefward.xcodeproj -scheme Reefward \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$reefward_test_dir/DerivedData" \
  CODE_SIGNING_ALLOWED=NO -only-testing:ReefwardTests/MagpieImportContractTests \
  -only-testing:ReefwardTests/MagpieImportReaderTests
```
