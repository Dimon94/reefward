# As-Built UI Baseline（DESIGN.md）

> 本文件只记录仓库内真实存在的 UI 源码坐标、Design Tokens 与页面路由；所有路径必须可在仓库内解析（零悬空引用）。

## UI 技术栈与源码坐标

- 原生 macOS SwiftUI 应用入口：repo://KitMesh/App/KitMeshApp.swift
- 主窗口视图与各确认/管理面板：repo://KitMesh/Views/ContentView.swift
- 状态栏菜单入口：repo://KitMesh/Views/MenuBarView.swift
- 应用级只读投影与意图编排：repo://KitMesh/AppModel/AppModel.swift、repo://KitMesh/AppModel/SkillReadModel.swift

## Design Tokens

- 主窗口全部间距、圆角、字号梯度、原生黑白自适应画布与语义状态色令牌：repo://KitMesh/Views/DesignTokens.swift
- 品牌图标与双态强调色资产目录：repo://KitMesh/Assets.xcassets

## 页面与路由清单

- 主窗口根视图（分组技能列表、顶部搜索与工具栏、按需详情与扫描范围/最近活动/更新确认面板）：repo://KitMesh/Views/ContentView.swift
- 状态栏弹出菜单（打开主窗口与退出应用）：repo://KitMesh/Views/MenuBarView.swift

## 视觉与交互约束

- 主窗口学习 Magpie 的本地技能分组卡片与行内宿主芯片布局（已接管按 `Skill Source` 分组卡片 + 未接管独立卡片区 + 行内四档胶囊与四宿主芯片 + 原地接管确认 + 按需详情与技术证据抽屉），并严格消费 repo://KitMesh/Views/DesignTokens.swift 中的原生黑白自适应画布、4pt 间距梯度、6pt/8pt 圆角与语义状态色。
- 非 Web 原生 macOS 项目在 `smyw` 方案预览中使用独立 HTML 页面与精确 `extract` 选择器面板；所有状态与边界异常除颜色外均具备图标与自然中文静态说明。
