package library_test

import (
	"maps"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
)

type projection struct {
	t                            *testing.T
	keys, previous               map[string]mcp.PersonalTarget
	request                      mcp.PersonalTarget
	fact                         mcp.HostFact
	reject, readErr, interrupted mcp.FailureCode
	writes, attempts, restores   int
	afterWrite                   func()
}

func host(t *testing.T) *projection {
	return &projection{t: t, keys: make(map[string]mcp.PersonalTarget)}
}

func problem(code mcp.FailureCode) *mcp.Failure {
	return &mcp.Failure{Code: code, Reason: "个人配置无法核对。", Path: "fixture", Remedy: "修复后重新核对。"}
}

func (p *projection) Inspect(target mcp.PersonalTarget) (mcp.HostFact, error) {
	if target.Operation.ID != "" {
		if target != p.request {
			p.t.Fatal("未按原请求目标、归属及操作核对")
		}
		if p.reject == mcp.BackupFailed {
			return mcp.HostFact{Target: target}, problem(mcp.ReceiptFailed)
		}
		return p.fact, nil
	}
	if p.readErr != "" {
		return mcp.HostFact{}, problem(p.readErr)
	}
	f := mcp.HostFact{Target: target, State: mcp.Missing}
	if key, ok := p.keys[target.Name]; ok {
		f.State = mcp.Occupied
		if target.Ownership != "" {
			f.State = mcp.Drifted
			if key == target {
				f.State = mcp.Managed
			}
		}
	}
	return f, nil
}

func (p *projection) rejectWrite(code mcp.FailureCode) (mcp.HostFact, error) {
	p.fact = mcp.HostFact{Target: p.request, Evidence: mcp.NotWritten}
	return p.fact, problem(code)
}

func (p *projection) Apply(c mcp.PersonalChange) (mcp.HostFact, error) {
	p.attempts++
	p.request = c.Target
	if c.Target.Operation.ID == "" || c.Target.Operation.RestoreOf != "" || c.Target.Host != personal.Claude || c.Target.ServerID == "" {
		p.t.Fatal("交付的操作或个人目标无效")
	}
	if p.reject != "" {
		return p.rejectWrite(p.reject)
	}
	if p.interrupted == mcp.WriteFailed {
		p.fact = mcp.HostFact{Target: c.Target, Evidence: mcp.WriteUnknown}
		return p.fact, problem(p.interrupted)
	}
	key := c.Target
	key.Operation = mcp.OperationID{}
	if key.Ownership != "" && p.keys[key.Name] != key {
		return p.rejectWrite(mcp.TargetChanged)
	}
	if c.Desired != nil {
		if c.Desired.ID != key.ServerID {
			p.t.Fatal("写入目标与登记身份不符")
		}
		if _, ok := p.keys[c.Desired.Name]; ok && (key.Ownership == "" || c.Desired.Name != key.Name) {
			return p.rejectWrite(mcp.NameConflict)
		}
	} else if key.Ownership == "" {
		p.t.Fatal("试图撤除未获归属的入口")
	}
	p.previous = maps.Clone(p.keys)
	delete(p.keys, key.Name)
	if c.Desired != nil {
		key.Name = c.Desired.Name
		key.Ownership = mcp.Ownership(c.Target.Operation.ID)
		p.keys[key.Name] = key
	}
	return p.receipt(key)
}

func (p *projection) RestoreLastWrite(op mcp.OperationID) (mcp.HostFact, error) {
	p.restores++
	if op.ID == "" || op.ID == op.RestoreOf || op.RestoreOf != p.request.Operation.ID {
		p.t.Fatal("恢复没有独立操作或关联了错误的写入")
	}
	p.request = p.fact.Target
	p.request.Operation = op
	if p.reject != "" {
		return p.rejectWrite(p.reject)
	}
	p.keys = p.previous
	key := p.request
	for _, old := range p.keys {
		if old.ServerID == key.ServerID {
			key = old
			break
		}
	}
	return p.receipt(key)
}

func (p *projection) receipt(key mcp.PersonalTarget) (mcp.HostFact, error) {
	p.writes++
	key.Operation = p.request.Operation
	state := mcp.Managed
	if _, ok := p.keys[key.Name]; !ok {
		state = mcp.Missing
		key.Ownership = ""
	}
	p.fact = mcp.HostFact{Target: key, State: state, Evidence: mcp.Written}
	if p.afterWrite != nil {
		p.afterWrite()
	}
	if p.interrupted != "" {
		if p.interrupted == mcp.ReceiptFailed {
			p.fact.Evidence = mcp.WriteUnknown
		}
		return p.fact, problem(p.interrupted)
	}
	return p.fact, nil
}
