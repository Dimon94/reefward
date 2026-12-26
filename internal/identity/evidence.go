package identity

import (
	"encoding/json"
	"errors"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/Dimon94/kitmesh/internal/pathmatch"
	p "github.com/Dimon94/kitmesh/internal/personal"
)

var _ p.ReadEvidence = ReadEvidence

type magpieSource struct {
	Kind, Repo, Path string
}

type journalEntry struct {
	Phase                                             string
	OriginalSourcePath, RelocatedSourcePath           p.CanonicalPath
	ManagedSourceKey                                  p.SourceKey
	ManagedRelativePath, GithubRepository, GithubFile string
}

func readJSON[T any](file string, issues *[]p.Issue) T {
	var result T
	data, err := os.ReadFile(file)
	if errors.Is(err, os.ErrNotExist) {
		return result
	}
	if err == nil {
		err = json.Unmarshal(data, &result)
	}
	if err != nil {
		*issues = append(*issues, p.Issue{Path: file, Reason: "无法读取本地来源记录，请核对文件格式和权限后重新扫描。" + err.Error()})
		var empty T
		return empty
	}
	return result
}

type scannedPaths map[p.CanonicalPath]bool

func (dirs scannedPaths) match(recorded p.CanonicalPath) p.CanonicalPath {
	if dirs[recorded] {
		return recorded
	}
	for dir := range dirs {
		if pathmatch.Directory(string(recorded), string(dir)) {
			return dir
		}
	}
	return recorded
}

func magpieAssociations(home string, dirs scannedPaths, issues *[]p.Issue) map[p.CanonicalPath]p.Upstream {
	root := filepath.Join(home, ".config", "magpie")
	type manifest struct {
		Skills []struct {
			Name           string
			Source, Shared *magpieSource
		}
	}
	library := readJSON[manifest](filepath.Join(root, "library.json"), issues)
	links := make(map[p.CanonicalPath]p.Upstream)
	for _, skill := range library.Skills {
		source := skill.Source
		if source == nil {
			source = skill.Shared
		}
		if source == nil || source.Kind != "github" || !validRepository(source.Repo) || !filepath.IsLocal(skill.Name) {
			continue
		}
		dir := filepath.Join(root, "library", "skills", skill.Name)
		links[dirs.match(p.CanonicalPath(dir))] = p.Upstream{Repository: source.Repo, File: path.Join(source.Path, "SKILL.md")}
	}
	return links
}

func validRepository(name string) bool {
	owner, repo, ok := strings.Cut(name, "/")
	return ok && owner != "" && repo != "" && !strings.Contains(repo, "/") && !strings.ContainsAny(name, ":\\ \t\n")
}

// ReadEvidence 只读取登记副本的正文。进度和旧库里的路径只用于关联，不能扩大读取范围。
func ReadEvidence(locations p.Locations, scan p.ScanResult, records p.Records) p.LocalEvidence {
	app := filepath.Join(locations.ConfigDir, "com.dimon.kitmesh")
	e := p.LocalEvidence{History: make(map[p.CanonicalPath][]p.Upstream)}
	journal := readJSON[struct{ Skills []journalEntry }](filepath.Join(app, "magpie-takeover-journal.json"), &e.Issues)
	roots := make(map[p.CanonicalPath]p.SourceKey)
	for _, tree := range scan.Worktrees {
		roots[tree.Root] = sourceKey(tree)
	}
	dirs := make(scannedPaths, len(scan.Entries))
	originals := make(map[p.CanonicalPath]p.SkillID)
	for _, entry := range scan.Entries {
		dirs[entry.Dir] = true
		if entry.Original {
			originals[entry.Dir] = skillID(entry, roots)
		}
	}
	e.Associations = magpieAssociations(locations.Home, dirs, &e.Issues)
	copies := make(map[p.CanonicalPath]bool)
	for _, item := range journal.Skills {
		copyDir, original := item.RelocatedSourcePath, item.OriginalSourcePath
		if item.Phase != "completed" || copyDir == "" || original == "" {
			continue
		}
		id := p.SkillID{Source: item.ManagedSourceKey, RelativeDir: item.ManagedRelativePath}
		if id.Source == "" {
			id.Source = p.SourceKey(copyDir)
		}
		copyDir, original = dirs.match(copyDir), dirs.match(original)
		e.Completed = append(e.Completed, p.Takeover{Original: original, Copy: copyDir, ID: id})
		if originals[copyDir] != id {
			continue
		}
		copies[copyDir] = true
		link := e.Associations[original]
		if item.GithubRepository != "" {
			link = p.Upstream{Repository: item.GithubRepository, File: item.GithubFile}
		}
		if validRepository(link.Repository) && link.File != "" {
			e.Associations[copyDir] = link
		}
	}
	for _, m := range records.Managed {
		dir := dirs.match(m.CheckoutRoot)
		if m.ID.Source != p.SourceKey(m.CheckoutRoot) || m.ID.RelativeDir != "" || originals[dir] != m.ID {
			continue
		}
		if m.Upstream != nil {
			e.Associations[dir] = *m.Upstream
		}
		if filepath.Dir(string(m.CheckoutRoot)) == filepath.Join(app, "TakeoverSources") {
			copies[dir] = true
		}
	}
	bodies := make(map[p.CanonicalPath]string)
	for _, entry := range scan.Entries {
		if !entry.Original || !copies[entry.Dir] {
			continue
		}
		dir := string(entry.Dir)
		hash, err := blobID(dir)
		if err != nil {
			e.Issues = append(e.Issues, p.Issue{Path: filepath.Join(dir, "SKILL.md"), Reason: err.Error()})
			continue
		}
		bodies[entry.Dir] = hash
	}
	if len(bodies) > 0 {
		readHistory(filepath.Join(app, "GitHubHistory"), scan.Worktrees, bodies, &e)
	}
	return e
}
