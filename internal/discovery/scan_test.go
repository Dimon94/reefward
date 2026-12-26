package discovery_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"testing"

	"github.com/Dimon94/kitmesh/internal/discovery"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

const markdown = "---\ndescription: 示例\n---\n# 原文\n"

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func TestPersonalRootsAndRescan(t *testing.T) {
	home := testkit.New(t).Home
	want := map[string][]personal.Host{
		".claude/skills":        {personal.Claude},
		".codex/skills":         {personal.Codex},
		".pi/agent/skills":      {personal.Pi},
		".gemini/config/skills": {personal.Antigravity},
		".agents/skills":        {personal.Codex, personal.Pi, personal.Antigravity},
	}
	for path := range want {
		testkit.Write(t, filepath.Join(home, path, "demo", "SKILL.md"), markdown)
	}
	testkit.Write(t, filepath.Join(home, "project/.agents/skills/other/SKILL.md"), markdown)
	roots := discovery.Roots(home)
	scan := discovery.Scan(roots, nil)
	if len(scan.Roots) != 5 || len(scan.Entries) != 5 || scan.Outcome != personal.Complete {
		t.Fatalf("五个个人根扫描结果异常 %+v", scan)
	}
	for _, e := range scan.Entries {
		path, err := filepath.Rel(home, e.Root)
		must(t, err)
		key := filepath.ToSlash(path)
		if e.Name != "demo" || e.Original || len(e.Hosts) == 0 || !slices.Equal(e.Hosts, want[key]) {
			t.Fatalf("个人入口或读者错误 %+v", e)
		}
		delete(want, key)
	}
	another := filepath.Join(home, ".codex/skills/.hidden/new")
	testkit.Write(t, filepath.Join(another, "SKILL.md"), "---\r\nname: '  '\r\ndescription: >-\r\n  第一行\r\n  第二行\r\n---\r\n")
	scan = discovery.Scan(roots, nil)
	if len(scan.Entries) != 6 || !slices.ContainsFunc(scan.Entries, func(e personal.Entry) bool {
		return e.Name == "new" && e.Description == "第一行 第二行"
	}) {
		t.Fatalf("重扫没有读到新增项 %+v", scan)
	}
}

func TestSelectedOriginalAndNearestWorktree(t *testing.T) {
	home := testkit.New(t).Home
	outer := filepath.Join(home, "outer")
	inner := filepath.Join(outer, "inner")
	selected := filepath.Join(inner, "skills", "one")
	testkit.Write(t, filepath.Join(outer, "README"), "外层")
	testkit.Repository(t, outer, "")
	testkit.Write(t, filepath.Join(selected, "SKILL.md"), markdown)
	testkit.Write(t, filepath.Join(inner, "skills/two/SKILL.md"), markdown)
	const origin = "git@example.invalid:Demo/Skills.git"
	testkit.Repository(t, inner, origin)
	link := filepath.Join(home, "chosen")
	must(t, os.Symlink(selected, link))
	original := personal.Original{RegisteredRoot: personal.RegisteredRoot{Path: personal.CanonicalPath(selected), AsFound: link}}
	scan := discovery.Scan(nil, []personal.Original{original})
	if scan.Outcome != personal.Complete || len(scan.Entries) != 1 || !slices.Equal(scan.Worktrees, []personal.Worktree{{Root: personal.CanonicalPath(inner), Origin: origin}}) {
		t.Fatalf("只应读取所选原件和最近工作树 %+v", scan)
	}
	e := scan.Entries[0]
	if !e.Original || e.Dir != original.Path || e.AsFound != link || len(e.Hosts) != 0 || e.WorktreeRoot != personal.CanonicalPath(inner) || e.Fingerprint != "" {
		t.Fatalf("登记原件错误 %+v", e)
	}
	doc, err := discovery.ReadText(e.Dir, "SKILL.md")
	must(t, err)
	if doc.Text != markdown {
		t.Fatalf("原件正文错误 %q", doc.Text)
	}
	original.Anchor = &personal.DirectoryAnchor{Inode: 1}
	if got := discovery.Scan(nil, []personal.Original{original}); len(got.Entries) != 0 || len(got.Issues) != 1 || got.Outcome == personal.Complete {
		t.Fatalf("错误物理锚点仍被接受 %+v", got)
	}
	original = personal.Original{RegisteredRoot: personal.RegisteredRoot{Path: personal.CanonicalPath(inner), AsFound: inner}}
	if got := discovery.Scan(nil, []personal.Original{original}); len(got.Entries) != 0 {
		t.Fatalf("登记原件不能递归扩大扫描范围 %+v", got)
	}
}

