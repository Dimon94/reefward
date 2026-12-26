package registry_test

import (
	"encoding/json/v2"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/registry"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func registryPath(l personal.Locations) string {
	return filepath.Join(l.ConfigDir, "com.dimon.kitmesh", "registry.json")
}

func checkFile(t *testing.T, path, want string) {
	t.Helper()
	if got, err := os.ReadFile(path); err != nil || string(got) != want {
		t.Fatalf("%s 内容改变或无法读取 %v", path, err)
	}
}

func checkOnlyRegistry(t *testing.T, path, want string) {
	t.Helper()
	checkFile(t, path, want)
	files, err := os.ReadDir(filepath.Dir(path))
	if err != nil || len(files) != 1 {
		t.Fatalf("登记目录有额外文件 %v，%v", files, err)
	}
}

func TestMissingRegistry(t *testing.T) {
	l := testkit.New(t)
	r := registry.New(l)
	for range 2 {
		got, err := r.Load()
		if err != nil || !reflect.DeepEqual(got, personal.Records{}) {
			t.Fatalf("首次使用得到 %#v，%v", got, err)
		}
	}
	if _, err := os.Stat(registryPath(l)); !errors.Is(err, fs.ErrNotExist) {
		t.Fatalf("首次使用应保留缺文件状态，得到 %v", err)
	}
}

const common = `"projectScanRoots":[{"canonicalPath":"/projects","asFoundPath":"/alias"}],
"sourceMappings":{"/copy":{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":""}},
"checkoutObservations":{"/checkout":{"result":"success","completedAt":"2026-08-25T00:00:00Z","remoteTipSHA":"abc123",
"identityDigest":{"checkoutCanonicalPath":"/checkout","gitCommonDirIdentifier":"git-dir",
"normalizedRemoteURL":"github.com/Owner/repo","branchName":"main","upstreamRefName":"origin/main"}}}`

const minimal = `{"schemaVersion":3,"projectScanRoots":[],"sourceMappings":{},"checkoutObservations":{},"visibilityClaims":[],"managedSkills":[]}`

func TestSourceVersions(t *testing.T) {
	const source = "github.com/Owner/repo"
	id := func(dir string) personal.SkillID { return personal.SkillID{Source: source, RelativeDir: dir} }
	for _, tc := range []struct {
		version int
		extra   string
		claims  []personal.Claim
		managed []personal.ManagedSkill
	}{
		{1, `,"visibilityClaims":"v1 忽略未知字段"`, nil, nil},
		{2, `,"visibilityClaims":[
			{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"a","host":"claude","exposureLevel":"nameOnly","previousLevel":{}},
			{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"b","host":"claude","exposureLevel":"fullyExposed"},
			{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"c","host":"codex","exposureLevel":"explicitOnly"},
			{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"d","host":"codex","exposureLevel":"fullyDisabled"}]`,
			[]personal.Claim{
				{ID: id("a"), Host: personal.Claude, Level: personal.Indexed},
				{ID: id("b"), Host: personal.Claude, Level: personal.Direct},
				{ID: id("c"), Host: personal.Codex, Level: personal.ManualOnly},
				{ID: id("d"), Host: personal.Codex, Level: personal.Disabled},
			}, nil},
		{3, `,"managedSkills":[{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"a",
			"upstreamCheckoutCanonicalPath":"/checkout","directorySlug":"a"}],
			"visibilityClaims":[{"skillSourceKey":"github.com/Owner/repo","repositoryRelativePath":"a","host":"pi","exposureLevel":"disabled"}]`,
			[]personal.Claim{{ID: id("a"), Host: personal.Pi, Level: personal.Disabled}},
			[]personal.ManagedSkill{{ID: id("a"), CheckoutRoot: "/checkout", DirectorySlug: "a"}}},
	} {
		t.Run(fmt.Sprintf("v%d", tc.version), func(t *testing.T) {
			l := testkit.New(t)
			raw := fmt.Sprintf(`{"schemaVersion":%d,%s%s}`, tc.version, common, tc.extra)
			testkit.Write(t, registryPath(l), raw)
			for range 2 {
				got, err := registry.New(l).Load()
				if err != nil {
					t.Fatal(err)
				}
				wantObservation := personal.Observation{CompletedAt: time.Date(2026, 8, 25, 0, 0, 0, 0, time.UTC),
					Succeeded: true, RemoteTipSHA: "abc123", CheckoutRoot: "/checkout", CommonDirID: "git-dir",
					NormalizedRemoteURL: source, Branch: "main", UpstreamRef: "origin/main"}
				if got.SchemaVersion != tc.version || !reflect.DeepEqual(got.ProjectRoots, []personal.RegisteredRoot{{Path: "/projects", AsFound: "/alias"}}) ||
					len(got.Originals) != 0 || len(got.Mappings) != 1 || got.Mappings["/copy"] != id("") ||
					len(got.Observations) != 1 || got.Observations["/checkout"] != wantObservation ||
					!reflect.DeepEqual(got.Claims, tc.claims) || !reflect.DeepEqual(got.Managed, tc.managed) ||
					len(got.IndexModes) != 0 || len(got.ProjectClaims) != 0 {
					t.Fatalf("旧登记读回错误 %#v", got)
				}
			}
			checkOnlyRegistry(t, registryPath(l), raw)
		})
	}
}

