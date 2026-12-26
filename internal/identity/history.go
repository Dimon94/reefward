package identity

import (
	"crypto/sha1"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strings"

	p "github.com/Dimon94/kitmesh/internal/personal"
)

func blobID(dir string) (string, error) {
	file, err := os.OpenInRoot(dir, "SKILL.md")
	if err != nil {
		return "", err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	h := sha1.New()
	fmt.Fprintf(h, "blob %d\x00", info.Size())
	_, err = io.Copy(h, file)
	return fmt.Sprintf("%x", h.Sum(nil)), err
}

type repository struct{ dir, name string }

func (r repository) git(args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = r.dir
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "GIT_CONFIG_GLOBAL=" + os.DevNull, "GIT_CONFIG_NOSYSTEM=1",
		"GIT_ALLOW_PROTOCOL=", "GIT_NO_LAZY_FETCH=1", "GIT_OPTIONAL_LOCKS=0", "GIT_TERMINAL_PROMPT=0"}
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("git %s：%w", args[0], err)
	}
	return string(out), nil
}

type version struct{ blob, revision string }
type fileHistory struct {
	current, last version
	revisions     map[string]string
	renamed       map[string]bool
}

func (r repository) history() (map[string]*fileHistory, error) {
	ref, err := r.git("for-each-ref", "--format=%(objectname)", "refs/kitmesh/upstream")
	if err != nil {
		return nil, err
	}
	if ref == "" {
		ref, err = r.git("rev-parse", "--verify", "HEAD")
		if err != nil {
			return nil, err
		}
	}
	head := strings.TrimSpace(ref)
	tree, err := r.git("ls-tree", "-rz", head)
	if err != nil {
		return nil, err
	}
	log, err := r.git("log", "--format=%H", "--raw", "--no-abbrev", "--find-renames=100%", "--no-ext-diff", "--no-textconv", "-z", head, "--", "*/SKILL.md", "SKILL.md")
	if err != nil {
		return nil, err
	}
	files := make(map[string]*fileHistory)
	file := func(name string) *fileHistory {
		if files[name] == nil {
			files[name] = &fileHistory{revisions: make(map[string]string), renamed: make(map[string]bool)}
		}
		return files[name]
	}
	for line := range strings.SplitSeq(tree, "\x00") {
		metadata, name, _ := strings.Cut(line, "\t")
		if strings.HasPrefix(metadata, "100") && path.Base(name) == "SKILL.md" {
			file(name).current = version{strings.Fields(metadata)[2], head}
		}
	}
	// --raw -z 把元数据和路径分别以 NUL 分隔，改名记录还包含原路径。
	fields := strings.Split(log, "\x00")
	var revision string
	for i := 0; i < len(fields); i++ {
		line := strings.TrimPrefix(fields[i], "\n")
		if !strings.HasPrefix(line, ":") {
			revision = line
			continue
		}
		meta := strings.Fields(line)
		i++
		name := fields[i]
		blob := meta[3]
		if meta[4] == "R100" {
			file(name).renamed[blob] = true
			i++
			name = fields[i]
		}
		if !strings.HasPrefix(meta[1], "100") {
			continue
		}
		f := file(name)
		if f.last.revision == "" {
			f.last = version{blob, revision}
		}
		if f.revisions[blob] == "" {
			f.revisions[blob] = revision
		}
	}
	return files, nil
}

func (f *fileHistory) link(repo, name, hash string) p.Upstream {
	v := f.current
	if v.revision == "" {
		v = f.last
		if revision := f.revisions[hash]; revision != "" {
			v = version{hash, revision}
		}
	}
	return p.Upstream{Repository: repo, File: name, Revision: v.revision, Historical: f.current.revision == "", MatchesContent: v.blob == hash}
}

func repositories(cache string, trees []p.Worktree, issues *[]p.Issue) []repository {
	var repos []repository
	owners, err := os.ReadDir(cache)
	if err != nil && !os.IsNotExist(err) {
		*issues = append(*issues, p.Issue{Path: cache, Reason: err.Error()})
	}
	for _, owner := range owners {
		if !owner.IsDir() {
			continue
		}
		dir := filepath.Join(cache, owner.Name())
		entries, err := os.ReadDir(dir)
		if err != nil {
			*issues = append(*issues, p.Issue{Path: dir, Reason: err.Error()})
			continue
		}
		for _, entry := range entries {
			if !entry.IsDir() {
				continue
			}
			r := repository{filepath.Join(dir, entry.Name()), owner.Name() + "/" + entry.Name()}
			origin, err := r.git("config", "--local", "--get", "remote.origin.url")
			if err != nil || sourceKey(p.Worktree{Origin: origin}) != p.SourceKey("github.com/"+r.name) {
				*issues = append(*issues, p.Issue{Path: r.dir, Reason: "无法核实历史仓库的来源，请核对 origin 后重新扫描。"})
				continue
			}
			repos = append(repos, r)
		}
	}
	for _, tree := range trees {
		if name, ok := strings.CutPrefix(string(sourceKey(tree)), "github.com/"); ok && validRepository(name) {
			repos = append(repos, repository{string(tree.Root), name})
		}
	}
	return repos
}

func readHistory(cache string, trees []p.Worktree, bodies map[p.CanonicalPath]string, e *p.LocalEvidence) {
	start := len(e.Issues)
	repos := repositories(cache, trees, &e.Issues)
	known := make(map[string]map[string]*fileHistory)
	for _, r := range repos {
		files, err := r.history()
		if err != nil {
			e.Issues = append(e.Issues, p.Issue{Path: r.dir, Reason: "无法读取本地历史，请检查仓库后重新扫描。" + err.Error()})
			continue
		}
		if known[r.name] == nil {
			known[r.name] = files
			continue
		}
		for name, other := range files {
			f := known[r.name][name]
			if f == nil {
				known[r.name][name] = other
				continue
			}
			for hash, revision := range other.revisions {
				if f.revisions[hash] == "" {
					f.revisions[hash] = revision
				}
			}
		}
	}
	for dir, hash := range bodies {
		if link, explicit := e.Associations[dir]; explicit {
			if f := known[link.Repository][link.File]; f != nil {
				e.Associations[dir] = f.link(link.Repository, link.File, hash)
			}
		} else if len(e.Issues) == start {
			e.History[dir] = candidates(known, hash)
		}
	}
}

func candidates(known map[string]map[string]*fileHistory, hash string) []p.Upstream {
	var matches []p.Upstream
	for repo, files := range known {
		var live, deleted []p.Upstream
		for file, f := range files {
			if f.revisions[hash] == "" && f.current.blob != hash {
				continue
			}
			link := f.link(repo, file, hash)
			if !link.Historical {
				live = append(live, link)
			} else if !f.renamed[hash] {
				deleted = append(deleted, link)
			}
		}
		if len(live) == 0 {
			matches = append(matches, deleted...)
			continue
		}
		if len(live) > 1 {
			var mirror *p.Upstream
			blob := files[live[0].File].current.blob
			for _, link := range live {
				if files[link.File].current.blob != blob {
					mirror = nil
					break
				}
				if link.File == "SKILL.md" {
					mirror = &link
				}
			}
			if mirror != nil {
				live = []p.Upstream{*mirror}
			}
		}
		matches = append(matches, live...)
	}
	return matches
}
