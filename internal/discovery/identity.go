package discovery

import (
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/Dimon94/kitmesh/internal/personal"
)

func directoryIdentity(path string, anchor *personal.DirectoryAnchor) (string, personal.FileID, error) {
	file, err := openDirectory(path)
	if err != nil {
		return "", "", fmt.Errorf("无法打开技能目录，请恢复目录并重新扫描。%w", err)
	}
	defer file.Close()
	id, err := openedID(file, anchor)
	if err != nil {
		return "", "", err
	}
	dir, err := directoryPath(file)
	return dir, id, err
}

func markdownID(path string) (personal.FileID, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	return openedID(file, nil)
}

func openedID(file *os.File, anchor *personal.DirectoryAnchor) (personal.FileID, error) {
	volume, inode, created, err := fileIdentity(file, anchor != nil)
	if err != nil {
		return "", err
	}
	if anchor != nil {
		epoch := time.Date(2001, 1, 1, 0, 0, 0, 0, time.UTC)
		if anchor.Volume != volume || anchor.Inode != inode || anchor.Created != created.Sub(epoch).Seconds() {
			return "", errors.New("目录与登记的原件不符。请恢复原件后重新扫描。")
		}
	}
	return personal.FileID(fmt.Sprintf("%d:%d:%d:%d", volume, inode, created.Unix(), created.Nanosecond())), nil
}
