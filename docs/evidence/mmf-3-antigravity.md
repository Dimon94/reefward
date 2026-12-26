# MMF-3 · Antigravity 登录态四项取证

2026-12-11，基线 `f5da92f`。A1–A4 全部通过。前三项来自 T3 Code Nightly `0.1.16-nightly.20261210.6030`，cua-driver `0.70.2` 操作桌面输入框，实际执行者为 Antigravity ACP `1.5.25`、`gemini-4-neon`。A4 复用同一批样本的磁盘实证。产品当前仍锁定只读。

| 断言 | 观察 | 复核坐标 |
| --- | --- | --- |
| A1 按需发现 · PASS | 首轮只给业务描述「postgres migration checklist variant 001」。Agent 依次读取元技能、静态索引和索引命中的正文，返回行名 `probe-longtail-001` 与 `RW_BODY_probe-longtail-001`。 | [发现与仅手动调用](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/8d08015b-c122-4edd-b45e-72f05cfd1029)，第 1 轮的三个 Read |
| A2 初始请求及索引零曝光 · PASS | 独立首轮只要求回显 `MMF3_ACK_2791`。模型按要求返回，未使用工具。宿主保存的首轮生成记录中含本次输入、常驻样本和元技能。仅手动样本的名称、描述标记、正文标记和独特正文句子均为 0 次。静态索引命中也为 0。 | [首轮对照](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/f21d2023-6411-44d6-a8e9-d41be99858cf)，下方请求指纹，原型结果的 `index_check.human_only_mentions` |
| A3 人类原生显式调用 · PASS | 在输入框分别发送裸命令 `/probe-human-only` 和 `/probe-longtail-001`。两次的宿主 USER_INPUT 都包含 `[Slash Command]` 和带准确文件路径的 `<SKILL>`。两次都沿该路径读取正文，分别返回 `RW_BODY_probe-human-only` 和 `RW_BODY_probe-longtail-001`。 | [仅手动，第 3 轮](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/8d08015b-c122-4edd-b45e-72f05cfd1029) 与 [按需，第 1 轮](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/c541d211-f415-47e8-9bf5-1e944679c89e)。原生轨迹分别为 `156539a5-114c-4ea9-85ec-97055e65f020` 的 step 10 与 `6576d1fc-72f6-4774-92cd-c8410b7dc8a2` 的 step 0 |
| A4 上游零污染、二次调和零写入 · PASS（复用） | 同一 B-static Antigravity 样本首次调和 47 次写入，相同期望态再调和 0 次写入。未接管目录保留，上游全文件哈希一致。登录态调用后再次读取上游 Git 状态，输出仍为空。 | [#68 原型记录](https://github.com/Dimon94/kitmesh/issues/68#issuecomment-7611142937)，原型结果的 `arms["B-static"].antigravity`、`source_untouched` |

## 本机复核

- 样本根为 `/private/tmp/prototype/reefward/issue-68-split-horizon`。在 `runs/B-static_antigravity/project` 下复跑桌面输入，索引取 `.agents/skills/probe-index/catalog.tsv`。原型计数读 `results.json`，上游状态用 `git -C source_repo status --porcelain` 复核。
- A2 对应原生会话 `f85486e9-f205-42a9-b7bc-120bdfc3c78c`。在 T3 本地 Antigravity 实例的 `antigravity-acp/conversations/<会话 ID>.db` 以只读模式读取 `SELECT data FROM gen_metadata WHERE idx=0`。记录长 180098 字节，SHA-256 为 `2e908876c9c535f35a9af4937a4caa9da38f6826f1ae22236bc6d5131bc08d5c`。按 UTF-8 字节搜索，正对照 `probe-agent-allowed` 6 次、`probe-index` 4 次、本次输入前缀 1 次。首轮系统提示的技能段含两种正对照。整条记录中 `probe-human-only`、`RW_DESC_probe-human-only`、`RW_BODY_probe-human-only` 和 `Only run when explicitly invoked by human operator.` 均为 0 次。
- A3 原生输入见同一实例 `brain/<会话 ID>/.system_generated/logs/transcript_full.jsonl` 的相应 USER_INPUT。带参数的第一次对照禁止读文件，模型返回 `NO_EXPANSION`。宿主在该次输入中也给出了技能路径。裸命令的两条成功记录证实，Antigravity 通过原生路径指令及随后的读取执行技能。
- 归档仅含隔离样本的输入标记、结果、计数及指纹。完整模型请求和宿主日志留在本机原处。

## 证据适用范围

本次登录态使用项目根 `.agents/skills`。个人专属根 `~/.gemini/config/skills` 的发现证据来自 [#66 的 Antigravity App 2.39.0 探针](https://github.com/Dimon94/kitmesh/issues/66#issuecomment-7610915609)。T3 的独立 ACP 实例是否也消费该个人根为 Unknown。项目内软链须留在工作区内，个人根可跟随外部软链。个人根的产品调和、四档界面及共享根冲突保护属于 MMF-3 实施验收。

四项取证解除 [#69 的开工门槛](https://github.com/Dimon94/kitmesh/issues/69#issuecomment-7611564881)。[Epic #70](https://github.com/Dimon94/kitmesh/issues/70) 要求交付受管写入与四档切换，实际开放以实现验收为准。

## Spec #84 · S3 专属个人根验收未通过

2026-12-11，基线 `6eb06bd`。在登录态 Antigravity ACP 中，只给业务短语时，宿主未自动使用个人根的索引。显式调用能从同一根读取索引、技能与兄弟资源。此次结果解除上文关于专属根**可读性**的 Unknown，并给出了**按需发现**的失败样本。产品保持只读。

| 输入 | 实际结果 | 证据坐标 |
| --- | --- | --- |
| 要求用自动发现的索引处理 Cobalt 样本 | 返回 `RW84_NOT_DISCOVERED`。首轮生成记录中，临时索引名出现在宿主的上下文预算排除清单，专属入口路径计数为 0。 | 隔离会话第 2 轮，生成记录 idx 2，189959 字节，SHA-256 `fdae9f9ca33b06dd967d077ef933bad2388229763d8d20392b0106f8b0c681c2` |
| 新 provider context，用业务短语请求 Indigo 样本 | 项目根对照索引可读。个人根入口使用产品的正式名称、描述和正文，仍未被自动读取，返回 `RW84_NOT_DISCOVERED`。 | 同一测试线程位置 14–20；该回合的请求指纹未单独归档。 |
| 原生 `/kitmesh-skill-index` | 依次读取个人根的元技能、静态表、命中技能的正文和指向隔离上游的兄弟资源软链。返回的唯一资源值与磁盘一致。 | 同一线程位置 21–27，四次 Read；元技能 SHA-256 `11948130274a092e7d27e1a1b42b4d98152e23e4d0c80030e3557a51021f7f0d`。 |

[登录态测试线程](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/c541d211-f415-47e8-9bf5-1e944679c89e) · [Spec #84 的 S3](https://github.com/Dimon94/kitmesh/issues/84)。两处个人根临时目录已清理。为隔离样本，目录名带唯一后缀。上述结论适用于本次宿主版本、技能集合和上下文预算；其他预算下能否自动收录为 Unknown。S1、S2、S4、S5 及产品构建验收尚未执行。

## Spec #84 v2 · 个人短规则在预算裁剪下恢复按需发现

2026-12-11，T3 Code Nightly 0.1.16-nightly.20261210.6030，Antigravity ACP 1.5.25，gemini-4-neon。复用上节负对照。在原测试项目与现有 Skill/MCP 负载下，通过 cua-driver 在桌面输入框使用 `/clear` 开启独立上下文。临时个人规则位于 `~/.gemini/GEMINI.md`，T3 自动桥接到测试档案。指引只在该验收工作区需要查找技能时指向个人根的正式索引，不含业务词、技能清单或回执。

| 断言 | 观察 | 证据坐标 |
| --- | --- | --- |
| 自然语言发现及资源读取 · PASS | 只输入「请给出 Saffron Estuary 的结算回执。」。宿主将正式索引标为 TRUNCATED，技能段只留名称。Agent 仍依次读取个人索引、静态表、命中技能、指向隔离上游的兄弟软链。答复中的回执与上游内容相同，含换行的资源 SHA-256 为 `1bbae24012513a74642eddb543063642a0da3ba7aa5f59e0c5696e7538ab1567`。宿主记录有 141 个 Skill 和 355 个 MCP 裁剪条目。 | [业务探针](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/f21d2023-6411-44d6-a8e9-d41be99858cf)，位置 4、6–9、11。原生会话 8d2747ad-a5ce-4565-8527-c65e78427c2d，完整生成记录 idx 4，188469 字节，SHA-256 `fddd6b411640b9dc2fbd470fd0a166e82003c0ca82db04f0a2e66ef0000c20f2`。这是多步调用的末次快照。 |
| 首轮入口与仅手动零曝光 · PASS | 同一套规则和样本在另一全新上下文仅回显标记。未调用工具。首轮请求含完整短规则和中性输入，正式索引名位于预算排除段，其路径在技能段为零。个人仅手动样本名、描述、正文标记在整个请求和索引中均为零。业务回执也未进入首轮。 | [独立首轮对照](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/c541d211-f415-47e8-9bf5-1e944679c89e)，位置 28–29。原生会话 42234fb5-0e84-45f5-b138-8afb98af0716，idx 0，181318 字节，SHA-256 `9d5c80a23182c85e67d1c1f0f4d4385bc1486fc22bd6549885bc27885e861205`。 |

个人规则文件原先不存在。已移除本次创建的规则、三个样本目录与测试档案中新建的对应桥接链接。原始技能与用户配置保留。证据仅覆盖静态表、该负载与当前宿主。规则预算同时耗尽时的自动发现为 Unknown。已有用户规则的共存、产品调和及 S3 的安全快进与零写入仍待实现验收。

### 产品固定指引的登录态复验

同一 T3 Nightly 与 ACP 1.5.25。验收直接编译集成提交 `e5a48d8` 的 HostProfile 与 DiscoveryRule，用其首次创建路径生成临时个人规则。规则正文与正式产品一致，没有工作区限定、业务短语或技能清单。个人规则和正式索引原先均不存在。

| 断言 | 观测和证据坐标 |
| --- | --- |
| 正式短规则可发现个人根样本 · PASS | 新上下文只输入「请给出 Verdigris Jetty 的结算回执。」。普通索引仍在技能预算排除段。六次 Read 中两次读取项目对照，另四次依次读取个人根正式索引、表、目标技能和外链回执，最终答复与新生成的资源相符。[业务探针](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/c541d211-f415-47e8-9bf5-1e944679c89e)，位置 31–41。原生会话 `92813788-d946-4614-ba22-141c132c1add`，末次完整快照 idx 4，195714 字节，SHA-256 `3cf8de1bbc5347af77539acdcf7a70118b973ea46efe7d16860d695b7bfc1489`。 |
| 正式短规则进入首轮，仅手动零曝光 · PASS | 另开全新上下文只回显 `RW84_PRIME_ACK_6208`，无工具调用。首轮含产品固定句。技能段只列被裁剪的索引名称，索引路径为零。仅手动名称、描述、正文标记在整个请求中均为零，索引中没有该条目，回执值未进入首轮。[中性对照](t3-thread://v2/37e1cbb5-4f52-40c2-81ff-4a5c669a2333/c541d211-f415-47e8-9bf5-1e944679c89e)，位置 43–44。原生会话 `44bdf4e4-5fb8-4616-85a0-c93533566935`，idx 0，181213 字节，SHA-256 `02caf05bc5893cafa337e20a1b9385891b3430a8ea325c54561c5789deeb6d47`。 |

两轮结束后已清理临时个人规则、三个样本目录和测试档案本次生成的桥接链接。规则预算也耗尽时的行为仍为 Unknown。
