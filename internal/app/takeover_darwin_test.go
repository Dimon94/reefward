package app_test

import (
	"os"
	"path/filepath"
	"slices"
	"syscall"
	"testing"
	"time"

	"github.com/Dimon94/kitmesh/internal/app"
	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

func TestS8TakeoverDirectoryCase(t *testing.T) {
	for _, scenario := range []string{"codex", "claude", "history"} {
		t.Run(scenario, func(t *testing.T) {
			l := testkit.New(t)
			dir := filepath.Join(support(l), "TakeoverSources/launch")
			body := skill("launch") + "原件"
			testkit.Write(t, filepath.Join(dir, "SKILL.md"), body)
			renamed := filepath.Join(filepath.Dir(dir), "Launch")
			if _, err := os.Stat(renamed); os.IsNotExist(err) {
				t.Skip("此卷区分大小写")
			}
			var stat syscall.Stat_t
			if err := syscall.Stat(dir, &stat); err != nil {
				t.Fatal(err)
			}
			epoch := time.Date(2001, 1, 1, 0, 0, 0, 0, time.UTC)
			created := time.Unix(stat.Birthtimespec.Sec, stat.Birthtimespec.Nsec).Sub(epoch).Seconds()
			anchor := map[string]any{"volume": stat.Dev, "inode": stat.Ino, "created": created}
			doc := registration(3)
			doc["projectScanRoots"] = []any{map[string]any{"canonicalPath": dir, "asFoundPath": dir, "localSkillDirectory": anchor}}
			doc["managedSkills"] = []any{map[string]string{"skillSourceKey": dir, "repositoryRelativePath": "", "upstreamCheckoutCanonicalPath": dir, "directorySlug": "launch"}}
			writeJSON(t, filepath.Join(support(l), "registry.json"), doc)

			if scenario == "history" {
				repo := filepath.Join(support(l), "GitHubHistory/Shared/skills")
				testkit.Write(t, filepath.Join(repo, "launch/SKILL.md"), body)
				testkit.Repository(t, repo, "https://github.com/Shared/skills.git")
				renamed = filepath.Join(support(l), "takeoversources/launch")
				if err := os.Rename(filepath.Dir(dir), filepath.Dir(renamed)); err != nil {
					t.Fatal(err)
				}
			} else {
				dest := filepath.Join(l.Home, "."+scenario, "skills/launch")
				testkit.Write(t, filepath.Join(dest, "SKILL.md"), skill("launch")+"投影")
				writeJSON(t, filepath.Join(dest, ".kitmesh-managed.json"), map[string]any{
					"schemaVersion": 1, "kind": "skill-projection", "host": scenario, "skillSourceKey": dir,
					"repositoryRelativePath": "", "upstreamCheckoutCanonicalPath": dir,
				})
				if err := os.Rename(dir, renamed); err != nil {
					t.Fatal(err)
				}
			}

			a := app.Open(l)
			a.Search("launch")
			m := a.Model()
			if m.Library.Count != 1 || len(m.Issues) != 0 {
				t.Fatalf("改名后应保留一个技能 %+v %+v", m.Library, m.Issues)
			}
			a.Read(m.Library.Groups[0].Rows[0].RowID, "")
			r := a.Model().Reader
			if r.Err != nil || r.ID.Source != p.SourceKey(dir) || r.Path != filepath.Join(renamed, "SKILL.md") || r.Text != body {
				t.Fatal(r)
			}
			if scenario == "history" {
				if len(r.Installations) != 0 || r.Repository != "Shared/skills" || r.Upstream == nil || r.Upstream.File != "launch/SKILL.md" {
					t.Fatalf("零安装原件未关联唯一历史 %+v", r)
				}
			} else if len(r.Installations) != 1 || !slices.Equal(r.Installations[0].Hosts, []p.Host{p.Host(scenario)}) || r.Installations[0].AsFound != filepath.Join(l.Home, "."+scenario, "skills/launch") {
				t.Fatal(r.Installations)
			}
		})
	}
}
