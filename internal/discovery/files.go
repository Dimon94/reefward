package discovery

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/Dimon94/kitmesh/internal/personal"
)

func fingerprint(dir string) (string, error) {
	var paths []string
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if !d.IsDir() {
			rel, err := filepath.Rel(dir, path)
			if err != nil {
				return err
			}
			paths = append(paths, filepath.ToSlash(rel))
		}
		return nil
	})
	if err != nil {
		return "", err
	}
	slices.Sort(paths)
	hash := sha256.New()
	for _, rel := range paths {
		path := filepath.Join(dir, rel)
		info, err := os.Lstat(path)
		if err != nil {
			return "", err
		}
		io.WriteString(hash, rel+"\x00")
		switch {
		case info.Mode().IsRegular():
			io.WriteString(hash, "F")
			file, err := os.Open(path)
			if err != nil {
				return "", err
			}
			_, err = io.Copy(hash, file)
			file.Close()
			if err != nil {
				return "", err
			}
		case info.Mode()&os.ModeSymlink != 0:
			target, err := os.Readlink(path)
			if err != nil {
				return "", err
			}
			io.WriteString(hash, "L"+target)
		default:
			return "", &os.PathError{Op: "生成目录指纹", Path: path, Err: errors.New("不支持的文件类型")}
		}
		io.WriteString(hash, "\x00")
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

func isText(data []byte) bool {
	return utf8.Valid(data) && bytes.IndexByte(data, 0) < 0
}

// ReadText 从目录实际列出的文件名中选择，正文与 Files 共用普通文本判据。
func ReadText(dir personal.CanonicalPath, name string) (personal.Document, error) {
	return ReadScannedText(dir, "", name)
}

// ReadScannedText 在枚举前核对已打开的目录。单个文件可以在原目录内恢复。
func ReadScannedText(dir personal.CanonicalPath, expected personal.FileID, name string) (personal.Document, error) {
	path := string(dir)
	canonical, err := filepath.EvalSymlinks(path)
	if err != nil {
		return personal.Document{}, fmt.Errorf("无法定位 %s，请恢复目录后重试。%w", path, err)
	}
	if canonical != path || !filepath.IsAbs(path) {
		return personal.Document{}, fmt.Errorf("目录 %s 已变更，请重新扫描后再打开", dir)
	}
	// Unix 的 OpenRoot 先打开再判断类型。末尾分隔符让内核在打开 FIFO 前拒绝非目录。
	root, err := os.OpenRoot(path + string(os.PathSeparator))
	if err != nil {
		return personal.Document{}, fmt.Errorf("无法打开 %s，请检查目录权限后重试。%w", path, err)
	}
	defer root.Close()
	directory, err := root.Open(".")
	if err != nil {
		return personal.Document{}, fmt.Errorf("无法打开 %s，请检查目录权限后重试。%w", path, err)
	}
	defer directory.Close()
	if expected != "" {
		id, err := openedID(directory, nil)
		if err != nil {
			return personal.Document{}, fmt.Errorf("无法核对目录 %s，请重新扫描。%w", path, err)
		}
		if id != expected {
			return personal.Document{}, fmt.Errorf("目录 %s 已更换，请恢复原目录后重试，或关闭阅读器重新扫描。", path)
		}
	}
	files, err := directory.ReadDir(-1)
	if err != nil {
		return personal.Document{}, fmt.Errorf("无法列出 %s，请检查权限后重试。%w", path, err)
	}
	var doc personal.Document
	for _, file := range files {
		leaf := file.Name()
		data, err := readTextFile(root, leaf)
		if err != nil {
			if leaf == name {
				return personal.Document{}, fmt.Errorf("无法读取 %s。%w", filepath.Join(path, leaf), err)
			}
			continue
		}
		if leaf == name {
			doc.Path = filepath.Join(path, leaf)
			doc.Text = string(data)
		}
		doc.Files = append(doc.Files, leaf)
	}
	if doc.Path == "" {
		return personal.Document{}, fmt.Errorf("在 %s 中找不到 %q。请恢复文件或选择同目录的文件后重试", dir, name)
	}
	slices.Sort(doc.Files)
	if i := slices.Index(doc.Files, "SKILL.md"); i > 0 {
		copy(doc.Files[1:i+1], doc.Files[:i])
		doc.Files[0] = "SKILL.md"
	}
	return doc, nil
}

func readTextFile(root *os.Root, name string) ([]byte, error) {
	info, err := root.Lstat(name)
	if err != nil {
		return nil, fmt.Errorf("请检查文件是否存在后重试。%w", err)
	}
	if strings.HasPrefix(name, ".") || hidden(info) || !info.Mode().IsRegular() {
		return nil, errors.New("请选择非隐藏的普通文件。")
	}
	data, err := root.ReadFile(name)
	if err != nil {
		return nil, fmt.Errorf("请检查文件权限后重试。%w", err)
	}
	if !isText(data) {
		return nil, errors.New("请选择 UTF-8 文本文件。")
	}
	return data, nil
}
