# VAL-08 隔离 Home 门禁读回

- run_type: automatic UI preparation
- `HOME`: `/tmp/val08-isolated-home`
- `CFFIXED_USER_HOME`: `/tmp/val08-isolated-home`
- expected: 应用只读取隔离 Home 的 Skill 根
- observed: 应用窗口仍显示宿主个人 Skill 根，隔离门禁失败
- write_policy: 未确认安装、投影、更新、停用或解除管理
- path_policy: 宿主路径统一脱敏，不记录个人绝对路径

本读回只证明自动段的隔离门禁结果。它不能替代独立用户的 P1–P6 记录。
