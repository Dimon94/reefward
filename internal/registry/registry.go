package registry

import (
	"encoding/json/v2"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/Dimon94/kitmesh/internal/personal"
)

type Registry struct {
	path string
}

var _ personal.Registry = (*Registry)(nil)

func New(locations personal.Locations) *Registry {
	return &Registry{path: filepath.Join(locations.ConfigDir, "com.dimon.kitmesh", "registry.json")}
}

type Reason string

const (
	Corrupt       Reason = "corrupt"
	Unreadable    Reason = "unreadable"
	FutureVersion Reason = "unknownFutureVersion"
)

type LoadError struct {
	Path   string
	Reason Reason
	Err    error
}

func (e *LoadError) Unwrap() error { return e.Err }

func (e *LoadError) Error() string {
	switch e.Reason {
	case FutureVersion:
		return "登记版本过高，请升级 KitMesh 后重新扫描。文件位置为 " + e.Path
	case Unreadable:
		return "无法读取登记，请检查文件和读取权限后重新扫描。文件位置为 " + e.Path
	default:
		return "登记已损坏，请修复文件后重新扫描。文件位置为 " + e.Path
	}
}

// Load 每次读取当前文件。保留来源版本，只在内存中转换旧档位。受限恢复时不返回部分记录。
func (r *Registry) Load() (personal.Records, error) {
	data, err := os.ReadFile(r.path)
	if errors.Is(err, fs.ErrNotExist) {
		return personal.Records{}, nil
	}
	if err != nil {
		return personal.Records{}, &LoadError{r.path, Unreadable, err}
	}

	var header struct {
		Version int `json:"schemaVersion"`
	}
	if err := json.Unmarshal(data, &header); err != nil {
		return personal.Records{}, &LoadError{r.path, Corrupt, err}
	}
	if header.Version > 3 {
		return personal.Records{}, &LoadError{r.path, FutureVersion, nil}
	}

	var doc v3
	doc.Modes = make(map[personal.Host]string)
	doc.ProjectClaims = []projectClaim{}
	switch header.Version {
	case 1:
		err = json.Unmarshal(data, &doc.v1)
	case 2:
		err = doc.decodeV2(data)
	case 3:
		err = json.Unmarshal(data, &doc)
	default:
		err = errors.New("schemaVersion")
	}
	if err != nil {
		return personal.Records{}, &LoadError{r.path, Corrupt, err}
	}
	support, err := filepath.EvalSymlinks(filepath.Dir(r.path))
	if err != nil {
		return personal.Records{}, &LoadError{r.path, Unreadable, err}
	}
	records, err := doc.records(header.Version, support)
	if err != nil {
		return personal.Records{}, &LoadError{r.path, Corrupt, err}
	}
	return records, nil
}

type v1 struct {
	Roots []struct {
		Path    personal.CanonicalPath `json:"canonicalPath"`
		AsFound string                 `json:"asFoundPath"`
		Local   *struct {
			Volume  *uint64  `json:"volume"`
			Inode   *uint64  `json:"inode"`
			Created *float64 `json:"created"`
		} `json:"localSkillDirectory"`
	} `json:"projectScanRoots"`
	Mappings     map[personal.CanonicalPath]skill `json:"sourceMappings"`
	Observations map[personal.CanonicalPath]struct {
		Result      string     `json:"result"`
		CompletedAt *time.Time `json:"completedAt"`
		RemoteTip   *string    `json:"remoteTipSHA"`
		Digest      struct {
			Root        personal.CanonicalPath `json:"checkoutCanonicalPath"`
			CommonDirID string                 `json:"gitCommonDirIdentifier"`
			Remote      string                 `json:"normalizedRemoteURL"`
			Branch      string                 `json:"branchName"`
			Upstream    string                 `json:"upstreamRefName"`
		} `json:"identityDigest"`
	} `json:"checkoutObservations"`
}

type skill struct {
	Source   personal.SourceKey `json:"skillSourceKey"`
	Relative *string            `json:"repositoryRelativePath"`
}

type claimFields struct {
	skill
	Host  personal.Host          `json:"host"`
	Level personal.ExposureLevel `json:"exposureLevel"`
}

type visibilityClaim struct {
	claimFields
	Previous *personal.ExposureLevel `json:"previousLevel"`
}

type v3 struct {
	v1
	Claims        []visibilityClaim        `json:"visibilityClaims"`
	Managed       []managedSkill           `json:"managedSkills"`
	ProjectClaims []projectClaim           `json:"projectVisibilityClaims"`
	Modes         map[personal.Host]string `json:"indexModes"`
}

