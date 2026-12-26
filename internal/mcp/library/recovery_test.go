package library_test

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/mcp/library"
)

func pending(t *testing.T, s mcp.Snapshot, ev mcp.WriteEvidence, kinds ...mcp.ResolutionKind) mcp.OperationID {
	t.Helper()
	if s.Pending == nil || s.LastWrite != nil || s.Pending.Evidence != ev || s.Pending.Problem == nil || len(s.Pending.Actions) != len(kinds) {
		t.Fatal("待办证据、问题或恢复入口不符")
	}
	for _, k := range kinds {
		if !slices.Contains(s.Pending.Actions, k) {
			t.Fatalf("缺少 %s", k)
		}
	}
	return s.Pending.Change.Operation
}

func resolve(t *testing.T, l mcp.Library, kind mcp.ResolutionKind, op mcp.OperationID) mcp.Snapshot {
	t.Helper()
	s, err := l.Resolve(mcp.Resolution{Kind: kind, Operation: op})
	if err != nil || s.Pending != nil {
		t.Fatalf("%s 未完成，%v", kind, err)
	}
	return s
}

func TestS7OccupiedNameCancelAndRetry(t *testing.T) {
	loc, p := isolated(t), host(t)
	l := library.New(loc, p)
	a := save(t, l, add("A", true)).Entries[0]
	id := a.Server.ID
	p.keys["B"] = mcp.PersonalTarget{Name: "B"}
	s, err := l.Save(edit(a, "B", "probe"))
	failure(t, err, mcp.NameConflict)
	op := pending(t, s, mcp.NotWritten, mcp.Cancel, mcp.Retry)
	if s.Entries[0].Server.Name != "A" || p.keys["A"].ServerID != id || p.writes != 1 {
		t.Fatal("冲突破坏了旧项")
	}
	resolve(t, l, mcp.Cancel, op)
	s, err = l.Save(add("B", true))
	failure(t, err, mcp.NameConflict)
	resolve(t, l, mcp.Cancel, s.Pending.Change.Operation)
	save(t, l, add("C", true))
	s, err = l.Save(edit(a, "B", "probe"))
	failure(t, err, mcp.NameConflict)
	delete(p.keys, "B")
	s = resolve(t, library.New(loc, p), mcp.Retry, s.Pending.Change.Operation)
	if s.Entries[0].Server.Name != "B" || len(p.keys) != 2 || p.keys["B"].ServerID != id || p.writes != 3 {
		t.Fatal("重试没有按本次空位执行")
	}
}

func TestS8S12HostChanges(t *testing.T) {
	for _, kind := range []mcp.ChangeKind{mcp.Pause, mcp.Revoke} {
		for _, code := range []mcp.FailureCode{"", mcp.TargetChanged, mcp.FileChanged, mcp.ReadFailed} {
			t.Run(string(kind)+"/"+string(code), func(t *testing.T) {
				loc, p := isolated(t), host(t)
				l := library.New(loc, p)
				a := save(t, l, add("A", true)).Entries[0]
				p.keys["neighbor"] = mcp.PersonalTarget{Name: "updated"}
				switch code {
				case mcp.TargetChanged:
					p.keys["A"] = mcp.PersonalTarget{Name: "A"}
				case mcp.ReadFailed:
					p.readErr = code
					p.reject = code
				case mcp.FileChanged:
					p.reject = code
				}
				if code == mcp.ReadFailed || code == mcp.TargetChanged {
					s, err := library.New(loc, p).Read()
					failure(t, err, code)
					if s.Entries[0].Problem == nil || s.Entries[0].HostState == mcp.Managed || p.writes != 1 {
						t.Fatal("重开未报告宿主问题")
					}
				}
				s, err := l.Save(action(kind, a))
				if code != "" {
					failure(t, err, code)
					if s.Entries[0].Version != a.Version || !s.Entries[0].Server.Enabled || p.writes != 1 {
						t.Fatal("漂移后推进了登记")
					}
					op := pending(t, s, mcp.NotWritten, mcp.Cancel, mcp.Retry)
					p.reject = ""
					p.readErr = ""
					if code == mcp.TargetChanged {
						resolve(t, l, mcp.Cancel, op)
						return
					}
					s = resolve(t, l, mcp.Retry, op)
				} else if err != nil {
					t.Fatal(err)
				}
				got := s.Entries[0].Server
				if (kind == mcp.Pause) != (len(got.Assignments) == 1) || got.Enabled != (kind == mcp.Revoke) || p.keys["neighbor"].Name != "updated" || len(p.keys) != 1 || p.writes != 2 {
					t.Fatal("换文件后分配、开关或邻项不符")
				}
			})
		}
	}
}

