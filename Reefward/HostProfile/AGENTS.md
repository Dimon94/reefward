# HostProfile 模块合同（L2）

- `HostProfile.swift` 定义四个 `AgentHost`、逐宿主 `SkillIndexMode`、四档 `ExposureLevel`、`HostVerificationStatus`、`HostSkillScope`、`HostProfile` 与 `HostProfiles`。宿主与档位 rawValue 是 Registry v3 的编码值。默认接管档位为 `indexed`。
- `NameCollision.swift` 定义 `HostSkillLocation`、`NameCollisionCandidate`、`NameCollisionGroup`、`CollisionDiagnostic` 和 `NameCollisionEngine`。引擎按 trim 与大小写折叠后的名称聚合，缺名时使用原见入口的安装目录名。同一目标在组内只计一个成员，各入口的位置仍参与逐宿主诊断。Claude Code 分别判断个人和项目范围内的不同目标，按范围报告歧义。个人和项目之间有不同目标时另报遮蔽。同名组可同时有歧义和遮蔽。其他三个宿主报告歧义共存。
- 测试见 repo://ReefwardTests/DiscoveryPiRootsTests.swift、repo://ReefwardTests/NameCollisionTests.swift 和 repo://ReefwardTests/IdentityTests.swift。

## `HostProfile.swift` 文件合同（L3）

- `HostProfiles.personalSkillRoots()` 派生个人扫描根，`hosts(for:scope:homeDirectory:)` 按宿主档案归因。共享根只用于发现。
- `HostVerificationStatus` 只为已验证宿主提供专属受管目标根。四个宿主已验证。Antigravity 的受管目标是 `~/.gemini/config/skills`，个人短规则落在 `~/.gemini/GEMINI.md`。项目根和共享个人根参与发现。
- `HostProfile.entryImpact(at:scope:homeDirectory:)` 接收当前范围内已见的原见路径。`confirmed` 沿用 `hosts(for:scope:homeDirectory:)` 的宿主归因，`candidate` 给出待核实的运行形态和版本。个人范围用调用方提供的 Home 拼出各路由根，只匹配该根及其子路径。根内同名子目录沿用外层个人根的归因。Antigravity App 档案与 CLI、ACP 的版本依据分别使用 [#66 版本探针](https://github.com/Dimon94/reefward/issues/66#issuecomment-7610915609) 和 repo://docs/evidence/mmf-3-antigravity.md「证据适用范围」「Spec #84 · S3 专属个人根验收未通过」。候选只用于披露影响，安装归因、默认扫描根和受管写入资格沿用各自的入口。未覆盖的旧路由待核实。
- `unscannedLegacyPersonalRoutes(home:personalRoots:)` 复用 Antigravity CLI 的版本探针。按 Home 下的路径与本次个人扫描根判断覆盖，只返回根覆盖之外的路由，供详情披露影响 Unknown。
- `projectEntryImpacts(at:)` 逐条匹配宿主的项目路由，将每个已确认影响或版本候选绑定到其路由根对应的工作区。同一宿主的匹配可以分属多个工作区。扫描根提供发现依据。迁出路径边界可按实际目录匹配，即使拼写不同，也核对标准路由与选中路由的物理目录身份。迁出会新建路由末级时，依据实际父目录和卷的名称规则判定。
- `nativeCommand(name:)` 用已核实名称生成宿主命令文本。名称未核实时传空值以显示格式。同名诊断使用 `NameCollisionEngine.groups(from:)`。核对调用时在同版本、同工作区的新会话检查宿主解析的目标路径与独有资源。命令提示和归因本身只提供复核线索。

## 公开 Git 首装

- `HostProfiles.availability` 用可执行命令或受支持 App 的可执行文件核实已安装宿主，并要求已有专属根写资格。目录、版本候选和档案本身不作为安装证据。

## 项目技能档位

- `HostProfile.projectExposureSupport` 是项目技能档位能力的唯一来源：Pi 四档，Codex 仅常驻自动与停用，Claude Code 与 Antigravity 不支持。不支持的宿主或档位附带面向用户的原因。实测依据见 repo://docs/adr/0014-project-skills-discovery-and-local-exposure.md。
