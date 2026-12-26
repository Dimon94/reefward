package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"
	"unicode/utf8"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	var query string
	if len(args) == 1 {
		query = strings.TrimFunc(args[0], func(r rune) bool {
			return unicode.IsSpace(r) || r == '\u200b'
		})
	}
	if query == "" {
		fmt.Fprintln(stderr, "请在技能索引目录使用 ./search '关键词'，传入一个非空关键词。")
		return 2
	}
	rows, ok := readIndex()
	if !ok {
		fmt.Fprintln(stderr, "无法读取或解析当前目录的 index.json。请在 KitMesh 中重新生成此宿主的技能索引。")
		return 1
	}
	for _, path := range search(rows, query) {
		fmt.Fprintln(stdout, path)
	}
	return 0
}

type indexRow struct {
	name, description, path string
}

func readIndex() ([]indexRow, bool) {
	file, err := os.OpenFile("index.json", os.O_RDONLY|indexFlags, 0)
	if err != nil {
		return nil, false
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil, false
	}
	data, err := io.ReadAll(file)
	if err != nil || !utf8.Valid(data) {
		return nil, false
	}
	data = bytes.TrimPrefix(data, []byte("\ufeff"))
	var objects []map[string]json.RawMessage
	if json.Unmarshal(data, &objects) != nil || objects == nil {
		return nil, false
	}
	rows := make([]indexRow, len(objects))
	for i, object := range objects {
		name, hasName := indexString(object["name"])
		description, hasDescription := indexString(object["description"])
		path, hasPath := indexString(object["skill_md_path"])
		if !hasName || !hasDescription || !hasPath || !filepath.IsAbs(path) || strings.ContainsAny(path, "\r\n\v\f\u0085\u2028\u2029") {
			return nil, false
		}
		rows[i] = indexRow{name, description, path}
	}
	return rows, true
}

func indexString(raw json.RawMessage) (string, bool) {
	var value string
	if len(raw) == 0 || raw[0] != '"' || json.Unmarshal(raw, &value) != nil {
		return "", false
	}
	// encoding/json 会把孤立代理码替换成 U+FFFD，须从原始转义区分合法的 U+FFFD。
	if !strings.ContainsRune(value, utf8.RuneError) {
		return value, true
	}
	for {
		_, escape, found := bytes.Cut(raw, []byte{'\\'})
		if !found {
			return value, true
		}
		raw = escape[1:]
		if escape[0] != 'u' {
			continue
		}
		first, _ := strconv.ParseUint(string(raw[:4]), 16, 16)
		raw = raw[4:]
		if !utf16.IsSurrogate(rune(first)) {
			continue
		}
		if !bytes.HasPrefix(raw, []byte(`\u`)) {
			return "", false
		}
		second, _ := strconv.ParseUint(string(raw[2:6]), 16, 16)
		if utf16.DecodeRune(rune(first), rune(second)) == utf8.RuneError {
			return "", false
		}
		raw = raw[6:]
	}
}

func search(rows []indexRow, query string) []string {
	query = fold(query).text
	var exact, names, descriptions []string
	for _, row := range rows {
		name := fold(row.name)
		switch {
		case name.text == query:
			exact = append(exact, row.path)
		case name.contains(query):
			names = append(names, row.path)
		case fold(row.description).contains(query):
			descriptions = append(descriptions, row.path)
		}
	}
	var paths []string
	for _, group := range [][]string{exact, names, descriptions} {
		slices.Sort(group)
		paths = append(paths, group...)
	}
	return paths[:min(5, len(paths))]
}
