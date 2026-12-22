# VAL-08 隔离 Home 门禁读回

- run_type: isolated Bundle direct UI run on current HEAD
- `HOME`: `/tmp/val08-isolated-home-v2`
- `CFFIXED_USER_HOME`: `/tmp/val08-isolated-home-v2`
- expected: 应用只读取隔离 Home 的 Skill 根
- observed: 窗口只显示隔离 fixture 的 1 个 Skill，宿主个人 Skill 数量为 0
- registry: `/tmp/val08-isolated-home-v2/Library/Application Support/com.dimon.reefward/registry.json`
- skill_root: `/tmp/val08-isolated-home-v2/.codex/skills`
- post-run: `managedSkills` 为空，宿主投影不存在，VAL-01 账本零改动
- evidence_file: `/tmp/val08-pilot-run-isolated-v2.json`
- evidence_sha256: `400f2159e6261c21ce1a05d52dcc49554d5d2bc2a2d104498f06b7a4dbbeb9c0`
- path_policy: 宿主路径统一脱敏，不记录个人绝对路径

本读回只证明隔离自动段的 P1–P5 结果。它不能替代独立用户的 P1–P6 记录。P6 VoiceOver 保持 `Unknown`，恢复动作见 `val-08-pilot-observations.md`。
