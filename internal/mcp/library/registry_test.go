package library_test

import (
	"crypto/rand"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/mcp/library"
	proj "github.com/Dimon94/kitmesh/internal/mcp/projection"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

// 新增在读库后生成 ID。用管道在第一次取随机数时暂停，不依赖进程调度速度。
type pauseAtID struct{ io.Reader }

func (p pauseAtID) Read(b []byte) (int, error) {
	rand.Reader = p.Reader
	fmt.Println("ready")
	io.Copy(io.Discard, os.Stdin)
	return p.Reader.Read(b)
}

func TestSaveAcrossProcesses(t *testing.T) {
	if dir := os.Getenv("KITMESH_TEST_WRITER_DIR"); dir != "" {
		loc := personal.Locations{Home: os.Getenv("HOME"), ConfigDir: dir}
		rand.Reader = pauseAtID{rand.Reader}
		save(t, library.New(loc, nil), add("A", false))
		return
	}

	loc, p := isolated(t), host(t)
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), exe, "-test.run=^TestSaveAcrossProcesses$")
	cmd.Env = append(os.Environ(), "KITMESH_TEST_WRITER_DIR="+loc.ConfigDir)
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	var line string
	if _, err := fmt.Fscanln(out, &line); err != nil || line != "ready" {
		t.Fatal("进程 A 未进入登记写入前的暂停点")
	}
	l := library.New(loc, p)
	_, writeErr := l.Save(add("B", true))
	in.Close()
	if err := cmd.Wait(); err != nil {
		t.Fatal(err)
	}
	s := read(t, library.New(loc, p))
	if writeErr == nil {
		t.Fatalf("两次保存均成功，重开后登记 %d 条，宿主 B 存在=%t", len(s.Entries), p.keys["B"].ServerID != "")
	}
	failure(t, writeErr, mcp.WriteFailed)
	if len(s.Entries) != 1 || s.Entries[0].Server.Name != "A" || s.Pending != nil || p.attempts != 0 {
		t.Fatal("拒绝并发保存后登记或宿主状态不符")
	}
	save(t, l, add("B", true))
	s = read(t, library.New(loc, p))
	if len(s.Entries) != 2 || s.Entries[0].Server.Name != "A" || s.Entries[1].Server.Name != "B" || s.Entries[1].HostState != mcp.Managed || p.writes != 1 {
		t.Fatal("重试后应保留 A，且只写入一次 B")
	}
}

func TestStaleEditorAfterRestore(t *testing.T) {
	loc := isolated(t)
	a := library.New(loc, proj.New(loc))
	b := library.New(loc, proj.New(loc))
	first := save(t, a, add("demo", true)).Entries[0]
	s := save(t, a, edit(first, "demo", "echo old"))
	stale := s.Entries[0]
	restored := resolve(t, b, mcp.Restore, s.LastWrite.Operation)
	current := save(t, b, edit(restored.Entries[0], "demo", "echo new")).Entries[0]
	if stale.Version != current.Version {
		t.Fatal("未复现恢复后版本号重用")
	}
	registry := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "library", "registry.json")
	host := filepath.Join(loc.Home, ".claude.json")
	stat := func(path string) os.FileInfo {
		t.Helper()
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		return info
	}
	before, personalFile := stat(registry), stat(host)
	wrongVersion, wrongStatus := current, current
	wrongVersion.Version--
	wrongStatus.Unverified = true
	for _, change := range []mcp.Change{
		edit(stale, "demo", "echo overwrite"), remove(stale),
		action(mcp.Assign, stale), action(mcp.Revoke, stale), action(mcp.Pause, stale), action(mcp.Resume, stale),
	} {
		for _, seen := range []*mcp.Entry{&stale, nil, &wrongVersion, &wrongStatus} {
			change.Before = seen
			got, err := a.Save(change)
			failure(t, err, mcp.RegistrationChanged)
			if got.Pending != nil || !os.SameFile(before, stat(registry)) || !os.SameFile(personalFile, stat(host)) {
				t.Fatalf("%s 写入了待办、登记或个人配置", change.Kind)
			}
		}
	}
	fresh := read(t, a).Entries[0]
	if fresh.HostState != mcp.Managed || fresh.Server.Arguments[0] != "new" {
		t.Fatal("最新登记或个人入口被覆盖")
	}
	save(t, a, edit(fresh, "demo", "echo confirmed"))
}

func TestIncompleteRegistration(t *testing.T) {
	loc := isolated(t)
	path := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "library", "registry.json")
	for _, raw := range []string{`{"Pending":{}}`, `{"LastWrite":{}}`} {
		testkit.Write(t, path, raw)
		l := library.New(loc, nil)
		_, err := l.Read()
		if failure(t, err, mcp.ReadFailed).Path != path {
			t.Fatal("未指出损坏的登记文件")
		}
		_, err = l.Save(add("A", false))
		failure(t, err, mcp.ReadFailed)
		if got, err := os.ReadFile(path); err != nil || string(got) != raw {
			t.Fatal("不完整登记被覆盖")
		}
	}
}

func TestNullAssignments(t *testing.T) {
	loc := isolated(t)
	path := filepath.Join(loc.ConfigDir, "com.dimon.kitmesh", "mcp", "library", "registry.json")
	const entry = `{"Server":{"ID":"x","Name":"demo","Command":"echo","Enabled":true,"Assignments":null},"Version":1}`
	for _, raw := range []string{
		`{"Records":[` + entry + `]}`,
		`{"LastWrite":{"Operation":{"ID":"op"},"Before":` + entry + `}}`,
		`{"Pending":{"Change":{"Operation":{"ID":"op"},"After":` + entry + `}}}`,
	} {
		testkit.Write(t, path, raw)
		l := library.New(loc, nil)
		_, readErr := l.Read()
		_, saveErr := l.Save(mcp.Change{Kind: mcp.Assign, ServerID: "x"})
		for _, err := range []error{readErr, saveErr} {
			if failure(t, err, mcp.ReadFailed).Path != path {
				t.Fatal("未指出分配表损坏的登记文件")
			}
		}
		if got, err := os.ReadFile(path); err != nil || string(got) != raw {
			t.Fatal("损坏的登记被改写")
		}
	}
}
