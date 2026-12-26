package main

import (
	"fmt"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/Dimon94/kitmesh/internal/app"
	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/readmodel"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/ui"
)

var (
	card       = s.Of(s.Background(s.Palette.Surface), s.BorderColor(s.Palette.Border), s.BorderWidth(1), s.Radius(9), s.NoShrink(true))
	line       = s.Of(s.Align(s.Center), s.Gap(12))
	disclosure = s.Of(line, s.Justify(s.Start), s.Padding(10, 14), s.Radius(8), s.Hover(s.Background(s.Palette.SurfaceHover)))
	muted      = s.Of(s.TextColor(s.Palette.TextMuted), s.FontSize(12))
)

func mainWindow(a *app.App, icon *ui.Bitmap) {
	light, dark := *ui.LightTheme(), *ui.DarkTheme()
	light.Background, light.Surface, light.SurfaceHover = s.Hex("#f6f6f6"), s.Hex("#ffffff"), s.Hex("#f1f1f3")
	dark.Background, dark.Surface, dark.SurfaceHover = s.Hex("#1c1c1e"), s.Hex("#28282b"), s.Hex("#353539")
	light.Text, light.TextMuted, light.Border = s.Hex("#141414"), s.Hex("#64646a"), s.Hex("#dedee0")
	dark.Text, dark.TextMuted, dark.Border = s.Hex("#f2f2f2"), s.Hex("#b4b4bc"), s.Hex("#414145")
	for _, t := range []*ui.Theme{&light, &dark} {
		t.Accent, t.Focus, t.AccentText = t.Text, t.Text, t.Surface
		t.FontSize = 14
		t.Font = "PingFang SC, Microsoft YaHei, Noto Sans CJK SC"
	}
	ui.Current().SetThemes(&light, &dark)
	query := ui.NewSignal(ui.Untrack(a.Model).Query)
	ui.Watch(query.Get, func(value, _ string) { a.Search(value) })
	ui.Column().Style(s.Width(s.Fill), s.Height(s.Fill), s.MaxWidth(900), s.AlignSelf(s.Center), s.Padding(20, 24, 0), s.Gap(16)).Children(func() {
		ui.Row().Style(line).Children(func() {
			ui.Image(icon).Style(s.Width(32), s.Height(32))
			ui.Text("KitMesh").Style(s.FontWeight(s.Bold), s.FontSize(17))
			ui.Box().Style(s.Grow(1))
			ui.Show(func() bool { return a.Model().Blocked == nil }, func() {
				search := ui.SearchField(query).Placeholder("搜索名称、简介或仓库").Label("搜索个人技能").Key("lookup").
					Style(s.Width(340), s.MinWidth(160), s.Height(34)).Disabled(func() bool { return a.Model().Loading })
				ui.Shortcut(ui.Cmd, ui.KeyF, func() { search.Focus() })
			})
			ui.Button("↻  重新扫描").Key("scan").Label("重新扫描").Style(s.Height(34)).Disabled(func() bool { return a.Model().Loading }).OnClick(a.Rescan)
		})
		ui.Show(func() bool { return a.Model().Loading }, func() {
			ui.Text("正在读取个人技能…").Role(ui.RoleStatus).Style(muted)
		}, func() {
			ui.Show(func() bool { return a.Model().Blocked != nil }, func() {
				ui.ScrollView().Style(s.Grow(1)).Children(func() {
					ui.Text(func() string { return a.Model().Blocked.Error() }).Style(card, s.Padding(16), s.BreakAll(true)).Selectable()
				})
			}, func() { library(a) })
		})
	})
}

func library(a *app.App) {
	readerDialog(a)
	ui.Row().Style(line).Children(func() {
		ui.Text("我的技能").Style(s.Grow(1), s.FontSize(21), s.FontWeight(s.Bold))
		ui.Text(func() string {
			m := a.Model()
			if m.Query != "" {
				return fmt.Sprintf("找到 %d 个技能", m.Library.Count)
			}
			return fmt.Sprintf("个人 · %d 个技能", m.Library.Count)
		}).Role(ui.RoleStatus).Style(muted)
	})
	ui.ScrollView().Style(s.Grow(1), s.Gap(10), s.Padding(3, 3, 24)).Children(func() {
		directories(ui.Untrack(a.Model))
		ui.Dynamic(func() {
			m := a.Model()
			if m.Library.Count > 0 || m.Outcome == p.Failed || m.Outcome == p.Partial && m.Query == "" {
				return
			}
			message := "还没有个人技能。添加技能后重新扫描。"
			if m.Query != "" {
				message = "没有匹配的技能。试试其他名称或简介。"
			}
			ui.Text(message).Style(s.Padding(44, 12), s.TextAlign(s.Center), s.TextColor(s.Palette.TextMuted))
		})
		ui.ForStore(func() []readmodel.Group { return a.Model().Library.Groups }, func(g readmodel.Group) p.GroupID { return g.ID }, func(g *ui.Store[readmodel.Group]) {
			sourceGroup(a, g)
		})
	})
}

func arrow(expanded bool) string {
	if expanded {
		return "⌄"
	}
	return "›"
}

