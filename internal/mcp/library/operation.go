package library

import (
	"reflect"

	"github.com/Dimon94/kitmesh/internal/mcp"
)

func (db *registry) matches(c mcp.RegistrationChange) bool {
	if c.After != nil && !db.available(c.After.Server) {
		return false
	}
	if c.Before == nil {
		return db.find(c.After.Server.ID) == nil
	}
	old := db.find(c.Before.Server.ID)
	return old != nil && reflect.DeepEqual(old.Entry, *c.Before)
}

// 交付前先落盘原登记与请求。Projection 可能无法保存停止阶段，随待办保留本次明确未写的结果。
func (l *library) execute(db *registry, c mcp.RegistrationChange) (mcp.Snapshot, error) {
	p := &intent{Change: c}
	if !db.matches(c) {
		p.Problem = registrationChanged()
		if c.Operation.RestoreOf != "" {
			p.Problem.Reason = "上次写入关联的服务器已编辑、已移除或原名称已被占用。"
			p.Problem.Remedy = "请取消恢复，按当前登记重新编辑或启用。"
		}
	} else if active(c.Before) || active(c.After) {
		if active(c.Before) {
			p.Target = target(c.Before, db.find(c.Before.Server.ID).Ownership)
		} else {
			p.Target = target(c.After, "")
		}
		p.Target.Operation = c.Operation
		p.Delivered = true
	}
	previous := db.Pending
	db.Pending = p
	if f := l.store(db); f != nil {
		db.Pending = previous
		return db.entries(), f
	}
	if p.Problem != nil {
		return l.blocked(db, p.Problem)
	}
	if !p.Delivered {
		return l.complete(db, mcp.HostFact{})
	}

	var result mcp.HostFact
	var err error
	if c.Operation.RestoreOf != "" {
		result, err = l.host.RestoreLastWrite(c.Operation)
	} else {
		request := mcp.PersonalChange{Target: p.Target}
		if active(c.After) {
			request.Desired = &c.After.Server
		}
		result, err = l.host.Apply(request)
	}
	if err != nil {
		p.Problem = hostProblem(err)
		p.ConfirmedNotWritten = result.Evidence == mcp.NotWritten && result.Target == p.Target
	}
	pending, fact := l.assess(db)
	if err == nil && pending.Evidence == mcp.Written {
		return l.complete(db, fact)
	}
	if err == nil && result.Evidence == mcp.NotWritten && pending.Evidence == mcp.NotWritten && p.matchesTarget(result) {
		return l.complete(db, result)
	}
	if p.Problem == nil {
		p.Problem = pending.Problem
	}
	s := db.entries()
	s.Pending = pending
	if f := l.store(db); f != nil {
		return s, f
	}
	return s, p.Problem
}

// 归属只取本次读回。改名时查验请求仍指向旧键，回执必须指向新键。
func (p *intent) matchesTarget(f mcp.HostFact) bool {
	t := f.Target
	if t.Operation != p.Change.Operation || t.Host != p.Target.Host || t.ServerID != p.Target.ServerID {
		return false
	}
	if active(p.Change.After) {
		return t.Name == p.Change.After.Server.Name && f.State == mcp.Managed && t.Ownership != ""
	}
	return t.Name == p.Target.Name && f.State == mcp.Missing
}

func (l *library) assess(db *registry) (*mcp.Pending, mcp.HostFact) {
	p := db.Pending
	pending := &mcp.Pending{Change: p.Change, Problem: p.Problem}
	fact := mcp.HostFact{Evidence: mcp.NotWritten}
	if p.Delivered && !p.ConfirmedNotWritten {
		var err error
		fact, err = l.host.Inspect(p.Target)
		if fact.Evidence == mcp.NotWritten && fact.Target != p.Target {
			fact.Evidence = mcp.WriteUnknown
		}
		if err != nil {
			pending.Problem = hostProblem(err)
			if fact.Evidence != mcp.NotWritten {
				fact.Evidence = mcp.WriteUnknown
			}
		}
		if fact.Evidence == mcp.Written {
			switch {
			case !p.matchesTarget(fact):
				fact.Evidence = mcp.WriteUnknown
				pending.Problem = unverified()
			case !db.matches(p.Change):
				fact.Evidence = mcp.WriteUnknown
				pending.Problem = registrationChanged()
			}
		}
	}
	pending.Evidence = fact.Evidence
	switch fact.Evidence {
	case mcp.NotWritten:
		pending.Actions = []mcp.ResolutionKind{mcp.Cancel, mcp.Retry}
		if !db.matches(p.Change) {
			pending.Actions = []mcp.ResolutionKind{mcp.Cancel}
		} else if pending.Problem == nil {
			pending.Problem = &mcp.Failure{Code: mcp.WriteFailed, Reason: "个人配置尚未写入。", Remedy: "请重试或取消本次操作。"}
		}
	case mcp.Written:
		pending.Actions = []mcp.ResolutionKind{mcp.CompleteRegistration}
		pending.Problem = &mcp.Failure{Code: mcp.WriteFailed, Reason: "个人配置已写入，资源库登记尚未完成。", Remedy: "请完成登记，无需再次写入个人配置。"}
	default:
		pending.Actions = []mcp.ResolutionKind{mcp.KeepHost}
		if pending.Problem == nil || pending.Problem.Code == mcp.WriteFailed {
			pending.Problem = unverified()
		}
	}
	return pending, fact
}

func (l *library) complete(db *registry, fact mcp.HostFact) (mcp.Snapshot, error) {
	c := db.Pending.Change
	var owner mcp.Ownership
	if active(c.After) {
		owner = fact.Target.Ownership
	}
	db.replace(c, owner)
	if c.Operation.RestoreOf != "" {
		db.LastWrite = nil
	} else if fact.Evidence == mcp.Written {
		db.LastWrite = &c
	}
	db.Pending = nil
	return l.commit(db)
}

func (l *library) commit(db *registry) (mcp.Snapshot, error) {
	if f := l.store(db); f != nil {
		original, readErr := l.load()
		if readErr != nil {
			return mcp.Snapshot{}, readErr
		}
		return l.blocked(original, f)
	}
	s, _ := l.snapshot(db)
	return s, nil
}
