package identity_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/Dimon94/kitmesh/internal/identity"
	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestS8TakeoverAndLocalGitHistory(t *testing.T) {
	loc := testkit.New(t)
	app := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh")
	magpie := filepath.Join(loc.Home, ".config", "magpie")
	repo := filepath.Join(app, "GitHubHistory", "Fixture", "Tools")
	const upstream = "Fixture/Tools"
	for dir, body := range map[string]string{"nested/unique": "unique\n", "one": "ambiguous", "two": "ambiguous", "modified": "new", "gone": "deleted", "old": "before", "renamed": "rename"} {
		testkit.Write(t, filepath.Join(repo, dir, "SKILL.md"), body)
	}
	testkit.Repository(t, repo, "https://github.com/Fixture/Tools.git")
	git := func(args ...string) string { return strings.TrimSpace(testkit.Git(t, repo, args...)) }
	first := git("rev-parse", "HEAD")
	git("rm", "-qr", "gone")
	git("mv", "renamed", "moved")
	testkit.Write(t, filepath.Join(repo, "nested/unique/example.txt"), "only upstream")
	testkit.Write(t, filepath.Join(repo, "old/SKILL.md"), "after")
	git("add", ".")
	git("commit", "-qm", "删除、改名与更新")
	head := git("rev-parse", "HEAD")
	files := map[string]string{}
	scan := p.ScanResult{Outcome: p.Complete}
	records := p.Records{SchemaVersion: 3}
	var journal []map[string]string
	copies := map[string]p.CanonicalPath{}
	for name, body := range map[string]string{
		"unique": "unique\n", "ambiguous": "ambiguous", "modified": "unique\n", "gone": "deleted", "old": "before", "renamed": "rename", "pending": "unique", "absent": "unique", "saved": "unique\n",
	} {
		original := filepath.Join(magpie, "library", "skills", name)
		copyDir := filepath.Join(app, "TakeoverSources", name)
		files[filepath.Join(original, "SKILL.md")] = body
		phase := "completed"
		if name == "pending" {
			phase = "projectionInstalled"
		}
		record := map[string]string{"phase": phase, "originalSourcePath": original, "relocatedSourcePath": copyDir, "managedSourceKey": copyDir, "managedRelativePath": ""}
		if name == "saved" {
			record["githubRepository"] = upstream
			record["githubFile"] = "one/SKILL.md"
		}
		journal = append(journal, record)
		shared := filepath.Join(loc.Home, ".agents", "skills")
		scan.Entries = append(scan.Entries, p.Entry{Root: shared, AsFound: filepath.Join(shared, name), Dir: p.CanonicalPath(original), LinkTarget: original, Hosts: []p.Host{p.Codex, p.Pi, p.Antigravity}, Name: name})
		if name == "absent" {
			continue
		}
		files[filepath.Join(copyDir, "SKILL.md")] = body
		dir := p.CanonicalPath(copyDir)
		copies[name] = dir
		scan.Entries = append(scan.Entries, p.Entry{Dir: dir, Original: true, Name: name})
		managed := p.ManagedSkill{ID: p.SkillID{Source: p.SourceKey(dir)}, CheckoutRoot: dir, DirectorySlug: name}
		if name == "saved" {
			managed.Upstream = &p.Upstream{Repository: upstream, File: "two/SKILL.md", Revision: first}
		}
		records.Managed = append(records.Managed, managed)
	}
	data, err := json.Marshal(map[string]any{"status": "interrupted", "skills": journal})
	if err != nil {
		t.Fatal(err)
	}
	files[filepath.Join(app, "magpie-takeover-journal.json")] = string(data)
	files[filepath.Join(magpie, "library.json")] = `{"skills":[{"name":"modified","source":{"kind":"github","repo":"Fixture/Tools","path":"modified"}}]}`
	for path, body := range files {
		testkit.Write(t, path, body)
	}
	e := identity.ReadEvidence(loc, scan, records)
	if len(e.Issues) != 0 || len(e.Completed) != 8 {
		t.Fatalf("完成记录与读取问题：%+v", e)
	}
	c := identity.Resolve(scan, records, e)
	if len(c.Skills) != 8 || len(c.Unattributed) != 2 || len(c.Installations) != 9 {
		t.Fatalf("接管合并错误：%+v", c)
	}
	for _, i := range c.Installations {
		name := filepath.Base(i.AsFound)
		if name == "pending" || name == "absent" {
			continue
		}
		s := skill(t, c, p.SkillID{Source: p.SourceKey(copies[name])})
		if i.RowID != s.RowID || s.Dir != copies[name] || len(s.Checkouts) != 0 || len(i.Hosts) != 3 {
			t.Fatalf("共享入口没有保留安装或副本：%+v %+v", i, s)
		}
	}
	for name, want := range map[string]*p.Upstream{
		"unique":    {Repository: upstream, File: "nested/unique/SKILL.md", Revision: head, MatchesContent: true},
		"modified":  {Repository: upstream, File: "modified/SKILL.md", Revision: head},
		"gone":      {Repository: upstream, File: "gone/SKILL.md", Revision: first, Historical: true, MatchesContent: true},
		"old":       {Repository: upstream, File: "old/SKILL.md", Revision: head},
		"renamed":   {Repository: upstream, File: "moved/SKILL.md", Revision: head, MatchesContent: true},
		"saved":     {Repository: upstream, File: "two/SKILL.md", Revision: head},
		"ambiguous": nil, "pending": nil,
	} {
		got := skill(t, c, p.SkillID{Source: p.SourceKey(copies[name])}).Upstream
		if (got == nil) != (want == nil) || (got != nil && *got != *want) {
			t.Errorf("%s 上游 %+v，预期 %+v", name, got, want)
		}
	}
	for path, want := range files {
		got, err := os.ReadFile(path)
		if err != nil || string(got) != want {
			t.Errorf("文件变化 %s：%v", path, err)
		}
	}
	if git("rev-parse", "HEAD") != head || git("status", "--porcelain") != "" {
		t.Fatal("历史工作树发生变化")
	}
	if _, err := os.Stat(filepath.Join(string(copies["unique"]), "example.txt")); !os.IsNotExist(err) {
		t.Fatal("关联写入了上游资源")
	}
}

