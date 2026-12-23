<module>
模块职责：Registry 串行变更 Project Scan Root、来源映射、逐检出观察单槽、显式接管记录、可见性主张和逐宿主索引偏好，并提供当前状态投影。
不拥有：registry.json 物理 IO、宿主文件写入、Discovery Scan、Skill Read Model、Check Run 编排或来源映射有效性裁决。
公开入口：`AppRegistry.load()`、Project Scan Root CRUD、`sourceMappings()`、来源映射 CRUD、`checkoutObservations()`、`recordCheckoutObservation(_:)`、`managedSkills()`、`visibilityClaims()`、`upsertManagedSkill(_:initialClaims:)`、`setVisibilityClaims(_:)`、`checkRegistryBytes()`、`commitExit(for:claims:change:)`、`verifyExitCommit()`、`indexModes()`、`indexMode(for:)`、`setIndexMode(_:for:)`、`reset(confirmed:)`。
依赖：Foundation、Persistence、Audit 与 HostProfile canonical 值类型。不得直接写文件，不得删除用户目录、Skill Source 或 Git 工作树。
成员：`Registry.swift` 保存主张语义、Project Scan Root 护栏、稳定错误与只读投影。
反模式：禁止持久化可用性或分歧状态、自动删除不可用记录、让 Registry Claim 覆写实时宿主文件、把写失败降级为内存态、重复实现 Persistence 写路径。
测试锚点：repo://ReefwardTests/RegistryTests.swift、repo://ReefwardTests/RegistryV3Tests.swift；映射创建/删除只审计实际落盘变更。
</module>

## `Registry.swift` 文件合同（L3）

- `AppRegistry` 串行执行变更，持久化成功后才发布内存状态。来源映射保存后再调用 Audit 窄入口。
- `upsertManagedSkill(_:initialClaims:)` 要求初始可见性主张属于本次显式接管的 Skill。首次接管同次保存接管记录与初始档位。更新接管记录时保留现有档位。初始交接事实随记录一起保存，`checkRegistryBytes()` 核对落盘结果。停用和结束旧共享链接授权保留交接事实，解除管理随记录移除。
- `setVisibilityClaims(_:)` 整批替换传入的 Skill × 宿主槽位，保留其余主张。写入停用主张时记下停用前的档位，重复停用不覆盖它；退出提交走同一规则。启用后不再保存。
- `commitExit(for:claims:change:)` 核对完整原登记（含精确检出锚点）。`claims` 必须是目标身份的全部旧主张，含已停用槽位。停用只改已有的选中槽位，同次减去调用方已披露且核实的精确授权。解除同次移除登记和该身份的全部主张。沿现有串行变更通道保存一次，漂移或保存失败保留上次有效内存状态。

- 退出首写前由 `checkRegistryBytes()` 对照已知字节。结果待核实时 `verifyExitCommit()` 只读核实本次完整预期，确认后发布接管关系和档位。旧字节确认未落盘，外部漂移或无法读取时保留上次有效事实。

## 公开 Git 首装

- `register(skillRoot:as:)` 一次写入所选目录。仅入库不接管。安装同时写入精确接管锚点和所选的一档主张，保留其他宿主参数。保存成功后才发布内存登记。

## 本地 Skill

显式选择的本地原件使用单技能扫描根登记，带卷号、inode 与创建时间。复用同一物理目录，不接受原位置替换成另一目录。仅入库和单宿主安装共用同一次保存边界。

## 项目技能档位

- `projectVisibilityClaims()` 与 `setProjectVisibilityClaims(_:removing:)` 读写项目技能档位。写入一次保存移除项与更新项，保存成功后才发布内存状态。常驻自动不存主张。个人技能的 `visibilityClaims` 不受影响。
