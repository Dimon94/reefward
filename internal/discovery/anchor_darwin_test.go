package discovery_test

import (
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/Dimon94/kitmesh/internal/discovery"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestRegisteredDirectoryCreationTime(t *testing.T) {
	dir := filepath.Join(testkit.New(t).Home, "launch")
	testkit.Write(t, filepath.Join(dir, "SKILL.md"), markdown)
	var stat syscall.Stat_t
	must(t, syscall.Stat(dir, &stat))
	epoch := time.Date(2001, 1, 1, 0, 0, 0, 0, time.UTC)
	created := time.Unix(stat.Birthtimespec.Sec, stat.Birthtimespec.Nsec).Sub(epoch).Seconds()
	original := personal.Original{
		RegisteredRoot: personal.RegisteredRoot{AsFound: dir, Path: personal.CanonicalPath(dir)},
		Anchor:         &personal.DirectoryAnchor{Volume: uint64(stat.Dev), Inode: stat.Ino, Created: created},
	}
	if got := discovery.Scan(nil, []personal.Original{original}); got.Outcome != personal.Complete || len(got.Entries) != 1 {
		t.Fatalf("正确锚点被拒绝 %+v", got)
	}
	renamed := filepath.Join(filepath.Dir(dir), "Launch")
	if _, err := os.Stat(renamed); err == nil {
		must(t, os.Rename(dir, renamed))
		got := discovery.Scan(nil, []personal.Original{original})
		if len(got.Entries) != 1 || got.Entries[0].AsFound != dir || string(got.Entries[0].Dir) != renamed {
			t.Errorf("同一登记原件改大小写后失效 %+v", got)
		}
		dir = renamed
	}
	saved := dir + "-saved"
	must(t, os.Rename(dir, saved))
	must(t, os.Symlink(saved, dir))
	if got := discovery.Scan(nil, []personal.Original{original}); got.Outcome != personal.Failed || len(got.Entries) != 0 {
		t.Fatal("原件锚点仍相同也不能接受符号链接改指", got)
	}
	must(t, os.Remove(dir))
	must(t, os.Rename(saved, dir))
	original.Anchor.Created--
	if got := discovery.Scan(nil, []personal.Original{original}); got.Outcome != personal.Failed || len(got.Entries) != 0 {
		t.Fatalf("创建时间不符的原件仍可读 %+v", got)
	}
}

func TestRegisteredPipeDoesNotBlockOtherSkills(t *testing.T) {
	home := testkit.New(t).Home
	pipe := filepath.Join(home, "pipe")
	must(t, syscall.Mkfifo(pipe, 0600))
	testkit.Write(t, filepath.Join(home, ".agents/skills/ok/SKILL.md"), markdown)
	original := personal.Original{RegisteredRoot: personal.RegisteredRoot{Path: personal.CanonicalPath(pipe)}}
	scan := discovery.Scan(discovery.Roots(home), []personal.Original{original})
	if scan.Outcome != personal.Partial || len(scan.Issues) != 1 || scan.Issues[0].Path != pipe || len(scan.Entries) != 1 || scan.Entries[0].Name != "ok" {
		t.Fatal(scan)
	}
}
