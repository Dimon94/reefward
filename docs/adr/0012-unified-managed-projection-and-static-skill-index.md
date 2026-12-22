# 统一受管投影与逐宿主技能索引

Status: accepted

Related: [Epic #70](https://github.com/Dimon94/reefward/issues/70)、[Spec #79](https://github.com/Dimon94/reefward/issues/79)、[Spec #84](https://github.com/Dimon94/reefward/issues/84)、[Spec #71](https://github.com/Dimon94/reefward/issues/71)、[双视图实证 #68](https://github.com/Dimon94/reefward/issues/68)、[旧写通道退出 #69](https://github.com/Dimon94/reefward/issues/69)、repo://docs/adr/0008-app-registry-persistence-contract.md

## Context

宿主私有配置和 Pi 扩展的生效方式会随运行时变化。长尾技能需要按需发现，首轮提示词前缀需要保持稳定。控制面调控必须保留上游检出的原始内容和 Git 更新资格。

## Decision

### 1. 专属个人根承载受管投影

Host Profile 持有受管写入资格和唯一目标根。Claude Code 写 `~/.claude/skills`，Codex 写 `~/.codex/skills`，Pi 写 `~/.pi/agent/skills`，Antigravity 写 `~/.gemini/config/skills`。共享根 `~/.agents/skills` 供 Codex、Pi 与 Antigravity 发现。上游检出始终只读。

已有身份的安装由用户点击「交给 Reefward 接管」发起。预览披露档位、迁入路径以及共享根旧链移除对各宿主的影响。取消保持零写入，确认后先生成受管投影、可读索引及适用的个人短规则，再移除已确认且仍关联同一上游的个人安装。来源不明的安装先绑定有效来源。项目安装及上游检出均保留。

### 2. 路线 B 统一四档

| 档位 | 宿主投影 | 技能索引 |
| --- | --- | --- |
| 常驻自动 `direct` | 薄 `SKILL.md` 与兄弟资源软链接，允许隐式发现与原生显式调用 | 排除 |
| 按需搜索 `indexed`（默认） | 原生显式调用，使用双原语屏蔽隐式曝光 | 收录 |
| 仅手动 `manualOnly` | 原生显式调用，使用双原语屏蔽隐式曝光 | 排除 |
| 停用 `disabled` | 移除本身份的受管投影 | 排除 |

双原语分别写入生成的 `SKILL.md` frontmatter `disable-model-invocation: true` 和逐 Skill 的 `agents/openai.yaml` 中 `policy.allow_implicit_invocation: false`。上游兄弟资源通过软链接访问。

每个有「按需搜索」条目的已验证宿主生成 `reefward-skill-index`。元 Skill 的名称与描述为编译期常数。UTF-8 `catalog.tsv` 按目录名升序写入 `name`、`description`、`skill_md_path` 三列，将名称和描述中的制表符和换行净化为单行，原样保留技能路径。技能路径须为单行绝对路径且无制表符，否则报告该技能冲突并继续生成其他合格行。最后一个索引条目移除时，调和同步移除有 Reefward 所有权标记的索引。静态表是默认入口。显式启用 CLI Top-5 后，同一批条目生成 `index.json`。元技能指引 Agent 在本目录运行 `./search 关键词`。链接指向 App 内置的一次性只读 helper。它仅打开工作目录内的常规文件 `index.json`，打开时拒绝跟随软链接，最多返回五条路径。两种模式均无常驻进程。

### 3. 接管记录与调和同步

Magpie 交接只接受独立原件、个人专属链接与可核实的名单控制，以一键接管发起，不要求用户在 Magpie 中逐个技能手动停发。Reefward 通过 Magpie 官方命令行执行撤销与恢复：以 `magpie library skill agents` 复核分发名单，以 `magpie library skill rm` 撤销对已安装受支持宿主（Claude Code、Codex、Pi、Antigravity）的分发并在不再分发给任何工具时才从库中移除，撤销后恢复分发以 `magpie library skill take-over` 重新分发，不直接改写 Magpie 数据文件。仍分发给 Cursor 等未支持工具的技能保留在 Magpie 中，其目录与分发名单在接管前后逐字节一致。仅存在于 Magpie 库内的原件先复制到 Reefward 管理的位置并核对哈希，再撤销分发；确认名单更新与旧入口路径消失后才安装 Reefward 投影，禁止替换旧链接。接管保持同一技能同一宿主只有 Reefward 一个管理者；失败以技能为单位隔离，找不到原件的不接管并在结果列出。逐技能进度持久化，应用中途终止后重开按日志恢复，可继续或整批撤销。读回投影和对应档位的索引后，才一次保存接管记录、主张和交接事实并核对落盘字节。保存失败列出未登记的落盘实物，用户处理后重新核对。复扫发现外部入口重现时保留实物并提示冲突。交接事实仅供展示与冲突检测，字段见 repo://docs/adr/0008-app-registry-persistence-contract.md §4。

Registry v3 持有显式接管记录与逐 Skill、逐宿主的可见性主张。接管记录保留来源键、仓内相对路径、上游检出 canonical 路径和投影目录名。全部宿主停用时仍保留接管关系。旧 v3 缺少 Antigravity 主张时原样读取，首次启用才新增按需主张。停用主张可带可选的 `previousLevel`，记录停用前的档位，供重新启用时恢复；旧 v3 缺少该字段时照常读取，恢复为按需搜索。

Registry v3 的 `indexModes` 对象以已验证宿主为键，值为 `catalog` 或 `cliTop5`。旧文档缺字段或宿主缺项时使用静态表。确认切换先保存选择，再调和并检查实际产物。重启、条数降至零及其他 Registry 操作均保留选择。非法宿主或模式进入受限恢复。

主窗口「技能索引」只读检查当前磁盘的归属、数据、入口及 CLI 链接与可执行性。静态收录超过 50 条才建议切换。L1 按名称、换行和描述估算，L2 按入口正文与静态表或最长五条 CLI 返回行估算，均按字符数除以四向上取整。缺少事实时显示未知。缺少 `search` 链接时保留可读的条数和 L1，L2 为未知。仍有已接管的按需主张但索引目录缺失时显示不可用及修复动作。末项移除后显示未生成和零。修复与回退只调和所选宿主的专属根，保留其他专属根和共享旧链接。操作后重新检查，失败保留所选模式和实际原因。

`.reefward-managed.json` 标识投影或索引的归属。调和同步只更新属于该宿主与该身份的受管产物。无标记或异源目标保持原状并报告冲突。上游缺失时保留现有投影。相同的文件字节、链接目标和目录成员对应零写操作。安全更新成功后调和同步下游产物。

### 4. 迁移与旧残留退出

Registry v1/v2 迁移保留单份迁移前原字节，原子替换前比对原文件。损坏、版本非法、未来版本或提交前字节漂移均进入受限恢复。迁移后接管列表为空。v2 档位依次映射 `fullyExposed → direct`、`nameOnly → indexed`、`explicitOnly → manualOnly`、`fullyDisabled → disabled`。

旧宿主配置读写器与内置 Pi 扩展退出应用。启动与重扫只读检测磁盘残留，Claude Code 与 Codex 的共享配置和备份只提供手动清理步骤。「卸载旧扩展」只处理经 Reefward 归属核实的 Pi 独占文件，保留未知归属的扩展。

### 5. Antigravity 的个人短规则与请求观测

真实登录态 A1–A4 验证按需发现、初始请求与索引的仅手动零曝光、原生显式调用，以及上游零污染和重扫零写。专属个人根里的索引可能从技能预算裁剪。登录态正反对照及证据适用范围见 repo://docs/evidence/mmf-3-antigravity.md。

首次接管或切入 Antigravity 按需搜索前披露 `~/.gemini/GEMINI.md` 及一行固定指引。指引只指向专属根内的索引 `SKILL.md`。索引可用后维护成对的归属标记，保留用户正文和实际文件元数据。最后一项退出时移除受管段，只有本应用创建且内容仍完全归本应用所有的文件才删除。受管段冲突、路径为软链、原文件发生变化或无法无损保留元数据时保留原件，重试成功后才能处理已确认的旧链接。

技能索引面板将磁盘事实与所选原生会话的最近一条完整请求分别呈现。规则进入请求和技能索引被裁剪各自判断，标明请求的来源与时间。主库存在 WAL 或 SHM、读取期间主库变化或无法识别时显示未知。发起选择的面板独占观测，关闭时释放。会话正文与观测摘要均不写入 Registry。

## Consequences

已验证宿主共用四档语义与逐宿主索引，接管记录支持重建下游投影。Reefward 负责目标路径的所有权与调和结果。当前交付状态见 repo://docs/architecture/current-system-map.md。
