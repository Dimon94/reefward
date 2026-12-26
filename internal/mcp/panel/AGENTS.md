# 主窗口 MCP 分区

在主窗口内容列中调用 `View(loc)`，与技能页共用个人目录。窗口和分区导航由应用入口维护。面板不启动命令，不记录输入、展开值或回执。

- `panel.go` 的 `New` 接收 Library。`Submit` 仅接受一项变更或处理动作，`Reload` 只读。
- `view.go` 从快照展示数量、分配、总开关和配置读回。控件用服务器 ID 定位。行内操作提交该行所见的登记，登记变化时提示重新核对。待办只展示 Library 允许的动作，恢复只在正常列表提供。
- `editor.go` 保留草稿和打开时的登记。按 repo://internal/mcp/library.go 的 `Draft.CommandLine` 规则回填命令，Windows 路径保留原有反斜杠。保存编辑与确认移除都提交原登记。取消移除回到草稿。登记已变化时提示退出编辑、重新核对并再次确认。
- `view_test.go` 用 MyGo 测试器操作真实面板和隔离个人目录。运行 `go test -v ./internal/mcp/panel/...`。正式窗口与新会话证据另取。
