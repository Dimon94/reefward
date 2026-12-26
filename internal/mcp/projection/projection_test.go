package projection

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

const original = "{\n  \"projects\": {\"local\":{\"mcpServers\":{\"echo\":{}}}}, \"unknown\":9007199254740993, \"mcpServers\":{\"other\":{\"plugin\":true}}\n}\n"

type fixture struct {
	loc           personal.Locations
	path, private string
	target        mcp.PersonalTarget
	server        mcp.LocalServer
}

func setup(t *testing.T) fixture {
	t.Helper()
	loc := testkit.New(t)
	t.Setenv("HOME", loc.Home)
	t.Setenv("CLAUDE_CONFIG_DIR", filepath.Join(loc.Home, ".claude"))
	t.Setenv("XDG_CONFIG_HOME", loc.ConfigDir)
	t.Chdir(t.TempDir())
	return fixture{loc, filepath.Join(loc.Home, ".claude.json"), filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "projection"),
		mcp.PersonalTarget{Host: personal.Claude, ServerID: "a", Name: "echo"},
		mcp.LocalServer{ID: "a", Name: "echo", Command: filepath.Join(loc.Home, "probe"), Arguments: []string{"blue sky", ""}, Environment: map[string]mcp.VariableReference{"MODE": "${TEST_MODE}"}, Enabled: true, Assignments: map[personal.Host]struct{}{personal.Claude: {}}}}
}

func request(target mcp.PersonalTarget, id string, desired *mcp.LocalServer) mcp.PersonalChange {
	target.Operation = mcp.OperationID{ID: id}
	return mcp.PersonalChange{Target: target, Desired: desired}
}

func apply(t *testing.T, p mcp.Projection, c mcp.PersonalChange) mcp.PersonalTarget {
	t.Helper()
	fact, err := p.Apply(c)
	if err != nil || fact.Evidence != mcp.Written || fact.Target.ServerID != c.Target.ServerID || fact.Target.Host != personal.Claude {
		t.Fatalf("写入未确认 %s %v", fact.Evidence, err)
	}
	if c.Desired == nil {
		if fact.State != mcp.Missing || fact.Target.Name != c.Target.Name || fact.Target.Ownership != "" {
			t.Fatal("撤除后未清除归属")
		}
	} else if fact.State != mcp.Managed || fact.Target.Name != c.Desired.Name || fact.Target.Ownership == "" {
		t.Fatal("写后归属有误")
	}
	target := fact.Target
	target.Operation = mcp.OperationID{}
	return target
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func info(t *testing.T, path string) os.FileInfo {
	t.Helper()
	i, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return i
}

func assertHost(t *testing.T, f fixture, base string, server *mcp.LocalServer) {
	t.Helper()
	decode := func(raw string) map[string]any {
		d := json.NewDecoder(strings.NewReader(raw))
		d.UseNumber()
		var doc map[string]any
		if err := d.Decode(&doc); err != nil {
			t.Fatal("个人配置无法解析")
		}
		return doc
	}
	want := decode(base)
	if server != nil {
		want["mcpServers"].(map[string]any)[server.Name] = map[string]any{"type": "stdio", "command": server.Command, "args": []any{server.Arguments[0], ""}, "env": map[string]any{"MODE": "${TEST_MODE}"}}
	}
	if !reflect.DeepEqual(decode(read(t, f.path)), want) {
		t.Fatal("个人入口、参数边界、引用或非目标值有误")
	}
}

func TestS2ToS6PersonalLifecycle(t *testing.T) {
	f := setup(t)
	testkit.Write(t, f.path, original)
	t.Setenv("TEST_MODE", "unexpanded")
	if err := os.WriteFile(f.server.Command, []byte("#!/bin/sh\ntouch started\n"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{".claude/settings.json", ".claude/skills/a/SKILL.md", ".codex/config.toml", ".mcp.json"} {
		testkit.Write(t, filepath.Join(f.loc.Home, path), "untouched")
	}
	p := New(f.loc)
	before := info(t, f.path)
	fact, err := p.Inspect(f.target)
	if err != nil || fact.State != mcp.Missing || !os.SameFile(before, info(t, f.path)) {
		t.Fatal("检查空位时改动宿主")
	}
	target := apply(t, p, request(f.target, "add", &f.server))
	assertHost(t, f, original, &f.server)
	if os.SameFile(before, info(t, f.path)) {
		t.Fatal("未原子替换")
	}
	p = New(f.loc)
	fact, err = p.Inspect(target)
	if err != nil || fact.State != mcp.Managed {
		t.Fatal("重开后无法核实归属")
	}
	before = info(t, f.path)
	same, err := p.Apply(request(target, "noop", &f.server))
	if err != nil || same.Evidence != mcp.NotWritten || !os.SameFile(before, info(t, f.path)) {
		t.Fatal("无差异仍写入")
	}
	f.server.Name = "renamed"
	f.server.Arguments[0] = "green"
	rename := request(target, "rename", &f.server)
	writes := 0
	p.(*projection).at = func(point string) {
		if point == "replaced" {
			writes++
		}
	}
	renamed := apply(t, p, rename)
	if writes != 1 {
		t.Fatal("改名未在一次替换内完成")
	}
	assertHost(t, f, original, &f.server)
	fact, err = New(f.loc).Inspect(rename.Target)
	if err != nil || fact.Evidence != mcp.Written || fact.Target.Name != "renamed" || fact.Target.Ownership != renamed.Ownership {
		t.Fatal("原请求未查到改名后的归属")
	}
	for _, id := range []string{"pause", "revoke", "remove"} {
		absent := apply(t, p, request(renamed, id, nil))
		assertHost(t, f, original, nil)
		fact, err = New(f.loc).Inspect(absent)
		if err != nil || fact.State != mcp.Missing {
			t.Fatal("撤除后入口仍在")
		}
		if id != "remove" {
			renamed = apply(t, p, request(absent, id+"-assign", &f.server))
			assertHost(t, f, original, &f.server)
		}
	}
	for _, path := range []string{".claude/settings.json", ".claude/skills/a/SKILL.md", ".codex/config.toml", ".mcp.json"} {
		if read(t, filepath.Join(f.loc.Home, path)) != "untouched" {
			t.Fatal("写入其他范围")
		}
	}
	if read(t, f.server.Command) != "#!/bin/sh\ntouch started\n" {
		t.Fatal("命令原件被改写")
	}
	if _, err := os.Stat("started"); !os.IsNotExist(err) {
		t.Fatal("执行了用户命令")
	}
}

func TestS2ConcurrentPersonalWriters(t *testing.T) {
	f := setup(t)
	testkit.Write(t, f.path, original)
	start := make(chan struct{})
	results := make(chan error, 2)
	for _, name := range []string{"first", "second"} {
		go func() {
			p := New(f.loc)
			target, server := f.target, f.server
			target.Name, target.ServerID = name, name
			server.Name, server.ID = name, name
			<-start
			_, err := p.Apply(request(target, name, &server))
			results <- err
		}()
	}
	close(start)
	for range 2 {
		if err := <-results; err != nil {
			t.Errorf("并发合并失败 %v", err)
		}
	}
	var doc struct {
		Servers map[string]json.RawMessage `json:"mcpServers"`
	}
	if json.Unmarshal([]byte(read(t, f.path)), &doc) != nil || len(doc.Servers) != 3 || doc.Servers["first"] == nil || doc.Servers["second"] == nil || doc.Servers["other"] == nil {
		t.Fatal("并发提交遗漏入口")
	}
}
