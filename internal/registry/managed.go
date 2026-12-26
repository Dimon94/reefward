package registry

import (
	"encoding/hex"
	"errors"
	"net/url"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/Dimon94/kitmesh/internal/personal"
)

func absolute(p string) bool {
	return path.IsAbs(p) && path.Clean(p) == p || filepath.IsAbs(p) && filepath.Clean(p) == p
}

func relative(p string) bool {
	return p == "" || p != "." && p != ".." && !strings.HasPrefix(p, "../") && !path.IsAbs(p) && path.Clean(p) == p
}

func validSource(s string) bool {
	if absolute(s) {
		return true
	}
	host, repo, ok := strings.Cut(s, "/")
	if !ok || host == "" || repo == "" || !relative(s) || host != strings.ToLower(host) ||
		strings.Contains(s, "@") || strings.Contains(repo, ":") || strings.IndexFunc(s, unicode.IsSpace) >= 0 ||
		strings.HasSuffix(strings.ToLower(repo), ".git") {
		return false
	}
	if !strings.Contains(host, ":") {
		return true
	}
	u, err := url.Parse("https://" + host)
	if err != nil || u.Hostname() == "" || u.Host != host {
		return false
	}
	if u.Port() == "" {
		return strings.HasPrefix(host, "[") && strings.HasSuffix(host, "]")
	}
	port, err := strconv.ParseUint(u.Port(), 10, 16)
	return err == nil && port != 0
}

func (s skill) id() (personal.SkillID, bool) {
	if s.Relative == nil || !relative(*s.Relative) || !validSource(string(s.Source)) {
		return personal.SkillID{}, false
	}
	return personal.SkillID{Source: s.Source, RelativeDir: *s.Relative}, true
}

type managedSkill struct {
	skill
	CheckoutRoot personal.CanonicalPath `json:"upstreamCheckoutCanonicalPath"`
	Slug         string                 `json:"directorySlug"`
	Links        []struct {
		Path        string  `json:"path"`
		Device      *int32  `json:"device"`
		Inode       *uint64 `json:"inode"`
		Seconds     *int64  `json:"creationSeconds"`
		Nanoseconds *int    `json:"creationNanoseconds"`
	} `json:"confirmedSharedLinks"`
	Handoff *struct {
		Host        personal.Host `json:"host"`
		EntryPath   string        `json:"entryPath"`
		Distributor string        `json:"distributor"`
		EntryID     string        `json:"entryID"`
		StoppedAt   *time.Time    `json:"stoppedAt"`
	} `json:"externalHandoff"`
	Upstream *struct {
		Repository     string `json:"repository"`
		File           string `json:"file"`
		Revision       string `json:"revision"`
		Historical     *bool  `json:"historical"`
		MatchesContent *bool  `json:"matchesContent"`
	} `json:"githubUpstream"`
}

func (m managedSkill) record() (personal.ManagedSkill, bool) {
	id, ok := m.id()
	if !ok || !absolute(string(m.CheckoutRoot)) || m.Slug == "" || m.Slug == "." || m.Slug == ".." || strings.ContainsAny(m.Slug, "/\x00") {
		return personal.ManagedSkill{}, false
	}
	out := personal.ManagedSkill{ID: id, CheckoutRoot: m.CheckoutRoot, DirectorySlug: m.Slug}
	for _, link := range m.Links {
		if !absolute(link.Path) || link.Device == nil || link.Inode == nil || link.Seconds == nil || link.Nanoseconds == nil {
			return out, false
		}
		out.SharedLinks = append(out.SharedLinks, personal.SharedLink{Path: link.Path, Device: *link.Device, Inode: *link.Inode,
			CreationSeconds: *link.Seconds, CreationNanoseconds: *link.Nanoseconds})
	}
	if h := m.Handoff; h != nil {
		if !validHost(h.Host) || !absolute(h.EntryPath) || h.EntryID == "" || h.Distributor != "magpie" || h.StoppedAt == nil {
			return out, false
		}
		out.Handoff = &personal.Handoff{Host: h.Host, EntryPath: h.EntryPath, Distributor: h.Distributor, EntryID: h.EntryID, StoppedAt: *h.StoppedAt}
	}
	if u := m.Upstream; u != nil {
		if !relative(u.Repository) || strings.Count(u.Repository, "/") != 1 || !relative(u.File) || path.Base(u.File) != "SKILL.md" ||
			(len(u.Revision) != 40 && len(u.Revision) != 64) || u.Historical == nil || u.MatchesContent == nil {
			return out, false
		}
		if _, err := hex.DecodeString(u.Revision); err != nil {
			return out, false
		}
		out.Upstream = &personal.Upstream{Repository: u.Repository, File: u.File, Revision: u.Revision, Historical: *u.Historical, MatchesContent: *u.MatchesContent}
	}
	return out, true
}

func validHost(host personal.Host) bool {
	return host == personal.Claude || host == personal.Codex || host == personal.Pi || host == personal.Antigravity
}

func validLevel(level personal.ExposureLevel) bool {
	return level == personal.Direct || level == personal.Indexed || level == personal.ManualOnly || level == personal.Disabled
}

func (doc v3) readClaims(out *personal.Records) error {
	type slot struct {
		id   personal.SkillID
		host personal.Host
	}
	seen := make(map[slot]bool)
	for _, c := range doc.Claims {
		id, ok := c.id()
		key := slot{id, c.Host}
		if !ok || seen[key] || !validHost(c.Host) || !validLevel(c.Level) {
			return errors.New("visibilityClaims")
		}
		seen[key] = true
		claim := personal.Claim{ID: id, Host: c.Host, Level: c.Level}
		if c.Previous != nil {
			if c.Level != personal.Disabled || !validLevel(*c.Previous) || *c.Previous == personal.Disabled {
				return errors.New("previousLevel")
			}
			claim.PreviousLevel = *c.Previous
		}
		out.Claims = append(out.Claims, claim)
	}

	type projectSlot struct {
		path personal.CanonicalPath
		host personal.Host
	}
	projects := make(map[projectSlot]bool)
	for _, c := range doc.ProjectClaims {
		key := projectSlot{c.Path, c.Host}
		supported := c.Host == personal.Pi && validLevel(c.Level) || c.Host == personal.Codex && (c.Level == personal.Direct || c.Level == personal.Disabled)
		if !absolute(string(c.Path)) || !supported || projects[key] {
			return errors.New("projectVisibilityClaims")
		}
		projects[key] = true
		out.ProjectClaims = append(out.ProjectClaims, personal.ProjectClaim{Path: c.Path, Host: c.Host, Level: c.Level})
	}
	for host, mode := range doc.Modes {
		if !validHost(host) || (mode != "catalog" && mode != "cliTop5") {
			return errors.New("indexModes")
		}
	}
	out.IndexModes = doc.Modes
	return nil
}
