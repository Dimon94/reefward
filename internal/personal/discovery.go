package personal

type PersonalRoots []PersonalRoot

type PersonalRoot struct {
	Path  string
	Hosts []Host
}

type Roots func(home string) PersonalRoots
type Scan func(roots PersonalRoots, originals []Original) ScanResult
type ReadText func(dir CanonicalPath, name string) (Document, error)

type ScanOutcome string

const (
	Complete ScanOutcome = "complete"
	Partial  ScanOutcome = "partial"
	Failed   ScanOutcome = "failed"
)

type ScanResult struct {
	Outcome   ScanOutcome
	Roots     []RootReport
	Entries   []Entry
	Worktrees []Worktree
	Issues    []Issue
}

type RootReport struct {
	Path    string
	Missing bool
}

type Issue struct {
	Path   string
	Reason string
}

// FileID 只比较物理对象。不同路径的硬链接可以共用一个 FileID。
type FileID string

type Entry struct {
	Root                    string
	AsFound                 string
	Dir                     CanonicalPath
	DirectoryID, MarkdownID FileID
	Hosts                   []Host
	Original                bool
	Name, Description       string
	WorktreeRoot            CanonicalPath
	LinkTarget              string
	Projection              *Projection
	// 空值表示没有完整目录指纹，不能据此合并安装。
	Fingerprint string
}

type Projection struct {
	ID           SkillID
	CheckoutRoot CanonicalPath
	Host         Host
}

type Worktree struct {
	Root   CanonicalPath
	Origin string
}

type Document struct {
	Path  string
	Text  string
	Files []string
}
