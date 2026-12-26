# 桌面个人目录读合同

`personal` 只定义跨包值和函数签名，不持有运行状态，不导入业务包或 MyGo。各实现包以编译期赋值核对签名，例如 `var _ personal.Scan = Scan`。测试才可导入 `testkit`。

## 按 #193 场景定位实现和检查

下表分配写入范围，检查在对应实现落地后运行。每票的测试与实现同目录。#200、#201、#202 独立依赖 `personal`，互不导入。各票先在仓库根运行 `go test ./...`。

| 票与写入目录 | 入口和结果 | 场景 | 检查 |
| --- | --- | --- | --- |
| #200 `internal/registry` | `registry.New(locations).Load()` 实现 `personal.Registry`，返回 `Records` 或带登记路径和原因的错误 | S1、S2、S3、S8、S10 | `go test ./internal/registry` |
| #201 `internal/discovery` | `Roots(home)`、`Scan(roots, records.Originals)`、`ReadText(dir, name)`、`ReadScannedText(dir, expected, name)` | S1、S4、S5、S7、S10、S11 | `go test ./internal/discovery` |
| #202 `internal/identity` | `ReadEvidence(locations, scan, records)` 读取本地证据，`Resolve(scan, records, evidence)` 纯计算得到 `Catalog` | S2、S5、S6、S7、S8 | `go test ./internal/identity` |
| #203 `internal/app`、`internal/readmodel`、`cmd/kitmesh` | `Open`、`Rescan`、`Model`、`Toggle`、`Search`、`Browse` 和原生主窗口 | S1–S4、S8、S9、S12 | `go test ./internal/app ./internal/readmodel ./cmd/kitmesh`，另用 repo://script/verify_desktop.py 复跑原生窗口 |
| #204 接续 #203 的目录 | `Read`、`CloseReader`、`Reader` 和原生阅读器 | S9–S12 | 同 #203，另验三端阅读交互 |

## 共享文件与边界

- `personal/registry.go` 定义 `Locations`、`Records`、`SkillID` 和 `Checkout`。生产入口提供用户 Home 和系统用户配置目录。Registry 从配置目录下的 `com.dimon.kitmesh/registry.json` 只读加载。项目根与个人原件分列，原件保留已有物理锚点。
- `pathmatch/directory.go` 的 `Directory` 供 Discovery 和 Identity 读取证据时共用。记录与扫描路径仅大小写不同时，逐级核对不同拼写是否指向同一目录。链接改指和区分大小写卷上的独立目录均不匹配。
- `personal/discovery.go` 定义 `ScanResult` 和 `Document`。只按目录打开登记原件，非目录逐项报告。同根按目录物理身份保留首个原见入口，跨根保留各安装和宿主。`Dir` 使用磁盘实际拼写，非 Git 原件沿用 `Root` 中登记的路径作为来源键。工作树另列，保留无技能的来源根。`Document.Files` 列出可选文本文件名。
- `personal/identity.go` 定义 `LocalEvidence` 和 `Catalog`。上游关联随行展示和搜索，不赋予 `SkillID`。登记和进度中的副本关联仅用于本轮核准且身份匹配的原件。受管标记按核准的登记根对应到实际目录，再核对技能身份和检出。无批次的副本按登记父目录判断历史匹配资格，按实际目录读取正文。接管完成后，原入口归入该副本行，保留原检出。未接管的库入口沿用自己的明确关联。安装按 `RowID` 关联展示行。
- `personal/reader.go` 固定 `Open`、`Browse` 和 `Reader` 的参数。App 和读模型各自定义返回类型。
- `testkit/fixture.go` 提供 `New(t)` 创建隔离目录，`Write(t, path, text)` 写入样本，`Repository(t, root, origin)` 提交本地目录，`Git(t, root, args...)` 操作样本历史。只传测试目录。用 `go test -v ./internal/testkit -run TestIsolatedCheckout` 复跑 `fixture_test.go` 的磁盘与 Git 读回。

## 主窗口、阅读器与读模型

- repo://internal/app/app.go 的 `Open` 和 `Rescan` 在桌面事件循环中异步读取，`Model` 订阅同一份 Signal。无事件循环时同步返回。repo://internal/app/app_test.go 从隔离目录核对 S1–S4、S8 的文件、链接、检出和来源。repo://internal/app/takeover_darwin_test.go 核对目录仅改大小写后的受管安装与历史来源。
- repo://internal/readmodel/browse.go 的 `Browse` 按完整目录确定账号层级，按命中行计数。搜索期间忽略折叠，清空后恢复。repo://internal/readmodel/browse_test.go 核对 S9。
- repo://cmd/kitmesh/window.go 的 `sourceGroup` 按 `GroupID` 保留焦点，`skillRow` 使用 `RowID` 区分同名结果。构建与窗口检查见 repo://docs/architecture/current-system-map.md 的「Go 桌面读合同」。
- repo://internal/readmodel/reader.go 的 `Reader` 按 `RowID` 从同一份 Catalog 取原件、检出和安装位置。打开、切换和重试都由 `Discovery.ReadScannedText` 先核对已打开目录的 `DirectoryID`，再按 `ReadText` 的规则读取直接文件。repo://internal/app/app.go 的 `Read` 失败时仅沿用同一行的可选文件名，`CloseReader` 保留浏览状态。repo://internal/app/reader_test.go 核对 S10、S11。
- repo://cmd/kitmesh/reader.go 的 `readerDialog` 用当前文件路径复制和定位。repo://script/verify_desktop.py 在隔离目录复跑 S9–S12。macOS 请求 Finder 显示文件，GitHub 托管运行器额外粘贴核对路径，避免覆盖本机剪贴板。
