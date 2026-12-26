package library

import (
	"crypto/rand"
	"maps"
	"reflect"
	"regexp"
	"runtime"
	"strings"
	"unicode"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
)

var (
	validName = regexp.MustCompile(`^[a-zA-Z0-9_-]+$`)
	reference = regexp.MustCompile(`^([A-Za-z_][A-Za-z0-9_]*)=(\$\{[A-Za-z_][A-Za-z0-9_]*\})$`)
)

func fieldError(field, reason, remedy string) *mcp.Failure {
	return &mcp.Failure{Code: mcp.InvalidField, Field: field, Reason: reason, Remedy: remedy}
}

func parse(d mcp.Draft, s *mcp.LocalServer) *mcp.Failure {
	if !validName.MatchString(d.Name) {
		return fieldError("Name", "服务器名称无效。", "请使用英文字母、数字、下划线或连字符。")
	}
	words, ok := splitCommand(d.CommandLine)
	if !ok || len(words) == 0 || strings.TrimSpace(words[0]) == "" {
		return fieldError("CommandLine", "命令为空或引号未闭合。", "请填写命令并补齐引号。")
	}
	env := make(map[string]mcp.VariableReference)
	for line := range strings.Lines(d.Environment) {
		match := reference.FindStringSubmatch(strings.TrimRight(line, "\r\n"))
		if match == nil {
			return fieldError("Environment", "环境变量引用格式有误。", "请每行填写一个 NAME=${VAR}。")
		}
		if _, exists := env[match[1]]; exists {
			return fieldError("Environment", "环境变量名称重复。", "请为每个名称保留一条引用。")
		}
		env[match[1]] = mcp.VariableReference(match[2])
	}
	s.Name, s.Command, s.Arguments, s.Environment = d.Name, words[0], words[1:], env
	return nil
}

func splitCommand(line string) ([]string, bool) {
	var words []string
	var word strings.Builder
	var quote rune
	started, escaped := false, false
	for i, r := range line {
		switch {
		case escaped:
			word.WriteRune(r)
			escaped = false
		case runtime.GOOS != "windows" && r == '\\' && quote != '\'':
			escaped = true
		case runtime.GOOS == "windows" && quote == '"' && r == '"' && strings.HasPrefix(line[i+1:], `"`):
			escaped = true
		case quote != 0:
			if r == quote {
				quote = 0
			} else {
				word.WriteRune(r)
			}
		case r == '\'' || r == '"':
			quote = r
		case unicode.IsSpace(r):
			if started {
				words = append(words, word.String())
				word.Reset()
				started = false
			}
			continue
		default:
			word.WriteRune(r)
		}
		started = true
	}
	if started {
		words = append(words, word.String())
	}
	return words, quote == 0 && !escaped
}

func (db *registry) plan(c mcp.Change, added mcp.LocalServer) (mcp.RegistrationChange, *mcp.Failure) {
	var change mcp.RegistrationChange
	next := mcp.Entry{Version: 1}
	if c.Kind == mcp.Add {
		next.Server = added
		next.Server.ID = rand.Text()
		next.Server.Enabled = true
		next.Server.Assignments = make(map[mcp.AgentHost]struct{})
		if c.Draft.Assigned {
			next.Server.Assignments[personal.Claude] = struct{}{}
		}
	} else {
		old := db.find(c.ServerID)
		// 恢复会重用版本号。核对用户所见的登记，排除读回时才生成的宿主状态和提示。
		seen := c.Before
		if old == nil || seen == nil || old.Version != seen.Version || old.Unverified != seen.Unverified ||
			!reflect.DeepEqual(old.Server, seen.Server) {
			return change, registrationChanged()
		}
		before := old.Entry
		change.Before = &before
		next = old.Entry
		next.Version++
		next.Server.Assignments = maps.Clone(old.Server.Assignments)
		if c.Kind == mcp.Edit {
			if f := parse(c.Draft, &next.Server); f != nil {
				return change, f
			}
		}
	}
	switch c.Kind {
	case mcp.Add, mcp.Edit:
		if !db.available(next.Server) {
			return change, &mcp.Failure{Code: mcp.NameConflict, Field: "Name", Reason: "资源库中已有同名服务器。", Remedy: "请换一个名称。"}
		}
	case mcp.Pause:
		next.Server.Enabled = false
	case mcp.Resume:
		next.Server.Enabled = true
	case mcp.Assign:
		next.Unverified = false
		next.Server.Assignments[personal.Claude] = struct{}{}
	case mcp.Revoke:
		delete(next.Server.Assignments, personal.Claude)
	case mcp.Remove:
		return change, nil
	default:
		return change, registrationChanged()
	}
	change.After = &next
	return change, nil
}
