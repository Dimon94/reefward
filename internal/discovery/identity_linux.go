package discovery

import (
	"errors"
	"os"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func fileIdentity(path string, needBirth bool) (uint64, uint64, time.Time, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, 0, time.Time{}, err
	}
	st := info.Sys().(*syscall.Stat_t)
	var created time.Time
	if needBirth {
		var x unix.Statx_t
		if err := unix.Statx(unix.AT_FDCWD, path, 0, unix.STATX_BTIME, &x); err != nil {
			return 0, 0, time.Time{}, err
		}
		if x.Mask&unix.STATX_BTIME == 0 {
			return 0, 0, time.Time{}, errors.New("文件系统未提供创建时间，无法核实登记原件。")
		}
		created = time.Unix(x.Btime.Sec, int64(x.Btime.Nsec))
	}
	return uint64(st.Dev), st.Ino, created, nil
}

func hidden(os.FileInfo) bool { return false }
