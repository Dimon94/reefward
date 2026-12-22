# VAL-08 首轮 Pilot 记录模板

本模板记录首用效果、卡点、误读、失败恢复和原话。证据引用使用外部路径和 SHA-256。

## 会话元数据

| 字段 | 值 |
| --- | --- |
| session_id |  |
| session_start |  |
| session_end |  |
| build_id |  |
| reefward_commit |  |
| observer_code |  |

会话 ID 只用于关联本次任务段和证据引用。

## 任务记录

每个任务段单独一行。时间使用带时区的 ISO 8601。没有观察到的项目写 `Unknown`，不要留空。

| task_id | input_mode | started_at | ended_at | duration_seconds | result | pause_start_end_and_duration | misread_or_unclear_state | failure_and_recovery | verbatim_quote | observer_note | evidence_path | evidence_sha256 |
| --- | --- | --- | --- | ---: | --- | --- | --- | --- | --- | --- | --- | --- |
| P1 | natural |  |  |  |  |  |  |  |  |  |  |  |
| P2 | natural |  |  |  |  |  |  |  |  |  |  |  |
| P3 | natural |  |  |  |  |  |  |  |  |  |  |  |
| P4 | natural |  |  |  |  |  |  |  |  |  |  |  |
| P5 | keyboard |  |  |  |  |  |  |  |  |  |  |  |
| P6 | voiceover |  |  |  |  |  |  |  |  |  |  |  |

## 结果摘要

| 字段 | 值 |
| --- | --- |
| understood_initial_state |  |
| completed_installation |  |
| adjusted_host_level |  |
| checked_or_updated |  |
| disabled_or_released |  |
| keyboard_main_flow |  |
| voiceover_main_flow |  |
| blocking_failure |  |
| severity_candidates |  |
| follow_up |  |

`severity_candidates` 只记录观察到的候选 P0/P1/P2，不在本模板中自行定级。`follow_up` 写可复现的恢复动作或 `Unknown`。
