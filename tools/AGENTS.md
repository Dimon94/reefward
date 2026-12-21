# tools

L2 模块地图。父级：repo://AGENTS.md。

## 成员清单

- `check-git.sh`：分支前缀、禁止 `main` 直提与 `wip:` 提交拦截。
- `check-git.test.sh`：`check-git.sh` 合同测试。
- `check-governance.py`：模板与文档治理不变量检查（`CLAUDE.md` 配对、指针、ADR、延后加固表、词汇表与 Python 禁注释）。
- `check-governance.test.py`：`check-governance.py` 单元测试。
- `check-skills.sh`：用户级 Skill 就绪检查；缺失时明确失败。
- `check-skills.test.sh`：`check-skills.sh` 缺口报告与退出码测试。
- `check-structure.sh`：结构阈值报告（单文件行数与目录直接代码文件数）；默认只报告，`--strict` 时失败。
- `check-structure.test.sh`：`check-structure.sh` 合同测试。
- `install-hooks.sh`：配置 `core.hooksPath=.githooks`，校验 `.githooks/pre-commit` 可执行权限并检测 `python3` 运行时。
- `install-hooks.test.sh`：`install-hooks.sh`、`.githooks/pre-commit` 与 `comment-lint/pre-commit` 回退行为合同测试。
- `comment-lint/check.py`：检查暂存区新增或修改的注释（由 `comment-lint/pre-commit` 与 `.github/workflows/comment-lint.yml` 调用）。

## 本地钩子与验证入口

- 安装本地 pre-commit 钩子：`bash tools/install-hooks.sh`
- 运行治理、分支与结构检查：`python3 -B tools/check-governance.py`、`bash tools/check-git.sh`、`bash tools/check-structure.sh`
- 运行工具单元测试：`bash tools/check-git.test.sh`、`bash tools/check-skills.test.sh`、`bash tools/check-structure.test.sh`、`bash tools/install-hooks.test.sh`、`python3 -B tools/check-governance.test.py`
