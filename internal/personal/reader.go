package personal

type GroupID string

// App、Library 和 Reading 由调用端定义，读合同无需导入窗口或读模型。
type Open[App any] func(locations Locations) *App
type Browse[Library any] func(catalog Catalog, query string, expanded []GroupID) Library
type Reader[Reading any] func(catalog Catalog, row RowID, file string) (Reading, error)
