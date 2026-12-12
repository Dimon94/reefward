# HostProfile 模块合同（L2）

- `HostProfile.swift` 定义四个 `AgentHost`、逐宿主 `SkillIndexMode`、四档 `ExposureLevel`、`HostVerificationStatus`、`HostSkillScope`、`HostProfile` 与 `HostProfiles`。宿主与档位 rawValue 是 Registry v3 的编码值。默认接管档位为 `indexed`。
- `NameCollision.swift` 定义 `HostSkillLocation`、`NameCollisionCandidate`、`NameCollisionGroup`、`CollisionDiagnostic` 和 `NameCollisionEngine`。引擎按 trim 与大小写折叠名称聚合，目录名可补缺失名称。Claude Code 的个人技能遮蔽同名项目技能，其他三个宿主诊断为歧义共存。
- 测试见 repo://ReefwardTests/DiscoveryPiRootsTests.swift、repo://ReefwardTests/NameCollisionTests.swift 和 repo://ReefwardTests/IdentityTests.swift。

## `HostProfile.swift` 文件合同（L3）

- `HostProfiles.personalSkillRoots()` 派生个人扫描根，`hosts(for:scope:)` 按宿主档案归因。共享根只用于发现。
- `HostVerificationStatus` 只为已验证宿主提供专属受管目标根。四个宿主已验证。Antigravity 的受管目标是 `~/.gemini/config/skills`，个人短规则落在 `~/.gemini/GEMINI.md`。项目根和共享个人根参与发现。
- `HostProfile.entryImpact(at:scope:)` 以 `HostReach` 区分档案归因与带运行形态、版本的候选。两者都只提供读取影响。该入口与 `nativeCommand(name:)` 当前返回空结果，#89 接入归因与命令提示。
