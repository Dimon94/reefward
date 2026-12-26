# KitMesh

**One toolkit. Every agent.**

![KitMesh Logo](docs/product/assets/brand/kitmesh-logo-rounded.png)

KitMesh 在 Mac 上统一管理 Codex、Claude Code、Pi 和 Antigravity 的 Skill。你可以查看来源、控制各宿主的可见性，并在更新前核对本地修改。MCP 和 CLI 管理仍在规划中。

## 从旧版迁移

首次启动 KitMesh 前，退出 Reefward 和 KitMesh，先运行 `python3 script/migrate_to_kitmesh.py` 查看受影响的文件和链接。确认后执行 `python3 script/migrate_to_kitmesh.py --apply`。如果目标已存在，脚本会停止，不会合并两套数据。

迁移会移动应用支持目录，更新受管技能的标记、资源软链和宿主索引。使用 CLI 索引时，请将 KitMesh.app 放在旧应用所在目录，或在迁移后从应用内修复索引。迁移完成后只启动 KitMesh。

## 产品与架构

- [产品愿景](docs/product/vision.md)：产品动机、目标用户、目标体验与品牌方向。
- [统一语言](GLOSSARY.md)：项目使用的 canonical term。
- [当前系统地图](docs/architecture/current-system-map.md)：当前实现、系统边界与产品不变量。

## 本地运行

要求 macOS 14+、Xcode 26 或兼容的 Swift 6 工具链。

```bash
./script/build_and_run.sh --verify
```

## 验证

```bash
xcodebuild test \
  -project KitMesh.xcodeproj \
  -scheme KitMesh \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

### 本地钩子与卫生检查

启用仓库共享 pre-commit 钩子（`.githooks/pre-commit`）：

```bash
bash tools/install-hooks.sh
```

手动运行与 `.github/workflows/hygiene.yml` 对应的本地检查：

```bash
python3 -B tools/check-governance.py
bash tools/check-git.sh
bash tools/check-structure.sh
bash tools/check-git.test.sh
bash tools/check-skills.test.sh
bash tools/check-structure.test.sh
bash tools/install-hooks.test.sh
python3 -B tools/check-governance.test.py
```

## License

MIT

## 远程状态

代码、Issues 与 GitHub Actions（`.github/workflows/ci.yml`、`.github/workflows/comment-lint.yml`、`.github/workflows/hygiene.yml`）托管于公开仓库 `Dimon94/kitmesh`。