func denyRegistryWrite(t *testing.T, configDir string) func() error {
	t.Helper()
	dir := filepath.Join(configDir, "com.dimon.kitmesh", "mcp", "library")
	if runtime.GOOS == "windows" {
		// 保持登记可读，只阻止用临时文件替换它。
		registry, err := os.Open(filepath.Join(dir, "registry.json"))
		if err != nil {
			t.Fatal(err)
		}
		return registry.Close
	}
	if err := os.Chmod(dir, 0500); err != nil {
		t.Fatal(err)
	}
	return func() error { return os.Chmod(dir, 0700) }
}

func TestS9IntentAndBackupFailure(t *testing.T) {
	loc, p := isolated(t), host(t)
	l := library.New(loc, p)
	seed := save(t, l, add("seed", false)).Entries[0]
	save(t, l, remove(seed))
	unlock := denyRegistryWrite(t, loc.ConfigDir)
	_, err := l.Save(add("A", true))
	if e := unlock(); e != nil {
		t.Fatal(e)
	}
	failure(t, err, mcp.WriteFailed)
	if p.attempts != 0 || read(t, l).Pending != nil {
		t.Fatal("意图失败仍触及宿主或留下待办")
	}
	p.reject = mcp.BackupFailed
	_, err = l.Save(add("A", true))
	failure(t, err, mcp.BackupFailed)
	l = library.New(loc, p)
	op := pending(t, read(t, l), mcp.NotWritten, mcp.Cancel, mcp.Retry)
	if _, err := l.Resolve(mcp.Resolution{Kind: mcp.CompleteRegistration, Operation: op}); err == nil {
		t.Fatal("未写不应补记")
	}
	resolve(t, l, mcp.Cancel, op)
	if p.writes != 0 || len(read(t, l).Entries) != 0 {
		t.Fatal("取消后残留")
	}
}

func TestS9PauseWithoutStageRecord(t *testing.T) {
	loc, p := isolated(t), host(t)
	open := func() mcp.Library { return library.New(loc, p) }
	a := save(t, open(), add("A", true)).Entries[0]
	p.reject = mcp.BackupFailed
	for _, kind := range []mcp.ResolutionKind{mcp.Cancel, mcp.Retry} {
		s, err := open().Save(action(mcp.Pause, a))
		cause := failure(t, err, mcp.BackupFailed)
		op := pending(t, s, mcp.NotWritten, mcp.Cancel, mcp.Retry)
		reopened := read(t, open())
		if pending(t, reopened, mcp.NotWritten, mcp.Cancel, mcp.Retry) != op ||
			*s.Pending.Problem != *cause || *reopened.Pending.Problem != *cause || p.writes != 1 {
			t.Fatal("备份失败后丢失操作或原因，或改写了宿主")
		}
		if kind == mcp.Retry {
			p.reject = ""
		}
		resolve(t, open(), kind, op)
		s = read(t, open())
		e := s.Entries[0]
		if s.Pending != nil || e.Server.ID != a.Server.ID || len(e.Server.Assignments) != 1 || e.Unverified {
			t.Fatal("处理待办后丢失原分配或仍需核实")
		}
		if kind == mcp.Cancel {
			if !e.Server.Enabled || e.HostState != mcp.Managed || e.Version != a.Version || p.writes != 1 {
				t.Fatal("取消改变了原登记或受管入口")
			}
		} else if e.Server.Enabled || len(p.keys) != 0 || p.writes != 2 {
			t.Fatal("修复后重试没有只执行一次暂停")
		}
	}
}

func TestS9RegistrationAndReadbackFailure(t *testing.T) {
	for _, code := range []mcp.FailureCode{mcp.ReadbackFailed, mcp.WriteFailed} {
		t.Run(string(code), func(t *testing.T) {
			loc, p := isolated(t), host(t)
			l := library.New(loc, p)
			a := save(t, l, add("A", true)).Entries[0]
			var unlock func() error
			if code == mcp.WriteFailed {
				p.afterWrite = func() {
					unlock = denyRegistryWrite(t, loc.ConfigDir)
				}
			} else {
				p.interrupted = code
			}
			s, err := l.Save(edit(a, "new", "probe green"))
			if unlock != nil {
				if e := unlock(); e != nil {
					t.Fatal(e)
				}
			}
			failure(t, err, code)
			if s.Entries[0].Server.Name != "A" {
				t.Fatal("失败后已推进登记")
			}
			l = library.New(loc, p)
			op := pending(t, read(t, l), mcp.Written, mcp.CompleteRegistration)
			if p.request.Name != "A" || op != p.request.Operation {
				t.Fatal("补记未关联改名前的操作")
			}
			resolve(t, l, mcp.CompleteRegistration, op)
			if _, err := l.Resolve(mcp.Resolution{Kind: mcp.CompleteRegistration, Operation: op}); err == nil {
				t.Fatal("重复补记成功")
			}
			s = read(t, library.New(loc, p))
			if s.Pending != nil || s.LastWrite.Operation != op || s.Entries[0].Server.Name != "new" || s.Entries[0].HostState != mcp.Managed || p.writes != 2 || p.attempts != 2 {
				t.Fatal("未保存新归属或重写了宿主")
			}
		})
	}
}

