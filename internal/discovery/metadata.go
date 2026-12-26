package discovery

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/Dimon94/kitmesh/internal/personal"
)

const markerName = ".kitmesh-managed.json"

func readMarker(dir, name string) (*personal.Projection, error) {
	path := filepath.Join(dir, markerName)
	var marker struct {
		SchemaVersion                 int
		Kind                          string
		Host                          personal.Host
		SkillSourceKey                *string
		RepositoryRelativePath        *string
		UpstreamCheckoutCanonicalPath *string
		GeneratedBodySHA256           *string
	}
	invalid := errors.New("受管标记无效或不可读。请恢复有效标记后重新扫描。")
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return nil, invalid
	}
	data, err := os.ReadFile(path)
	if err != nil || json.Unmarshal(data, &marker) != nil || marker.SchemaVersion != 1 {
		return nil, invalid
	}
	switch marker.Host {
	case personal.Claude, personal.Codex, personal.Pi, personal.Antigravity:
	default:
		return nil, invalid
	}
	key, rel, root := marker.SkillSourceKey, marker.RepositoryRelativePath, marker.UpstreamCheckoutCanonicalPath
	if marker.Kind == "skill-index" && name == "kitmesh-skill-index" && key == nil && rel == nil && root == nil {
		return nil, nil
	}
	if marker.Kind != "skill-projection" || key == nil || *key == "" || strings.TrimSpace(*key) != *key ||
		rel == nil || (*rel != "" && (*rel == "." || !fs.ValidPath(*rel) || strings.Contains(*rel, "\\"))) ||
		root == nil || !filepath.IsAbs(*root) || filepath.Clean(*root) != *root {
		return nil, invalid
	}
	return &personal.Projection{
		ID:           personal.SkillID{Source: personal.SourceKey(*key), RelativeDir: *rel},
		CheckoutRoot: personal.CanonicalPath(*root), Host: marker.Host,
	}, nil
}

var quotedField = regexp.MustCompile(`^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*')(?:[ \t]+#.*)?$`)

func metadata(path string) (string, string, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return "", "", err
	}
	if !info.Mode().IsRegular() {
		return "", "", errors.New("SKILL.md 不是普通文件。请恢复原文后重新扫描。")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return "", "", err
	}
	invalid := errors.New("SKILL.md 不可解析。请检查文件头和 description 后重新扫描。")
	if !isText(data) {
		return "", "", invalid
	}
	lines := strings.Split(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n")
	if strings.TrimSpace(lines[0]) != "---" {
		return "", "", invalid
	}
	fields := make(map[string]string)
	indent := -1
	for i := 1; i < len(lines); i++ {
		line := lines[i]
		if strings.TrimSpace(line) == "---" {
			if strings.TrimSpace(fields["description"]) == "" {
				return "", "", invalid
			}
			return strings.TrimSpace(fields["name"]), fields["description"], nil
		}
		trimmed := strings.TrimLeft(line, " ")
		key, value, ok := strings.Cut(trimmed, ":")
		if !ok || strings.HasPrefix(trimmed, "#") {
			continue
		}
		if indent == -1 {
			indent = len(line) - len(trimmed)
		}
		if len(line)-len(trimmed) != indent {
			continue
		}
		key = strings.Trim(strings.TrimSpace(key), "'\"")
		if key != "name" && key != "description" {
			continue
		}
		value = strings.TrimSpace(value)
		switch {
		case strings.HasPrefix(value, ">"), strings.HasPrefix(value, "|"):
			var parts []string
			for i+1 < len(lines) && strings.HasPrefix(lines[i+1], strings.Repeat(" ", indent+1)) {
				i++
				parts = append(parts, strings.TrimSpace(lines[i]))
			}
			value = strings.Join(parts, " ")
		case strings.HasPrefix(value, "\""), strings.HasPrefix(value, "'"):
			match := quotedField.FindStringSubmatch(value)
			if match == nil {
				return "", "", invalid
			}
			value = match[1]
			if value[0] == '\'' {
				value = strings.ReplaceAll(value[1:len(value)-1], "''", "'")
			} else if json.Unmarshal([]byte(value), &value) != nil {
				return "", "", invalid
			}
		default:
			value, _, _ = strings.Cut(value, " #")
		}
		fields[key] = value
	}
	return "", "", invalid
}
