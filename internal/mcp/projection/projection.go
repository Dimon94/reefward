package projection

import (
	"crypto/sha256"
	"encoding/json"
	"path/filepath"
	"sync"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
)

var _ mcp.NewProjection = New
var locks sync.Map

type projection struct {
	path, dir string
	mu        *sync.Mutex
	at        func(string)
}

func New(loc personal.Locations) mcp.Projection {
	path := filepath.Join(loc.Home, ".claude.json")
	mu, _ := locks.LoadOrStore(path, &sync.Mutex{})
	return &projection{path: path, dir: filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "projection"), mu: mu.(*sync.Mutex), at: func(string) {}}
}

func (p *projection) Inspect(target mcp.PersonalTarget) (mcp.HostFact, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if target.Host != personal.Claude {
		return mcp.HostFact{Target: target}, p.unsupported()
	}
	if target.Operation.ID != "" {
		var phase stage
		if p.load("stage", &phase) == nil && phase.stoppedBefore(target) {
			return mcp.HostFact{Target: target, Evidence: mcp.NotWritten}, nil
		}
		receipt, err := p.receipt()
		if err != nil || receipt.Request != target {
			return p.unknown(target)
		}
		return p.verify(receipt)
	}
	doc, err := p.read()
	if err != nil {
		return mcp.HostFact{Target: target}, err
	}
	return p.check(doc, target)
}

func (p *projection) unsupported() error {
	return &mcp.Failure{Code: mcp.TargetChanged, Path: p.path, Reason: "请求与 Claude Code 个人入口不匹配。", Remedy: "重新载入资源库后再提交。"}
}

func (p *projection) Apply(change mcp.PersonalChange) (mcp.HostFact, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	t, server := change.Target, change.Desired
	if t.Host != personal.Claude || t.Operation.ID == "" || t.Operation.RestoreOf != "" || (server != nil && server.ID != t.ServerID) {
		return mcp.HostFact{Target: t, Evidence: mcp.NotWritten}, p.unsupported()
	}
	doc, err := p.read()
	if err != nil {
		return p.stop(mcp.HostFact{Target: t}, err)
	}
	fact, err := p.check(doc, t)
	if err != nil {
		return p.stop(fact, err)
	}
	result := t
	result.Ownership = ""
	delete(doc.servers, t.Name)
	if server != nil {
		if doc.servers[server.Name] != nil {
			return p.stop(fact, p.conflict(server.Name))
		}
		entry := stdio(server)
		result.Name = server.Name
		result.Ownership = p.ownership(result, entry)
		doc.servers[server.Name] = entry
	}
	if result == t {
		fact.Evidence = mcp.NotWritten
		return fact, nil
	}
	servers, err := json.Marshal(doc.servers)
	if err != nil {
		return p.stop(fact, p.writeFailure())
	}
	doc.root["mcpServers"] = servers
	next, err := json.Marshal(doc.root)
	if err != nil {
		return p.stop(fact, p.writeFailure())
	}
	return p.commit(doc, fact, result, next)
}

func (p *projection) RestoreLastWrite(op mcp.OperationID) (mcp.HostFact, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	last, err := p.receipt()
	request := last.Result
	request.Operation = op
	fact := mcp.HostFact{Target: request}
	if err != nil || op.RestoreOf == "" || op.ID == "" || op.ID == op.RestoreOf || op.RestoreOf != last.Request.Operation.ID {
		return p.stop(fact, &mcp.Failure{Code: mcp.ReceiptFailed, Path: p.dir, Reason: "无法核对要恢复的上次写入。", Remedy: "保留现场，重新载入资源库。"})
	}
	var slot backup
	if p.load("slot", &slot) != nil || slot.Operation != last.Request.Operation || sha256.Sum256(slot.encode()) != last.Original {
		return p.stop(fact, &mcp.Failure{Code: mcp.BackupFailed, Path: p.dir, Reason: "无法核对上次写入的原件。", Remedy: "保留现场，重新载入资源库。"})
	}
	current, err := p.read()
	if err != nil {
		return p.stop(fact, err)
	}
	if !last.matches(current) {
		return p.stop(fact, p.changed())
	}
	fact, err = p.check(current, request)
	if err != nil {
		return p.stop(fact, err)
	}
	result := last.Request
	result.Operation = op
	return p.commit(current, fact, result, slot.Bytes)
}
