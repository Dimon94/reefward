# Runs 模块合同（L2）

模块职责: owns Check Run 的全量冻结 scope、有界并发 fetch（同仓串行）、身份复核、逐项发布与汇总；owns Update Run 两段式流程（fetch 重查、精确 SHA 计划、确认取消、确认后实时身份、资格与影响复核、重取同一 upstream、ff-only、post-verify）、九类稳定失败及对应 terminal 审计调用。单份计划只操作一份物理检出。调用方持有批次、顺序与确认。Run 瞬态不持久。

成员清单:
- `CheckRun.swift`：`CheckRunner.startCheck(scope:)`、`UpdateRunner.prepareUpdate(request:checkContinuing:)`、`cancelPrepared(_:)`、`executeConfirmed(_:checkContinuing:recheckImpact:)`、`UpdatePlan`、`UpdateRunFailureReason` 与两类 run 的事件/结果值类型。

依赖: Git、Eligibility、Registry、Audit。does not own Git Fact、观察/审计物理 IO、UI 投影或第二把互斥锁。

反模式: 不持久 run；不新增局部检查；UpdatePlan 之外不保存当次目标；不按 ref 合并或移动其他检出；不在身份漂移后执行；不自动重试、回滚、reset、force、stash 或 checkout；不持久原始 Git 输出。

测试锚点: repo://ReefwardTests/CheckRunTests.swift（含零网络 scratch Update Run 的成功、lock-busy、tip-changed、ff-rejected 与 verification-failed 路径）。