func TestWorktreeFileAndRepositoryWithoutSkills(t *testing.T) {
	home := testkit.New(t).Home
	roots := discovery.Roots(home)
	repo := filepath.Join(home, "repo")
	testkit.Write(t, filepath.Join(repo, "SKILL.md"), "---\nname: '检出'\ndescription: 测试\n---\n")
	testkit.Repository(t, repo, "")
	linked := filepath.Join(roots[0].Path, "linked")
	testkit.Git(t, repo, "worktree", "add", "-q", "--detach", linked)
	empty := filepath.Join(roots[1].Path, "empty")
	testkit.Write(t, filepath.Join(empty, "README"), "没有技能")
	testkit.Repository(t, empty, "")
	testkit.Write(t, filepath.Join(empty, ".git/ignored/SKILL.md"), markdown)
	scan := discovery.Scan(roots, nil)
	if scan.Outcome != personal.Complete || len(scan.Entries) != 1 || scan.Entries[0].Name != "检出" ||
		scan.Entries[0].WorktreeRoot != personal.CanonicalPath(linked) || len(scan.Worktrees) != 2 ||
		!slices.Contains(scan.Worktrees, personal.Worktree{Root: personal.CanonicalPath(empty)}) {
		t.Fatalf("工作树事实错误 %+v", scan)
	}
}

func TestIssuesAndRecovery(t *testing.T) {
	home := testkit.New(t).Home
	roots := discovery.Roots(home)
	empty := discovery.Scan(roots, nil)
	if empty.Outcome != personal.Complete || len(empty.Entries) != 0 || len(empty.Issues) != 0 || len(empty.Roots) != 5 {
		t.Fatalf("缺默认根应为空库 %+v", empty)
	}
	for i, report := range empty.Roots {
		if !report.Missing || report.Path != roots[i].Path {
			t.Fatalf("缺根位置错误 %+v", report)
		}
	}
	root := roots[0].Path
	testkit.Write(t, filepath.Join(root, "ok/SKILL.md"), markdown)
	bad := filepath.Join(root, "bad/SKILL.md")
	testkit.Write(t, bad, "---\nname: bad\n---\n")
	broken := filepath.Join(root, "link")
	must(t, os.Symlink(filepath.Join(home, "missing"), broken))
	testkit.Write(t, roots[1].Path, "不是目录")
	scan := discovery.Scan(roots, nil)
	if scan.Outcome != personal.Partial || len(scan.Entries) != 1 || scan.Entries[0].Name != "ok" || len(scan.Issues) != 3 {
		t.Fatalf("部分扫描错误 %+v", scan)
	}
	for _, path := range []string{bad, broken, roots[1].Path} {
		if !slices.ContainsFunc(scan.Issues, func(issue personal.Issue) bool { return issue.Path == path && issue.Reason != "" }) {
			t.Fatalf("缺少 %s 的问题和原因 %+v", path, scan.Issues)
		}
	}
	if failed := discovery.Scan(roots[1:], nil); failed.Outcome != personal.Failed || failed.Roots[0].Missing {
		t.Fatalf("未创建根不能掩盖失败 %+v", failed)
	}
	testkit.Write(t, bad, markdown)
	testkit.Write(t, filepath.Join(home, "missing/SKILL.md"), markdown)
	must(t, os.Remove(roots[1].Path))
	if got := discovery.Scan(roots, nil); got.Outcome != personal.Complete || len(got.Entries) != 3 || len(got.Issues) != 0 {
		t.Fatalf("修复后重扫错误 %+v", got)
	}
}

func TestAllRootsUnreadable(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("需要能用 Unix 权限禁止读取目录的普通用户")
	}
	roots := discovery.Roots(testkit.New(t).Home)
	for _, root := range roots {
		must(t, os.MkdirAll(root.Path, 0o755))
		must(t, os.Chmod(root.Path, 0))
		t.Cleanup(func() { must(t, os.Chmod(root.Path, 0o755)) })
	}
	got := discovery.Scan(roots, nil)
	if got.Outcome != personal.Failed || len(got.Issues) != 5 || len(got.Entries) != 0 {
		t.Fatalf("五根不可读应报告扫描失败 %+v", got)
	}
}

