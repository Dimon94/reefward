package readmodel

import (
	"cmp"
	"maps"
	"path/filepath"
	"slices"
	"strings"

	p "github.com/Dimon94/kitmesh/internal/personal"
)

var _ p.Browse[Library] = Browse

type Library struct {
	Groups []Group
	Count  int
}

type Group struct {
	ID                  p.GroupID
	Label               string
	Expanded, Nested    bool
	Repositories, Count int
	Rows                []Entry
}

type Entry struct {
	p.Row
	Hosts []p.Host
}

func repository(skill p.Skill) (owner, label string) {
	source := string(skill.ID.Source)
	if skill.Upstream != nil {
		source = "github.com/" + skill.Upstream.Repository
	}
	if source == "" || filepath.IsAbs(source) {
		return "", "本机"
	}
	label = strings.TrimPrefix(source, "github.com/")
	owner, _, _ = strings.Cut(label, "/")
	if label == source {
		owner = source[:strings.LastIndex(source, "/")]
	}
	return owner, label
}

// Browse 按完整目录判定账号层级。搜索临时展开，折叠只影响可见行，不改变命中总数。
func Browse(catalog p.Catalog, query string, expanded []p.GroupID) Library {
	query = strings.ToLower(strings.TrimSpace(query))
	matches := func(s string) bool { return strings.Contains(strings.ToLower(s), query) }
	hosts := map[p.RowID][]p.Host{}
	for _, i := range catalog.Installations {
		for _, host := range i.Hosts {
			if !slices.Contains(hosts[i.RowID], host) {
				hosts[i.RowID] = append(hosts[i.RowID], host)
			}
		}
	}
	accounts := map[string]map[string][]Entry{}
	add := func(skill p.Skill) {
		owner, label := repository(skill)
		if accounts[owner] == nil {
			accounts[owner] = map[string][]Entry{}
		}
		rows := accounts[owner][label]
		if query == "" || matches(label) || matches(string(skill.ID.Source)) || matches(skill.Name) || matches(skill.Description) {
			rows = append(rows, Entry{Row: skill.Row, Hosts: hosts[skill.RowID]})
		}
		accounts[owner][label] = rows
	}
	for _, s := range catalog.Skills {
		add(s)
	}
	for _, row := range catalog.Unattributed {
		add(p.Skill{Row: row})
	}
	group := func(prefix, label string) Group {
		id := p.GroupID(prefix + label)
		return Group{ID: id, Label: label, Expanded: query != "" || slices.Contains(expanded, id)}
	}
	var lib Library
	owners := slices.Sorted(maps.Keys(accounts))
	if len(owners) > 0 && owners[0] == "" {
		owners = append(owners[1:], "")
	}
	for _, owner := range owners {
		repos := accounts[owner]
		parent := group("owner:", owner)
		var children []Group
		for _, label := range slices.Sorted(maps.Keys(repos)) {
			rows := repos[label]
			if len(rows) == 0 {
				continue
			}
			g := group("repo:", label)
			g.Count = len(rows)
			g.Nested = len(repos) > 1
			if g.Expanded {
				slices.SortStableFunc(rows, func(a, b Entry) int { return cmp.Compare(a.Name, b.Name) })
				g.Rows = rows
			}
			parent.Count += g.Count
			children = append(children, g)
		}
		lib.Count += parent.Count
		if len(repos) > 1 && parent.Count > 0 {
			parent.Repositories = len(children)
			lib.Groups = append(lib.Groups, parent)
			if !parent.Expanded {
				continue
			}
		}
		lib.Groups = append(lib.Groups, children...)
	}
	return lib
}
