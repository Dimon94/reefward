package testkit

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/Dimon94/kitmesh/internal/personal"
)

func New(t testing.TB) personal.Locations {
	t.Helper()
	dir := func() string {
		t.Helper()
		path, err := filepath.EvalSymlinks(t.TempDir())
		if err != nil {
			t.Fatal(err)
		}
		return path
	}
	return personal.Locations{Home: dir(), ConfigDir: dir()}
}

func Write(t testing.TB, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

// Repository 把 root 内已有的样本提交为首版。空 origin 表示纯本地仓库。
func Repository(t testing.TB, root, origin string) {
	t.Helper()
	Git(t, root, "init", "-q", "-b", "main")
	if origin != "" {
		Git(t, root, "remote", "add", "origin", origin)
	}
	Git(t, root, "add", ".")
	Git(t, root, "commit", "-qm", "初始样本")
}

func Git(t testing.TB, root string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = root
	cmd.Env = []string{
		"PATH=" + os.Getenv("PATH"),
		"GIT_CONFIG_GLOBAL=" + os.DevNull, "GIT_CONFIG_NOSYSTEM=1",
		"GIT_AUTHOR_NAME=KitMesh", "GIT_AUTHOR_EMAIL=test@example.invalid",
		"GIT_COMMITTER_NAME=KitMesh", "GIT_COMMITTER_EMAIL=test@example.invalid",
	}
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v (%s): %v\n%s", args, root, err, out)
	}
	return string(out)
}
