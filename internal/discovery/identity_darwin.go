package discovery

import (
	"os"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func fileIdentity(path string, _ bool) (uint64, uint64, time.Time, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, 0, time.Time{}, err
	}
	st := info.Sys().(*syscall.Stat_t)
	return uint64(st.Dev), st.Ino, time.Unix(st.Birthtimespec.Sec, st.Birthtimespec.Nsec), nil
}

func hidden(info os.FileInfo) bool {
	return info.Sys().(*syscall.Stat_t).Flags&unix.UF_HIDDEN != 0
}
