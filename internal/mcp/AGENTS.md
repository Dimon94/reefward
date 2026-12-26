# Claude Code 个人 MCP 合同

`library.go` 定义表单、定义、登记版本、待办、错误和构造签名。`projection.go` 定义个人目标、归属和写入证据。共享包只依赖 `personal`，不持有运行状态。测试 `contract_test.go` 用 `testkit.New(t)` 和拒绝调用的桩检查接线。仓库根运行 `go test -v ./internal/mcp/...`。桩通过只证明合同可调用、失败明确且没有写入或启动命令。

## 实现包各自导入 mcp，面板负责组合

每票独占下表目录及其中测试。各包用 `var _ mcp.NewProjection = New` 等赋值核对构造签名。构造只接线，读取错误由方法返回。#208 与 #210 互不导入。#211 用同一份 `loc personal.Locations` 组装 `panel.New(library.New(loc, projection.New(loc)))`。

| 票与独占目录 | 构造签名 | 唯一写入范围 |
| --- | --- | --- |
| #208 `internal/mcp/projection/` | `New(personal.Locations) mcp.Projection` | `Home/.claude.json` 顶层 `mcpServers` 的受管键，以及 `ConfigDir/com.dimon.kitmesh/mcp/projection/` 下的阶段、单槽和回执 |
| #210 `internal/mcp/library/` | `New(personal.Locations, mcp.Projection) mcp.Library` | `ConfigDir/com.dimon.kitmesh/mcp/library/` 下的定义、登记版本、待办和关联写入 |
| #211 `internal/mcp/panel/` | `New(mcp.Library) mcp.Panel` | 分区、草稿和移除确认。复用 #193 的窗口和导航 |

测试只用隔离 Home、应用数据、宿主配置和工作目录。生产和测试均从注入目录定位，不改技能登记。宿主替换时点与回执故障由 #208 在包内控制，登记落盘故障由 #210 在包内控制。#210 可注入受控 Projection。失败返回 `*mcp.Failure`，保留可用的 Snapshot 或 HostFact。字段错误以 `Name`、`CommandLine`、`Environment` 定位草稿。禁止输出命令原文、展开值、单槽和回执。

## 操作和归属分别核对

登记、待办和恢复记录中的服务器都必须有分配表。未分配用空对象表示。分配表缺失或为 null 时，Library 返回带登记路径的 ReadFailed，保留原文件。

1. Panel 把提交交给 Save 或 Resolve，Reload 调用 Read。操作已有条目时必须携带 Before。分配、重新分配、撤回、启用和暂停取自所见列表行，编辑和移除取自打开编辑页时的登记。Library 持锁加载后核对版本、定义与未核实标记。缺少前态或登记不符时返回 RegistrationChanged，不写登记、待办或宿主。通过后才持久化唯一操作 ID、原登记和意图。新增或移除用 nil 表达缺失。Edit 保持 ID、开关与分配。仅启用且分给 `personal.Claude` 才需要入口。无入口变化不写宿主，也不取代上次宿主写入。
2. 普通 Inspect 不带操作 ID。Apply 带本次 ID、原目标与上次完成登记时保存的 Ownership。新增不带归属。Projection 按文件串行，核实最新目标及提交前整份字节与存在性。S12 允许文件身份改变且目标原样，保留最新邻项。读回返回新目标，撤除返回原名和 Missing。只有 Managed 且无错误才可展示已写入，调用情况另验。
3. Library 交付前可判定 NotWritten。交付后用原请求目标和操作 ID 调 Inspect。Projection 记录进入替换阶段，只有明确未写才返回 NotWritten。无差异以 NotWritten 和 nil 错误返回。实际替换后回执绑定操作、条目、个人目标、本次提交文件身份和写后摘要。恢复原缺失时记录移除成功并核对仍缺失。严格核对通过才返回 Written 和写后目标。缺证、同值新文件或无法核对均为 WriteUnknown。普通登记的 Ownership 不能替代回执。
4. Pending 期间隐藏 LastWrite。确认未写允许 Retry、Cancel。Written 且目标及登记前态均匹配才可 CompleteRegistration，零宿主写入。未知时可 Reload 再核对，KeepHost 只结束待办，保留原登记，撤销争议归属并标记 Unverified。新增未完成不入库。争议键不能补记、删改或恢复。
5. 正常列表以 LastWrite.Operation 发起 Restore。Library 核对关联 ID、写后版本或缺失及原名空闲。以新 ID 及指向原写入 ID 的 RestoreOf 调 RestoreLastWrite。Projection 严格核对同笔单槽、回执和现场，恢复原字节或原缺失。恢复本身独立记证，沿用待办规则。Library 只回退关联登记，保留其他条目。

## #206 场景按公开入口分工

每行依次列出 #211 Panel、#210 Library、#208 Projection 的入口。真实新会话与窗口取证归 #211。

| 场景 | Panel | Library | Projection |
| --- | --- | --- | --- |
| S1 表单校验与取消 | Reload、Submit | Read、Save | 无 |
| S2 添加与重开 | Submit、Reload | Save、Read | Apply、Inspect |
| S3 改名与参数 | Submit | Save | Apply |
| S4 暂停与恢复 | Submit、Reload | Save、Read | Apply、Inspect |
| S5 分配与撤回 | Submit | Save | Apply |
| S6 确认移除 | Submit、Reload | Save、Read | Apply、Inspect |
| S7 同名冲突 | Submit | Save、Resolve | Apply、Inspect |
| S8 文件漂移 | Submit、Reload | Save、Read、Resolve | Apply、Inspect |
| S9 中断补记与退出 | Submit、Reload | Save、Read、Resolve | Apply、Inspect |
| S10 恢复上次写入 | Submit、Reload | Resolve、Read | RestoreLastWrite、Inspect |
| S11 启动失败与脱敏 | Submit | Save | 沿用 S2，调用由新会话验证 |
| S12 宿主换文件 | Submit、Reload | Save、Read | Apply、Inspect |
