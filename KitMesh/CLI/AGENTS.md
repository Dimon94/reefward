# 技能索引 CLI 模块合同（L2）

- `SkillSearch.swift` 提供一次性只读查询。Xcode 随 `KitMesh.app` 构建并嵌入 `Contents/MacOS/kitmesh-skill-search`。App 通过 `Bundle.url(forAuxiliaryExecutable:)` 定位工具。
- `SkillIndexRow` 由 ManagedProjection 定义。索引写者负责宿主隔离、档位筛选和受管路径归属。验收从 repo://KitMeshTests/SkillSearchE2ETests.swift 启动 App 包内的工具。

## `SkillSearch.swift` 的进程合同（L3–L6）

- `main` 以禁止跟随软链接的方式打开工作目录内的 `index.json`，仅从该次打开的常规文件读取。输入是使用 `name`、`description`、`skill_md_path` 三个字符串字段的 JSON 数组。`skill_md_path` 是可逐行输出的绝对路径。
- `search` 对去除首尾空白的关键词做忽略大小写的字面匹配。名称全等、名称包含、描述包含依次优先。同级按路径 UTF-8 字节升序。stdout 每行一个路径，最多五行。
- `main` 先校验参数，再完整读取和解码数据。成功退出 0，零命中时 stdout 为空。读取或解码失败退出 1，参数数目错误或关键词为空白退出 2。两类错误仅写 stderr。
