# VAL-08 M8 新主窗口隔离自动段观察

- build_commit: `67c06f296087b575f29086b7993bee3816112bae`
- run_type: isolated HOME automatic UI pilot
- evidence_file: `/tmp/val08-pilot-run-isolated.json`
- evidence_sha256: `45f040db964ba5d4f474cf1f7a2cf61402ef74420cebb399aa4a260f48402da6`
- public_path_policy: personal paths redacted

## Isolation gate

直接启动独立 Bundle 后，窗口只显示隔离 fixture 的 1 个 Skill。`HOME` 与 `CFFIXED_USER_HOME` 均为 `/tmp/val08-isolated-home`。Registry 位于隔离 Home，宿主个人 Skill 数量为 0。运行结束读回没有宿主投影，`registry.json` 的 `managedSkills` 为空，VAL-01 账本未改动。

## P1–P4

| task | result | observation | recovery |
| --- | --- | --- | --- |
| P1 installation | pass | 添加来源接受隔离 fixture。原件入库后选择 Codex，确认宿主投影和索引读回相符。 | 无 |
| P2 host level | pass | 打开调用面档位弹层，将 `按需搜索` 改为 `常驻自动`，读回成功提示和列表状态。 | 无 |
| P3 check/update | pass | 检查完成，读回 `成功 0 · 失败 0 · 不适用 0`。 | 无 |
| P4 disable/release | pass | 选择移除，读回 `已移除`、列表状态 `停用`，隔离宿主投影已移除。 | 无 |

## P5 keyboard

`pass`。聚焦搜索框并输入 fixture 名称。Tab 移到调用面按钮。Return 打开调用档位弹层。Escape 关闭弹层且未改变状态。

## P6 VoiceOver

`Unknown`。本轮没有自动开启 VoiceOver。恢复动作是由真人开启 VoiceOver，只用 VoiceOver 和键盘重走 P1–P5，并记录读屏名称、停顿、误读和恢复。
