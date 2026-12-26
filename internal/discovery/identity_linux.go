package discovery

import (
	"errors"
	"os"
	"strconv"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

func openDirectory(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_RDONLY|unix.O_DIRECTORY|unix.O_NONBLOCK, 0)
}

func directoryPath(file *os.File) (string, error) {
	return os.Readlink("/proc/self/fd/" + strconv.Itoa(int(file.Fd())))
}

func fileIdentity(file *os.File, needBirth bool) (uint64, uint64, time.Time, error) {
	info, err := file.Stat()
	if err != nil {
		return 0, 0, time.Time{}, err
	}
	st := info.Sys().(*syscall.Stat_t)
	var created time.Time
	if info.IsDir() {
		var x unix.Statx_t
		if err := unix.Statx(int(file.Fd()), "", unix.AT_EMPTY_PATH, unix.STATX_BTIME, &x); err != nil {
			return 0, 0, time.Time{}, err
		}
		if needBirth && x.Mask&unix.STATX_BTIME == 0 {
			return 0, 0, time.Time{}, errors.New("文件系统未提供创建时间，无法核实登记原件。")
		}
		created = time.Unix(x.Btime.Sec, int64(x.Btime.Nsec))
	}
	return uint64(st.Dev), st.Ino, created, nil
}

func hidden(os.FileInfo) bool { return false }
