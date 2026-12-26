package projection

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func inspectEvidence(t *testing.T, f fixture, target mcp.PersonalTarget, want mcp.WriteEvidence) mcp.HostFact {
	t.Helper()
	fact, err := New(f.loc).Inspect(target)
	if fact.Evidence != want || (err != nil) != (want == mcp.WriteUnknown) || (want == mcp.WriteUnknown && fact.State == mcp.Managed) {
		t.Fatalf("重开后需要 %q，实际 %q %v", want, fact.Evidence, err)
	}
	return fact
}

func interrupt(t *testing.T, p *projection, point string, run func()) {
	t.Helper()
	p.at = func(now string) {
		if now == point {
			panic("interrupted")
		}
	}
	defer func() {
		if recover() != "interrupted" {
			t.Fatal("未到达中断时点")
		}
	}()
	run()
}

func TestS9BackupFailureAndRetry(t *testing.T) {
	f := setup(t)
	testkit.Write(t, f.path, original)
	slot := filepath.Join(f.private, "slot.json")
	if err := os.MkdirAll(slot, 0700); err != nil {
		t.Fatal(err)
	}
	c := request(f.target, "backup", &f.server)
	fact, err := New(f.loc).Apply(c)
	reject(t, fact, err, mcp.BackupFailed)
	if read(t, f.path) != original {
		t.Fatal("单槽失败仍写入")
	}
	inspectEvidence(t, f, c.Target, mcp.NotWritten)
	if err := os.Remove(slot); err != nil {
		t.Fatal(err)
	}
	apply(t, New(f.loc), c)
	inspectEvidence(t, f, c.Target, mcp.Written)
	for _, name := range []string{"slot.json", "stage.json", "receipt.json"} {
		mode := info(t, filepath.Join(f.private, name)).Mode()
		if runtime.GOOS != "windows" && mode.Perm()&0077 != 0 {
			t.Fatal("其他用户可读取私有记录")
		}
	}
	if runtime.GOOS == "windows" {
		t.Log("Windows 文件模式不能证明用户隔离，私有记录 ACL 未验证")
	}
}

func TestS9InterruptedApply(t *testing.T) {
	for _, point := range []string{"replacing", "replaced", "recorded", "receiptFailure", "swapBeforeReceipt", "swapAfterReceipt", "changedBytes"} {
		t.Run(point, func(t *testing.T) {
			f := setup(t)
			testkit.Write(t, f.path, original)
			p := New(f.loc).(*projection)
			c := request(f.target, "write", &f.server)
			switch point {
			case "replacing", "replaced", "recorded":
				interrupt(t, p, point, func() { p.Apply(c) })
				if point == "replacing" {
					if read(t, f.path) != original {
						t.Fatal("替换前已改宿主")
					}
					inspectEvidence(t, f, c.Target, mcp.WriteUnknown)
					// 用独立入口产生与期望相同的整份配置，再让外部写入本次目标。
					other := testkit.New(t)
					testkit.Write(t, filepath.Join(other.Home, ".claude.json"), original)
					apply(t, New(other), c)
					replace(t, f.path, read(t, filepath.Join(other.Home, ".claude.json")))
				}
			case "receiptFailure":
				p.at = func(now string) {
					if now == "replaced" {
						if err := os.Mkdir(filepath.Join(f.private, "receipt.json"), 0700); err != nil {
							t.Fatal(err)
						}
					}
				}
				fact, err := p.Apply(c)
				if err == nil || fact.Evidence != mcp.WriteUnknown {
					t.Fatal("回执失败误报成功")
				}
			case "swapBeforeReceipt", "swapAfterReceipt":
				p.at = func(now string) {
					if (point == "swapBeforeReceipt" && now == "replaced") || (point == "swapAfterReceipt" && now == "recorded") {
						replace(t, f.path, read(t, f.path))
					}
				}
				fact, err := p.Apply(c)
				if err == nil || fact.Evidence != mcp.WriteUnknown {
					t.Fatal("误认同值新文件")
				}
			case "changedBytes":
				apply(t, p, c)
				testkit.Write(t, f.path, read(t, f.path)+"\n")
			}
			assertHost(t, f, original, &f.server)
			before := info(t, f.path)
			raw := read(t, f.path)
			if point == "recorded" {
				fact := inspectEvidence(t, f, c.Target, mcp.Written)
				if fact.State != mcp.Managed || fact.Target.Ownership == "" {
					t.Fatal("缺少写后归属")
				}
				for _, field := range []string{"operation", "entry", "name", "ownership"} {
					wrong := c.Target
					switch field {
					case "operation":
						wrong.Operation.ID = "other"
					case "entry":
						wrong.ServerID = "b"
					case "name":
						wrong.Name = "other"
					case "ownership":
						wrong.Ownership = fact.Target.Ownership
					}
					inspectEvidence(t, f, wrong, mcp.WriteUnknown)
				}
			} else {
				inspectEvidence(t, f, c.Target, mcp.WriteUnknown)
				q := New(f.loc)
				if _, err := q.RestoreLastWrite(mcp.OperationID{ID: "restore", RestoreOf: "write"}); err == nil {
					t.Fatal("恢复了归属未知的现场")
				}
				fact, err := q.Apply(request(f.target, "remove", nil))
				reject(t, fact, err, mcp.NameConflict)
			}
			if !os.SameFile(before, info(t, f.path)) || read(t, f.path) != raw {
				t.Fatal("重开核对或拒绝操作写入了宿主")
			}
		})
	}
}