func TestS9UnknownNeverClaimsHost(t *testing.T) {
	for _, scenario := range []string{"missing-receipt", "external-same-value", "new-file", "wrong-target", "stale-not-written"} {
		t.Run(scenario, func(t *testing.T) {
			loc, p := isolated(t), host(t)
			l := library.New(loc, p)
			c := add("A", true)
			existing := scenario == "new-file" || scenario == "wrong-target"
			if existing {
				a := save(t, l, c).Entries[0]
				c = edit(a, "A", "probe green")
			}
			p.interrupted = mcp.ReceiptFailed
			if scenario == "external-same-value" {
				p.interrupted = mcp.WriteFailed
			}
			if existing {
				p.interrupted = mcp.ReadbackFailed
			}
			if scenario == "stale-not-written" {
				p.interrupted = mcp.ReadbackFailed
				p.afterWrite = func() {
					p.fact.Target.Operation.ID = "previous"
					p.fact.Evidence = mcp.NotWritten
				}
			}
			s, err := l.Save(c)
			failure(t, err, p.interrupted)
			p.afterWrite = nil
			if scenario == "new-file" {
				p.fact.Evidence = mcp.WriteUnknown
			}
			if scenario == "wrong-target" {
				p.fact.Target.Name = "other"
			}
			if scenario == "external-same-value" {
				if p.writes != 0 {
					t.Fatal("中断应发生在替换前")
				}
				p.keys["A"] = mcp.PersonalTarget{Name: "A"}
			}
			l = library.New(loc, p)
			op := pending(t, read(t, l), mcp.WriteUnknown, mcp.KeepHost)
			count := p.attempts
			for _, k := range []mcp.ResolutionKind{mcp.CompleteRegistration, mcp.Cancel, mcp.Retry, mcp.Restore} {
				if _, err := l.Resolve(mcp.Resolution{Kind: k, Operation: op}); err == nil {
					t.Fatal("未知证据开放了危险动作")
				}
			}
			resolve(t, l, mcp.KeepHost, op)
			s = read(t, library.New(loc, p))
			if s.Pending != nil || s.LastWrite != nil || p.attempts != count || p.restores != 0 || len(p.keys) != 1 {
				t.Fatal("保留现场后仍有待办、恢复权或宿主写入")
			}
			p.interrupted = ""
			if existing {
				a := s.Entries[0]
				if !a.Unverified || !a.Server.Enabled || len(a.Server.Assignments) != 1 || a.Server.Arguments[0] != "blue sky" || a.HostState == mcp.Managed {
					t.Fatal("未保留原定义和未核实状态")
				}
				if _, err := l.Save(remove(a)); err == nil || p.attempts != count {
					t.Fatal("撤除了争议入口")
				}
				delete(p.keys, "A")
				s = save(t, l, action(mcp.Assign, a))
				if s.Entries[0].Unverified || s.Entries[0].HostState != mcp.Managed || p.request.Ownership != "" {
					t.Fatal("空位未重新获得归属")
				}
			} else {
				if len(s.Entries) != 0 {
					t.Fatal("新增未完成却入库")
				}
				save(t, l, add("free", true))
			}
		})
	}
}

