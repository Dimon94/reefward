package app

import (
	"slices"
	"strings"

	"github.com/Dimon94/kitmesh/internal/discovery"
	"github.com/Dimon94/kitmesh/internal/identity"
	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/readmodel"
	"github.com/Dimon94/kitmesh/internal/registry"
	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
)

var _ p.Open[App] = Open

type SkillReadModel struct {
	Loading bool
	Blocked error
	Records p.Records
	Roots   []p.RootReport
	Outcome p.ScanOutcome
	Issues  []p.Issue
	Catalog p.Catalog
	Query   string
	Library readmodel.Library
	Reader  *Selection
}

type Selection struct {
	readmodel.Reading
	Err error
}

type App struct {
	locations p.Locations
	model     ui.Signal[SkillReadModel]
	expanded  []p.GroupID
}

func Open(locations p.Locations) *App {
	a := &App{locations: locations}
	a.Rescan()
	return a
}

func (a *App) Model() SkillReadModel { return a.model.Get() }

func scan(locations p.Locations) SkillReadModel {
	records, err := registry.New(locations).Load()
	if err != nil {
		return SkillReadModel{Blocked: err}
	}
	result := discovery.Scan(discovery.Roots(locations.Home), records.Originals)
	evidence := identity.ReadEvidence(locations, result, records)
	catalog := identity.Resolve(result, records, evidence)
	issues := append(result.Issues, evidence.Issues...)
	for path, mapping := range catalog.Mappings {
		if mapping.State == p.Invalid {
			issues = append(issues, p.Issue{Path: string(path), Reason: mapping.Reason})
		}
	}
	return SkillReadModel{Records: records, Roots: result.Roots, Outcome: result.Outcome, Issues: issues, Catalog: catalog}
}

// Rescan 在桌面事件循环中异步读取，回主线程一次发布。无事件循环时同步完成。
func (a *App) Rescan() {
	m := a.model.Peek()
	if m.Loading || m.Reader != nil {
		return
	}
	publish := func(next SkillReadModel) {
		next.Query = m.Query
		a.publish(next)
	}
	if !mygo.App.IsReady() {
		publish(scan(a.locations))
		return
	}
	a.model.Set(SkillReadModel{Loading: true, Query: m.Query})
	go func() {
		next := scan(a.locations)
		mygo.App.WhenReady(func() { publish(next) })
	}()
}

func (a *App) publish(m SkillReadModel) {
	m.Library = readmodel.Browse(m.Catalog, m.Query, a.expanded)
	a.model.Set(m)
}

func (a *App) Search(query string) {
	m := a.model.Peek()
	query = strings.TrimSpace(query)
	if m.Reader != nil || m.Loading || m.Blocked != nil || m.Query == query {
		return
	}
	m.Query = query
	a.publish(m)
}

func (a *App) Toggle(group p.GroupID) {
	m := a.model.Peek()
	if m.Reader != nil || m.Query != "" || !slices.ContainsFunc(m.Library.Groups, func(g readmodel.Group) bool { return g.ID == group }) {
		return
	}
	if i := slices.Index(a.expanded, group); i >= 0 {
		a.expanded = slices.Delete(a.expanded, i, i+1)
	} else {
		a.expanded = append(a.expanded, group)
	}
	a.publish(m)
}

func (a *App) Read(row p.RowID, file string) {
	m := a.model.Peek()
	if m.Loading || m.Blocked != nil || m.Reader != nil && m.Reader.RowID != row {
		return
	}
	r, err := readmodel.Reader(m.Catalog, row, file)
	if err != nil && m.Reader != nil {
		r.Files = m.Reader.Files
	}
	m.Reader = &Selection{Reading: r, Err: err}
	a.model.Set(m)
}

func (a *App) CloseReader() {
	m := a.model.Peek()
	m.Reader = nil
	a.model.Set(m)
}
