# Reefward

![Reefward Logo](docs/product/assets/brand/reefward-logo-rounded.png)

Reefward 是一个面向 Codex 与 Claude Code 的本地 macOS Agent Skill 管理与安全同步应用。

当前仓库只包含可运行的技术基线：SwiftUI 主窗口、状态栏入口、构建脚本和工程治理文档。Skill 扫描、状态检查、每日检查与 Git 更新尚未实现。

计划中的内容真相由 Git 源仓库拥有，Agent 安装目录只作为投影。Reefward 只会自动更新干净且可 fast-forward 的已识别源仓库。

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
  -project Reefward.xcodeproj \
  -scheme Reefward \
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

代码、Issues 与 GitHub Actions（`.github/workflows/ci.yml`、`.github/workflows/comment-lint.yml`、`.github/workflows/hygiene.yml`）托管于公开仓库 `Dimon94/reefward`。
