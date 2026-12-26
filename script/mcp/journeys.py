from .desktop import Desktop
from .fixture import BLUE, draft, require, stdio


def invalid(t, baseline):
    ui = t.ui
    ui.press("mcp-create")
    for title, name, command, env, error in [
        ("非法名称", "bad name", "", "", "服务器名称无效。请使用英文字母、数字、下划线或连字符。"),
        ("空命令", "demo", "", "", "命令为空或引号未闭合。请填写命令并补齐引号。"),
        ("引号", "demo", draft()["CommandLine"] + ' "', "", "命令为空或引号未闭合。请填写命令并补齐引号。"),
        ("错误引用", "demo", draft()["CommandLine"], "MODE=literal", "环境变量引用格式有误。请每行填写一个 NAME=${VAR}。"),
    ]:
        ui.fill(name=name, command=command, env=env)
        ui.press("mcp-save")
        controls = ui.screen(title, error)
        require([controls["mcp-" + key]["value"] for key in ("name", "command", "env")] ==
                [name, command, env], "错误后草稿丢失")
    ui.press("mcp-dismiss")
    ui.screen("取消", "0 台")
    ui.press("nav-skills")
    ui.screen("返回技能", "个人 · 1 个技能", "搜索个人技能")
    ui.press("scan")
    ui.screen("重扫", "个人 · 1 个技能")
    require(t.disk() == baseline and not t.panel("read")["Entries"], "取消或重扫写入或执行了命令")


def exercise(t, baseline):
    t.ui = ui = Desktop(t)
    try:
        ui.start()
        ui.screen("空库", "0 台")
        require(t.disk() == baseline, "打开应用写入或执行了命令")
        if t.scenario == "S1":
            return invalid(t, baseline)
        first = "failed" if t.scenario == "S11" else BLUE
        assigned = t.scenario != "S5"
        t.add(first, assigned)
        saved = t.state(first=first, assigned=assigned)
        require(saved["neighbors"] == baseline["neighbors"] and saved["starts"] == 0, "添加覆盖邻项或试跑命令")
        if t.scenario == "S2":
            ui.reopen()
            require(t.state() == saved, "重开改变登记或个人入口")
            t.call()
        elif t.scenario == "S3":
            rename(t, saved)
        elif t.scenario == "S4":
            toggle(t)
        elif t.scenario == "S5":
            assignment(t, baseline, saved)
        elif t.scenario == "S6":
            remove(t)
        elif t.scenario == "S7":
            conflict(t, saved)
        elif t.scenario == "S12":
            replaced(t)
        elif t.scenario == "S11":
            t.call("failed")
    finally:
        ui.close()


def rename(t, saved):
    t.submit("edit", Draft=draft("green", "green"))
    require(t.state("green", "green")["neighbors"] == saved["neighbors"], "改名覆盖邻项")
    t.call("green", "green")


def toggle(t):
    t.call()
    t.submit("pause")
    t.ui.reopen()
    t.state(enabled=False)
    t.call("absent")
    t.submit("resume")
    t.state()
    t.call()


def assignment(t, baseline, saved):
    require(saved["host"] == baseline["host"], "仅入库仍写宿主")
    t.submit("assign")
    t.state()
    t.call()
    t.submit("revoke")
    t.state(assigned=False)
    t.call("absent")
    t.submit("assign")
    t.submit("pause")
    paused = t.state(enabled=False)
    t.submit("revoke")
    t.state(assigned=False, enabled=False)
    t.submit("resume")
    resumed = t.state(assigned=False)
    require(resumed["host"] == paused["host"], "恢复重建已撤回入口")
    t.call("absent")


