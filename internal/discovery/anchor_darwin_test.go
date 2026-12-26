package discovery_test

import (
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/Dimon94/kitmesh/internal/discovery"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestRegisteredDirectoryCreationTime(t *testing.T) {
	dir := testkit.New(t).Home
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
	original.Anchor.Created--
	if got := discovery.Scan(nil, []personal.Original{original}); got.Outcome != personal.Failed || len(got.Entries) != 0 {
		t.Fatalf("创建时间不符的原件仍可读 %+v", got)
	}
}
