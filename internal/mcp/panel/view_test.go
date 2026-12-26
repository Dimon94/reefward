package panel_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/mcp/library"
	"github.com/Dimon94/kitmesh/internal/mcp/panel"
	"github.com/Dimon94/kitmesh/internal/mcp/projection"
	"github.com/Dimon94/kitmesh/internal/testkit"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

func TestViewManagesPersonalEntry(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Run("WindowsDrive", func(t *testing.T) {
			managePersonalEntry(t, `C:\tools\echo.exe D:\data\file ""`, `C:\tools\echo.exe`, []string{`D:\data\file`, ""})
		})
		t.Run("WindowsSpaces", func(t *testing.T) {
			managePersonalEntry(t, `"C:\Program Files\echo.exe" "D:\blue sky\" "say ""hi""" ""`,
				`C:\Program Files\echo.exe`, []string{`D:\blue sky\`, `say "hi"`, ""})
		})
		t.Run("WindowsUNC", func(t *testing.T) {
			managePersonalEntry(t, `\\host\share\echo.exe \\host\data\ ""`, `\\host\share\echo.exe`, []string{`\\host\data\`, ""})
		})
	} else {
		t.Run("Escapes", func(t *testing.T) {
			managePersonalEntry(t, `sample "a\\b\"c" ""`, "sample", []string{`a\b"c`, ""})
		})
	}
	managePersonalEntry(t, `sample "blue sky" ""`, "sample", []string{"blue sky", ""})
}

func managePersonalEntry(t *testing.T, line, command string, args []string) {
	loc := testkit.New(t)
	t.Chdir(t.TempDir())
	t.Setenv("HOME", loc.Home)
	t.Setenv("CFFIXED_USER_HOME", loc.Home)
	t.Setenv("XDG_CONFIG_HOME", loc.ConfigDir)
	t.Setenv("CLAUDE_CONFIG_DIR", filepath.Join(loc.Home, ".claude"))
	view := ui.NewTester(func() {
		ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { panel.View(loc) })
	}, 860, 620)
	defer view.Close()
	click := func(label string) {
		t.Helper()
		if view.Click(label) != nil {
			t.Fatalf("无法点击 %s", label)
		}
	}
	read := func() mcp.Snapshot {
		t.Helper()
		state, err := panel.New(library.New(loc, projection.New(loc))).Reload()
		if err != nil {
			t.Fatal(err)
		}
		return state
	}
	click("添加服务器")
	if !view.Checked("Claude Code · 个人") {
		t.Fatal("新建时未勾选个人分配")
	}
	click("名称")
	view.Type("echo")
	click("添加")
	if _, ok := view.Find("命令为空或引号未闭合。请填写命令并补齐引号。"); !ok {
		t.Fatal("缺少命令错误提示")
	}
	click("命令")
	view.SetClipboard(line)
	view.Key(ui.Cmd, ui.KeyV)
	click("环境变量引用")
	view.Type("MODE=${TEST_MODE}")
	if _, err := os.Stat(filepath.Join(loc.Home, ".claude.json")); !os.IsNotExist(err) || len(read().Entries) != 0 {
		t.Fatal("提交前已有写入")
	}
	click("添加")
	check := func(name string) mcp.LocalServer {
		t.Helper()
		state := read()
		if len(state.Entries) != 1 || state.Entries[0].HostState != mcp.Managed {
			t.Fatal("未读回受管个人入口")
		}
		server := state.Entries[0].Server
		if server.Command != command || !slices.Equal(server.Arguments, args) {
			t.Errorf("%s 资源库中的命令或参数与输入不符", name)
		}
		data, err := os.ReadFile(filepath.Join(loc.Home, ".claude.json"))
		if err != nil {
			t.Fatal(err)
		}
		var host struct {
			MCPServers map[string]struct {
				Command string
				Args    []string
			}
		}
		if err := json.Unmarshal(data, &host); err != nil {
			t.Fatal(err)
		}
		entry := host.MCPServers[name]
		if entry.Command != command || !slices.Equal(entry.Args, args) {
			t.Errorf("%s 个人入口中的命令或参数与输入不符", name)
		}
		return server
	}
	id := check("echo").ID
	click("编辑 echo")
	if field, ok := view.AccessByRole(ui.RoleTextField, "命令"); !ok || field.Value != line {
		t.Error("编辑回填改变了命令或参数的写法")
	}
	click("名称")
	view.Key(ui.Cmd, ui.KeyA)
	view.Type("green")
	click("移除")
	click("取消移除")
	if read().Entries[0].Server.Name != "echo" {
		t.Fatal("取消移除改变了原登记")
	}
	click("保存")
	server := check("green")
	if server.ID != id || server.Name != "green" || server.Environment["MODE"] != "${TEST_MODE}" {
		t.Fatal("编辑丢失草稿、身份、参数边界或引用")
	}
	click("启用 green")
	if !view.Checked("分配给 Claude Code · green") || read().Entries[0].Server.Enabled {
		t.Fatal("暂停应保留分配")
	}
	click("分配给 Claude Code · green")
	click("启用 green")
	if read().Entries[0].HostState != mcp.Missing || view.Checked("分配给 Claude Code · green") {
		t.Fatal("恢复错误地重建了已撤回的入口")
	}
	click("编辑 green")
	click("移除")
	if !view.HasText("只移除资源库中的 green") {
		t.Fatal("未说明只移除登记")
	}
	other := library.New(loc, projection.New(loc))
	if _, err := other.Save(mcp.Change{Kind: mcp.Assign, ServerID: id, Before: &read().Entries[0]}); err != nil {
		t.Fatal(err)
	}
	click("确认移除")
	if state := read(); len(state.Entries) != 1 || state.Entries[0].HostState != mcp.Managed || state.Pending != nil {
		t.Fatal("旧确认移除了随后分配的个人入口或留下待办")
	}
	if !view.HasText("重新确认") {
		t.Fatal("未提示重新核对并确认")
	}
	click("取消")
	click("重新核对")
	click("编辑 green")
	click("移除")
	if !view.HasText("资源库登记和 Claude Code 个人入口") {
		t.Fatal("新确认未披露个人入口")
	}
	click("确认移除")
	if len(read().Entries) != 0 {
		t.Fatal("确认移除后仍有登记")
	}
	click("恢复到上次写入前")
	click("确认恢复")
	if state := read(); len(state.Entries) != 1 || state.Entries[0].Server.ID != id || state.Entries[0].HostState != mcp.Managed {
		t.Fatal("未恢复关联的登记和个人入口")
	}
}

