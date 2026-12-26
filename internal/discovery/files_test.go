package discovery_test

import (
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/discovery"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestFingerprintAndIncompleteRead(t *testing.T) {
	home := testkit.New(t).Home
	roots := discovery.Roots(home)
	dir := filepath.Join(roots[0].Path, "copy")
	target := filepath.Join(home, "outside")
	file := filepath.Join(dir, "scripts", "run")
	testkit.Write(t, filepath.Join(dir, "SKILL.md"), markdown)
	testkit.Write(t, file, "one")
	testkit.Write(t, target, "外部文件")
	must(t, os.Symlink(target, filepath.Join(dir, "link")))
	fingerprint := func() string {
		t.Helper()
		got := discovery.Scan(roots, nil)
		if got.Outcome != personal.Complete || len(got.Entries) != 1 || len(got.Entries[0].Fingerprint) != 64 {
			t.Fatalf("缺少完整指纹 %+v", got)
		}
		return got.Entries[0].Fingerprint
	}
	first := fingerprint()
	testkit.Write(t, target, "改变外部文件")
	if fingerprint() != first {
		t.Fatal("指纹跟随了软链接")
	}
	testkit.Write(t, file, "two")
	second := fingerprint()
	if second == first {
		t.Fatal("脚本变化未改变目录指纹")
	}
	must(t, os.Rename(file, file+".sh"))
	if fingerprint() == second {
		t.Fatal("脚本改名未改变目录指纹")
	}
	if runtime.GOOS != "windows" && os.Geteuid() != 0 {
		must(t, os.Chmod(file+".sh", 0))
		got := discovery.Scan(roots, nil)
		if got.Outcome != personal.Partial || len(got.Issues) != 1 || got.Issues[0].Path != file+".sh" || len(got.Entries) != 1 || got.Entries[0].Fingerprint != "" {
			t.Fatalf("部分读取产生有效指纹或丢失条目 %+v", got)
		}
	}
}

func TestReadSelectedTextOnly(t *testing.T) {
	home := testkit.New(t).Home
	dir := filepath.Join(home, "skill")
	texts := map[string]string{"SKILL.md": markdown + strings.Repeat("正文\n", 4096), "README": "没有扩展名\r\n", "notes.txt": "普通文本\n"}
	for name, text := range texts {
		testkit.Write(t, filepath.Join(dir, name), text)
	}
	for name, text := range map[string]string{".hidden": "隐藏", "file.bin": "a\x00b", "bad.txt": "\xff", "sub/nested": "下级", "../outside": "外部"} {
		testkit.Write(t, filepath.Join(dir, name), text)
	}
	must(t, os.Symlink("README", filepath.Join(dir, "alias")))
	must(t, os.Symlink(filepath.Join(home, "outside"), filepath.Join(dir, "external")))
	for name, text := range texts {
		doc, err := discovery.ReadText(personal.CanonicalPath(dir), name)
		must(t, err)
		if doc.Path != filepath.Join(dir, name) || doc.Text != text || !slices.Equal(doc.Files, []string{"SKILL.md", "README", "notes.txt"}) {
			t.Fatalf("文档内容或可选文件错误 %s %v", doc.Path, doc.Files)
		}
	}
	for _, name := range []string{"", ".", "../outside", filepath.Join(home, "outside"), "sub/nested", "sub", ".hidden", "alias", "external", "file.bin", "bad.txt", "missing"} {
		doc, err := discovery.ReadText(personal.CanonicalPath(dir), name)
		if err == nil || doc.Text != "" || !strings.Contains(err.Error(), dir) {
			t.Fatalf("未拒绝 %q 或缺少位置 %v", name, err)
		}
	}
	for name, text := range texts {
		b, err := os.ReadFile(filepath.Join(dir, name))
		must(t, err)
		if string(b) != text {
			t.Fatalf("原件被修改 %s", name)
		}
	}
	must(t, os.Rename(dir, dir+"-moved"))
	must(t, os.Symlink(dir+"-moved", dir))
	if _, err := discovery.ReadText(personal.CanonicalPath(dir), "SKILL.md"); err == nil {
		t.Fatal("原件目录被替换成软链接后仍可读取")
	}
}
