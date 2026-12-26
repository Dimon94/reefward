package library

import (
	"crypto/rand"
	"errors"
	"reflect"
	"slices"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
)

func registrationChanged() *mcp.Failure {
	return &mcp.Failure{Code: mcp.RegistrationChanged, Reason: "关联的服务器登记或操作已改变。", Remedy: "请点「重新核对」，确认最新登记后再操作。"}
}

func unverified() *mcp.Failure {
	return &mcp.Failure{Code: mcp.TargetChanged, Reason: "Claude Code 个人入口的归属未核实。", Remedy: "请先在 Claude Code 中处理该入口，再向空位分配。"}
}

func hostProblem(err error) *mcp.Failure {
	var f *mcp.Failure
	if errors.As(err, &f) {
		return f
	}
	return &mcp.Failure{Code: mcp.ReadbackFailed, Reason: "无法核对 Claude Code 个人入口。", Remedy: "请检查个人配置后重新加载。"}
}

func active(e *mcp.Entry) bool {
	if e == nil || e.Unverified || !e.Server.Enabled {
		return false
	}
	_, ok := e.Server.Assignments[personal.Claude]
	return ok
}

func target(e *mcp.Entry, owner mcp.Ownership) mcp.PersonalTarget {
	return mcp.PersonalTarget{ServerID: e.Server.ID, Host: personal.Claude, Name: e.Server.Name, Ownership: owner}
}

func (l *library) Read() (mcp.Snapshot, error) {
	operations.Lock()
	defer operations.Unlock()
	db, f := l.load()
	if f != nil {
		return mcp.Snapshot{}, f
	}
	return l.snapshot(db)
}

func (l *library) Save(c mcp.Change) (mcp.Snapshot, error) {
	operations.Lock()
	defer operations.Unlock()
	var added mcp.LocalServer
	var invalid *mcp.Failure
	if c.Kind == mcp.Add {
		invalid = parse(c.Draft, &added)
	}
	if invalid == nil {
		lock, f := l.lockWriter(c.Kind == mcp.Add)
		if f != nil {
			return mcp.Snapshot{}, f
		}
		defer lock.Close()
	}
	db, f := l.load()
	if f != nil {
		return mcp.Snapshot{}, f
	}
	if db.Pending != nil {
		return l.blocked(db, registrationChanged())
	}
	if invalid != nil {
		return db.entries(), invalid
	}
	change, f := db.plan(c, added)
	if f != nil {
		return db.entries(), f
	}
	before, after := change.Before, change.After
	if before != nil && before.Unverified && c.Kind != mcp.Assign {
		return db.entries(), unverified()
	}
	if before != nil && after != nil && !before.Unverified && reflect.DeepEqual(before.Server, after.Server) {
		return l.snapshot(db)
	}
	change.Operation.ID = rand.Text()
	return l.execute(db, change)
}

func (l *library) Resolve(r mcp.Resolution) (mcp.Snapshot, error) {
	operations.Lock()
	defer operations.Unlock()
	lock, f := l.lockWriter(false)
	if f != nil {
		return mcp.Snapshot{}, f
	}
	defer lock.Close()
	db, f := l.load()
	if f != nil {
		return mcp.Snapshot{}, f
	}
	if r.Kind == mcp.Restore && db.Pending == nil && db.LastWrite != nil && db.LastWrite.Operation == r.Operation {
		last := db.LastWrite
		return l.execute(db, mcp.RegistrationChange{
			Operation: mcp.OperationID{ID: rand.Text(), RestoreOf: last.Operation.ID},
			Before:    last.After, After: last.Before,
		})
	}
	if db.Pending == nil || db.Pending.Change.Operation != r.Operation {
		return l.blocked(db, registrationChanged())
	}
	pending, fact := l.assess(db)
	if !slices.Contains(pending.Actions, r.Kind) {
		s := db.entries()
		s.Pending = pending
		return s, registrationChanged()
	}
	change := pending.Change
	switch r.Kind {
	case mcp.Retry:
		change.Operation.ID = rand.Text()
		return l.execute(db, change)
	case mcp.CompleteRegistration:
		return l.complete(db, fact)
	case mcp.KeepHost:
		if current := db.find(db.Pending.Target.ServerID); current != nil {
			current.Ownership = ""
			current.Unverified = true
			current.Version++
		}
		db.LastWrite = nil
	}
	db.Pending = nil
	return l.commit(db)
}

func (db *registry) entries() mcp.Snapshot {
	var s mcp.Snapshot
	if db.Pending == nil {
		s.LastWrite = db.LastWrite
	}
	for _, r := range db.Records {
		e := r.Entry
		if e.Unverified {
			e.Problem = unverified()
		} else if !active(&e) {
			e.HostState = mcp.Missing
		}
		s.Entries = append(s.Entries, e)
	}
	return s
}

func (l *library) snapshot(db *registry) (mcp.Snapshot, error) {
	s := db.entries()
	if db.Pending != nil {
		s.Pending, _ = l.assess(db)
	}
	var issue error
	for i := range s.Entries {
		e := &s.Entries[i]
		if !active(e) || (db.Pending != nil && db.Pending.Target.ServerID == e.Server.ID) {
			continue
		}
		req := target(e, db.Records[i].Ownership)
		fact, err := l.host.Inspect(req)
		if fact.State != mcp.Managed {
			e.HostState = fact.State
		}
		switch {
		case err != nil:
			e.Problem = hostProblem(err)
		case fact.State != mcp.Managed || fact.Target != req:
			e.Problem = &mcp.Failure{Code: mcp.TargetChanged, Reason: "Claude Code 的个人入口已更改或缺失。", Remedy: "请检查个人配置，恢复原入口后重新加载。"}
		default:
			e.HostState = mcp.Managed
		}
		if issue == nil && e.Problem != nil {
			issue = e.Problem
		}
	}
	return s, issue
}

func (l *library) blocked(db *registry, f *mcp.Failure) (mcp.Snapshot, error) {
	s, _ := l.snapshot(db)
	return s, f
}