func TestStaleRow(t *testing.T) {
	for _, kind := range []mcp.ChangeKind{mcp.Assign, mcp.Resume, mcp.Revoke, mcp.Pause} {
		t.Run(string(kind), func(t *testing.T) {
			loc := testkit.New(t)
			t.Chdir(t.TempDir())
			other := library.New(loc, projection.New(loc))
			save := func(c mcp.Change) mcp.Snapshot {
				t.Helper()
				snapshot, err := other.Save(c)
				if err != nil {
					t.Fatal(err)
				}
				return snapshot
			}
			old := save(mcp.Change{Kind: mcp.Add, Draft: mcp.Draft{Name: "demo", CommandLine: "echo old", Assigned: kind != mcp.Assign}}).Entries[0]
			if kind == mcp.Resume {
				old = save(mcp.Change{Kind: mcp.Pause, ServerID: old.Server.ID, Before: &old}).Entries[0]
			}
			view := ui.NewTester(func() {
				ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill)).Children(func() { panel.View(loc) })
			}, 860, 620)
			defer view.Close()
			save(mcp.Change{Kind: mcp.Edit, ServerID: old.Server.ID, Before: &old, Draft: mcp.Draft{Name: "other", CommandLine: "printf new"}})
			before := save(mcp.Change{Kind: mcp.Add, Draft: mcp.Draft{Name: "demo", CommandLine: "echo replacement"}})
			label := "分配给 Claude Code · "
			if kind == mcp.Pause || kind == mcp.Resume {
				label = "启用 "
			}
			if err := view.Click(label + "demo"); err != nil {
				t.Fatal(err)
			}
			if got, err := other.Read(); err != nil || !reflect.DeepEqual(got, before) {
				t.Fatal("旧行操作改变了最新登记、个人入口或待办")
			}
			if !view.HasText("登记或操作已改变") || !view.HasText("请点「重新核对」") {
				t.Fatal("缺少登记变化原因或重新核对提示")
			}
			if err := view.Click("重新核对"); err != nil {
				t.Fatal(err)
			}
			if err := view.Click(label + "other"); err != nil {
				t.Fatal(err)
			}
			got, err := other.Read()
			if err != nil || got.Pending != nil || len(got.Entries) != 2 || !reflect.DeepEqual(got.Entries[1], before.Entries[1]) {
				t.Fatal("重新核对后操作失败或改变了同名新条目")
			}
			row := got.Entries[0]
			if row.Server.ID != old.Server.ID || row.Server.Enabled != (kind != mcp.Pause) ||
				(len(row.Server.Assignments) == 1) != (kind != mcp.Revoke) ||
				(row.HostState == mcp.Managed) != (kind == mcp.Assign || kind == mcp.Resume) {
				t.Fatal("重新核对后的操作未正确更新原条目和个人入口")
			}
		})
	}
}
