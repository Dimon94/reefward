package personal

type Resolve func(scan ScanResult, records Records, evidence LocalEvidence) Catalog

// ReadEvidence 在 Resolve 前读取本地证据。只有完成的交接才进入 Completed。
type ReadEvidence func(locations Locations, scan ScanResult, records Records) LocalEvidence

type LocalEvidence struct {
	Completed    []Takeover
	Associations map[CanonicalPath]Upstream
	History      map[CanonicalPath][]Upstream
	Issues       []Issue
}

type Takeover struct {
	Original CanonicalPath
	Copy     CanonicalPath
	ID       SkillID
}

type RowID string

type Catalog struct {
	Skills        []Skill
	Unattributed  []Row
	Installations []Installation
	Checkouts     []Checkout
	Mappings      map[CanonicalPath]MappingResult
}

type Skill struct {
	Row
	ID        SkillID
	Checkouts []Checkout
}

// Dir 是本行的实际阅读目标，不能用展示名反查。
type Row struct {
	RowID             RowID
	Dir               CanonicalPath
	DirectoryID       FileID
	Name, Description string
	Upstream          *Upstream
}

type Installation struct {
	RowID         RowID
	Root, AsFound string
	Dir           CanonicalPath
	Hosts         []Host
}

type MappingState string

const (
	Valid      MappingState = "valid"
	Invalid    MappingState = "invalid"
	Unverified MappingState = "unverified"
)

type MappingResult struct {
	Target SkillID
	State  MappingState
	Reason string
}
