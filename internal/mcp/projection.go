package mcp

type Projection interface {
	Inspect(PersonalTarget) (HostFact, error)
	Apply(PersonalChange) (HostFact, error)
	RestoreLastWrite(OperationID) (HostFact, error)
}

// 每次恢复有新 ID。RestoreOf 只指向要恢复的单槽与回执所属的写入 ID。
type OperationID struct {
	ID        string
	RestoreOf string
}

// Ownership 由 Projection 签发，绑定条目、宿主、个人范围、名称和受管内容。
// Library 随登记保存。空值不授权修改已有键，普通操作不绑定文件身份。
type Ownership string

// Inspect 省略 Operation 时核对普通归属。指定操作时另查该次写入证据。
type PersonalTarget struct {
	ServerID  string
	Host      AgentHost
	Name      string
	Ownership Ownership
	Operation OperationID
}

// Target 指向旧键，首次分配指向空位。Desired 为 nil 时撤除旧键。
// 改名由 Projection 在同一次替换中移旧建新。
type PersonalChange struct {
	Target  PersonalTarget
	Desired *LocalServer
}

type EntryState string

const (
	Missing  EntryState = "missing"
	Managed  EntryState = "managed"
	Occupied EntryState = "occupied"
	Drifted  EntryState = "drifted"
)

type WriteEvidence string

const (
	WriteUnknown WriteEvidence = ""
	NotWritten   WriteEvidence = "notWritten"
	Written      WriteEvidence = "written"
)

// Target 返回读回的目标及归属。只有 Projection 核对提交身份和摘要
// 或已成功移除且仍缺失后，才可返回 Written。错误不能代替 Evidence。
type HostFact struct {
	Target   PersonalTarget
	State    EntryState
	Evidence WriteEvidence
}