func TestS10RestoreBytesOrAbsence(t *testing.T) {
	for _, kind := range []string{"existing", "absent", "rename", "pause"} {
		t.Run(kind, func(t *testing.T) {
			f := setup(t)
			p := New(f.loc)
			if kind != "absent" {
				testkit.Write(t, f.path, original)
			}
			before := original
			old := f.target
			c := request(old, "write", &f.server)
			if kind == "rename" || kind == "pause" {
				old = apply(t, p, request(old, "add", &f.server))
				before = read(t, f.path)
				f.server.Name = "after"
				c = request(old, "write", &f.server)
				if kind == "pause" {
					c.Desired = nil
				}
			}
			current := apply(t, p, c)
			op := mcp.OperationID{ID: "undo", RestoreOf: "write"}
			current.Operation = op
			fact, err := New(f.loc).RestoreLastWrite(op)
			if err != nil || fact.Evidence != mcp.Written || fact.Target.Name != old.Name || fact.Target.Ownership != old.Ownership {
				t.Fatalf("未恢复原目标 %v", err)
			}
			if (fact.State == mcp.Missing) != (old.Ownership == "") {
				t.Fatal("恢复后入口状态错误")
			}
			if reopened := inspectEvidence(t, f, current, mcp.Written); reopened != fact {
				t.Fatal("无法按新操作和原请求查验恢复")
			}
			if kind == "absent" {
				if _, err := os.Stat(f.path); !os.IsNotExist(err) {
					t.Fatal("原缺失未恢复")
				}
				testkit.Write(t, f.path, "{}")
				inspectEvidence(t, f, current, mcp.WriteUnknown)
			} else if read(t, f.path) != before {
				t.Fatal("未逐字节恢复")
			}
		})
	}
}

func TestS9S10RetryRestoreAfterRemovalDenied(t *testing.T) {
	f := setup(t)
	target := apply(t, New(f.loc), request(f.target, "add", &f.server))
	target.Operation = mcp.OperationID{ID: "undo", RestoreOf: "add"}
	before := read(t, f.path)
	var unlock func() error
	if runtime.GOOS == "windows" {
		// Windows 的 os.Open 允许读写，但不共享删除权限。
		host, err := os.Open(f.path)
		if err != nil {
			t.Fatal(err)
		}
		unlock = host.Close
	} else {
		if err := os.Chmod(f.loc.Home, 0500); err != nil {
			t.Fatal(err)
		}
		unlock = func() error { return os.Chmod(f.loc.Home, 0700) }
	}
	fact, err := New(f.loc).RestoreLastWrite(target.Operation)
	if e := unlock(); e != nil {
		t.Fatal(e)
	}
	reject(t, fact, err, mcp.WriteFailed)
	if read(t, f.path) != before {
		t.Fatal("删除被拒后宿主已变")
	}
	inspectEvidence(t, f, target, mcp.NotWritten)

	target.Operation.ID = "retry"
	fact, err = New(f.loc).RestoreLastWrite(target.Operation)
	if err != nil || fact.Evidence != mcp.Written || fact.State != mcp.Missing {
		t.Fatalf("修复权限后重试恢复失败 %v", err)
	}
	if _, err := os.Stat(f.path); !os.IsNotExist(err) {
		t.Fatal("重试未恢复原缺失状态")
	}
	inspectEvidence(t, f, target, mcp.Written)
}

func TestS10RejectMismatchedRestore(t *testing.T) {
	for _, kind := range []string{"otherOperation", "changedHost", "sameValueReplacement", "missingReceipt", "differentSlot", "duringCommit"} {
		t.Run(kind, func(t *testing.T) {
			f := setup(t)
			testkit.Write(t, f.path, original)
			p := New(f.loc).(*projection)
			target := apply(t, p, request(f.target, "write", &f.server))
			op := mcp.OperationID{ID: "undo", RestoreOf: "write"}
			slot := filepath.Join(f.private, "slot.json")
			raw := read(t, f.path)
			switch kind {
			case "otherOperation":
				op.RestoreOf = "old"
			case "changedHost":
				raw += "\n"
				testkit.Write(t, f.path, raw)
			case "sameValueReplacement":
				replace(t, f.path, raw)
			case "missingReceipt":
				if err := os.Remove(filepath.Join(f.private, "receipt.json")); err != nil {
					t.Fatal(err)
				}
			case "differentSlot":
				testkit.Write(t, slot, strings.Replace(read(t, slot), "write", "other", 1))
			case "duringCommit":
				p.at = func(point string) {
					if point == "beforeCheck" {
						replace(t, f.path, raw)
					}
				}
			}
			oldSlot := read(t, slot)
			fact, err := p.RestoreLastWrite(op)
			if err == nil || fact.Evidence != mcp.NotWritten || read(t, f.path) != raw || read(t, slot) != oldSlot {
				t.Fatal("错误恢复或覆盖原件")
			}
			target.Operation = op
			inspectEvidence(t, f, target, mcp.NotWritten)
		})
	}
}

func TestS9S10InterruptedRestore(t *testing.T) {
	for _, point := range []string{"replacing", "replaced", "recorded"} {
		t.Run(point, func(t *testing.T) {
			f := setup(t)
			p := New(f.loc).(*projection)
			target := apply(t, p, request(f.target, "add", &f.server))
			target.Operation = mcp.OperationID{ID: "undo", RestoreOf: "add"}
			interrupt(t, p, point, func() { p.RestoreLastWrite(target.Operation) })
			if point == "replacing" {
				assertHost(t, f, `{"mcpServers":{}}`, &f.server)
			} else if _, err := os.Stat(f.path); !os.IsNotExist(err) {
				t.Fatal("应已移除文件")
			}
			if point == "recorded" {
				fact := inspectEvidence(t, f, target, mcp.Written)
				if fact.State != mcp.Missing || fact.Target.Ownership != "" {
					t.Fatal("恢复缺失后归属仍在")
				}
			} else {
				inspectEvidence(t, f, target, mcp.WriteUnknown)
			}
		})
	}
}
