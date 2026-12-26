package identity_test

import (
	"maps"
	"path/filepath"
	"slices"
	"testing"

	"github.com/Dimon94/kitmesh/internal/identity"
	p "github.com/Dimon94/kitmesh/internal/personal"
)

func skill(t *testing.T, c p.Catalog, id p.SkillID) p.Skill {
	t.Helper()
	for _, s := range c.Skills {
		if s.ID == id {
			return s
		}
	}
	t.Fatalf("缺少身份 %+v，实际 %+v", id, c.Skills)
	return p.Skill{}
}

func TestS2RegisteredOriginalWithoutInstallations(t *testing.T) {
	records := p.Records{SchemaVersion: 2, ProjectRoots: []p.RegisteredRoot{{Path: "/project"}},
		Originals: []p.Original{{RegisteredRoot: p.RegisteredRoot{Path: "/local"}}},
		Mappings:  map[p.CanonicalPath]p.SkillID{"/missing": {Source: "/local"}}}
	before := maps.Clone(records.Mappings)
	scan := p.ScanResult{Outcome: p.Complete, Entries: []p.Entry{{Original: true, Dir: "/local", Name: "demo", Description: "原件"}}}
	c := identity.Resolve(scan, records, p.LocalEvidence{})
	if len(c.Skills) != 1 || c.Skills[0].Dir != "/local" || c.Skills[0].ID.Source != "/local" || c.Skills[0].Description != "原件" ||
		len(c.Installations) != 0 || len(c.Unattributed) != 0 || !maps.Equal(before, records.Mappings) {
		t.Fatalf("零安装的个人原件或旧映射错误：%+v", c)
	}
}

func TestS5S6InstallationsAndPhysicalCheckouts(t *testing.T) {
	shared := []p.Host{p.Codex, p.Pi, p.Antigravity}
	worktrees := []p.Worktree{
		{Root: "/one", Origin: "https://user:token@GITHUB.COM/Owner/Tools.GIT/"},
		{Root: "/two", Origin: "git@github.com:Owner/Tools.git"},
		{Root: "/fork", Origin: "ssh://git@github.com/Owner/tools.git"},
		{Root: "/local"},
	}
	a := p.Entry{Root: "/claude", AsFound: "/claude/a", Dir: "/one/a", WorktreeRoot: "/one", Name: "demo", MarkdownID: "hard", DirectoryID: "dir", Hosts: []p.Host{p.Claude}, LinkTarget: "/one/a"}
	alias, other := a, a
	alias.AsFound = "/claude/alias"
	other.Root, other.AsFound, other.Hosts = "/shared", "/shared/a", shared
	entries := []p.Entry{alias, other, a,
		{Original: true, Dir: "/two/a", WorktreeRoot: "/two", Name: "demo", MarkdownID: "independent"},
		{Original: true, Dir: "/one/b", WorktreeRoot: "/one", Name: "demo", MarkdownID: "hard"},
		{Original: true, Dir: "/fork/a", WorktreeRoot: "/fork", Name: "demo", MarkdownID: "hard"},
		{Original: true, Dir: "/local", WorktreeRoot: "/local", Name: "demo"},
	}
	c := identity.Resolve(p.ScanResult{Outcome: p.Complete, Worktrees: worktrees, Entries: entries}, p.Records{}, p.LocalEvidence{})
	id := p.SkillID{Source: "github.com/Owner/Tools", RelativeDir: "a"}
	s := skill(t, c, id)
	if len(c.Skills) != 4 || len(c.Checkouts) != 4 || len(s.Checkouts) != 2 || s.Dir != "/one/a" || len(c.Installations) != 2 {
		t.Fatalf("检出或安装错误：%+v", c)
	}
	for _, root := range []p.CanonicalPath{"/one", "/two"} {
		if !slices.Contains(s.Checkouts, p.Checkout{Source: id.Source, Root: root}) {
			t.Errorf("缺少检出 %s", root)
		}
	}
	for _, e := range []p.Entry{a, other} {
		if !slices.ContainsFunc(c.Installations, func(i p.Installation) bool {
			return i.RowID == s.RowID && i.Root == e.Root && i.AsFound == e.AsFound && i.Dir == e.Dir && slices.Equal(i.Hosts, e.Hosts)
		}) {
			t.Errorf("安装位置或读者错误：%+v", c.Installations)
		}
	}
	for _, otherID := range []p.SkillID{{Source: id.Source, RelativeDir: "b"}, {Source: "github.com/Owner/tools", RelativeDir: "a"}, {Source: "/local"}} {
		if skill(t, c, otherID).RowID == s.RowID {
			t.Errorf("同名身份被合并：%+v", otherID)
		}
	}
}