func TestS10RestoreChecksOnlyLinkedRegistration(t *testing.T) {
	for _, scenario := range []string{"edit-A", "edit-B", "host-drift", "old-name", "removed", "originally-missing", "interrupted", "rename"} {
		t.Run(scenario, func(t *testing.T) {
			loc, p := isolated(t), host(t)
			l := library.New(loc, p)
			a := save(t, l, add("A", true)).Entries[0]
			id := a.Server.ID
			b := save(t, l, add("B", false)).Entries[1]
			switch scenario {
			case "removed", "old-name":
				save(t, l, remove(a))
				if scenario == "old-name" {
					save(t, l, add("A", false))
				}
			case "originally-missing":
			case "rename":
				save(t, l, edit(a, "new", "probe green"))
			default:
				paused := save(t, l, action(mcp.Pause, a))
				switch scenario {
				case "edit-A":
					save(t, l, edit(paused.Entries[0], "A", "updated"))
				case "edit-B":
					save(t, l, edit(b, "B", "updated"))
				case "host-drift":
					p.reject = mcp.FileChanged
				case "interrupted":
					p.interrupted = mcp.ReadbackFailed
				}
			}
			l = library.New(loc, p)
			op := read(t, l).LastWrite.Operation
			s, err := l.Resolve(mcp.Resolution{Kind: mcp.Restore, Operation: op})
			switch scenario {
			case "edit-A", "old-name", "host-drift":
				if scenario == "host-drift" {
					failure(t, err, mcp.FileChanged)
				} else {
					failure(t, err, mcp.RegistrationChanged)
					if p.restores != 0 {
						t.Fatal("登记不匹配仍向宿主交付恢复")
					}
				}
				if s.Pending == nil || s.LastWrite != nil || s.Pending.Evidence != mcp.NotWritten {
					t.Fatal("拒绝恢复后无法取消")
				}
				resolve(t, l, mcp.Cancel, s.Pending.Change.Operation)
				s = read(t, library.New(loc, p))
				if s.Pending != nil || len(p.keys) != 0 || len(s.Entries) != 2 {
					t.Fatal("取消改变了现场")
				}
				if scenario == "edit-A" {
					got := s.Entries[0].Server
					if got.Enabled || len(got.Assignments) != 1 || got.Command != "updated" {
						t.Fatal("恢复覆盖暂停后的编辑")
					}
				}
				return
			case "interrupted":
				failure(t, err, mcp.ReadbackFailed)
				l = library.New(loc, p)
				next := pending(t, read(t, l), mcp.Written, mcp.CompleteRegistration)
				if next.RestoreOf != op.ID || next.ID == op.ID {
					t.Fatal("恢复中断使用旧回执")
				}
				resolve(t, l, mcp.CompleteRegistration, next)
			default:
				if err != nil {
					t.Fatal(err)
				}
			}
			s = read(t, library.New(loc, p))
			if s.Pending != nil || s.LastWrite != nil || p.restores != 1 {
				t.Fatal("恢复重复、残留或未提交")
			}
			if scenario == "originally-missing" {
				if len(s.Entries) != 1 || s.Entries[0].Server.ID != b.Server.ID || len(p.keys) != 0 {
					t.Fatal("未回退到原缺失")
				}
				return
			}
			if len(s.Entries) != 2 || p.keys["A"].ServerID != id {
				t.Fatal("未恢复原入口")
			}
			for _, e := range s.Entries {
				if e.Server.ID == id && (e.Server.Name != "A" || !e.Server.Enabled || e.HostState != mcp.Managed || e.Version != a.Version) {
					t.Fatal("关联登记未回退")
				}
				if e.Server.ID == b.Server.ID && scenario == "edit-B" && e.Server.Command != "updated" {
					t.Fatal("覆盖了 B 的编辑")
				}
			}
		})
	}
}

func TestS9ChangedRegistrationBlocksCompletion(t *testing.T) {
	loc, p := isolated(t), host(t)
	l := library.New(loc, p)
	a := save(t, l, add("A", true)).Entries[0]
	p.interrupted = mcp.ReadbackFailed
	s, err := l.Save(edit(a, "A", "probe green"))
	failure(t, err, mcp.ReadbackFailed)
	op := pending(t, s, mcp.Written, mcp.CompleteRegistration)
	path := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "library", "registry.json")
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	b = bytes.Replace(b, []byte(`"Version":1`), []byte(`"Version":9`), 1)
	if err := os.WriteFile(path, b, 0600); err != nil {
		t.Fatal(err)
	}
	s, err = l.Resolve(mcp.Resolution{Kind: mcp.CompleteRegistration, Operation: op})
	failure(t, err, mcp.RegistrationChanged)
	pending(t, s, mcp.WriteUnknown, mcp.KeepHost)
	if s.Entries[0].Version != 9 || p.writes != 2 {
		t.Fatal("补登记覆盖了变化后的前态")
	}
}

func TestS9ReassignAfterInterruptedResume(t *testing.T) {
	loc, p := isolated(t), host(t)
	l := library.New(loc, p)
	s := save(t, l, add("A", true))
	s = save(t, l, action(mcp.Pause, s.Entries[0]))
	p.interrupted = mcp.ReceiptFailed
	s, err := l.Save(action(mcp.Resume, s.Entries[0]))
	failure(t, err, mcp.ReceiptFailed)
	s = resolve(t, l, mcp.KeepHost, s.Pending.Change.Operation)
	delete(p.keys, "A")
	p.interrupted = ""
	s = save(t, l, action(mcp.Assign, s.Entries[0]))
	s = save(t, l, action(mcp.Resume, s.Entries[0]))
	if s.Entries[0].Unverified || p.request.Ownership != "" || s.Entries[0].HostState != mcp.Managed {
		t.Fatal("暂停中的未核实条目无法重新分配空位")
	}
}
