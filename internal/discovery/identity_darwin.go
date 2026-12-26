package discovery

import (
	"os"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/unix"
)

func openDirectory(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_RDONLY|unix.O_DIRECTORY|unix.O_NONBLOCK, 0)
}

func directoryPath(file *os.File) (string, error) {
	var buf [unix.PathMax]byte
	_, _, errno := syscall.Syscall(syscall.SYS_FCNTL, file.Fd(), unix.F_GETPATH, uintptr(unsafe.Pointer(&buf[0])))
	if errno != 0 {
		return "", errno
	}
	return unix.ByteSliceToString(buf[:]), nil
}

func fileIdentity(file *os.File, _ bool) (uint64, uint64, time.Time, error) {
	info, err := file.Stat()
	if err != nil {
		return 0, 0, time.Time{}, err
	}
	st := info.Sys().(*syscall.Stat_t)
	return uint64(st.Dev), st.Ino, time.Unix(st.Birthtimespec.Sec, st.Birthtimespec.Nsec), nil
}

func hidden(info os.FileInfo) bool {
	return info.Sys().(*syscall.Stat_t).Flags&unix.UF_HIDDEN != 0
}
