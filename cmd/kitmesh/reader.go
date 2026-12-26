package main

import (
	"path/filepath"
	"strings"

	"github.com/Dimon94/kitmesh/internal/app"
	"github.com/Dimon94/kitmesh/internal/readmodel"
	"github.com/egoist/mygo"
	s "github.com/egoist/mygo/style"
	"github.com/egoist/mygo/transfer"
	"github.com/egoist/mygo/ui"
	"github.com/egoist/mygo/ui/markdown"
)

func readerDialog(a *app.App) {
	ui.Show(func() bool { return a.Model().Reader != nil }, func() {
		open := ui.NewSignal(true)
		ui.Watch(open.Get, func(show, _ bool) {
			if !show {
				a.CloseReader()
			}
		})
		ui.Dialog(open, func(panel ui.Element) {
			panel.Key("reader").Label("只读阅读器").Style(s.Width(580), s.MaxWidth(s.Percent(100)), s.Height(520), s.MaxHeight(s.Percent(100)), s.Background(s.Palette.Surface))
			ui.Dynamic(func() {
				readerContent(a, a.Model().Reader, func() { open.Set(false) })
			})
		})
	})
}

func readerContent(a *app.App, r *app.Selection, close func()) {
	file := ui.NewSignal(r.File)
	ui.Row().Style(line).Children(func() {
		ui.Text(r.Name).Style(s.Grow(1), s.Basis(0), s.FontWeight(s.Bold), s.MaxLines(1))
		if len(r.Files) > 0 {
			ui.Select(file, r.Files).Key("file").Label("选择文件").Style(s.MaxWidth(240)).
				OnChange(func() { a.Read(r.RowID, file.Peek()) })
		}
		ui.Button("关闭").Key("close").OnClick(close)
	})
	ui.Text(r.Repository+"　·　"+r.Description).Style(muted, s.MaxLines(2))
	ui.ScrollView().Key("body").Label("文件正文").Focusable().AutoFocus().
		Style(s.Grow(1), s.Basis(0), s.BorderWidth(1, 0), s.BorderColor(s.Palette.Border), s.Padding(12, 2), s.Gap(12), s.BreakAll(true)).Children(func() {
		if r.Err != nil {
			ui.Text(r.Err.Error()).Role(ui.RoleAlert).Selectable()
			ui.Button("重试").Key("retry").OnClick(func() { a.Read(r.RowID, r.File) })
			if len(r.Files) == 0 {
				name := ui.NewSignal("")
				ui.TextInput(name).Placeholder("输入同目录文件名，按回车打开").
					OnSubmit(func() { a.Read(r.RowID, name.Peek()) }).Label("打开同目录文件")
			}
			return
		}
		document(r.Reading)
	})
	locations(r.Reading)
	if r.Err == nil {
		fileActions(r.Path)
	}
}

func document(r readmodel.Reading) {
	body := r.Text
	if r.File == "SKILL.md" {
		lines := strings.Split(strings.ReplaceAll(body, "\r\n", "\n"), "\n")
		for i, line := range lines {
			if i == 0 && strings.TrimSpace(line) != "---" {
				break
			}
			if i > 0 && strings.TrimSpace(line) == "---" {
				ui.Text(strings.Join(lines[1:i], "\n")).Style(muted).Selectable()
				body = strings.Join(lines[i+1:], "\n")
				break
			}
		}
	}
	switch strings.ToLower(filepath.Ext(r.File)) {
	case ".md", ".markdown":
		markdown.View(body, &markdown.Options{OnLink: func(string) bool { return true }})
	default:
		ui.Text(body).Selectable()
	}
}

func locations(r readmodel.Reading) {
	expanded := ui.NewSignal(false)
	ui.ButtonBase().Key("locations").Expanded(expanded).Style(disclosure, s.Padding(4, 0)).
		OnClick(func() { expanded.Set(!expanded.Peek()) }).Children(func() {
		ui.Text(func() string { return arrow(expanded.Get()) })
		ui.Text("安装位置与来源")
	})
	ui.Show(expanded, func() {
		ui.ScrollView().Style(s.MaxHeight(132), s.Gap(6), s.BreakAll(true), muted).Children(func() {
			if r.ID.Source == "" {
				ui.Text("来源不明")
			} else {
				ui.Text("来源　" + string(r.ID.Source)).Selectable()
				if r.ID.RelativeDir != "" {
					ui.Text("仓内路径　" + r.ID.RelativeDir).Selectable()
				}
			}
			if u := r.Upstream; u != nil {
				source := u.Repository + "/" + u.File
				if u.Historical {
					source += " · 历史版本 " + u.Revision
				}
				if u.Revision != "" && !u.MatchesContent {
					source += " · 本地内容有差异"
				}
				ui.Text("上游　" + source).Selectable()
			}
			for _, c := range r.Checkouts {
				ui.Text("检出　" + string(c.Root)).Selectable()
			}
			if len(r.Installations) == 0 {
				ui.Text("未安装")
			}
			for _, i := range r.Installations {
				ui.Text(hostNames(i.Hosts) + "　" + i.AsFound).Selectable()
			}
		})
	})
}

func fileActions(path string) {
	result := ui.NewSignal("")
	ui.Row().Style(line).Children(func() {
		ui.Text(path).Style(muted, s.Basis(0), s.Grow(1), s.BreakAll(true)).Selectable()
		ui.Button("复制路径").Key("copy").OnClick(func() {
			if err := mygo.Clipboard.Write(transfer.TextData(path)); err != nil {
				result.Set("无法复制。请选择左侧路径手动复制。")
				return
			}
			result.Set("已复制路径")
		})
		ui.Button("显示位置").Key("show").OnClick(func() {
			if err := mygo.Shell.RevealItem(path); err != nil {
				result.Set("无法显示文件。请检查左侧路径，确认文件仍在原处。")
				return
			}
			result.Set("已请求显示文件位置")
		})
	})
	ui.Show(func() bool { return result.Get() != "" }, func() {
		ui.Text(result).Role(ui.RoleStatus).Style(muted)
	})
}
