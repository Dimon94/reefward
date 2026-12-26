package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

var executable string

func TestMain(m *testing.M) {
	dir, err := os.MkdirTemp("", "skill-search-")
	if err != nil {
		panic(err)
	}
	defer os.RemoveAll(dir)
	executable = filepath.Join(dir, "skill-search")
	if runtime.GOOS == "windows" {
		executable += ".exe"
	}
	build := exec.Command("go", "build", "-o", executable, ".")
	build.Stdout, build.Stderr = os.Stdout, os.Stderr
	if err := build.Run(); err != nil {
		panic(err)
	}
	m.Run()
}

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func contents(t *testing.T, root string) map[string]string {
	t.Helper()
	entries := make(map[string]string)
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		switch {
		case entry.IsDir():
			entries[path] = "dir"
		case entry.Type()&fs.ModeSymlink != 0:
			target, err := os.Readlink(path)
			entries[path] = "link:" + target
			return err
		default:
			body, err := os.ReadFile(path)
			entries[path] = "file:" + string(body)
			return err
		}
		return nil
	})
	must(t, err)
	return entries
}

func query(t *testing.T, home, host string, args []string, code int, stdout, stderr string) {
	t.Helper()
	before := contents(t, home)
	cmd := exec.Command(executable, args...)
	cmd.Dir = host
	cmd.Env = []string{"HOME=" + home, "USERPROFILE=" + home}
	var out, diagnostics bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &diagnostics
	if err := cmd.Run(); err != nil && cmd.ProcessState == nil {
		t.Fatal(err)
	}
	got := cmd.ProcessState.ExitCode()
	t.Logf("cwd=%q args=%q exit=%d stdout=%q stderr=%q", host, args, got, out.String(), diagnostics.String())
	if got != code || out.String() != stdout || diagnostics.String() != stderr {
		t.Errorf("期望 exit=%d stdout=%q stderr=%q", code, stdout, stderr)
	}
	if !maps.Equal(before, contents(t, home)) {
		t.Error("查询改变了目录项、链接目标或文件内容")
	}
}

type row map[string]any

func skill(name, description, path string) row {
	return row{"name": name, "description": description, "skill_md_path": path}
}

func writeIndex(t *testing.T, host string, rows ...row) {
	t.Helper()
	data, err := json.Marshal(rows)
	must(t, err)
	must(t, os.WriteFile(filepath.Join(host, "index.json"), data, 0600))
}

func hosts(t *testing.T, home string) (string, string) {
	codex, claude := filepath.Join(home, "codex"), filepath.Join(home, "claude")
	install := func(host, slug, name, description string) row {
		dir := filepath.Join(host, slug)
		must(t, os.MkdirAll(dir, 0700))
		path := filepath.Join(dir, "SKILL.md")
		must(t, os.WriteFile(path, []byte("# "+name+"\n"+description+"\n"), 0600))
		return skill(name, description, path)
	}
	rows := []row{
		install(codex, "d-description", "fourth", "about PROBE"),
		install(codex, "ß-name", "with probe", ""),
		install(codex, "b-description", "second", "about probe"),
		install(codex, "z-exact", "Probe", ""),
		install(codex, "c-description", "third", "about probe"),
		install(codex, "z-name", "PROBE first", ""),
		install(codex, "a-description", "first", "about probe"),
	}
	for i := range 93 {
		slug := fmt.Sprintf("unrelated-%d", i)
		rows = append(rows, install(codex, slug, slug, ""))
	}
	writeIndex(t, codex, rows...)
	writeIndex(t, claude, install(claude, "other", "other-host-only", ""))
	for _, name := range []string{"manual-only", "disabled-only", "automatic-only"} {
		install(codex, name, name, "")
	}
	return codex, claude
}

func TestS1(t *testing.T) {
	home := t.TempDir()
	codex, _ := hosts(t, home)
	var paths []string
	for _, slug := range []string{"z-exact", "z-name", "ß-name", "a-description", "b-description"} {
		paths = append(paths, filepath.Join(codex, slug, "SKILL.md"))
	}
	for _, keyword := range []string{" \t PROBE \n", "\u200bprobe\u200b"} {
		query(t, home, codex, []string{keyword}, 0, strings.Join(paths, "\n")+"\n", "")
	}
	query(t, home, codex, []string{"pro\u200bbe"}, 0, "", "")
	for _, path := range paths {
		body, err := os.ReadFile(path)
		must(t, err)
		if len(body) == 0 {
			t.Errorf("正文为空 %q", path)
		}
	}
	t.Run("Unicode", func(t *testing.T) {
		dir := t.TempDir()
		exact := filepath.Join(dir, "z-exact")
		name := filepath.Join(dir, "b-name")
		description := filepath.Join(dir, "a-description")
		writeIndex(t, dir, skill("myStraße", "", name), skill("Straße", "", exact), skill("", "myStraße", description))
		query(t, dir, dir, []string{"STRASSE"}, 0, exact+"\n"+name+"\n"+description+"\n", "")
		query(t, dir, dir, []string{"se"}, 0, "", "")
		writeIndex(t, dir, skill("ΟΣ", "", exact), skill("", "ﬃ", description), skill("İ", "", name))
		query(t, dir, dir, []string{"ος"}, 0, exact+"\n", "")
		query(t, dir, dir, []string{"ffi"}, 0, description+"\n", "")
		query(t, dir, dir, []string{"i"}, 0, "", "")
		query(t, dir, dir, []string{"i\u0307"}, 0, name+"\n", "")
		for _, pair := range []struct{ keyword, target string }{
			{"\ua7cb", "\u0264"},
			{"\u1c8a\ua7cd\ua7db\u019b", "\u1c89\ua7cc\ua7da\ua7dc"},
			{"\U00010d50\U00010d65", "\U00010d70\U00010d85"},
		} {
			writeIndex(t, dir, skill("X"+pair.target, "", name), skill(pair.target, "", exact), skill("", "X"+pair.target, description))
			query(t, dir, dir, []string{pair.keyword}, 0, exact+"\n"+name+"\n"+description+"\n", "")
		}
	})
}

