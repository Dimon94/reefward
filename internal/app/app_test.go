package app_test

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/app"
	"github.com/Dimon94/kitmesh/internal/discovery"
	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/registry"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func skill(name string) string {
	return "---\nname: " + name + "\ndescription: 说明 " + name + "\n---\n# " + name
}

func support(l p.Locations) string { return filepath.Join(l.ConfigDir, "com.dimon.kitmesh") }

func TestS1OpenAndRescan(t *testing.T) {
	l := testkit.New(t)
	roots := []string{".claude/skills", ".codex/skills", ".pi/agent/skills", ".gemini/config/skills", ".agents/skills"}
	for _, root := range append(roots, "project/.claude/skills") {
		testkit.Write(t, filepath.Join(l.Home, root, "sample/SKILL.md"), skill(root))
	}
	a := app.Open(l)
	for _, want := range []int{5, 6} {
		if want == 6 {
			testkit.Write(t, filepath.Join(l.Home, roots[0], "new/SKILL.md"), skill("new"))
			a.Rescan()
		}
		m := a.Model()
		if m.Library.Count != want || len(m.Catalog.Installations) != want || m.Outcome != p.Complete {
			t.Fatalf("个人技能数量或扫描结果错误 %+v", m)
		}
		for _, root := range roots {
			path := filepath.Join(l.Home, root, "sample")
			i := slices.IndexFunc(m.Catalog.Installations, func(v p.Installation) bool { return v.AsFound == path })
			if i < 0 || root == roots[4] && !slices.Equal(m.Catalog.Installations[i].Hosts, []p.Host{p.Codex, p.Pi, p.Antigravity}) {
				t.Fatalf("安装位置或共享读者错误 %+v", m.Catalog.Installations)
			}
		}
		t.Logf("个人技能 %d，共享入口 Codex、Pi、Antigravity，未列项目", m.Library.Count)
	}
	if _, err := os.Stat(support(l)); !errors.Is(err, fs.ErrNotExist) {
		t.Fatal("意外创建登记目录", err)
	}
}

func registration(version int, paths ...string) map[string]any {
	roots := []map[string]string{}
	for _, dir := range paths {
		roots = append(roots, map[string]string{"canonicalPath": dir, "asFoundPath": dir})
	}
	doc := map[string]any{"schemaVersion": version, "projectScanRoots": roots, "sourceMappings": map[string]string{}, "checkoutObservations": map[string]string{}}
	if version >= 2 {
		doc["visibilityClaims"] = []string{}
	}
	if version == 3 {
		doc["managedSkills"] = []string{}
	}
	return doc
}

func writeJSON(t *testing.T, path string, doc any) {
	t.Helper()
	raw, err := json.Marshal(doc)
	if err != nil {
		t.Fatal(err)
	}
	testkit.Write(t, path, string(raw))
}