func TestS8ScannedHistoryAndAmbiguousRepositories(t *testing.T) {
	loc := testkit.New(t)
	dir := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "TakeoverSources", "demo")
	testkit.Write(t, filepath.Join(dir, "SKILL.md"), "exact")
	id := p.SkillID{Source: p.SourceKey(dir)}
	records := p.Records{Managed: []p.ManagedSkill{{ID: id, CheckoutRoot: p.CanonicalPath(dir), DirectorySlug: "demo"}}}
	scan := p.ScanResult{Outcome: p.Complete, Entries: []p.Entry{{Original: true, Dir: p.CanonicalPath(dir)}}}
	for index, owner := range []string{"First", "Second"} {
		root := filepath.Join(loc.Home, owner)
		testkit.Write(t, filepath.Join(root, "SKILL.md"), "exact")
		origin := "git@github.com:" + owner + "/Skills.git"
		testkit.Repository(t, root, origin)
		scan.Worktrees = append(scan.Worktrees, p.Worktree{Root: p.CanonicalPath(root), Origin: origin})
		e := identity.ReadEvidence(loc, scan, records)
		got := skill(t, identity.Resolve(scan, records, e), id).Upstream
		if len(e.Issues) > 0 || (index == 0 && (got == nil || got.Repository != "First/Skills" || got.File != "SKILL.md")) || (index == 1 && got != nil) {
			t.Fatalf("仓库数 %d：%+v %+v", index+1, got, e)
		}
	}
}

func TestS8InvalidProgressCannotHideEntryOrOverrideRegistration(t *testing.T) {
	loc := testkit.New(t)
	file := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "magpie-takeover-journal.json")
	testkit.Write(t, file, `{"skills":[{"phase":"completed","originalSourcePath":"/legacy","relocatedSourcePath":"/copy","managedSourceKey":"/copy"},{"phase":42}]}`)
	scan := p.ScanResult{Entries: []p.Entry{{Original: true, Dir: "/copy"}, {Root: "/shared", Dir: "/legacy", LinkTarget: "/legacy"}}}
	saved := p.Upstream{Repository: "Known/Tools", File: "path/SKILL.md", Historical: true, Revision: "known"}
	id := p.SkillID{Source: "/copy"}
	records := p.Records{Managed: []p.ManagedSkill{{ID: id, CheckoutRoot: "/copy", Upstream: &saved}}}
	e := identity.ReadEvidence(loc, p.ScanResult{}, records)
	if len(e.Issues) != 1 || e.Issues[0].Path != file || len(e.Completed) != 0 {
		t.Errorf("损坏的进度产生了合并依据：%+v", e)
	}
	e = p.LocalEvidence{History: map[p.CanonicalPath][]p.Upstream{"/copy": {{Repository: "Other/Tools", File: "SKILL.md"}}}}
	c := identity.Resolve(scan, records, e)
	got := skill(t, c, id).Upstream
	if got == nil || *got != saved || len(c.Unattributed) != 1 {
		t.Errorf("历史候选覆盖了已登记的关联：%+v", got)
	}
}
