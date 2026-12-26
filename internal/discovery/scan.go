package discovery

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/Dimon94/kitmesh/internal/personal"
)

var (
	_ personal.Roots    = Roots
	_ personal.Scan     = Scan
	_ personal.ReadText = ReadText
)

func Roots(home string) personal.PersonalRoots {
	return personal.PersonalRoots{
		{Path: filepath.Join(home, ".claude/skills"), Hosts: []personal.Host{personal.Claude}},
		{Path: filepath.Join(home, ".codex/skills"), Hosts: []personal.Host{personal.Codex}},
		{Path: filepath.Join(home, ".pi/agent/skills"), Hosts: []personal.Host{personal.Pi}},
		{Path: filepath.Join(home, ".gemini/config/skills"), Hosts: []personal.Host{personal.Antigravity}},
		{Path: filepath.Join(home, ".agents/skills"), Hosts: []personal.Host{personal.Codex, personal.Pi, personal.Antigravity}},
	}
}

type scan struct {
	personal.ScanResult
	worktrees map[string]bool
}

// Scan 按个人根分别去重。登记原件只读所选目录，投影标记不扩大扫描范围。
// 默认根缺失只记入 Roots。存在问题时，有可读入口为 Partial，否则为 Failed。
func Scan(roots personal.PersonalRoots, originals []personal.Original) personal.ScanResult {
	s := scan{worktrees: make(map[string]bool)}
	readable := false
	for _, root := range roots {
		info, err := os.Lstat(root.Path)
		missing := errors.Is(err, os.ErrNotExist)
		s.Roots = append(s.Roots, personal.RootReport{Path: root.Path, Missing: missing})
		if missing {
			continue
		}
		if err != nil {
			s.issue(root.Path, err.Error())
			continue
		}
		r := rootScan{scan: &s, root: root, seen: make(map[personal.FileID]bool)}
		if r.visit(root.Path, info.Mode(), "") {
			readable = true
		}
	}
	for _, original := range originals {
		if s.original(original) {
			readable = true
		}
	}
	switch {
	case len(s.Issues) == 0:
		s.Outcome = personal.Complete
	case readable:
		s.Outcome = personal.Partial
	default:
		s.Outcome = personal.Failed
	}
	return s.ScanResult
}

func (s *scan) issue(path, reason string) {
	s.Issues = append(s.Issues, personal.Issue{Path: path, Reason: reason})
}

type rootScan struct {
	*scan
	root personal.PersonalRoot
	seen map[personal.FileID]bool
}

func (r *rootScan) visit(path string, mode os.FileMode, link string) bool {
	if mode&os.ModeSymlink != 0 {
		target, err := os.Readlink(path)
		if err != nil {
			r.issue(path, err.Error())
			return false
		}
		link = target
		info, err := os.Stat(path)
		if err != nil {
			r.issue(path, "软链接无法解析，请检查目标后重新扫描。"+err.Error())
			return false
		}
		mode = info.Mode()
	}
	if !mode.IsDir() {
		if path == r.root.Path {
			r.issue(path, "个人技能根不是目录。请恢复目录后重新扫描。")
		}
		return false
	}
	dir, err := filepath.EvalSymlinks(path)
	if err != nil {
		r.issue(path, err.Error())
		return false
	}
	id, err := physicalID(dir, nil)
	if err != nil {
		r.issue(path, err.Error())
		return false
	}
	if r.seen[id] {
		return false
	}
	r.seen[id] = true
	children, err := os.ReadDir(dir)
	if err != nil {
		r.issue(path, "目录不可读，请检查权限后重新扫描。"+err.Error())
		return false
	}
	var skill, repository bool
	var projection *personal.Projection
	for _, child := range children {
		switch child.Name() {
		case markerName:
			projection, err = readMarker(dir, filepath.Base(path))
			if err != nil {
				r.issue(filepath.Join(path, markerName), err.Error())
				return false
			}
			if projection == nil {
				return true
			}
		case "SKILL.md":
			skill = true
		case ".git":
			repository = true
		}
	}
	if repository {
		r.recordWorktree(dir)
	}
	if skill || projection != nil {
		r.addSkill(personal.Entry{
			Root: r.root.Path, Hosts: r.root.Hosts, AsFound: path, Dir: personal.CanonicalPath(dir),
			DirectoryID: id, LinkTarget: link, Projection: projection,
		})
		return true
	}
	for _, child := range children {
		if child.Name() != ".git" && (child.IsDir() || child.Type()&os.ModeSymlink != 0) {
			r.visit(filepath.Join(path, child.Name()), child.Type(), link)
		}
	}
	return true
}

