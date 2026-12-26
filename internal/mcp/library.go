package mcp

import "github.com/Dimon94/kitmesh/internal/personal"

type AgentHost = personal.Host
type VariableReference string

type NewProjection func(personal.Locations) Projection
type NewLibrary func(personal.Locations, Projection) Library
type NewPanel func(Library) Panel

type LocalServer struct {
	ID, Name, Command string
	Arguments         []string
	Environment       map[string]VariableReference
	Enabled           bool
	Assignments       map[AgentHost]struct{}
}

type Panel interface {
	Submit(Action) (Snapshot, error)
	Reload() (Snapshot, error)
}

// Action 只提交其中一项。草稿输入和取消移除留在视图。
type Action struct {
	Change     *Change
	Resolution *Resolution
}

type Library interface {
	Save(Change) (Snapshot, error)
	Read() (Snapshot, error)
	Resolve(Resolution) (Snapshot, error)
}

type ChangeKind string

const (
	Add    ChangeKind = "add"
	Edit   ChangeKind = "edit"
	Assign ChangeKind = "assign"
	Revoke ChangeKind = "revoke"
	Pause  ChangeKind = "pause"
	Resume ChangeKind = "resume"
	Remove ChangeKind = "remove"
)

// Add 由 Library 分配 ID。其余操作必须携带列表行或编辑页打开时所见的 Before。
// 登记已变化时返回 RegistrationChanged，不写待办或个人入口。
type Change struct {
	Kind     ChangeKind
	ServerID string
	Before   *Entry
	Draft    Draft
}

// CommandLine 用单引号或双引号保留空格和空参数。Windows 原样保留反斜杠，
// 双引号内用两个连续双引号表示一个双引号。其他平台在单引号外用反斜杠转义下一字符。
// Environment 每行保留 NAME=${VAR} 原文。Assigned 只用于新增时勾选 Claude Code。
type Draft struct {
	Name, CommandLine, Environment string
	Assigned                       bool
}

type ResolutionKind string

const (
	Retry                ResolutionKind = "retry"
	Cancel               ResolutionKind = "cancel"
	CompleteRegistration ResolutionKind = "completeRegistration"
	KeepHost             ResolutionKind = "keepHost"
	Restore              ResolutionKind = "restore"
)

// Restore 指向上次写入，其余动作指向当前待办。Library 执行前重查。
type Resolution struct {
	Kind      ResolutionKind
	Operation OperationID
}

type Snapshot struct {
	Entries   []Entry
	Pending   *Pending
	LastWrite *RegistrationChange
}

type Entry struct {
	Server     LocalServer
	Version    uint64
	HostState  EntryState
	Unverified bool
	Problem    *Failure
}

// Before 或 After 为 nil 表示该 ID 在对应版本缺失。恢复仅核对并回退这一条。
type RegistrationChange struct {
	Operation     OperationID
	Before, After *Entry
}

type Pending struct {
	Change   RegistrationChange
	Evidence WriteEvidence
	Actions  []ResolutionKind
	Problem  *Failure
}

type FailureCode string

const (
	InvalidField        FailureCode = "invalidField"
	NameConflict        FailureCode = "nameConflict"
	TargetChanged       FailureCode = "targetChanged"
	FileChanged         FailureCode = "fileChanged"
	RegistrationChanged FailureCode = "registrationChanged"
	ReadFailed          FailureCode = "readFailed"
	BackupFailed        FailureCode = "backupFailed"
	WriteFailed         FailureCode = "writeFailed"
	ReceiptFailed       FailureCode = "receiptFailed"
	ReadbackFailed      FailureCode = "readbackFailed"
)

// Failure 只含可展示的定位、原因与下一步。调用失败仍返回非 nil error。
type Failure struct {
	Code           FailureCode
	Field, Path    string
	Reason, Remedy string
}

func (f *Failure) Error() string { return f.Reason }
