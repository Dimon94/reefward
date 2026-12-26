package app_test

import (
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/app"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestS10ReadCheckoutsAndInstallations(t *testing.T) {
	l := testkit.New(t)
	var originals []string
	for _, host := range []string{".claude", ".codex"} {
		root := filepath.Join(l.Home, host, "skills", "one")
		dir := filepath.Join(root, "release")
		originals = append(originals, dir)
		testkit.Write(t, filepath.Join(dir, "SKILL.md"), skill("release")+"\n"+host)
		testkit.Write(t, filepath.Join(dir, "README"), "说明\r\n")
		testkit.Write(t, filepath.Join(dir, ".hidden"), "隐藏")
		testkit.Write(t, filepath.Join(dir, "binary"), "\x00")
		testkit.Repository(t, root, "https://github.com/Demo/one.git")
	}
	before := disk(t, l)
	a := app.Open(l)
	a.Search("release")
	row := a.Model().Library.Groups[0].Rows[0]
	a.Read(row.RowID, "")
	r := a.Model().Reader
	if r.Err != nil || r.Text != skill("release")+"\n.claude" || r.ID.Source != "github.com/Demo/one" ||
		len(r.Checkouts) != 2 || len(r.Installations) != 2 || !slices.Equal(r.Files, []string{"SKILL.md", "README"}) {
		t.Fatal(r)
	}
	for i, dir := range originals {
		if string(r.Checkouts[i].Root) != filepath.Dir(dir) || r.Installations[i].AsFound != dir {
			t.Fatalf("检出或安装位置不符 %+v", r)
		}
	}
	a.Read(row.RowID, "README")
	r = a.Model().Reader
	if r.Err != nil || r.Text != "说明\r\n" || r.Path != filepath.Join(originals[0], "README") {
		t.Fatal(r)
	}
	for _, file := range []string{".hidden", "../SKILL.md", "binary"} {
		a.Read(row.RowID, file)
		if r := a.Model().Reader; r.Err == nil || r.Text != "" || r.Path != "" {
			t.Fatal(r)
		}
	}
	if !reflect.DeepEqual(before, disk(t, l)) {
		t.Fatal("阅读改变了原件或登记")
	}
	t.Log("两份检出和安装位置，首选 SKILL.md，README 保留 CRLF，拒绝隐藏、越界和二进制，磁盘不变")
}

func TestS11ReadAfterRemoval(t *testing.T) {
	l := testkit.New(t)
	dir := filepath.Join(l.Home, ".codex/skills/release")
	path := filepath.Join(dir, "SKILL.md")
	testkit.Write(t, path, skill("release"))
	testkit.Write(t, filepath.Join(dir, "guide.txt"), "同目录文本")
	a := app.Open(l)
	a.Search("ReLeAsE")
	lib := a.Model().Library
	row := lib.Groups[0].Rows[0]
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	a.Read(row.RowID, "")
	r := a.Model().Reader
	if r.File != "SKILL.md" || r.Err == nil || !strings.Contains(r.Err.Error(), dir) || r.Text != "" {
		t.Fatal(r)
	}
	a.Read(r.RowID, "guide.txt")
	if r = a.Model().Reader; r.Err != nil || r.Text != "同目录文本" || r.ID.Source != "" {
		t.Fatal(r)
	}
	a.Read(row.RowID, "SKILL.md")
	if r = a.Model().Reader; r.Err == nil || r.Text != "" || !slices.Contains(r.Files, "guide.txt") {
		t.Fatal(r)
	}
	a.CloseReader()
	if m := a.Model(); m.Reader != nil || m.Query != "ReLeAsE" || !reflect.DeepEqual(m.Library, lib) {
		t.Fatal(m)
	}
	t.Log("来源不明行原文移走后改选 guide.txt，失败不留正文，关闭保留查询和列表")
}