func TestAliasesCyclesAndFileIdentity(t *testing.T) {
	home := testkit.New(t).Home
	roots := discovery.Roots(home)
	real := filepath.Join(home, "source")
	testkit.Write(t, filepath.Join(real, "SKILL.md"), markdown)
	alias := filepath.Join(home, "Source")
	if _, err := os.Stat(alias); os.IsNotExist(err) {
		alias = real
	}
	for i, root := range roots[:2] {
		first, second := real, alias
		if i == 1 {
			first, second = alias, real
		}
		must(t, os.MkdirAll(root.Path, 0o755))
		must(t, os.Symlink(first, filepath.Join(root.Path, "a")))
		must(t, os.Symlink(second, filepath.Join(root.Path, "b")))
		must(t, os.Symlink(root.Path, filepath.Join(root.Path, "cycle")))
	}
	hard := filepath.Join(roots[2].Path, "hard")
	must(t, os.MkdirAll(hard, 0o755))
	must(t, os.Link(filepath.Join(real, "SKILL.md"), filepath.Join(hard, "SKILL.md")))
	testkit.Write(t, filepath.Join(roots[3].Path, "copy/SKILL.md"), markdown)
	scan := discovery.Scan(roots, nil)
	if scan.Outcome != personal.Complete || len(scan.Entries) != 4 {
		t.Fatalf("别名、循环或跨根去重错误 %+v", scan)
	}
	a, b, h, c := scan.Entries[0], scan.Entries[1], scan.Entries[2], scan.Entries[3]
	if a.AsFound != filepath.Join(roots[0].Path, "a") || a.Name != "a" || a.LinkTarget != real || a.Dir != personal.CanonicalPath(real) ||
		b.Root != roots[1].Path || b.AsFound != filepath.Join(roots[1].Path, "a") || b.LinkTarget != alias || a.Dir != b.Dir ||
		a.DirectoryID == "" || a.DirectoryID != b.DirectoryID || a.DirectoryID == h.DirectoryID ||
		a.MarkdownID == "" || h.Dir == a.Dir || a.MarkdownID != h.MarkdownID || a.MarkdownID == c.MarkdownID || c.Fingerprint != h.Fingerprint {
		t.Fatalf("路径与物理身份混淆 %+v", scan.Entries)
	}
}

func TestManagedProjectionAndIndex(t *testing.T) {
	home := testkit.New(t).Home
	roots := discovery.Roots(home)
	root := roots[1].Path
	upstream := filepath.Join(home, "external")
	testkit.Write(t, filepath.Join(upstream, "SKILL.md"), markdown)
	testkit.Repository(t, upstream, "")
	for _, name := range []string{"projected", "kitmesh-skill-index", "invalid", "broken"} {
		testkit.Write(t, filepath.Join(root, name, "SKILL.md"), markdown)
	}
	testkit.Write(t, filepath.Join(roots[0].Path, "kitmesh-skill-index/SKILL.md"), markdown)
	encoded, err := json.Marshal(upstream)
	must(t, err)
	const marker = ".kitmesh-managed.json"
	testkit.Write(t, filepath.Join(root, "projected", marker), `{"schemaVersion":1,"host":"codex","kind":"skill-projection","skillSourceKey":"example.invalid/demo","repositoryRelativePath":"","upstreamCheckoutCanonicalPath":`+string(encoded)+"}")
	testkit.Write(t, filepath.Join(root, "kitmesh-skill-index", marker), `{"schemaVersion":1,"host":"codex","kind":"skill-index"}`)
	testkit.Write(t, filepath.Join(root, "invalid", marker), `{"schemaVersion":1,"host":"codex","kind":"skill-projection"}`)
	testkit.Write(t, filepath.Join(root, "broken", marker), "{")
	scan := discovery.Scan(roots, nil)
	if scan.Outcome != personal.Partial || len(scan.Issues) != 2 || len(scan.Entries) != 2 || len(scan.Worktrees) != 0 || scan.Entries[0].Name != "kitmesh-skill-index" {
		t.Fatalf("标记影响扫描范围或误收无效项 %+v", scan)
	}
	e := scan.Entries[1]
	want := personal.Projection{Host: personal.Codex, ID: personal.SkillID{Source: "example.invalid/demo"}, CheckoutRoot: personal.CanonicalPath(upstream)}
	if e.Projection == nil || *e.Projection != want || e.Fingerprint != "" {
		t.Fatalf("受管投影身份错误 %+v", e)
	}
}

func TestQuotedMetadataWithComments(t *testing.T) {
	home := testkit.New(t).Home
	testkit.Write(t, filepath.Join(home, ".claude/skills/a/SKILL.md"), `---
name: "demo" # label
description: 'Test #1''s case' # note
---
# demo
`)
	testkit.Write(t, filepath.Join(home, ".claude/skills/b/SKILL.md"), `---
name: 'second' # label
description: "Test \" #2" # note
---
`)
	scan := discovery.Scan(discovery.Roots(home), nil)
	if scan.Outcome != personal.Complete || len(scan.Entries) != 2 ||
		scan.Entries[0].Name != "demo" || scan.Entries[0].Description != "Test #1's case" ||
		scan.Entries[1].Name != "second" || scan.Entries[1].Description != `Test " #2` {
		t.Fatalf("引号和注释解析错误 %+v", scan)
	}
}