func (s *scan) original(original personal.Original) bool {
	dir := string(original.Path)
	canonical, err := filepath.EvalSymlinks(dir)
	if err != nil {
		s.issue(dir, err.Error())
		return false
	}
	if canonical != dir {
		s.issue(dir, "登记路径已改指其他目录。请恢复原件后重新扫描。")
		return false
	}
	found := original.AsFound
	if found == "" {
		found = dir
	}
	id, err := physicalID(dir, original.Anchor)
	if err != nil {
		s.issue(found, err.Error())
		return false
	}
	return s.addSkill(personal.Entry{Root: dir, AsFound: found, Dir: original.Path, DirectoryID: id, Original: true})
}

func (s *scan) addSkill(entry personal.Entry) bool {
	dir := string(entry.Dir)
	var err error
	md := filepath.Join(dir, "SKILL.md")
	entry.Name, entry.Description, err = metadata(md)
	if err != nil {
		s.issue(filepath.Join(entry.AsFound, "SKILL.md"), err.Error())
		return false
	}
	if entry.Name == "" {
		entry.Name = filepath.Base(entry.AsFound)
	}
	entry.MarkdownID, err = physicalID(md, nil)
	if err != nil {
		s.issue(filepath.Join(entry.AsFound, "SKILL.md"), err.Error())
		return false
	}
	if entry.Projection == nil {
		entry.WorktreeRoot, err = s.nearestWorktree(dir)
		if err != nil {
			s.issue(entry.AsFound, err.Error())
		} else if entry.WorktreeRoot == "" {
			entry.Fingerprint, err = fingerprint(dir)
			if err != nil {
				var pathErr *os.PathError
				path := entry.AsFound
				if errors.As(err, &pathErr) {
					path = entry.AsFound + strings.TrimPrefix(pathErr.Path, dir)
				}
				s.issue(path, "内容读取不完整，无法计算目录指纹。请检查文件后重新扫描。"+err.Error())
			}
		}
	}
	s.Entries = append(s.Entries, entry)
	return true
}

func (s *scan) nearestWorktree(dir string) (personal.CanonicalPath, error) {
	for {
		if s.worktrees[dir] {
			return personal.CanonicalPath(dir), nil
		}
		_, err := os.Stat(filepath.Join(dir, ".git"))
		if err == nil {
			s.recordWorktree(dir)
			return personal.CanonicalPath(dir), nil
		}
		if !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", nil
		}
		dir = parent
	}
}

func (s *scan) recordWorktree(dir string) {
	if s.worktrees[dir] {
		return
	}
	s.worktrees[dir] = true
	cmd := exec.Command("git", "config", "--local", "--get", "remote.origin.url")
	cmd.Dir = dir
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "GIT_CONFIG_GLOBAL=" + os.DevNull, "GIT_CONFIG_NOSYSTEM=1"}
	out, err := cmd.Output()
	var exit *exec.ExitError
	if err != nil && !(errors.As(err, &exit) && exit.ExitCode() == 1) {
		s.issue(dir, fmt.Sprintf("本地 Git 来源读取失败。请检查工作树后重新扫描。%v", err))
	}
	s.Worktrees = append(s.Worktrees, personal.Worktree{Root: personal.CanonicalPath(dir), Origin: strings.TrimSpace(string(out))})
}
