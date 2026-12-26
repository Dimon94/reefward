package readmodel

import (
	"errors"

	"github.com/Dimon94/kitmesh/internal/discovery"
	p "github.com/Dimon94/kitmesh/internal/personal"
)

var _ p.Reader[Reading] = Reader

type Reading struct {
	p.Skill
	p.Document
	File, Repository string
	Installations    []p.Installation
}

// Reader 以行的原件目录读取。失败仍返回所选行和文件名，供重试使用。
func Reader(catalog p.Catalog, row p.RowID, file string) (Reading, error) {
	if file == "" {
		file = "SKILL.md"
	}
	r := Reading{File: file}
	for _, skill := range catalog.Skills {
		if skill.RowID == row {
			r.Skill = skill
			break
		}
	}
	if r.Dir == "" {
		for _, local := range catalog.Unattributed {
			if local.RowID == row {
				r.Row = local
				break
			}
		}
	}
	if r.Dir == "" {
		return r, errors.New("找不到所选技能。请关闭阅读器，重新扫描后再打开。")
	}
	_, r.Repository = repository(r.Skill)
	for _, install := range catalog.Installations {
		if install.RowID == row {
			r.Installations = append(r.Installations, install)
		}
	}
	doc, err := discovery.ReadScannedText(r.Dir, r.DirectoryID, file)
	r.Document = doc
	return r, err
}
