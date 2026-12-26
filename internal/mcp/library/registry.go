package library

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"sync"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
)

var _ mcp.NewLibrary = New

// 同一应用的多个窗口共用一个待办和恢复槽。读改写期间不让其他实例越过版本核对。
var operations sync.Mutex

type library struct {
	path string
	host mcp.Projection
}

// New 只接线。登记归 loc.ConfigDir 下的当前用户所有，个人入口只经 host 核对和更改。
func New(loc personal.Locations, host mcp.Projection) mcp.Library {
	return &library{path: filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "library", "registry.json"), host: host}
}

type record struct {
	mcp.Entry
	Ownership mcp.Ownership
}

type registry struct {
	Records   []record
	Pending   *intent
	LastWrite *mcp.RegistrationChange
}

type intent struct {
	Change              mcp.RegistrationChange
	Target              mcp.PersonalTarget
	Delivered           bool
	ConfirmedNotWritten bool
	Problem             *mcp.Failure
}

func (db *registry) find(id string) *record {
	for i := range db.Records {
		if db.Records[i].Server.ID == id {
			return &db.Records[i]
		}
	}
	return nil
}

func (db *registry) available(s mcp.LocalServer) bool {
	for _, r := range db.Records {
		if r.Server.Name == s.Name && r.Server.ID != s.ID {
			return false
		}
	}
	return true
}

func (db *registry) replace(c mcp.RegistrationChange, owner mcp.Ownership) {
	if c.After == nil {
		db.Records = slices.DeleteFunc(db.Records, func(r record) bool { return r.Server.ID == c.Before.Server.ID })
		return
	}
	r := record{Entry: *c.After, Ownership: owner}
	if old := db.find(r.Server.ID); old != nil {
		*old = r
	} else {
		db.Records = append(db.Records, r)
	}
}

func (l *library) load() (*registry, *mcp.Failure) {
	b, err := os.ReadFile(l.path)
	if errors.Is(err, os.ErrNotExist) {
		return &registry{}, nil
	}
	var db *registry
	if err != nil || json.Unmarshal(b, &db) != nil || db == nil {
		return nil, &mcp.Failure{Code: mcp.ReadFailed, Path: l.path, Reason: "无法读取 MCP 资源库。", Remedy: "请检查登记文件及读取权限后重新加载。"}
	}
	return db, nil
}

func (l *library) store(db *registry) *mcp.Failure {
	dir := filepath.Dir(l.path)
	fail := &mcp.Failure{Code: mcp.WriteFailed, Path: l.path, Reason: "无法保存 MCP 登记。", Remedy: "请检查目录写入权限和可用空间后重新加载。"}
	if os.MkdirAll(dir, 0700) != nil {
		return fail
	}
	f, err := os.CreateTemp(dir, ".registry-")
	if err != nil {
		return fail
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(db)
	if err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err != nil || closeErr != nil || os.Rename(f.Name(), l.path) != nil {
		return fail
	}
	return nil
}