func TestReopenOriginalsAndTakeover(t *testing.T) {
	l := testkit.New(t)
	support := filepath.Dir(registryPath(l))
	repo := filepath.Join(support, "Sources", "97FC440B-5760-45BC-B13D-EC43B70090B3")
	selected := filepath.Join(repo, "skills", "sample")
	project := filepath.Join(support, "Sources", "project")
	local := filepath.Join(support, "TakeoverSources", "local")
	shared := filepath.Join(l.Home, ".agents", "skills", "local")
	journal := filepath.Join(support, "magpie-takeover-journal.json")
	files := map[string]string{
		filepath.Join(selected, "SKILL.md"):                                             "git original",
		filepath.Join(local, "SKILL.md"):                                                "# local\n",
		filepath.Join(local, "README.md"):                                               "notes",
		filepath.Join(local, ".hidden"):                                                 "hidden",
		filepath.Join(local, "resource.bin"):                                            "a\x00b",
		filepath.Join(l.Home, ".codex", "skills", "kitmesh-skill-index", "catalog.tsv"): "local\tentry",
		journal: `{"status":"completed","skills":[{"phase":"completed","skillName":"local"}]}`,
	}
	for path, text := range files {
		testkit.Write(t, path, text)
	}
	testkit.Repository(t, repo, "https://github.com/Owner/repo.git")
	head := testkit.Git(t, repo, "rev-parse", "HEAD")
	if err := os.MkdirAll(filepath.Dir(shared), 0755); err != nil {
		t.Fatal(err)
	}
	links := map[string]string{shared: local, filepath.Join(local, "guide"): "README.md"}
	for path, target := range links {
		if err := os.Symlink(target, path); err != nil {
			t.Fatal(err)
		}
	}
	quote := func(path string) string {
		b, err := json.Marshal(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	raw := fmt.Sprintf(`{"schemaVersion":3,"projectScanRoots":[
		{"canonicalPath":%[1]s,"asFoundPath":%[1]s,"localSkillDirectory":{"volume":42,"inode":18446744073709551610,"created":785001234.125}},
		{"canonicalPath":%[2]s,"asFoundPath":%[2]s},{"canonicalPath":%[3]s,"asFoundPath":%[3]s}],
		"sourceMappings":{},"checkoutObservations":{},
		"managedSkills":[{"skillSourceKey":%[1]s,"repositoryRelativePath":"","upstreamCheckoutCanonicalPath":%[1]s,"directorySlug":"local",
		"confirmedSharedLinks":[{"path":%[4]s,"device":-1,"inode":12,"creationSeconds":123,"creationNanoseconds":456}],
		"externalHandoff":{"host":"codex","entryPath":%[4]s,"distributor":"magpie","entryID":"original","stoppedAt":"2026-09-01T01:02:03Z"},
		"githubUpstream":{"repository":"Owner/repo","file":"gone/SKILL.md","revision":%[5]s,"historical":true,"matchesContent":false}}],
		"visibilityClaims":[{"skillSourceKey":%[1]s,"repositoryRelativePath":"","host":"antigravity","exposureLevel":"disabled","previousLevel":"indexed"}],
		"projectVisibilityClaims":[{"canonicalSkillPath":%[3]s,"host":"pi","exposureLevel":"manualOnly"}],
		"indexModes":{"codex":"catalog","pi":"cliTop5"}}`, quote(local), quote(selected), quote(project), quote(shared), quote(strings.TrimSpace(head)))
	testkit.Write(t, registryPath(l), raw)
	id := personal.SkillID{Source: personal.SourceKey(local)}
	root := func(p string) personal.RegisteredRoot {
		return personal.RegisteredRoot{Path: personal.CanonicalPath(p), AsFound: p}
	}
	want := personal.Records{
		SchemaVersion: 3, ProjectRoots: []personal.RegisteredRoot{root(project)},
		Originals: []personal.Original{
			{RegisteredRoot: root(local), Anchor: &personal.DirectoryAnchor{Volume: 42, Inode: 18446744073709551610, Created: 785001234.125}},
			{RegisteredRoot: root(selected)},
		},
		Mappings: map[personal.CanonicalPath]personal.SkillID{}, Observations: map[personal.CanonicalPath]personal.Observation{},
		Managed: []personal.ManagedSkill{{ID: id, CheckoutRoot: personal.CanonicalPath(local), DirectorySlug: "local",
			SharedLinks: []personal.SharedLink{{Path: shared, Device: -1, Inode: 12, CreationSeconds: 123, CreationNanoseconds: 456}},
			Handoff:     &personal.Handoff{Host: personal.Codex, EntryPath: shared, Distributor: "magpie", EntryID: "original", StoppedAt: time.Date(2026, 9, 1, 1, 2, 3, 0, time.UTC)},
			Upstream:    &personal.Upstream{Repository: "Owner/repo", File: "gone/SKILL.md", Revision: strings.TrimSpace(head), Historical: true, MatchesContent: false},
		}},
		Claims:        []personal.Claim{{ID: id, Host: personal.Antigravity, Level: personal.Disabled, PreviousLevel: personal.Indexed}},
		ProjectClaims: []personal.ProjectClaim{{Path: personal.CanonicalPath(project), Host: personal.Pi, Level: personal.ManualOnly}},
		IndexModes:    map[personal.Host]string{personal.Codex: "catalog", personal.Pi: "cliTop5"},
	}
	alias := filepath.Join(l.Home, "config")
	if err := os.Symlink(l.ConfigDir, alias); err != nil {
		t.Fatal(err)
	}
	for _, config := range []string{l.ConfigDir, alias} {
		got, err := registry.New(personal.Locations{ConfigDir: config, Home: l.Home}).Load()
		if err != nil || !reflect.DeepEqual(got, want) {
			t.Fatalf("原件或接管证据不符 %#v，%v", got, err)
		}
	}
	checkFile(t, registryPath(l), raw)
	for path, text := range files {
		checkFile(t, path, text)
	}
	for path, target := range links {
		if got, err := os.Readlink(path); err != nil || got != target {
			t.Fatalf("链接 %s 变为 %q，%v", path, got, err)
		}
	}
	if testkit.Git(t, repo, "rev-parse", "HEAD") != head || testkit.Git(t, repo, "status", "--porcelain") != "" {
		t.Fatal("工作树或提交改变")
	}
}

func TestRecoveryAndReload(t *testing.T) {
	for _, tc := range []struct {
		name, raw string
		reason    registry.Reason
	}{
		{"corrupt", "{", registry.Corrupt},
		{"future", `{"schemaVersion":4,"projectScanRoots":true}`, registry.FutureVersion},
		{"permission", minimal, registry.Unreadable},
	} {
		t.Run(tc.name, func(t *testing.T) {
			l := testkit.New(t)
			path := registryPath(l)
			testkit.Write(t, path, tc.raw)
			r := registry.New(l)
			if tc.reason == registry.Unreadable {
				if runtime.GOOS == "windows" || os.Geteuid() == 0 {
					t.Skip("当前用户不受 POSIX 读权限限制")
				}
				if err := os.Chmod(path, 0); err != nil {
					t.Fatal(err)
				}
			}
			got, err := r.Load()
			var failure *registry.LoadError
			if !errors.As(err, &failure) || failure.Path != path || failure.Reason != tc.reason || !reflect.DeepEqual(got, personal.Records{}) {
				t.Fatalf("受限恢复错误 %#v，%v", got, err)
			}
			if tc.reason == registry.Unreadable {
				if !errors.Is(err, fs.ErrPermission) {
					t.Fatal(err)
				}
				if err := os.Chmod(path, 0600); err != nil {
					t.Fatal(err)
				}
			}
			checkOnlyRegistry(t, path, tc.raw)
			testkit.Write(t, path, minimal)
			if got, err := r.Load(); err != nil || got.SchemaVersion != 3 {
				t.Fatalf("恢复后得到 %#v，%v", got, err)
			}
		})
	}
}

func TestCorruptRecords(t *testing.T) {
	const legacy = `{"schemaVersion":2,` + common + `,"visibilityClaims":[{"skillSourceKey":"/repo","repositoryRelativePath":"","host":"codex","exposureLevel":"nameOnly"}]}`
	const claim = `{"skillSourceKey":"/repo","repositoryRelativePath":"","host":"pi","exposureLevel":"direct"}`
	with := func(extra string) string { return strings.TrimSuffix(minimal, "}") + "," + extra + "}" }
	for name, raw := range map[string]string{
		"decimalVersion":      strings.Replace(minimal, "3", "3.0", 1),
		"missingManaged":      `{"schemaVersion":3,` + common + `,"visibilityClaims":[]}`,
		"missingV2Claims":     `{"schemaVersion":2,` + common + `}`,
		"v2CodexNameOnly":     legacy,
		"v2Pi":                strings.Replace(legacy, "codex", "pi", 1),
		"tipOnFailure":        `{"schemaVersion":1,` + strings.Replace(common, "success", "failure", 1) + `}`,
		"missingRelativePath": `{"schemaVersion":1,` + strings.Replace(common, `,"repositoryRelativePath":""`, "", 1) + `}`,
		"unnormalizedSource":  `{"schemaVersion":1,` + strings.Replace(common, "github.com", "https://github.com", 1) + `}`,
		"duplicateClaim":      strings.Replace(minimal, `"visibilityClaims":[]`, `"visibilityClaims":[`+claim+","+claim+"]", 1),
		"previousOnDirect":    strings.Replace(minimal, `"visibilityClaims":[]`, `"visibilityClaims":[`+strings.TrimSuffix(claim, "}")+`,"previousLevel":"indexed"}]`, 1),
		"projectHost":         with(`"projectVisibilityClaims":[{"canonicalSkillPath":"/a","host":"codex","exposureLevel":"indexed"}]`),
		"nullModes":           with(`"indexModes":null`),
		"unknownMode":         with(`"indexModes":{"pi":"other"}`),
		"incompleteAnchor":    strings.Replace(minimal, `"projectScanRoots":[]`, `"projectScanRoots":[{"canonicalPath":"/a","asFoundPath":"/a","localSkillDirectory":{"inode":1}}]`, 1),
	} {
		t.Run(name, func(t *testing.T) {
			l := testkit.New(t)
			testkit.Write(t, registryPath(l), raw)
			_, err := registry.New(l).Load()
			var failure *registry.LoadError
			if !errors.As(err, &failure) || failure.Reason != registry.Corrupt {
				t.Fatalf("应拒绝损坏登记，得到 %v", err)
			}
			checkOnlyRegistry(t, registryPath(l), raw)
		})
	}
}