func disk(t *testing.T, l p.Locations) map[string]string {
	t.Helper()
	files := map[string]string{}
	for _, root := range []string{l.Home, l.ConfigDir} {
		err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			switch {
			case d.IsDir():
				files[path] = "dir"
			case d.Type()&os.ModeSymlink != 0:
				files[path], err = os.Readlink(path)
			default:
				var data []byte
				data, err = os.ReadFile(path)
				files[path] = string(data)
			}
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	return files
}

func TestS2ReadOldRegistry(t *testing.T) {
	for _, tc := range []struct {
		version int
		full    bool
	}{{1, false}, {2, false}, {3, false}, {3, true}} {
		t.Run(fmt.Sprintf("v%d-full-%v", tc.version, tc.full), func(t *testing.T) {
			l := testkit.New(t)
			repo := filepath.Join(support(l), "Sources", "97FC440B-5760-45BC-B13D-EC43B70090B3")
			dir := filepath.Join(repo, "original")
			project := filepath.Join(l.Home, "project")
			testkit.Write(t, filepath.Join(project, "SKILL.md"), skill("项目"))
			testkit.Write(t, filepath.Join(dir, "SKILL.md"), skill("原件"))
			testkit.Repository(t, repo, "https://github.com/Demo/one.git")
			doc := registration(tc.version, dir, project)
			if tc.full {
				doc["indexModes"] = map[string]string{"pi": "cliTop5"}
				copyPath := filepath.Join(l.Home, ".claude/skills/copy")
				testkit.Write(t, filepath.Join(copyPath, "SKILL.md"), skill("复制"))
				doc["sourceMappings"] = map[string]any{copyPath: map[string]string{"skillSourceKey": "github.com/Demo/one", "repositoryRelativePath": "original"}}
			}
			writeJSON(t, filepath.Join(support(l), "registry.json"), doc)
			testkit.Write(t, filepath.Join(l.Home, ".codex/skills/kitmesh-skill-index/catalog.tsv"), "index")
			before := disk(t, l)
			a := app.Open(l)
			for i := range 3 {
				if i == 1 {
					a.Rescan()
				}
				if i == 2 {
					a = app.Open(l)
				}
				m := a.Model()
				if m.Blocked != nil || m.Records.SchemaVersion != tc.version || m.Library.Count != 1 || len(m.Catalog.Skills) != 1 || m.Catalog.Skills[0].Dir != p.CanonicalPath(dir) ||
					!slices.Equal(m.Catalog.Checkouts, []p.Checkout{{Source: "github.com/Demo/one", Root: p.CanonicalPath(repo)}}) {
					t.Fatalf("旧登记或检出错误 %+v", m)
				}
				if tc.full && (m.Records.IndexModes[p.Pi] != "cliTop5" || len(m.Catalog.Installations) != 1 || m.Catalog.Installations[0].RowID != m.Catalog.Skills[0].RowID) {
					t.Fatal("映射或偏好丢失")
				}
				if !tc.full && len(m.Catalog.Installations) != 0 {
					t.Fatal("未安装原件多出安装")
				}
				read, err := discovery.ReadText(m.Catalog.Skills[0].Dir, "SKILL.md")
				if err != nil || read.Text != skill("原件") {
					t.Fatal(read, err)
				}
				if !reflect.DeepEqual(before, disk(t, l)) {
					t.Fatal("磁盘内容变化")
				}
			}
			t.Logf("原件 %s，检出 %+v，安装 %d", dir, a.Model().Catalog.Checkouts, len(a.Model().Catalog.Installations))
		})
	}
}

func TestS3RegistryRecovery(t *testing.T) {
	l := testkit.New(t)
	path := filepath.Join(support(l), "registry.json")
	testkit.Write(t, filepath.Join(l.Home, ".claude/skills/one/SKILL.md"), skill("one"))
	for _, tc := range []struct {
		body   string
		reason registry.Reason
		action string
	}{{"{", registry.Corrupt, "修复"}, {`{"schemaVersion":4}`, registry.FutureVersion, "升级"}, {"denied", registry.Unreadable, "权限"}} {
		testkit.Write(t, path, tc.body)
		if tc.reason == registry.Unreadable {
			if err := os.Chmod(path, 0); err != nil {
				t.Fatal(err)
			}
		}
		a := app.Open(l)
		m := a.Model()
		if err := os.Chmod(path, 0644); err != nil {
			t.Fatal(err)
		}
		var blocked *registry.LoadError
		if !errors.As(m.Blocked, &blocked) || blocked.Reason != tc.reason || blocked.Path != path || !strings.Contains(blocked.Error(), tc.action) || m.Library.Count != 0 || len(m.Roots) != 0 {
			t.Fatalf("登记受限错误 %+v", m)
		}
		if raw, err := os.ReadFile(path); err != nil || string(raw) != tc.body {
			t.Fatal("覆盖了受限登记", err)
		}
		writeJSON(t, path, registration(3))
		a.Rescan()
		if m := a.Model(); m.Blocked != nil || m.Library.Count != 1 {
			t.Fatalf("恢复失败 %+v", m)
		}
		t.Log(blocked, "→ 1 个技能")
	}
}

func TestS4RootReports(t *testing.T) {
	l := testkit.New(t)
	root := filepath.Join(l.Home, ".codex/skills")
	bad := filepath.Join(root, "bad/SKILL.md")
	link := filepath.Join(root, "alias")
	testkit.Write(t, filepath.Join(root, "good/SKILL.md"), skill("good"))
	testkit.Write(t, bad, "invalid")
	if err := os.Symlink("gone", link); err != nil {
		t.Fatal(err)
	}
	a := app.Open(l)
	m := a.Model()
	if m.Outcome != p.Partial || m.Library.Count != 1 || len(m.Issues) != 2 || len(m.Roots) != 5 || !m.Roots[0].Missing || m.Roots[0].Path != filepath.Join(l.Home, ".claude/skills") {
		t.Fatalf("缺根或坏项错误 %+v", m)
	}
	for _, path := range []string{bad, link} {
		if !slices.ContainsFunc(m.Issues, func(issue p.Issue) bool { return issue.Path == path && issue.Reason != "" }) {
			t.Fatal(m.Issues)
		}
	}
	testkit.Write(t, bad, skill("fixed"))
	testkit.Write(t, filepath.Join(root, "gone/SKILL.md"), skill("back"))
	a.Rescan()
	if m := a.Model(); m.Outcome != p.Complete || len(m.Issues) != 0 || m.Library.Count != 3 {
		t.Fatal(m)
	}
	l = testkit.New(t)
	if m := app.Open(l).Model(); m.Outcome != p.Complete || m.Library.Count != 0 {
		t.Fatal(m)
	}
	for _, r := range discovery.Roots(l.Home) {
		if err := os.MkdirAll(r.Path, 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(r.Path, 0); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() {
			if err := os.Chmod(r.Path, 0755); err != nil {
				t.Error(err)
			}
		})
	}
	failed := app.Open(l).Model()
	if failed.Outcome != p.Failed || len(failed.Issues) != 5 {
		t.Fatal(failed)
	}
	t.Logf("部分扫描 %d 个问题，修复后 %d 个技能，空库与 %d 个不可读目录区分", len(m.Issues), a.Model().Library.Count, len(failed.Issues))
}

func TestS8RestartAndSearch(t *testing.T) {
	l := testkit.New(t)
	repo := filepath.Join(support(l), "GitHubHistory/Demo/tools")
	for dir, name := range map[string]string{"nested/unique": "unique", "one": "ambiguous", "two": "ambiguous", "changed": "upstream", "gone": "gone"} {
		testkit.Write(t, filepath.Join(repo, dir, "SKILL.md"), skill(name))
	}
	testkit.Repository(t, repo, "https://github.com/Demo/tools.git")
	first := strings.TrimSpace(testkit.Git(t, repo, "rev-parse", "HEAD"))
	testkit.Git(t, repo, "rm", "-qr", "gone")
	testkit.Git(t, repo, "commit", "-qm", "删除原文")
	head := strings.TrimSpace(testkit.Git(t, repo, "rev-parse", "HEAD"))
	shared := filepath.Join(l.Home, ".agents/skills")
	if err := os.MkdirAll(shared, 0755); err != nil {
		t.Fatal(err)
	}
	var originals []string
	var journal []map[string]string
	for _, name := range []string{"unique", "ambiguous", "changed", "gone", "pending", "absent"} {
		original := filepath.Join(l.Home, ".config/magpie/library/skills", name)
		dir := filepath.Join(support(l), "Sources/97FC440B-5760-45BC-B13D-EC43B70090B3", name)
		testkit.Write(t, filepath.Join(original, "SKILL.md"), skill(name))
		if err := os.Symlink(original, filepath.Join(shared, name)); err != nil {
			t.Fatal(err)
		}
		entry := map[string]string{"phase": "completed", "originalSourcePath": original, "relocatedSourcePath": dir, "managedSourceKey": dir}
		if name == "pending" {
			entry["phase"] = "projectionInstalled"
		}
		if name == "changed" {
			entry["githubRepository"] = "Demo/tools"
			entry["githubFile"] = "changed/SKILL.md"
		}
		journal = append(journal, entry)
		if name != "absent" {
			originals = append(originals, dir)
			testkit.Write(t, filepath.Join(dir, "SKILL.md"), skill(name))
		}
	}
	doc := registration(3, originals...)
	doc["managedSkills"] = []map[string]any{{"skillSourceKey": originals[0], "repositoryRelativePath": "", "upstreamCheckoutCanonicalPath": originals[0], "directorySlug": "unique",
		"externalHandoff": map[string]string{"host": "codex", "entryPath": filepath.Join(shared, "unique"), "distributor": "magpie", "entryID": "unique", "stoppedAt": "2026-09-01T01:02:03Z"}}}
	writeJSON(t, filepath.Join(support(l), "registry.json"), doc)
	writeJSON(t, filepath.Join(support(l), "magpie-takeover-journal.json"), map[string]any{"skills": journal})
	before := disk(t, l)
	for range 2 {
		a := app.Open(l)
		m := a.Model()
		if m.Library.Count != 7 || len(m.Catalog.Installations) != 6 || len(m.Catalog.Unattributed) != 2 || len(m.Catalog.Skills) != 5 || m.Records.Managed[0].Handoff.EntryID != "unique" {
			t.Fatal(m)
		}
		for _, s := range m.Catalog.Skills {
			var want *p.Upstream
			switch s.Name {
			case "unique":
				want = &p.Upstream{Repository: "Demo/tools", File: "nested/unique/SKILL.md", Revision: head, MatchesContent: true}
			case "changed":
				want = &p.Upstream{Repository: "Demo/tools", File: "changed/SKILL.md", Revision: head}
			case "gone":
				want = &p.Upstream{Repository: "Demo/tools", File: "gone/SKILL.md", Revision: first, Historical: true, MatchesContent: true}
			}
			if !reflect.DeepEqual(s.Upstream, want) {
				t.Fatalf("%s 来源 %+v，期望 %+v", s.Name, s.Upstream, want)
			}
			if s.Name != "pending" && !slices.ContainsFunc(m.Catalog.Installations, func(i p.Installation) bool {
				return i.RowID == s.RowID && i.AsFound == filepath.Join(shared, s.Name) && len(i.Hosts) == 3
			}) {
				t.Fatal(s)
			}
			t.Logf("%s 来源 %+v", s.Name, s.Upstream)
		}
		for query, count := range map[string]int{"Demo/tools": 3, "本机": 4, "unique": 1, "pending": 2, "absent": 1} {
			a.Search(query)
			lib := a.Model().Library
			t.Logf("搜索 %s → %d 个技能", query, lib.Count)
			if lib.Count != count || len(lib.Groups) != 1 || len(lib.Groups[0].Rows) != count {
				t.Fatalf("%s %+v", query, lib)
			}
		}
		if !reflect.DeepEqual(before, disk(t, l)) {
			t.Fatal("接管记录、链接、Git 或原件发生变化")
		}
	}
}

func TestS8MagpieSharedEntry(t *testing.T) {
	l := testkit.New(t)
	root := filepath.Join(l.Home, ".config/magpie")
	original := filepath.Join(root, "library/skills/launch")
	testkit.Write(t, filepath.Join(original, "SKILL.md"), skill("launch")+"原入口")
	testkit.Write(t, filepath.Join(root, "library.json"), `{"skills":[{"name":"launch","source":{"kind":"github","repo":"Owner/Repo","path":"launch"}}]}`)
	shared := filepath.Join(l.Home, ".agents/skills")
	if err := os.MkdirAll(shared, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(original, filepath.Join(shared, "launch")); err != nil {
		t.Fatal(err)
	}
	first := filepath.Join(shared, "launch")
	alias := filepath.Join(filepath.Dir(original), "Launch")
	_, aliasErr := os.Stat(alias)
	if aliasErr == nil {
		first = filepath.Join(shared, "a")
		if err := os.Symlink(alias, first); err != nil {
			t.Fatal(err)
		}
	}
	a := app.Open(l)
	a.Search("Owner/Repo")
	if m := a.Model(); m.Library.Count != 1 || len(m.Catalog.Unattributed) != 1 {
		t.Errorf("未接管的库入口应能按上游搜索 %+v", m.Library)
	} else {
		a.Read(m.Library.Groups[0].Rows[0].RowID, "")
		r := a.Model().Reader
		if r.Err != nil || r.Path != filepath.Join(original, "SKILL.md") || len(r.Installations) != 1 || r.Installations[0].AsFound != first ||
			r.ID.Source != "" || r.Text != skill("launch")+"原入口" || r.Repository != "Owner/Repo" || r.Upstream == nil || r.Upstream.File != "launch/SKILL.md" {
			t.Fatal(r)
		}
	}
	if aliasErr == nil {
		if err := os.Rename(original, alias); err != nil {
			t.Fatal(err)
		}
		a = app.Open(l)
		a.Search("Owner/Repo")
		if m := a.Model(); m.Library.Count != 1 || len(m.Catalog.Installations) != 1 || m.Catalog.Installations[0].AsFound != first {
			t.Errorf("磁盘大小写变化后丢失库来源或首个安装 %+v", m.Library)
		}
	}
	testkit.Repository(t, filepath.Dir(original), "https://github.com/Shared/skills.git")
	copyDir := filepath.Join(support(l), "Sources/97FC440B-5760-45BC-B13D-EC43B70090B3/launch")
	testkit.Write(t, filepath.Join(copyDir, "SKILL.md"), skill("launch")+"副本")
	writeJSON(t, filepath.Join(support(l), "registry.json"), registration(3, copyDir))
	entry := map[string]string{"phase": "completed", "originalSourcePath": original, "relocatedSourcePath": copyDir, "managedSourceKey": copyDir}
	writeJSON(t, filepath.Join(support(l), "magpie-takeover-journal.json"), map[string]any{"skills": []map[string]string{entry}})
	a = app.Open(l)
	a.Search("launch")
	m := a.Model()
	if m.Library.Count != 1 || len(m.Catalog.Checkouts) != 1 || len(m.Catalog.Installations) != 1 {
		t.Fatalf("接管后应保留一行、原检出与共享入口 %+v", m.Catalog)
	}
	a.Read(m.Library.Groups[0].Rows[0].RowID, "")
	r := a.Model().Reader
	if r.Err != nil || r.Text != skill("launch")+"副本" || r.Repository != "Owner/Repo" ||
		!slices.Equal(r.Checkouts, m.Catalog.Checkouts) || len(r.Installations) != 1 || len(r.Installations[0].Hosts) != 3 {
		t.Fatal(r)
	}
	other := filepath.Join(l.Home, ".claude/skills")
	testkit.Write(t, filepath.Join(other, "launch/SKILL.md"), skill("launch")+"独立检出")
	testkit.Repository(t, other, "https://github.com/Shared/skills.git")
	a.CloseReader()
	a.Rescan()
	a.Search("Shared/skills")
	if m := a.Model(); m.Library.Count != 1 || len(m.Catalog.Installations) != 2 || len(m.Catalog.Checkouts) != 2 {
		t.Fatalf("独立检出被接管记录覆盖 %+v", m.Catalog)
	}
	a.Read(a.Model().Library.Groups[0].Rows[0].RowID, "")
	if r := a.Model().Reader; r.Err != nil || r.Text != skill("launch")+"独立检出" || len(r.Checkouts) != 1 || len(r.Installations) != 1 {
		t.Fatal(r)
	}
}

func TestS8RejectedCopyKeepsOnlyItsOwnSource(t *testing.T) {
	l := testkit.New(t)
	dir := filepath.Join(support(l), "TakeoverSources/demo")
	testkit.Write(t, filepath.Join(dir, "SKILL.md"), skill("unrelated"))
	shared := filepath.Join(l.Home, ".agents/skills")
	if err := os.MkdirAll(shared, 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(dir, filepath.Join(shared, "other")); err != nil {
		t.Fatal(err)
	}
	root := map[string]any{"canonicalPath": dir, "asFoundPath": dir, "localSkillDirectory": map[string]int{"volume": 0, "inode": 0, "created": 0}}
	doc := registration(3)
	doc["projectScanRoots"] = []any{root}
	managed := map[string]any{"skillSourceKey": dir, "repositoryRelativePath": "", "upstreamCheckoutCanonicalPath": dir, "directorySlug": "demo",
		"githubUpstream": map[string]any{"repository": "Saved/tools", "file": "demo/SKILL.md", "revision": strings.Repeat("a", 40), "historical": false, "matchesContent": true}}
	journal := map[string]string{"phase": "completed", "originalSourcePath": filepath.Join(l.Home, ".config/magpie/library/skills/demo"), "relocatedSourcePath": dir, "githubRepository": "Demo/tools", "githubFile": "demo/SKILL.md"}
	writeJSON(t, filepath.Join(support(l), "magpie-takeover-journal.json"), map[string]any{"skills": []any{journal}})
	for _, managedSkills := range [][]any{{}, {managed}} {
		doc["managedSkills"] = managedSkills
		writeJSON(t, filepath.Join(support(l), "registry.json"), doc)
		a := app.Open(l)
		a.Search("tools")
		if m := a.Model(); m.Library.Count != 0 || len(m.Issues) != 1 || m.Issues[0].Path != dir {
			t.Errorf("替换物继承原件关联或未报告锚点错误 %+v %+v", m.Library, m.Issues)
			continue
		}
		a.Search("本机")
		if a.Model().Library.Count != 1 {
			t.Fatal(a.Model().Library)
		}
		a.Read(a.Model().Library.Groups[0].Rows[0].RowID, "")
		if r := a.Model().Reader; r.Err != nil || r.Text != skill("unrelated") || r.Upstream != nil {
			t.Fatal(r)
		}
	}
}
