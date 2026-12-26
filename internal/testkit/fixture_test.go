package testkit_test

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestIsolatedCheckout(t *testing.T) {
	locations := testkit.New(t)
	for _, dir := range []string{locations.Home, locations.ConfigDir} {
		entries, err := os.ReadDir(dir)
		if err != nil || len(entries) != 0 {
			t.Fatalf("隔离目录 %s 应为空，得到 %v，错误 %v", dir, entries, err)
		}
	}

	root := filepath.Join(locations.Home, ".agents", "skills", "demo")
	const markdown = "---\nname: demo\n---\n来自历史\n"
	const origin = "https://example.invalid/Demo/Repo.git"
	testkit.Write(t, filepath.Join(root, "SKILL.md"), markdown)
	testkit.Repository(t, root, origin)
	testkit.Write(t, filepath.Join(root, "SKILL.md"), "本地修改\n")

	if got := testkit.Git(t, root, "show", "HEAD:SKILL.md"); got != markdown {
		t.Fatalf("提交中的原文为 %q", got)
	}
	if got := testkit.Git(t, root, "config", "--get", "remote.origin.url"); got != origin+"\n" {
		t.Fatalf("origin 为 %q", got)
	}
	if entries, err := os.ReadDir(locations.ConfigDir); err != nil || len(entries) != 0 {
		t.Fatalf("配置目录混入了样本，得到 %v，错误 %v", entries, err)
	}
}