type projectClaim struct {
	Path  personal.CanonicalPath `json:"canonicalSkillPath"`
	Host  personal.Host          `json:"host"`
	Level personal.ExposureLevel `json:"exposureLevel"`
}

func (doc *v3) decodeV2(data []byte) error {
	var old struct {
		v1
		Claims []claimFields `json:"visibilityClaims"`
	}
	if err := json.Unmarshal(data, &old); err != nil {
		return err
	}
	if old.Claims == nil {
		return errors.New("visibilityClaims")
	}
	levels := map[personal.ExposureLevel]personal.ExposureLevel{
		"fullyExposed":  personal.Direct,
		"nameOnly":      personal.Indexed,
		"explicitOnly":  personal.ManualOnly,
		"fullyDisabled": personal.Disabled,
	}
	doc.v1 = old.v1
	for _, c := range old.Claims {
		if c.Host != personal.Claude && (c.Host != personal.Codex || c.Level == "nameOnly") {
			return errors.New("visibilityClaims.host")
		}
		c.Level = levels[c.Level]
		doc.Claims = append(doc.Claims, visibilityClaim{claimFields: c})
	}
	return nil
}

var checkoutID = regexp.MustCompile(`(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

func (doc v3) records(version int, support string) (personal.Records, error) {
	var out personal.Records
	if doc.Roots == nil || doc.Mappings == nil || doc.Observations == nil ||
		version == 3 && (doc.Claims == nil || doc.Managed == nil) ||
		doc.Modes == nil || doc.ProjectClaims == nil {
		return out, errors.New("缺少登记集合")
	}
	out.SchemaVersion = version
	seen := make(map[personal.CanonicalPath]bool)
	prefix := filepath.Join(support, "Sources") + string(filepath.Separator)
	for _, r := range doc.Roots {
		if !absolute(string(r.Path)) || !absolute(r.AsFound) || seen[r.Path] {
			return out, errors.New("projectScanRoots")
		}
		seen[r.Path] = true
		root := personal.RegisteredRoot{Path: r.Path, AsFound: r.AsFound}
		suffix, retained := strings.CutPrefix(string(r.Path), prefix)
		first, _, _ := strings.Cut(suffix, string(filepath.Separator))
		if a := r.Local; a != nil {
			if a.Volume == nil || a.Inode == nil || a.Created == nil {
				return out, errors.New("localSkillDirectory")
			}
			anchor := &personal.DirectoryAnchor{Volume: *a.Volume, Inode: *a.Inode, Created: *a.Created}
			out.Originals = append(out.Originals, personal.Original{RegisteredRoot: root, Anchor: anchor})
		} else if retained && checkoutID.MatchString(first) {
			out.Originals = append(out.Originals, personal.Original{RegisteredRoot: root})
		} else {
			out.ProjectRoots = append(out.ProjectRoots, root)
		}
	}

	out.Mappings = make(map[personal.CanonicalPath]personal.SkillID, len(doc.Mappings))
	for path, m := range doc.Mappings {
		id, ok := m.id()
		if !absolute(string(path)) || !ok {
			return out, errors.New("sourceMappings")
		}
		out.Mappings[path] = id
	}

	out.Observations = make(map[personal.CanonicalPath]personal.Observation, len(doc.Observations))
	for path, o := range doc.Observations {
		d := o.Digest
		if !absolute(string(path)) || path != d.Root || d.CommonDirID == "" || d.Remote == "" || d.Branch == "" || d.Upstream == "" ||
			o.CompletedAt == nil {
			return out, errors.New("checkoutObservations")
		}
		obs := personal.Observation{Succeeded: o.Result == "success", CompletedAt: *o.CompletedAt, CheckoutRoot: path,
			CommonDirID: d.CommonDirID, NormalizedRemoteURL: d.Remote, Branch: d.Branch, UpstreamRef: d.Upstream}
		switch {
		case obs.Succeeded && o.RemoteTip != nil && *o.RemoteTip != "":
			obs.RemoteTipSHA = *o.RemoteTip
		case o.Result != "failure" || o.RemoteTip != nil:
			return out, errors.New("checkoutObservations.result")
		}
		out.Observations[path] = obs
	}

	managed := make(map[personal.SkillID]bool)
	for _, m := range doc.Managed {
		record, ok := m.record()
		if !ok || managed[record.ID] {
			return out, errors.New("managedSkills")
		}
		managed[record.ID] = true
		out.Managed = append(out.Managed, record)
	}
	if err := doc.readClaims(&out); err != nil {
		return out, err
	}
	return out, nil
}
