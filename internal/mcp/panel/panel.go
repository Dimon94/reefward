package panel

import "github.com/Dimon94/kitmesh/internal/mcp"

var _ mcp.NewPanel = New

type panel struct{ library mcp.Library }

func New(library mcp.Library) mcp.Panel { return panel{library} }

func (p panel) Reload() (mcp.Snapshot, error) { return p.library.Read() }

func (p panel) Submit(a mcp.Action) (mcp.Snapshot, error) {
	switch {
	case a.Change != nil && a.Resolution == nil:
		return p.library.Save(*a.Change)
	case a.Change == nil && a.Resolution != nil:
		return p.library.Resolve(*a.Resolution)
	default:
		return mcp.Snapshot{}, &mcp.Failure{Code: mcp.InvalidField, Reason: "未能确定要提交的操作。", Remedy: "请一次只提交一项操作。"}
	}
}
