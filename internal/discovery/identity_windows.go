package discovery

import (
	"os"
	"path/filepath"
	"syscall"
	"time"
)

func openDirectory(path string) (*os.File, error) {
	return os.OpenInRoot(path, ".")
}

func directoryPath(file *os.File) (string, error) {
	return filepath.EvalSymlinks(file.Name())
}

func fileIdentity(file *os.File, _ bool) (uint64, uint64, time.Time, error) {
	var st syscall.ByHandleFileInformation
	if err := syscall.GetFileInformationByHandle(syscall.Handle(file.Fd()), &st); err != nil {
		return 0, 0, time.Time{}, err
	}
	index := uint64(st.FileIndexHigh)<<32 | uint64(st.FileIndexLow)
	return uint64(st.VolumeSerialNumber), index, time.Unix(0, st.CreationTime.Nanoseconds()), nil
}

func hidden(info os.FileInfo) bool {
	return info.Sys().(*syscall.Win32FileAttributeData).FileAttributes&syscall.FILE_ATTRIBUTE_HIDDEN != 0
}
