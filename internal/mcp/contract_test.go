package mcp_test

import (
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/Dimon94/kitmesh/internal/mcp"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/Dimon94/kitmesh/internal/testkit"
)

var errUnimplemented = errors.New("未实现")

type unavailable struct{}

func (unavailable) Submit(mcp.Action) (mcp.Snapshot, error) { return mcp.Snapshot{}, errUnimplemented }
func (unavailable) Reload() (mcp.Snapshot, error)           { return mcp.Snapshot{}, errUnimplemented }
func (unavailable) Save(mcp.Change) (mcp.Snapshot, error)   { return mcp.Snapshot{}, errUnimplemented }
func (unavailable) Read() (mcp.Snapshot, error)             { return mcp.Snapshot{}, errUnimplemented }
func (unavailable) Resolve(mcp.Resolution) (mcp.Snapshot, error) {
	return mcp.Snapshot{}, errUnimplemented
}
func (unavailable) Inspect(mcp.PersonalTarget) (mcp.HostFact, error) {
	return mcp.HostFact{}, errUnimplemented
}
func (unavailable) Apply(mcp.PersonalChange) (mcp.HostFact, error) {
	return mcp.HostFact{}, errUnimplemented
}
func (unavailable) RestoreLastWrite(mcp.OperationID) (mcp.HostFact, error) {
	return mcp.HostFact{}, errUnimplemented
}

func TestIsolatedContract(t *testing.T) {
	loc := testkit.New(t)
	t.Setenv("HOME", loc.Home)
	t.Setenv("CLAUDE_CONFIG_DIR", filepath.Join(loc.Home, ".claude"))
	t.Chdir(t.TempDir())
	host := filepath.Join(loc.Home, ".claude.json")
	const original = `{"projects":{},"mcpServers":{}}`
	testkit.Write(t, host, original)
	marker := filepath.Join(loc.ConfigDir, "started")
	command := filepath.Join(loc.Home, "probe")
	if err := os.WriteFile(command, []byte("#!/bin/sh\n: > \""+marker+"\"\n"), 0o700); err != nil {
		t.Fatal(err)
	}

	var newProjection mcp.NewProjection = func(personal.Locations) mcp.Projection { return unavailable{} }
	var newLibrary mcp.NewLibrary = func(personal.Locations, mcp.Projection) mcp.Library { return unavailable{} }
	var newPanel mcp.NewPanel = func(mcp.Library) mcp.Panel { return unavailable{} }
	projection := newProjection(loc)
	library := newLibrary(loc, projection)
	panel := newPanel(library)
	change := mcp.Change{Kind: mcp.Add, Draft: mcp.Draft{
		Name: "echo", CommandLine: command + ` "blue sky" ""`, Environment: "MODE=${TEST_MODE}", Assigned: true,
	}}
	server := mcp.LocalServer{
		ID: "A", Name: "echo", Command: command, Arguments: []string{"blue sky", ""},
		Environment: map[string]mcp.VariableReference{"MODE": "${TEST_MODE}"},
		Enabled:     true, Assignments: map[mcp.AgentHost]struct{}{personal.Claude: {}},
	}
	op := mcp.OperationID{ID: "write"}
	target := mcp.PersonalTarget{ServerID: server.ID, Host: personal.Claude, Name: server.Name, Operation: op}
	rejected := func(method string, err error) {
		t.Helper()
		if !errors.Is(err, errUnimplemented) {
			t.Errorf("%s 未明确拒绝调用，得到 %v", method, err)
		}
	}
	_, err := panel.Submit(mcp.Action{Change: &change})
	rejected("Submit", err)
	_, err = panel.Reload()
	rejected("Reload", err)
	_, err = library.Save(change)
	rejected("Save", err)
	_, err = library.Read()
	rejected("Read", err)
	for evidence, actions := range map[mcp.WriteEvidence][]mcp.ResolutionKind{
		mcp.NotWritten:   {mcp.Cancel, mcp.Retry},
		mcp.Written:      {mcp.CompleteRegistration},
		mcp.WriteUnknown: {mcp.KeepHost},
	} {
		pending := mcp.Pending{
			Change:   mcp.RegistrationChange{Operation: op, After: &mcp.Entry{Server: server, Version: 1}},
			Evidence: evidence, Actions: actions,
		}
		for _, kind := range pending.Actions {
			resolution := mcp.Resolution{Kind: kind, Operation: pending.Change.Operation}
			_, err = library.Resolve(resolution)
			rejected("Resolve", err)
			_, err = panel.Submit(mcp.Action{Resolution: &resolution})
			rejected("Submit", err)
		}
	}
	fact, err := projection.Inspect(target)
	rejected("Inspect", err)
	if fact.Evidence != mcp.WriteUnknown {
		t.Error("无证据不能判定写入结果")
	}
	_, err = projection.Apply(mcp.PersonalChange{Target: target, Desired: &server})
	rejected("Apply", err)
	_, err = projection.RestoreLastWrite(mcp.OperationID{ID: "restore", RestoreOf: op.ID})
	rejected("RestoreLastWrite", err)

	if got, err := os.ReadFile(host); err != nil || string(got) != original {
		t.Fatalf("宿主原文未保留，读取错误 %v", err)
	}
	if files, err := os.ReadDir(loc.ConfigDir); err != nil || len(files) != 0 {
		t.Fatalf("应用目录应为空，命令也不得留下启动标记，得到 %v，错误 %v", files, err)
	}
	t.Log("八个方法均拒绝未实现调用，宿主原文不变，应用目录为空，无命令启动标记")
}
