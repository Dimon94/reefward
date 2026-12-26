package panel

import (
	"fmt"
	"strings"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/mcp/library"
	"github.com/Dimon94/kitmesh/internal/mcp/projection"
	"github.com/Dimon94/kitmesh/internal/personal"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

var (
	line    = s.Of(s.Align(s.Center), s.Gap(10))
	card    = s.Of(s.Background(s.Palette.Surface), s.BorderColor(s.Palette.Border), s.BorderWidth(1), s.Radius(10), s.NoShrink(true))
	muted   = s.Of(s.TextColor(s.Palette.TextMuted), s.FontSize(12))
	heading = s.Of(s.FontSize(18), s.FontWeight(s.Bold), s.BreakAll(true))
)

type result struct {
	mcp.Snapshot
	problem *mcp.Failure
}

type screen struct {
	api     mcp.Panel
	current *ui.Signal[*result]
	editing *ui.Signal[*mcp.LocalServer]
}

// View 在主窗口的 MCP 分区内构建。每次进入都从同一份个人目录重新核对。
func View(loc personal.Locations) {
	api := New(library.New(loc, projection.New(loc)))
	v := screen{
		api:     api,
		current: ui.NewSignal(newResult(api.Reload())),
		editing: ui.NewSignal[*mcp.LocalServer](nil),
	}
	ui.Row().Style(line).Children(func() {
		ui.Text("资源库中").Style(heading)
		ui.Text(func() string {
			r := v.current.Get()
			if r.problem != nil && len(r.Entries) == 0 && r.Pending == nil {
				return "读取失败"
			}
			return fmt.Sprintf("%d 台", len(r.Entries))
		}).Key("mcp-count").Role(ui.RoleStatus).Style(muted)
		ui.Box().Style(s.Grow(1))
		ui.Button("重新核对").Key("mcp-reload").OnClick(v.reload)
		ui.Show(func() bool {
			r := v.current.Get()
			return r.Pending == nil && (r.problem == nil || len(r.Entries) > 0)
		}, func() {
			ui.PrimaryButton("＋ 添加服务器").Label("添加服务器").Key("mcp-create").OnClick(func() { v.editing.Set(&mcp.LocalServer{}) })
		})
	})
	ui.ScrollView().Style(s.Grow(1), s.Gap(12), s.Padding(3, 3, 24)).Children(func() {
		ui.Text("暂停会保留分配。配置写入后，请在 Claude Code 新会话中验证调用。").Style(muted)
		ui.DynamicOn(v.current.Get, v.list)
	})
	ui.DialogFor(v.editing, v.editor)
}

func newResult(snapshot mcp.Snapshot, err error) *result {
	f, _ := err.(*mcp.Failure)
	return &result{snapshot, f}
}

func (v screen) show(snapshot mcp.Snapshot, err error) {
	v.current.Set(newResult(snapshot, err))
}

func (v screen) reload() { v.show(v.api.Reload()) }

func (v screen) resolve(kind mcp.ResolutionKind, op mcp.OperationID) {
	v.show(v.api.Submit(mcp.Action{Resolution: &mcp.Resolution{Kind: kind, Operation: op}}))
}

func problem(f *mcp.Failure) {
	where := strings.TrimSpace(f.Path + " " + f.Field)
	if where != "" {
		ui.Text(where).Style(muted, s.BreakAll(true)).Selectable()
	}
	ui.Text(f.Reason+f.Remedy).Role(ui.RoleAlert).Style(s.TextColor(s.Palette.Danger), s.BreakAll(true))
}

func (v screen) list(r *result) {
	if r.Pending != nil {
		v.pending(r.Pending)
	}
	reported := r.Pending != nil && r.Pending.Problem == r.problem
	for _, e := range r.Entries {
		if e.Problem == r.problem {
			reported = true
		}
	}
	if r.problem != nil && !reported {
		problem(r.problem)
	}
	if len(r.Entries) == 0 && r.problem == nil && r.Pending == nil {
		ui.Text("还没有服务器。点「添加服务器」配置本地命令。").Style(card, s.Padding(36), s.TextAlign(s.Center), muted)
	}
	if len(r.Entries) > 0 {
		ui.Column().Style(card).Children(func() {
			for i, e := range r.Entries {
				if i > 0 {
					ui.Box().Style(s.Height(1), s.Background(s.Palette.Border))
				}
				v.row(e, r.Pending != nil)
			}
		})
	}
	if r.LastWrite != nil && r.Pending == nil {
		last := r.LastWrite
		asking := ui.NewSignal(false)
		ui.Row().Style(line).Children(func() {
			ui.Text("上次写入 · "+names(last)).Style(muted, s.Grow(1), s.BreakAll(true))
			ui.Button("恢复到上次写入前").Key("mcp-restore").OnClick(func() { asking.Set(true) })
		})
		confirm(asking, "恢复", "将恢复 "+names(last)+" 上次写入前的个人配置和关联登记。其他服务器的登记不变。", func() {
			v.resolve(mcp.Restore, last.Operation)
		})
	}
}

func names(c *mcp.RegistrationChange) string {
	if c.Before == nil {
		return c.After.Server.Name
	}
	if c.After == nil || c.After.Server.Name == c.Before.Server.Name {
		return c.Before.Server.Name
	}
	return c.Before.Server.Name + " → " + c.After.Server.Name
}

func (v screen) pending(p *mcp.Pending) {
	ui.Column().Style(card, s.Padding(16), s.Gap(8)).Children(func() {
		ui.Text("需要处理 · "+names(&p.Change)).Style(s.FontWeight(s.Bold), s.BreakAll(true))
		if p.Problem != nil {
			problem(p.Problem)
		}
		if p.Evidence == mcp.WriteUnknown {
			ui.Text("个人入口可能已改变。结束后保留现场和原有登记，未完成的新增不会入库。").Style(muted)
		}
		labels := map[mcp.ResolutionKind]string{
			mcp.Cancel: "取消操作", mcp.Retry: "重试", mcp.CompleteRegistration: "完成登记", mcp.KeepHost: "保留现场并结束",
		}
		ui.Row().Style(line).Children(func() {
			for _, kind := range p.Actions {
				ui.Button(labels[kind]).Key("mcp-" + string(kind)).OnClick(func() { v.resolve(kind, p.Change.Operation) })
			}
		})
	})
}

func status(e mcp.Entry, assigned bool) string {
	switch {
	case e.Unverified:
		return "分配未核实"
	case e.Problem != nil:
		return "需要处理"
	case !e.Server.Enabled:
		return "已暂停"
	case !assigned:
		return "仅在资源库"
	case e.HostState == mcp.Managed:
		return "已写入 Claude Code"
	default:
		return "待核对"
	}
}

func (v screen) row(e mcp.Entry, blocked bool) {
	server := e.Server
	_, assigned := server.Assignments[personal.Claude]
	canEdit := !blocked && e.Problem == nil && !e.Unverified
	apply := func(kind mcp.ChangeKind) {
		v.show(v.api.Submit(mcp.Action{Change: &mcp.Change{Kind: kind, ServerID: server.ID}}))
	}
	ui.Column().Style(s.Padding(14), s.Gap(8)).Children(func() {
		ui.Row().Role(ui.RoleListItem).Style(line).Children(func() {
			ui.Text(">_").Style(s.Background(s.Palette.SurfaceHover), s.Padding(10), s.Radius(8), s.FontWeight(s.Bold))
			ui.Column().Style(s.Grow(1), s.Basis(0), s.Gap(4), s.Align(s.Start)).Children(func() {
				if canEdit {
					ui.ButtonBase().Label("编辑 " + server.Name).Key("mcp-edit-" + server.ID).OnClick(func() { v.editing.Set(&server) }).Children(func() {
						ui.Text(server.Name).Style(s.FontSize(15), s.FontWeight(s.Semibold), s.BreakAll(true))
					})
				} else {
					ui.Text(server.Name).Style(s.FontWeight(s.Semibold), s.BreakAll(true))
				}
				ui.Text(fmt.Sprintf("直连 · %d 个参数 · %d 个环境变量引用", len(server.Arguments), len(server.Environment))).Style(muted)
			})
			ui.Text(status(e, assigned)).Role(ui.RoleStatus).Style(muted)
			if canEdit {
				host := "Claude Code"
				kind := mcp.Assign
				if assigned {
					host = "✓ Claude Code"
					kind = mcp.Revoke
				}
				ui.Toggle(ui.NewSignal(assigned), host).Key("mcp-assign-" + server.ID).Label("分配给 Claude Code · " + server.Name).OnChange(func() { apply(kind) })
				ui.Switch(ui.NewSignal(server.Enabled), "").Key("mcp-enable-" + server.ID).Label("启用 " + server.Name).OnChange(func() {
					if server.Enabled {
						apply(mcp.Pause)
					} else {
						apply(mcp.Resume)
					}
				})
			} else if e.Unverified && !blocked {
				ui.Button("重新分配").Label("重新分配给 Claude Code · " + server.Name).Key("mcp-assign-" + server.ID).OnClick(func() { apply(mcp.Assign) })
			}
		})
		if e.Problem != nil {
			problem(e.Problem)
		}
	})
}