func TestS7FingerprintMappingAndRevival(t *testing.T) {
	id := p.SkillID{Source: "/repo", RelativeDir: "path"}
	target := p.Entry{Original: true, Dir: "/repo/path", WorktreeRoot: "/repo", Name: "demo"}
	entry := func(path, fp string) p.Entry {
		return p.Entry{Root: filepath.Dir(path), AsFound: path, Dir: p.CanonicalPath(path), Hosts: []p.Host{p.Codex}, Name: "demo", Fingerprint: fp}
	}
	a, b := entry("/a/demo", "same"), entry("/b/demo", "same")
	link := entry("/c/link", "same")
	link.Dir, link.LinkTarget = "/outside", "/outside"
	scan := p.ScanResult{Outcome: p.Complete, Worktrees: []p.Worktree{{Root: "/repo"}}, Entries: []p.Entry{a, b, link, target}}
	for _, tc := range []struct {
		left, right string
		groups      int
	}{{"same", "same", 2}, {"same", "changed", 3}, {"", "", 3}} {
		scan.Entries[0].Fingerprint, scan.Entries[1].Fingerprint = tc.left, tc.right
		c := identity.Resolve(scan, p.Records{}, p.LocalEvidence{})
		if len(c.Unattributed) != tc.groups || len(c.Installations) != 3 || len(c.Skills) != 1 {
			t.Fatalf("展示合组 %v：%+v", tc, c)
		}
	}
	scan.Entries[0], scan.Entries[1] = a, b
	records := p.Records{Mappings: map[p.CanonicalPath]p.SkillID{a.Dir: id, link.Dir: id, target.Dir: {Source: "/fake"}}}
	before := maps.Clone(records.Mappings)
	for _, tc := range []struct {
		outcome       p.ScanOutcome
		source, found bool
		state         p.MappingState
	}{
		{p.Complete, true, true, p.Valid}, {p.Partial, true, false, p.Unverified}, {p.Failed, false, false, p.Unverified},
		{p.Complete, false, false, p.Invalid}, {p.Complete, true, false, p.Invalid}, {p.Complete, true, true, p.Valid},
	} {
		s := scan
		s.Outcome = tc.outcome
		if !tc.source {
			s.Worktrees = nil
		}
		if !tc.found {
			s.Entries = s.Entries[:3]
		}
		c := identity.Resolve(s, records, p.LocalEvidence{})
		m := c.Mappings[a.Dir]
		if m.State != tc.state || m.Target != id || (tc.state == p.Invalid && m.Reason == "") || !maps.Equal(records.Mappings, before) {
			t.Fatalf("重验 %v：%+v", tc, c.Mappings)
		}
		if tc.state != p.Valid {
			if len(c.Unattributed) != 2 {
				t.Fatalf("无效或未核实时拆分了安装：%+v", c)
			}
			continue
		}
		row := skill(t, c, id).RowID
		if c.Mappings[link.Dir].State != p.Invalid || c.Mappings[target.Dir].State != p.Invalid || len(c.Unattributed) != 2 {
			t.Fatalf("覆盖了自动归因或链接：%+v", c)
		}
		for _, i := range c.Installations {
			if (i.RowID == row) != (i.Dir == a.Dir) {
				t.Fatalf("映射拆错安装：%+v", i)
			}
		}
	}
}

func TestProjectionRequiresMatchingCheckout(t *testing.T) {
	id := p.SkillID{Source: "github.com/O/R"}
	projection := &p.Projection{ID: id, CheckoutRoot: "/first", Host: p.Codex}
	scan := p.ScanResult{Outcome: p.Complete, Worktrees: []p.Worktree{{Root: "/first", Origin: "https://github.com/O/R"}}, Entries: []p.Entry{
		{Original: true, Dir: "/first", WorktreeRoot: "/first"},
		{Root: "/codex", Dir: "/codex/demo", AsFound: "/codex/demo", Hosts: []p.Host{p.Codex}, Projection: projection},
	}}
	c := identity.Resolve(scan, p.Records{}, p.LocalEvidence{})
	if len(c.Installations) != 1 || c.Installations[0].RowID != skill(t, c, id).RowID {
		t.Fatal(c)
	}
	projection.CheckoutRoot = "/other"
	c = identity.Resolve(scan, p.Records{}, p.LocalEvidence{})
	if len(c.Unattributed) != 1 || c.Installations[0].RowID == skill(t, c, id).RowID {
		t.Fatal(c)
	}
}
