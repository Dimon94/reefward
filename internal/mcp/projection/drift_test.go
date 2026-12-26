package projection

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func reject(t *testing.T, fact mcp.HostFact, err error, code mcp.FailureCode) {
	t.Helper()
	failure, ok := err.(*mcp.Failure)
	if !ok || failure.Code != code || failure.Path == "" || failure.Reason == "" || failure.Remedy == "" || fact.Evidence != mcp.NotWritten {
		t.Fatalf("预期拒绝 %s，得到 %s %v", code, fact.Evidence, err)
	}
}

func replace(t *testing.T, path, raw string) {
	t.Helper()
	testkit.Write(t, path+".new", raw)
	if err := os.Rename(path+".new", path); err != nil {
		t.Fatal(err)
	}
}

func TestS7SameValueDoesNotGrantOwnership(t *testing.T) {
	f := setup(t)
	p := New(f.loc)
	target := apply(t, p, request(f.target, "add", &f.server))
	doc := read(t, f.path)
	external := strings.Replace(doc, `"echo":`, `"manual":`, 1)
	replace(t, f.path, external)
	occupied := f.target
	occupied.Name = "manual"
	f.server.Name = "manual"
	fact, err := p.Apply(request(occupied, "conflict", &f.server))
	reject(t, fact, err, mcp.NameConflict)
	if fact.State != mcp.Occupied || read(t, f.path) != external {
		t.Fatal("认领了同值外部入口")
	}
	replace(t, f.path, strings.TrimSuffix(doc, "}}")+","+strings.TrimPrefix(external, `{"mcpServers":{`))
	// 两个同值入口中只有 echo 有已完成登记。
	both := read(t, f.path)
	fact, err = p.Apply(request(target, "rename-conflict", &f.server))
	reject(t, fact, err, mcp.NameConflict)
	if read(t, f.path) != both {
		t.Fatal("冲突时删改了原入口")
	}
	for _, other := range []mcp.PersonalTarget{
		{Host: personal.Claude, Name: "manual", ServerID: target.ServerID, Ownership: target.Ownership},
		{Host: personal.Claude, Name: target.Name, ServerID: "other", Ownership: target.Ownership},
		{Host: personal.Codex, Name: target.Name, ServerID: target.ServerID, Ownership: target.Ownership},
	} {
		fact, err = p.Apply(request(other, "wrong-target", nil))
		reject(t, fact, err, mcp.TargetChanged)
	}
	fresh := f.target
	fresh.ServerID = "b"
	fresh.Name = "free"
	f.server.ID = "b"
	f.server.Name = "free"
	apply(t, p, request(fresh, "free", &f.server))
	assertHost(t, f, both, &f.server)
}

func TestS8RejectUnreadableOrDamagedHost(t *testing.T) {
	f := setup(t)
	p := New(f.loc)
	for _, raw := range []string{"", "{", "null", `{"mcpServers":[]}`, `{"mcpServers":null}`, `{"mcpServers":{},"mcpServers":{}}`} {
		testkit.Write(t, f.path, raw)
		fact, err := p.Apply(request(f.target, "invalid", &f.server))
		reject(t, fact, err, mcp.ReadFailed)
		if read(t, f.path) != raw {
			t.Fatal("损坏配置被当作空文件")
		}
	}
	if err := os.Remove(f.path); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(f.path, 0700); err != nil {
		t.Fatal(err)
	}
	fact, err := p.Apply(request(f.target, "unreadable", &f.server))
	reject(t, fact, err, mcp.ReadFailed)
	if !info(t, f.path).IsDir() {
		t.Fatal("覆盖不可读现场")
	}
}

func TestS8PresenceChangedBeforeCommit(t *testing.T) {
	f := setup(t)
	p := New(f.loc).(*projection)
	p.at = func(point string) {
		if point == "beforeCheck" {
			testkit.Write(t, f.path, original)
		}
	}
	fact, err := p.Apply(request(f.target, "create", &f.server))
	reject(t, fact, err, mcp.FileChanged)
	if read(t, f.path) != original {
		t.Fatal("覆盖外部新建文件")
	}
}

func TestS12LatestHostAndS8Drift(t *testing.T) {
	const latest = `{"projects":{"latest":1},"unknown":{"keep":[true,3]},"mcpServers":{"other":{"new":1}}}`
	for _, action := range []string{"pause", "revoke", "commandChanged", "missing", "neighborChanged"} {
		t.Run(action, func(t *testing.T) {
			f := setup(t)
			testkit.Write(t, f.path, original)
			p := New(f.loc).(*projection)
			target := apply(t, p, request(f.target, "add", &f.server))
			var host struct {
				Servers map[string]map[string]any `json:"mcpServers"`
			}
			if json.Unmarshal([]byte(read(t, f.path)), &host) != nil || host.Servers["echo"] == nil {
				t.Fatal("无法读取写后入口")
			}
			if action == "commandChanged" {
				host.Servers["echo"]["command"] = "external"
			}
			updated := latest
			if action != "missing" {
				entry, err := json.Marshal(host.Servers["echo"])
				if err != nil {
					t.Fatal(err)
				}
				updated = strings.Replace(latest, `"other":`, `"echo":`+string(entry)+`,"other":`, 1)
			}
			replace(t, f.path, updated)
			c := request(target, action, nil)
			slot := filepath.Join(f.private, "slot.json")
			old := read(t, slot)
			switch action {
			case "commandChanged", "missing":
				fact, err := p.Inspect(target)
				if err == nil || (action == "missing" && fact.State != mcp.Missing) || (action == "commandChanged" && fact.State != mcp.Drifted) {
					t.Fatal("重开没有指出入口漂移")
				}
				fact, err = p.Apply(c)
				reject(t, fact, err, mcp.TargetChanged)
				if read(t, f.path) != updated || read(t, slot) != old {
					t.Fatal("覆盖目标或原件")
				}
				return
			case "neighborChanged":
				newer := strings.Replace(updated, `"latest":1`, `"latest":2`, 1)
				p.at = func(point string) {
					if point == "beforeCheck" {
						replace(t, f.path, newer)
					}
				}
				fact, err := p.Apply(c)
				reject(t, fact, err, mcp.FileChanged)
				if read(t, f.path) != newer || read(t, slot) != old {
					t.Fatal("覆盖最新邻项或上次原件")
				}
				writes := 0
				p.at = func(point string) {
					if point == "replaced" {
						writes++
					}
				}
				apply(t, p, c)
				if writes != 1 {
					t.Fatal("重试写入次数有误")
				}
				assertHost(t, f, strings.Replace(latest, `"latest":1`, `"latest":2`, 1), nil)
			default:
				apply(t, p, c)
				assertHost(t, f, latest, nil)
			}
		})
	}
}

func TestS8NeighborChangesAtReplacement(t *testing.T) {
	f := setup(t)
	p := New(f.loc).(*projection)
	target := apply(t, p, request(f.target, "add", &f.server))
	slot := filepath.Join(f.private, "slot.json")
	previous := read(t, slot)
	next := strings.Replace(read(t, f.path), "{", `{"external":true,`, 1)
	p.at = func(point string) {
		if point == "replacing" {
			replace(t, f.path, next)
		}
	}
	fact, err := p.Apply(request(target, "withdraw", nil))
	reject(t, fact, err, mcp.FileChanged)
	if read(t, f.path) != next || read(t, slot) != previous {
		t.Fatal("提交时改动了邻项或上次原件")
	}
}