func directories(m app.SkillReadModel) {
	open := ui.NewSignal(len(m.Issues) > 0)
	missing, available := 0, 0
	for _, root := range m.Roots {
		if root.Missing {
			missing++
			continue
		}
		if !slices.ContainsFunc(m.Issues, func(issue p.Issue) bool { return issue.Path == root.Path }) {
			available++
		}
	}
	summary := fmt.Sprintf("%d 个目录可用", available)
	if missing > 0 {
		summary += fmt.Sprintf(" · %d 个尚未创建", missing)
	}
	if len(m.Issues) > 0 {
		summary += fmt.Sprintf(" · %d 个问题", len(m.Issues))
	}
	ui.Column().Style(card).Children(func() {
		ui.ButtonBase().Style(disclosure).Key("roots").Label("目录情况　" + summary).Expanded(open).OnClick(func() { open.Set(!open.Peek()) }).Children(func() {
			ui.Text(func() string { return arrow(open.Get()) }).Style(s.FontSize(17))
			ui.Text("目录情况")
			ui.Text(summary).Style(muted)
		})
		ui.Show(open, func() {
			ui.Column().Style(s.Padding(0, 16, 14), s.Gap(8), s.FontSize(13), s.BreakAll(true)).Children(func() {
				for _, root := range m.Roots {
					if root.Missing {
						ui.Text(root.Path + " 尚未创建。创建后重新扫描即可。").Selectable()
					} else {
						ui.Text(root.Path).Style(muted).Selectable()
					}
				}
				for _, issue := range m.Issues {
					ui.Text(issue.Path + "　" + issue.Reason).Selectable()
				}
			})
		})
	})
	switch m.Outcome {
	case p.Partial:
		ui.Text("扫描不完整。请检查目录情况，修复后重新扫描。").Style(muted)
	case p.Failed:
		ui.Text("扫描失败。请检查目录和读取权限后重新扫描。").Style(muted)
	}
}

func sourceGroup(a *app.App, store *ui.Store[readmodel.Group]) {
	g := store.Peek()
	indent := 0
	if g.Nested {
		indent = 24
	}
	expanded := func() bool { return store.Get().Expanded }
	count := func() string {
		group := store.Get()
		n := fmt.Sprintf("%d 个技能", group.Count)
		if group.Repositories > 0 {
			return fmt.Sprintf("%d 个仓库 · %s", group.Repositories, n)
		}
		return n
	}
	ui.Column().Style(card, s.MarginLeft(indent)).Children(func() {
		ui.ButtonBase().Key(string(g.ID)).Label(func() string { return g.Label + "　" + count() }).Expanded(expanded).
			Disabled(func() bool { return a.Model().Query != "" }).DimDisabled(false).Style(disclosure, s.MinHeight(48)).
			OnClick(func() { a.Toggle(g.ID) }).Children(func() {
			ui.Text(func() string { return arrow(expanded()) }).Style(s.Width(12), s.FontSize(17), s.TextColor(s.Palette.TextMuted))
			if !g.Nested && g.Label != "本机" {
				initial, _ := utf8.DecodeRuneInString(g.Label)
				ui.Box().Style(s.Width(26), s.Height(26), s.Radius(7), s.Background(s.Palette.Text), s.Align(s.Center), s.Justify(s.Center)).Children(func() {
					ui.Text(string(initial)).Style(s.TextColor(s.Palette.Surface), s.FontWeight(s.Bold))
				})
			}
			ui.Text(g.Label).Style(s.FontWeight(s.Semibold), s.Grow(1), s.BreakAll(true))
			ui.Text(count).Style(muted)
		})
		ui.For(func() []readmodel.Entry { return store.Get().Rows }, func(row readmodel.Entry) p.RowID { return row.RowID }, func(row readmodel.Entry) {
			skillRow(a, row)
		})
	})
}

func skillRow(a *app.App, row readmodel.Entry) {
	ui.Row().Role(ui.RoleListItem).Focusable().Key(string(row.RowID)).OnClick(func() { a.Read(row.RowID, "") }).
		Style(line, s.Hover(s.Background(s.Palette.SurfaceHover)), s.BorderWidth(1, 0, 0, 0), s.BorderColor(s.Palette.Border), s.Padding(12, 16, 12, 44)).Children(func() {
		ui.Column().Style(s.Grow(1), s.Basis(0), s.Gap(2)).Children(func() {
			ui.Text(row.Name).Style(s.FontWeight(s.Semibold), s.BreakAll(true))
			ui.Text(row.Description).Style(s.FontSize(13), s.TextColor(s.Palette.TextMuted), s.MaxLines(2))
		})
		ui.Text(hostNames(row.Hosts)).Style(muted, s.MaxWidth(s.Percent(42)))
	})
}

func hostNames(hosts []p.Host) string {
	if len(hosts) == 0 {
		return "未安装"
	}
	labels := map[p.Host]string{p.Claude: "Claude Code", p.Codex: "Codex", p.Pi: "Pi", p.Antigravity: "Antigravity"}
	var names []string
	for _, host := range hosts {
		names = append(names, labels[host])
	}
	return strings.Join(names, " · ")
}