def remove(t):
    ui = t.ui
    t.submit("add", Draft=draft("second", "green", False))
    t.second = t.ids["second"]
    before = t.state(extra=True)
    ui.press("mcp-edit-" + t.identity)
    ui.fill(name="unsaved")
    ui.press("mcp-remove")
    ui.screen("确认移除", "将移除 demo 的资源库登记和 Claude Code 个人入口。命令原件和其他服务器不变。未保存的编辑将丢弃。")
    ui.press("mcp-back")
    fields = ui.screen("取消移除", "保存")
    require(fields["mcp-name"]["value"] == "unsaved" and t.disk() == before, "取消移除丢失草稿或写入磁盘")
    ui.press("mcp-remove")
    ui.press("mcp-confirm")
    ui.screen("移除", "1 台", "编辑 second")
    ui.reopen()
    ui.screen("重开", "1 台", "编辑 second", "仅在资源库")
    rows = t.panel("read")["Entries"]
    after = t.disk()
    require(len(rows) == 1 and rows[0]["Server"]["ID"] == t.second and
            rows[0]["Server"]["Arguments"] == ["green", ""] and not rows[0]["Server"]["Assignments"] and
            not after["targets"] and after["neighbors"] == before["neighbors"], "移除影响独立定义或个人邻项")
    t.call("absent")


def conflict(t, saved):
    ui = t.ui
    ui.form(draft())
    ui.press("mcp-save")
    fields = ui.screen("库内重名", "资源库中已有同名服务器。请换一个名称。")
    require(fields["mcp-name"]["value"] == "demo" and t.disk() == saved, "重名未保留草稿或发生写入")
    ui.press("mcp-dismiss")
    occupied = t.change("occupy")
    require(occupied["targets"] == {"demo": stdio(), "taken": stdio()}, "未建立同值外部入口")
    for edit in (False, True):
        ui.form(draft("taken"), edit)
        ui.press("mcp-save")
        controls = ui.screen("冲突", "Claude Code 已有同名入口。换用空闲名称，或在 Claude Code 中处理冲突后重试。",
                             "取消操作", "重试")
        state = t.panel("read")
        require("mcp-restore" not in controls and sorted(state["Actions"]) == ["cancel", "retry"] and
                state["Failure"]["Code"] == "nameConflict" and t.disk()["host"] == occupied["host"], "冲突覆盖个人配置")
        if not edit:
            ui.press("mcp-cancel")
            ui.screen("取消冲突", "1 台", "编辑 demo")
            read = t.panel("read")
            require(not read["Actions"] and len(read["Entries"]) == 1 and
                    t.disk()["host"] == occupied["host"], "取消冲突仍有残留")
    t.change("release")
    ui.press("mcp-retry")
    ui.screen("重试", "编辑 taken", "已写入 Claude Code")
    t.state("taken")
    t.submit("add", Draft=draft("second"))
    ui.screen("换名添加", "2 台", "编辑 second", "编辑 taken")
    disk = t.disk()
    require(disk["targets"] == {"taken": stdio(), "second": stdio()} and
            disk["neighbors"] == saved["neighbors"], "换名添加影响旧入口或邻项")


def replaced(t):
    t.ui.reopen()
    t.state()
    t.call()
    for kind, undo in [("pause", "resume"), ("revoke", "assign")]:
        before = t.disk()
        latest = t.change("neighbors")
        require(latest["host"][0] != before["host"][0] and latest["targets"] == before["targets"]
                and latest["neighbors"] != before["neighbors"],
                "宿主替换未保留原入口")
        t.submit(kind)
        after = t.state(enabled=kind != "pause", assigned=kind != "revoke")
        require(after["neighbors"] == latest["neighbors"], "宿主替换后邻项丢失")
        t.call("absent")
        t.submit(undo)
        t.state()
        drift = t.change("drift")
        t.ui.press("mcp-" + ("enable" if kind == "pause" else "assign") + "-" + t.identity)
        t.ui.screen("拒绝外改", "受管入口已更改或缺失。核对个人配置，恢复原入口后重试。", "取消操作")
        pending = t.panel("read")
        require(pending["Failure"]["Code"] == "targetChanged" and t.disk()["host"] == drift["host"],
                "外改入口被覆盖")
        t.ui.press("mcp-cancel")
        t.ui.screen("保留现场", "需要处理")
        require(t.disk()["host"] == drift["host"], "取消后外改丢失")
        t.change("repair")
        t.ui.press("mcp-reload")
        t.state()
