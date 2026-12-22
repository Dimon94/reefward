# VAL-08 M8 新主窗口自动段观察

- build_commit: `67c06f296087b575f29086b7993bee3816112bae`
- evidence_scope: isolated fixture preview and read-only UI actions
- public_path_policy: personal paths redacted

## Isolation gate

应用以隔离 `HOME` 和 `CFFIXED_USER_HOME` 启动，但进程仍显示宿主已有个人 Skill 清单。脱敏门禁读回见 `val-08-isolation-readback.md`，SHA-256 为 `77e60abbfb7d2716f5f7da95143699c3493c56ed1d6c6802317df9a39e73688d`。为保持 fail closed，本轮没有执行安装确认、宿主投影、更新、停用或解除管理写入。P1–P4 记为 `Unknown`。

恢复动作是在能证明隔离 Home 生效的运行上下文中重跑 P1–P4。

## P1–P4

| task | result | observation | recovery |
| --- | --- | --- | --- |
| P1 installation | Unknown | 新主窗口的添加来源流程接受隔离 fixture 路径并显示一个可选 Skill。未确认安装。 | 通过隔离 Home 门禁后重跑。 |
| P2 host level | Unknown | 新预览显示宿主选择和四档调用方式。未执行宿主写入。 | 通过隔离 Home 门禁后重跑。 |
| P3 check/update | Unknown | 本轮未执行检查或更新写入。 | 通过隔离 Home 门禁后重跑。 |
| P4 disable/release | Unknown | 本轮未执行停用或解除管理写入。 | 通过隔离 Home 门禁后重跑。 |

## P5 keyboard

`通过`。Tab 聚焦搜索框，键盘输入可以筛选列表。继续 Tab 后，Return 打开调用档位弹层，Escape 关闭弹层且未改变状态。

## P6 VoiceOver

`Unknown`。本轮没有自动开启 VoiceOver。恢复动作是由真人开启 VoiceOver，只用 VoiceOver 和键盘重走 P1–P5，并记录读屏名称、停顿、误读和恢复。
