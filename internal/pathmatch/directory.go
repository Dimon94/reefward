package pathmatch

import (
	"os"
	"path/filepath"
	"strings"
)

// Directory 只接受磁盘认可的大小写差异。父目录改成链接也不能把记录转给链接目标。
func Directory(recorded, actual string) bool {
	if recorded == actual {
		return true
	}
	if !strings.EqualFold(recorded, actual) {
		return false
	}
	if parent := filepath.Dir(recorded); parent != recorded && !Directory(parent, filepath.Dir(actual)) {
		return false
	}
	info, err := os.Lstat(recorded)
	if err != nil || !info.IsDir() {
		return false
	}
	disk, err := os.Lstat(actual)
	return err == nil && os.SameFile(info, disk)
}
