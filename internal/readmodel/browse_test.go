package readmodel_test

import (
	"slices"
	"testing"

	p "github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/readmodel"
)

func TestS9Browse(t *testing.T) {
	var c p.Catalog
	for _, row := range []struct{ repo, name, summary string }{
		{"Demo/one", "release", "发布公告"}, {"Demo/one", "review", "检查改动"}, {"Demo/two", "outline", "列提纲"}, {"North/book", "release", "更新说明"},
	} {
		c.Skills = append(c.Skills, p.Skill{Row: p.Row{RowID: p.RowID(row.repo + "/" + row.name), Name: row.name, Description: row.summary}, ID: p.SkillID{Source: p.SourceKey("github.com/" + row.repo), RelativeDir: row.name}})
	}
	start := readmodel.Browse(c, "", nil)
	if start.Count != 4 || len(start.Groups) != 2 || start.Groups[0].Label != "Demo" || start.Groups[0].Repositories != 2 || start.Groups[0].Count != 3 || start.Groups[1].Label != "North/book" {
		t.Fatal(start)
	}
	expanded := []p.GroupID{start.Groups[0].ID}
	open := readmodel.Browse(c, "", expanded)
	if len(open.Groups) != 4 || open.Groups[1].Label != "Demo/one" || !open.Groups[1].Nested {
		t.Fatal(open)
	}
	expanded = append(expanded, open.Groups[1].ID)
	for _, tc := range []struct {
		query string
		names []string
	}{
		{" Demo ", []string{"Demo/one/release", "Demo/one/review", "Demo/two/outline"}},
		{"one", []string{"Demo/one/release", "Demo/one/review"}},
		{"ReLEase", []string{"Demo/one/release", "North/book/release"}},
		{"检查", []string{"Demo/one/review"}},
		{"不存在", nil},
		{"", []string{"Demo/one/release", "Demo/one/review"}},
	} {
		lib := readmodel.Browse(c, tc.query, expanded)
		var names []string
		for _, g := range lib.Groups {
			for _, row := range g.Rows {
				names = append(names, string(row.RowID))
			}
		}
		count := len(tc.names)
		if tc.query == "" {
			count = 4
		}
		if !slices.Equal(names, tc.names) || lib.Count != count {
			t.Fatalf("%q %+v", tc.query, lib)
		}
	}
}
