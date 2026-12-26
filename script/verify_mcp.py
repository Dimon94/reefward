"""python3 -BS script/verify_mcp.py run|readback S编号 外部证据目录。窗口运行另传 --wiring 接线目录。"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from mcp import faults
from mcp.build import build, sources, MCP, WINDOW, PATCH
from mcp.fixture import BLUE, ROOT, Fixture, digest, draft, require, stdio


FAULTS = {"S8": faults.s8, "S9": faults.s9, "S10": faults.s10}


class Journey:
    def __init__(self, scenario, output, record, fixture):
        self.scenario, self.output, self.record, self.fixture = scenario, output, record, fixture
        self.index = 0
        self.ids = {}
        self.sessions = set()
        self.challenges = set()
        self.ui = None

    def take(self, action, observe):
        events = self.record["events"]
        if self.fixture:
            events.append({"input": action, "value": observe()})
        event = events[self.index]
        require(event["input"] == action, "读回动作或顺序不符")
        self.index += 1
        return event["value"]

    def disk(self):
        return self.take("disk", lambda: self.fixture.disk())

    def change(self, action):
        return self.take(["external", action], lambda: self.fixture.change(action))

    def panel(self, kind, **params):
        if kind in ("pause", "resume", "edit", "remove", "assign", "revoke"):
            params.setdefault("ID", self.ids["demo"])
        request = dict(Kind=kind, **params)
        state = self.take(request, lambda: self.fixture.submit(request))
        for entry in state.get("Entries") or []:
            server = entry["Server"]
            self.ids[server["Name"]] = server["ID"]
        return state

    def submit(self, kind, **params):
        if self.ui:
            self.ui.submit(kind, **params)
            result = self.panel("read")
        else:
            result = self.panel(kind, **params)
        require(not result["Failure"] and not result["Actions"], f"{kind} 未完成")
        return result

    def add(self, first=BLUE, assigned=True):
        self.submit("add", Draft=draft(first=first, assigned=assigned))
        self.identity = self.ids["demo"]

    def state(self, name="demo", first=BLUE, enabled=True, assigned=True, extra=False):
        snapshot = self.panel("read")
        entries = snapshot["Entries"] or []
        require(not snapshot["Failure"] and not snapshot["Actions"] and len(entries) == 1 + extra, "登记数量或待办不符")
        rows = {e["Server"]["Name"]: e for e in entries}
        if extra:
            other = rows["second"]["Server"]
            require(other["Arguments"] == ["green", ""] and not other["Assignments"] and
                    other["ID"] == self.second, "独立登记被更改")
        row = rows[name]
        target = stdio(first)
        expected = dict(ID=self.identity, Name=name, Command=target["command"], Arguments=target["args"],
                        Environment=target["env"], Enabled=enabled, Assignments={"claude": {}} if assigned else {})
        require(self.identity and row["Server"] == expected and not row["Unverified"], "身份、命令、开关或分配不符")
        active = enabled and assigned
        require(row["HostState"] == ("managed" if active else "missing"), "归属不符")
        disk = self.disk()
        require(disk["targets"] == ({name: target} if active else {}), "个人入口与登记不符")
        if self.ui:
            self.ui.row(name, assigned, enabled)
        return disk

    def call(self, first=BLUE, name="demo"):
        before = self.disk()
        seen = self.take(["session", name, first], lambda: self.fixture.call(name, first))
        after = self.disk()
        challenge = seen["challenge"]
        require(seen["version"].endswith("(Claude Code)") and seen["exit"] == 0 and seen["session"]
                and seen["session"] not in self.sessions and challenge and challenge not in self.challenges,
                "缺少独立 Claude Code 会话")
        self.sessions.add(seen["session"])
        self.challenges.add(challenge)
        require(seen["uses"] == ["toolu_" + challenge] and seen["results"] == 1, "工具调用与返回无法配对")
        active = first not in ("failed", "absent")
        require(seen["offered"] and set(seen["offered"]) == {int(active)}, "模型收到错误工具清单")
        require(seen["tools"] == ([f"mcp__{name}__echo"] if active else []), "新会话工具清单不符")
        require(after["targets"] == before["targets"] and after["starts"] - before["starts"] == int(active),
                "服务启动次数或宿主入口异常")
        if active:
            require(seen["servers"] == ["connected"] and not seen["errors"] and
                    seen["answer"] == dict(challenge=challenge, argsMatch=True, referenceMatch=True), "挑战值、参数或引用不符")
        else:
            require(seen["servers"] == ([] if first == "absent" else ["failed"]) and
                    seen["errors"] == 1 and not seen["answer"], "未拒绝不存在或启动失败的工具")

    def run(self):
        s = self.scenario
        if s in faults.TESTS:
            result = self.take(["go", s], lambda: faults.tests(s, self.fixture))
            require(result["exit"] == 0 and set(faults.TESTS[s]) <= set(result["passed"]), "缺少 Go 故障检查")
        baseline = self.disk()
        if s in FAULTS:
            FAULTS[s](self)
        else:
            from mcp.journeys import exercise
            exercise(self, baseline)
        require(self.disk()["samples"] == baseline["samples"], "命令、技能或其他范围样本被改变")
        require(self.index == len(self.record["events"]), "读回有多余步骤")


def execute(args, path):
    record = dict(scenario=args.scenario, base=MCP, window=WINDOW, patch=PATCH, events=[])
    if args.mode == "readback":
        record = json.loads(path.read_bytes())
        require(record["source"] == sources(ROOT) and record["base"] == MCP and record["window"] == WINDOW
                and record["patch"] == PATCH and record["scenario"] == args.scenario, "当前代码或取证入口不匹配")
        Journey(args.scenario, path.parent, record, None).run()
        return record
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="km-") as temp:
        root = Path(temp).resolve()
        fixture = Fixture(root / "home", root / "panel")
        wiring = None if args.scenario in FAULTS else args.wiring.resolve()
        record["source"] = build(fixture, wiring)
        try:
            Journey(args.scenario, path.parent, record, fixture).run()
        finally:
            path.write_text(fixture.redact(json.dumps(record, ensure_ascii=False, indent=2)))
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["run", "readback"])
    parser.add_argument("scenario", choices=[f"S{i}" for i in range(1, 13)])
    parser.add_argument("output", type=Path)
    parser.add_argument("--wiring", type=Path)
    args = parser.parse_args()
    if args.mode == "run" and args.scenario not in FAULTS and not args.wiring:
        parser.error("窗口验收需要 --wiring 指向 #193 接线目录")
    path = args.output.resolve() / f"{args.scenario}.json"
    try:
        record = execute(args, path)
        events = record["events"]
        sessions = [e["value"] for e in events if isinstance(e["input"], list) and e["input"][0] == "session"]
        summary = dict(steps=len(events), sha256=digest(path.read_bytes()),
                       screens=sum(isinstance(e["input"], list) and e["input"][0] == "screen" for e in events),
                       sessions=[dict(version=s["version"], servers=s["servers"], results=s["results"],
                                      errors=s["errors"]) for s in sessions])
        ok = True
    except (OSError, ValueError, IndexError, KeyError, TypeError, subprocess.SubprocessError) as err:
        summary = {"failed": str(err) if type(err) is ValueError else type(err).__name__}
        ok = False
    seen = dict(locator=str(path), observed=json.dumps(summary, ensure_ascii=False, sort_keys=True))
    print(json.dumps(dict(scenario=args.scenario, cases=[dict(input=args.scenario, seen=seen, ok=ok)]),
                     ensure_ascii=False))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
