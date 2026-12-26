package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"unicode/utf8"
)

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	var query string
	if len(args) == 1 {
		query = strings.TrimSpace(args[0])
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
	var objects []map[string]any
	if json.Unmarshal(data, &objects) != nil || objects == nil {
		return nil, false
	}
	rows := make([]indexRow, len(objects))
	for i, object := range objects {
		name, hasName := object["name"].(string)
		description, hasDescription := object["description"].(string)
		path, hasPath := object["skill_md_path"].(string)
		if !hasName || !hasDescription || !hasPath || !filepath.IsAbs(path) || strings.ContainsAny(path, "\r\n\v\f\u0085\u2028\u2029") {
			return nil, false
		}
		rows[i] = indexRow{name, description, path}
	}
	return rows, true
}

func search(rows []indexRow, query string) []string {
	query = strings.ToLower(query)
	var exact, names, descriptions []string
	for _, row := range rows {
		name := strings.ToLower(row.name)
		switch {
		case name == query:
			exact = append(exact, row.path)
		case strings.Contains(name, query):
			names = append(names, row.path)
		case strings.Contains(strings.ToLower(row.description), query):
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
