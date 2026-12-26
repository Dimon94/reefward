"""S8–S10 从 Panel 读回现场，精确写入时点交给已有 Go 测试。"""
import json
import subprocess

from .fixture import draft, require


TESTS = {
    "S6": ["TestViewManagesPersonalEntry", "TestStaleRow/assign", "TestStaleRow/resume",
           "TestStaleRow/revoke", "TestStaleRow/pause"],
    "S8": ["TestS8RejectUnreadableOrDamagedHost", "TestS8PresenceChangedBeforeCommit",
           "TestS8NeighborChangesAtReplacement", "TestS12LatestHostAndS8Drift/neighborChanged",
           "TestS8S12HostChanges/pause/fileChanged"],
    "S9": ["TestSaveAcrossProcesses", "TestIncompleteRegistration", "TestNullAssignments",
           "TestS9IntentAndBackupFailure", "TestS9RegistrationAndReadbackFailure/writeFailed",
           "TestS9RegistrationAndReadbackFailure/readbackFailed", "TestS9UnknownNeverClaimsHost/external-same-value",
           "TestS9UnknownNeverClaimsHost/missing-receipt", "TestS9UnknownNeverClaimsHost/new-file",
           "TestS9ChangedRegistrationBlocksCompletion", "TestS9ReassignAfterInterruptedResume",
           "TestS9BackupFailureAndRetry", "TestS9InterruptedApply/replacing", "TestS9InterruptedApply/replaced",
           "TestS9InterruptedApply/recorded", "TestS9InterruptedApply/swapAfterReceipt"],
    "S10": ["TestS9S10RetryRestoreAfterRemovalDenied", "TestStaleEditorAfterRestore",
            "TestS10RestoreBytesOrAbsence/existing", "TestS10RestoreBytesOrAbsence/absent",
            "TestS10RejectMismatchedRestore/changedHost", "TestS10RestoreChecksOnlyLinkedRegistration/edit-A",
            "TestS10RestoreChecksOnlyLinkedRegistration/edit-B", "TestS10RestoreChecksOnlyLinkedRegistration/host-drift"],
    "S12": ["TestS12LatestHostAndS8Drift/neighborChanged", "TestS12LatestHostAndS8Drift/commandChanged",
            "TestS8S12HostChanges/revoke/fileChanged", "TestS8S12HostChanges/pause/targetChanged"],
}


def tests(scenario, fixture):
    pattern = "|".join(sorted({name.split("/")[0] for name in TESTS[scenario]}))
    packages = ["./internal/mcp/panel"] if scenario == "S6" else ["./internal/mcp/library", "./internal/mcp/projection"]
    cmd = ["go", "test", "-json", "-run", f"^({pattern})$", *packages]
    proc = subprocess.run(cmd, cwd=fixture.root, env=fixture.build_env,
                          capture_output=True, encoding="utf-8", timeout=120)
    events = [json.loads(line) for line in proc.stdout.splitlines()]
    return dict(cmd=cmd, exit=proc.returncode, passed=[e["Test"] for e in events if "Test" in e and e["Action"] == "pass"])


def rejected(t, action, code, actions, **params):
    before = t.disk()
    state = t.panel(action, **params)
    require(state["Failure"]["Code"] == code, "错误类型不匹配")
    retry = t.panel("read")
    for current in [state, retry]:
        issue = current["Failure"]
        require(issue and issue["Reason"] and issue["Remedy"], "缺少原因或恢复动作")
        require(sorted(current["Actions"]) == sorted(actions) and not current["Restore"], "待办动作不符")
    require(t.disk()["host"] == before["host"], "拒绝仍写入宿主")
    return retry


def s8(t):
    t.add()
    for fault, code in [("damage", "readFailed"), ("drift", "targetChanged")]:
        before = t.change(fault)
        state = t.panel("read")
        require(state["Failure"]["Code"] == code and state["Failure"]["Path"] == "@/.claude.json", "重开未定位损坏或外改")
        require(t.disk() == before, "重开改动了现场")
        rejected(t, "pause", code, ["cancel", "retry"])
        t.change("repair")
        fresh = t.change("neighbors")
        t.submit("retry")
        t.state(enabled=False)
        require(t.disk()["neighbors"] == fresh["neighbors"], "重试覆盖邻项")
        t.submit("resume")
        t.state()


def s9(t):
    t.change("block-slot")
    rejected(t, "add", "backupFailed", ["cancel", "retry"], Draft=draft())
    t.change("free-slot")
    t.submit("retry")
    t.identity = t.ids["demo"]
    t.state()
    t.panel("edit", Draft=draft(first="green"), Interrupt=True)
    before = t.disk()
    pending = t.panel("read")
    require(pending["Actions"] == ["completeRegistration"] and not pending["Restore"], "不能唯一补记")
    t.submit("completeRegistration")
    require(t.disk()["host"] == before["host"], "补记重写宿主")
    t.state(first="green")
    t.panel("edit", Draft=draft(), Interrupt=True)
    before = t.disk()
    same = t.change("same")
    require(same["host"][0] != before["host"][0] and same["host"][2] == before["host"][2], "同值替换未生效")
    state = t.panel("read")
    require(state["Actions"] == ["keepHost"] and not state["Restore"], "同值新文件仍能补记或恢复")
    t.submit("keepHost")
    state = t.panel("read")
    entry = state["Entries"][0]
    require(not state["Actions"] and not state["Restore"] and entry["Unverified"] and
            entry["Server"]["Arguments"] == ["green", ""], "争议结束后登记错误")
    require(t.panel("remove")["Failure"]["Code"] == "targetChanged", "可移除争议入口")
    require(t.disk()["host"] == same["host"], "争议现场被改写")
    t.submit("add", Draft=draft("second"))
    t.change("lock")
    try:
        rejected(t, "pause", "backupFailed", ["cancel", "retry"], ID=t.ids["second"])
    finally:
        t.change("unlock")
    t.submit("cancel")
    require(not t.panel("read")["Actions"], "取消后仍有待办")


def s10(t):
    original = t.disk()
    t.add()
    t.submit("restore")
    require(t.disk()["host"][2] == original["host"][2] and not t.panel("read")["Entries"], "原字节或登记未恢复")
    t.change("missing")
    t.add()
    t.submit("restore")
    require(t.disk()["host"] is None and not t.panel("read")["Entries"], "原缺失未恢复")
    t.add()
    t.change("neighbors")
    rejected(t, "restore", "fileChanged", ["cancel", "retry"])
    t.submit("cancel")
    t.state()
    t.submit("pause")
    t.submit("add", Draft=draft("second", assigned=False))
    t.second = t.ids["second"]
    t.submit("edit", ID=t.ids["second"], Draft=draft("second", "green", False))
    t.submit("restore")
    t.state(extra=True)
    t.submit("pause")
    t.submit("edit", Draft=draft(first="green"))
    state = rejected(t, "restore", "registrationChanged", ["cancel"])
    require("已编辑" in state["Failure"]["Reason"], "未说明登记已编辑")
    t.submit("cancel")
    t.state(first="green", enabled=False, extra=True)
