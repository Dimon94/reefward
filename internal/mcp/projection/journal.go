package projection

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"os"
	"path/filepath"

	"github.com/Dimon94/kitmesh/internal/mcp"
)

type stage struct {
	Request mcp.PersonalTarget
	Stopped bool
}

func (s stage) stoppedBefore(target mcp.PersonalTarget) bool {
	// 恢复只接收操作和 RestoreOf。原回执缺失时，写前拒绝仍可按这两个字段核对。
	if target.Operation.RestoreOf != "" {
		return s.Stopped && s.Request.Operation == target.Operation
	}
	return s.Stopped && s.Request == target
}

type backup struct {
	Operation mcp.OperationID
	Bytes     []byte
}

func (b backup) encode() []byte {
	raw, _ := json.Marshal(b)
	return raw
}

type receipt struct {
	Request, Result mcp.PersonalTarget
	Original, After [32]byte
	Identity        string
	Removed         bool
}

func (r receipt) matches(d document) bool {
	if r.Removed {
		return r.Request.Operation.RestoreOf != "" && d.raw == nil
	}
	return d.raw != nil && r.Identity == d.identity && r.After == sha256.Sum256(d.raw)
}

func (p *projection) load(name string, into any) error {
	raw, err := os.ReadFile(filepath.Join(p.dir, name+".json"))
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, into)
}

func (p *projection) receipt() (receipt, error) {
	var r receipt
	err := p.load("receipt", &r)
	return r, err
}

// 文件身份取自待提交的打开句柄。替换后按路径取身份会误认同时写入的同值文件。
func prepare(dir string, raw []byte) (string, string, error) {
	f, err := os.CreateTemp(dir, ".kitmesh-*")
	if err != nil {
		return "", "", err
	}
	_, err = f.Write(raw)
	var id string
	if err == nil {
		id, err = fileID(f)
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		os.Remove(f.Name())
		return "", "", err
	}
	return f.Name(), id, nil
}

func (p *projection) save(name string, value any) error {
	if err := os.MkdirAll(p.dir, 0700); err != nil {
		return err
	}
	raw, err := json.Marshal(value)
	if err != nil {
		return err
	}
	path, _, err := prepare(p.dir, raw)
	if err != nil {
		return err
	}
	defer os.Remove(path)
	return os.Rename(path, filepath.Join(p.dir, name+".json"))
}

func (p *projection) stop(fact mcp.HostFact, err error) (mcp.HostFact, error) {
	fact.Evidence = mcp.NotWritten
	// 即时调用明确未写。若阶段也无法保存，重开只能按证据未知处理。
	if saveErr := p.save("stage", stage{fact.Target, true}); saveErr != nil {
		return fact, &mcp.Failure{Code: mcp.BackupFailed, Path: p.dir, Reason: "未写入个人配置，也无法记录停止状态。", Remedy: "检查应用数据目录权限后重试。"}
	}
	return fact, err
}

func (p *projection) changed() error {
	return &mcp.Failure{Code: mcp.FileChanged, Path: p.path, Reason: "个人配置已变化，无法按原状态写入。", Remedy: "重新载入并核对最新配置。"}
}

func (p *projection) writeFailure() error {
	return &mcp.Failure{Code: mcp.WriteFailed, Path: p.path, Reason: "无法写入 Claude Code 个人配置。", Remedy: "检查目录权限和剩余空间后重试。"}
}

func (p *projection) unknown(t mcp.PersonalTarget) (mcp.HostFact, error) {
	return mcp.HostFact{Target: t, Evidence: mcp.WriteUnknown}, &mcp.Failure{Code: mcp.ReceiptFailed, Path: p.path, Field: "mcpServers." + t.Name, Reason: "无法确认这次写入，个人入口可能已改变。", Remedy: "重新载入核对，或保留现场并结束。"}
}

func (p *projection) verify(r receipt) (mcp.HostFact, error) {
	current, err := p.read()
	if err != nil || !r.matches(current) {
		return mcp.HostFact{Target: r.Request}, &mcp.Failure{Code: mcp.ReadbackFailed, Path: p.path, Reason: "写后配置与本次提交无法核对。", Remedy: "重新载入核对，或保留现场并结束。"}
	}
	fact, err := p.check(current, r.Result)
	if err != nil {
		return p.unknown(r.Request)
	}
	fact.Evidence = mcp.Written
	return fact, nil
}

func (p *projection) commit(before document, fact mcp.HostFact, result mcp.PersonalTarget, next []byte) (mcp.HostFact, error) {
	slot := backup{fact.Target.Operation, before.raw}.encode()
	r := receipt{Request: fact.Target, Result: result, Original: sha256.Sum256(slot), After: sha256.Sum256(next), Removed: next == nil}
	var tmp string
	if !r.Removed {
		var err error
		tmp, r.Identity, err = prepare(filepath.Dir(p.path), next)
		if err != nil {
			return p.stop(fact, p.writeFailure())
		}
		defer os.Remove(tmp)
	}
	p.at("beforeCheck")
	backupFailure := &mcp.Failure{Code: mcp.BackupFailed, Path: p.dir, Reason: "无法保存上次写入前的个人配置。", Remedy: "检查应用数据目录权限和剩余空间后重试。"}
	if p.save("stage", stage{fact.Target, false}) != nil {
		fact.Evidence = mcp.NotWritten
		return fact, backupFailure
	}
	staged, _, err := prepare(p.dir, slot)
	if err != nil {
		return p.stop(fact, backupFailure)
	}
	defer os.Remove(staged)
	// 单槽先于宿主替换。暂留旧原件的硬链接，确认未写时还原与上次回执匹配的单槽。
	slotPath := filepath.Join(p.dir, "slot.json")
	previous := staged + ".previous"
	linkErr := os.Link(slotPath, previous)
	if linkErr == nil {
		defer os.Remove(previous)
	} else if !os.IsNotExist(linkErr) {
		return p.stop(fact, backupFailure)
	}
	// 先备齐两份临时文件，再比对宿主。漂移时不发布新单槽。
	p.at("replacing")
	current, err := p.read()
	if err != nil {
		return p.stop(fact, err)
	}
	if (before.raw == nil) != (current.raw == nil) || !bytes.Equal(before.raw, current.raw) || (r.Request.Operation.RestoreOf != "" && before.identity != current.identity) {
		return p.stop(fact, p.changed())
	}
	if os.Rename(staged, slotPath) != nil {
		return p.stop(fact, backupFailure)
	}
	if r.Removed {
		err = os.Remove(p.path)
	} else {
		err = os.Rename(tmp, p.path)
	}
	if err != nil {
		if linkErr == nil {
			err = os.Rename(previous, slotPath)
		} else {
			err = os.Remove(slotPath)
		}
		if err != nil {
			return p.stop(fact, backupFailure)
		}
		return p.stop(fact, p.writeFailure())
	}
	p.at("replaced")
	if p.save("receipt", r) != nil {
		return p.unknown(fact.Target)
	}
	p.at("recorded")
	return p.verify(r)
}
