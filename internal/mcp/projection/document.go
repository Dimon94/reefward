package projection

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"unicode/utf8"

	"github.com/Dimon94/kitmesh/internal/mcp"
)

type object map[string]json.RawMessage

type document struct {
	raw           []byte
	identity      string
	root, servers object
}

// 根和 mcpServers 的重名键会使合并丢掉其中一份。其余值保留原始 JSON，避免数字精度损失。
func parseObject(raw []byte) (object, bool) {
	fields := object{}
	if raw == nil {
		return fields, true
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return nil, false
	}
	for d.More() {
		token, err := d.Token()
		name, ok := token.(string)
		var value json.RawMessage
		if err != nil || !ok || fields[name] != nil || d.Decode(&value) != nil {
			return nil, false
		}
		fields[name] = value
	}
	if _, err := d.Token(); err != nil {
		return nil, false
	}
	_, err := d.Token()
	return fields, err == io.EOF
}

func (p *projection) read() (document, error) {
	f, err := os.Open(p.path)
	if os.IsNotExist(err) {
		return document{root: object{}, servers: object{}}, nil
	}
	failure := &mcp.Failure{Code: mcp.ReadFailed, Path: p.path, Reason: "无法读取 Claude Code 个人配置。", Remedy: "检查文件权限后重新载入。"}
	if err != nil {
		return document{}, failure
	}
	defer f.Close()
	id, err := fileID(f)
	if err != nil {
		return document{}, failure
	}
	raw, err := io.ReadAll(f)
	if err != nil {
		return document{}, failure
	}
	root, ok := parseObject(raw)
	servers, valid := parseObject(root["mcpServers"])
	if !ok || !valid || !utf8.Valid(raw) {
		return document{}, &mcp.Failure{Code: mcp.ReadFailed, Path: p.path, Reason: "个人配置或 mcpServers 不是有效的 JSON 对象。", Remedy: "修复配置后重新载入。"}
	}
	return document{raw, id, root, servers}, nil
}

func stdio(server *mcp.LocalServer) []byte {
	args := server.Arguments
	if args == nil {
		args = []string{}
	}
	env := server.Environment
	if env == nil {
		env = map[string]mcp.VariableReference{}
	}
	data, _ := json.Marshal(map[string]any{"type": "stdio", "command": server.Command, "args": args, "env": env})
	return data
}

// 普通归属随条目和个人入口内容走，Claude Code 重排字段或换文件不撤销已登记的归属。
func (p *projection) ownership(t mcp.PersonalTarget, raw []byte) mcp.Ownership {
	var value any
	if err := json.Unmarshal(raw, &value); err != nil {
		return ""
	}
	canonical, _ := json.Marshal([]any{p.path, t.Host, t.ServerID, t.Name, value})
	return mcp.Ownership(fmt.Sprintf("%x", sha256.Sum256(canonical)))
}

func (p *projection) check(doc document, t mcp.PersonalTarget) (mcp.HostFact, error) {
	fact := mcp.HostFact{Target: t, State: mcp.Missing}
	entry := doc.servers[t.Name]
	if entry != nil {
		if t.Ownership == "" {
			fact.State = mcp.Occupied
			return fact, p.conflict(t.Name)
		}
		if p.ownership(t, entry) == t.Ownership {
			fact.State = mcp.Managed
			return fact, nil
		}
		fact.State = mcp.Drifted
	} else if t.Ownership == "" {
		return fact, nil
	}
	return fact, &mcp.Failure{Code: mcp.TargetChanged, Path: p.path, Field: "mcpServers." + t.Name, Reason: "受管入口已更改或缺失。", Remedy: "核对个人配置，恢复原入口后重试。"}
}

func (p *projection) conflict(name string) error {
	return &mcp.Failure{Code: mcp.NameConflict, Path: p.path, Field: "mcpServers." + name, Reason: "Claude Code 已有同名入口。", Remedy: "换用空闲名称，或在 Claude Code 中处理冲突后重试。"}
}