func TestS2(t *testing.T) {
	home := t.TempDir()
	codex, claude := hosts(t, home)
	for _, keyword := range []string{"manual-only", "disabled-only", "automatic-only", "other-host-only", "pro.*"} {
		query(t, home, codex, []string{keyword}, 0, "", "")
	}
	query(t, home, claude, []string{"other-host-only"}, 0, filepath.Join(claude, "other", "SKILL.md")+"\n", "")
	query(t, home, codex, []string{"Probe First"}, 0, filepath.Join(codex, "z-name", "SKILL.md")+"\n", "")
}

const indexError = "无法读取或解析当前目录的 index.json。请在 KitMesh 中重新生成此宿主的技能索引。\n"

func TestS3(t *testing.T) {
	dir := t.TempDir()
	query(t, dir, dir, []string{"probe"}, 1, "", indexError)
	index := filepath.Join(dir, "index.json")
	for _, empty := range []string{"[]", "\ufeff[]"} {
		must(t, os.WriteFile(index, []byte(empty), 0600))
		query(t, dir, dir, []string{"probe"}, 0, "", "")
	}
	path := filepath.Join(dir, "SKILL.md")
	hit := skill("probe", "", path)
	hit["extra"] = json.Number("1e400")
	writeIndex(t, dir, hit)
	query(t, dir, dir, []string{"probe"}, 0, path+"\n", "")
	for _, invalid := range []string{"[", "null", "[] []"} {
		t.Run(invalid, func(t *testing.T) {
			must(t, os.WriteFile(index, []byte(invalid), 0600))
			query(t, dir, dir, []string{"probe"}, 1, "", indexError)
		})
	}
}

func TestS4(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "SKILL.md")
	hit := skill("probe", "", path)
	reject := func(t *testing.T, bad row) {
		t.Helper()
		writeIndex(t, dir, hit, bad)
		query(t, dir, dir, []string{"probe"}, 1, "", indexError)
	}
	reject(t, skill("other", "", "relative/SKILL.md"))
	t.Run("UTF16", func(t *testing.T) {
		quoted, err := json.Marshal(path)
		must(t, err)
		withSuffix := func(name, suffix string) row {
			r := skill(name, "", path)
			r["skill_md_path"] = json.RawMessage(string(quoted[:len(quoted)-1]) + suffix + `"`)
			return r
		}
		for _, suffix := range []string{`\ud800`, `\uDC00`, `\ud800\u0041`} {
			reject(t, withSuffix("other", suffix))
		}
		writeIndex(t, dir, withSuffix("probe", `\ud83d\ude00\ufffd�\\ud800`))
		query(t, dir, dir, []string{"probe"}, 0, path+"😀\ufffd\ufffd\\ud800\n", "")
	})
	for _, sep := range "\r\n\v\f\u0085\u2028\u2029" {
		t.Run(fmt.Sprintf("%U", sep), func(t *testing.T) {
			reject(t, skill("other", "", path+string(sep)+"extra"))
		})
	}
	for _, key := range []string{"name", "description", "skill_md_path"} {
		t.Run(key, func(t *testing.T) {
			bad := skill("other", "", path)
			value := bad[key]
			delete(bad, key)
			reject(t, bad)
			bad[strings.ToUpper(key)] = value
			reject(t, bad)
			delete(bad, strings.ToUpper(key))
			bad[key] = nil
			reject(t, bad)
			bad[key] = 42
			reject(t, bad)
		})
	}
}

func TestS5(t *testing.T) {
	dir := t.TempDir()
	index := filepath.Join(dir, "index.json")
	must(t, os.WriteFile(filepath.Join(dir, "example.json"), []byte("[]"), 0600))
	must(t, os.Symlink("example.json", index))
	query(t, dir, dir, []string{"probe"}, 1, "", indexError)
	must(t, os.Remove(index))
	must(t, os.Mkdir(index, 0700))
	query(t, dir, dir, []string{"probe"}, 1, "", indexError)
}

func TestS6(t *testing.T) {
	dir := t.TempDir()
	must(t, os.WriteFile(filepath.Join(dir, "index.json"), []byte("["), 0600))
	for _, args := range [][]string{nil, {" \t\n"}, {"\u200b"}, {"probe", "extra"}} {
		query(t, dir, dir, args, 2, "", "请在技能索引目录使用 ./search '关键词'，传入一个非空关键词。\n")
	}
}

func TestS7(t *testing.T) {
	dir := t.TempDir()
	path := dir + filepath.FromSlash("/missing folder/../skill with spaces/SKILL.md")
	hit := skill("probe", "about probe", path)
	writeIndex(t, dir, hit, hit)
	query(t, dir, dir, []string{"probe"}, 0, path+"\n"+path+"\n", "")
}

func TestS8(t *testing.T) {
	dir := t.TempDir()
	paths := []string{filepath.Join(dir, "本机", "SKILL.md")}
	if runtime.GOOS == "windows" {
		paths = append(paths, `C:\skills\SKILL.md`, `\\server\share\SKILL.md`)
		writeIndex(t, dir, skill("probe", "", `C:skill.md`))
		query(t, dir, dir, []string{"probe"}, 1, "", indexError)
	}
	for _, path := range paths {
		writeIndex(t, dir, skill("probe", "", path))
		query(t, dir, dir, []string{"probe"}, 0, path+"\n", "")
	}
}
