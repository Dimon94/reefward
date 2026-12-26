package personal

import "time"

// ConfigDir 是系统用户配置目录，尚未拼接 com.dimon.kitmesh。
type Locations struct {
	Home      string
	ConfigDir string
}

type CanonicalPath string
type SourceKey string
type Host string

const (
	Claude      Host = "claude"
	Codex       Host = "codex"
	Pi          Host = "pi"
	Antigravity Host = "antigravity"
)

type SkillID struct {
	Source      SourceKey
	RelativeDir string
}

type Checkout struct {
	Source SourceKey
	Root   CanonicalPath
}

type Registry interface {
	Load() (Records, error)
}

// Records 是按来源版本校验后的只读值。磁盘格式与缺省值归 Registry。
type Records struct {
	SchemaVersion int
	ProjectRoots  []RegisteredRoot
	Originals     []Original
	Mappings      map[CanonicalPath]SkillID
	Observations  map[CanonicalPath]Observation
	Managed       []ManagedSkill
	Claims        []Claim
	ProjectClaims []ProjectClaim
	IndexModes    map[Host]string
}

type RegisteredRoot struct {
	AsFound string
	Path    CanonicalPath
}

type Original struct {
	RegisteredRoot
	Anchor *DirectoryAnchor
}

// Created 保留旧登记中相对 2001-01-01 UTC 的秒数。
type DirectoryAnchor struct {
	Volume, Inode uint64
	Created       float64
}

type Observation struct {
	CompletedAt         time.Time
	Succeeded           bool
	RemoteTipSHA        string
	CheckoutRoot        CanonicalPath
	CommonDirID         string
	NormalizedRemoteURL string
	Branch              string
	UpstreamRef         string
}

type ManagedSkill struct {
	ID            SkillID
	CheckoutRoot  CanonicalPath
	DirectorySlug string
	SharedLinks   []SharedLink
	Handoff       *Handoff
	Upstream      *Upstream
}

type SharedLink struct {
	Path                string
	Device              int32
	Inode               uint64
	CreationSeconds     int64
	CreationNanoseconds int
}

type Handoff struct {
	Host        Host
	EntryPath   string
	Distributor string
	EntryID     string
	StoppedAt   time.Time
}

type Upstream struct {
	Repository, File, Revision string
	Historical, MatchesContent bool
}

type ExposureLevel string

const (
	Direct     ExposureLevel = "direct"
	Indexed    ExposureLevel = "indexed"
	ManualOnly ExposureLevel = "manualOnly"
	Disabled   ExposureLevel = "disabled"
)

type Claim struct {
	ID                   SkillID
	Host                 Host
	Level, PreviousLevel ExposureLevel
}

type ProjectClaim struct {
	Path  CanonicalPath
	Host  Host
	Level ExposureLevel
}
