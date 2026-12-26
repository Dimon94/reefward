// 每次调用重开同一隔离目录。只输出验收需要的面板字段，不导出私有写入证据。
package main

import (
	"encoding/json"
	"errors"
	"os"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/mcp/library"
	"github.com/Dimon94/kitmesh/internal/mcp/panel"
	"github.com/Dimon94/kitmesh/internal/mcp/projection"
	"github.com/Dimon94/kitmesh/internal/personal"
)

type interrupt struct{ mcp.Projection }

func (p interrupt) Apply(c mcp.PersonalChange) (mcp.HostFact, error) {
	fact, err := p.Projection.Apply(c)
	if err == nil && fact.Evidence == mcp.Written {
		os.Exit(73) // 真实替换已完成，Library 尚未收到返回值。
	}
	return fact, err
}

type request struct {
	Kind, ID  string
	Draft     mcp.Draft
	Interrupt bool
}

func main() {
	var req request
	if err := json.NewDecoder(os.Stdin).Decode(&req); err != nil {
		panic(err)
	}
	loc := personal.Locations{Home: os.Getenv("HOME"), ConfigDir: os.Getenv("XDG_CONFIG_HOME")}
	host := projection.New(loc)
	if req.Interrupt {
		host = interrupt{host}
	}
	api := panel.New(library.New(loc, host))
	var s mcp.Snapshot
	var err error
	switch req.Kind {
	case "read":
		s, err = api.Reload()
	case "restore", "retry", "cancel", "keepHost", "completeRegistration":
		s, _ = api.Reload()
		var op mcp.OperationID
		if s.Pending != nil {
			op = s.Pending.Change.Operation
		} else if s.LastWrite != nil {
			op = s.LastWrite.Operation
		}
		s, err = api.Submit(mcp.Action{Resolution: &mcp.Resolution{Kind: mcp.ResolutionKind(req.Kind), Operation: op}})
	default:
		change := mcp.Change{Kind: mcp.ChangeKind(req.Kind), ServerID: req.ID, Draft: req.Draft}
		if change.Kind != mcp.Add {
			s, err = api.Reload()
			// 宿主漂移时仍有登记，提交后由 Library 核对并记录未写原因。
			if err != nil && len(s.Entries) == 0 {
				break
			}
			for i := range s.Entries {
				if s.Entries[i].Server.ID == req.ID {
					change.Before = &s.Entries[i]
					break
				}
			}
		}
		s, err = api.Submit(mcp.Action{Change: &change})
	}
	out := struct {
		Entries []mcp.Entry
		Restore bool
		Actions []mcp.ResolutionKind
		Failure *mcp.Failure
	}{Entries: s.Entries, Restore: s.LastWrite != nil}
	if err != nil && !errors.As(err, &out.Failure) {
		panic("面板未返回可识别的错误")
	}
	if s.Pending != nil {
		out.Actions = s.Pending.Actions
		if err == nil {
			out.Failure = s.Pending.Problem
		}
	}
	if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
		panic(err)
	}
}
