# Git 模块合同（L2）

模块职责: owns 唯一 Git 子进程 seam、非交互环境、仓库 hook 屏蔽、单调时钟秒级 timeout、exit/stderr 与锁冲突原语的单次归一化、在途进程尽力终止及正交 `CheckoutGitFacts`；只读 inspection 同时读取本地 remote-tracking SHA。does not own Checkout Git State、九类失败、Eligible Update、检查运行或更新编排。

成员清单:
- `GitClient.swift`：`GitInspecting`、`GitExecuting.fetch(remote:upstreamRef:at:)`、`fastForward(to:at:)`、`terminateInFlight()`、`CheckoutGitFacts`、typed command error 与生产 `GitClient`；两个公开面共享唯一内部 runner，全部生产 Git 命令统一登记到同一在途进程表。本地命令默认 3 秒超时，联网命令（`fetch`、`stagePublicRepository`）使用独立超时（默认 30 秒）。fast-forward 只接受完整精确 SHA。

反模式: 不裁决业务状态；不读取 App Registry；不让第二个 `Process` runner 绕过本模块。

`inspectCheckout(at:scope:)` 的 `git status` 禁用可选锁与文件监视器，避免只读检查刷新 Git 索引或触发仓库监视器。

测试锚点: repo://ReefwardTests/GitEligibilityTests.swift（真实 git + file:// scratch；覆盖 fetch/ff-only、锁冲突原语与在途进程终止；零外网）。

## 远程 Git 首装

- `stagePublicRepository` 接收不含内嵌凭据的 HTTPS、`ssh://`、SCP 风格 SSH 及 GitHub `owner/repo` 地址。SSH 远端直接走非交互本机凭据（`anonymous: false`、仅允许 `ssh` 协议）；HTTPS 远端优先匿名 clone，仅在认证或私有仓失败时回退一次非交互本机凭据（`anonymous: false`，移除 `credential.helper=`）。`StagedCheckout` 保留同卷临时路径、无覆盖的最终路径与凭据模式；失败和取消只释放临时材料。

## 工作树归并

- `GitInspecting.commonGitDir(at:)` 只读返回公共 Git 目录的绝对路径，查询失败返回 nil。归并规则归 Discovery。
