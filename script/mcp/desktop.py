"""MyGo 原生窗口自动化。回查只读取脱敏的可访问树字段和对应截图。"""
import base64
import json
import socket
import subprocess
import time

from .fixture import digest, require


class Desktop:
    def __init__(self, journey):
        self.t = journey
        self.f = journey.fixture
        self.process = None
        self.number = 0

    def request(self, method, **params):
        self.stream.write((json.dumps(dict(id=1, method=method, params=params)) + "\n").encode())
        reply = json.loads(self.stream.readline())
        require("result" in reply, f"MyGo {method} 失败")
        return reply["result"]

    def start(self):
        if self.f:
            address = self.f.home / f"window-{self.number}.sock"
            env = dict(self.f.env, MYGO_AUTOMATION=str(address))
            self.process = subprocess.Popen([self.f.binary], cwd=self.f.work, env=env,
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + 15
            while not address.exists():
                require(time.monotonic() < deadline and self.process.poll() is None, "原生窗口未就绪")
                try:
                    self.process.wait(timeout=0.02)
                except subprocess.TimeoutExpired:
                    pass
            self.sock = socket.socket(socket.AF_UNIX)
            self.sock.settimeout(15)
            self.sock.connect(str(address))
            self.stream = self.sock.makefile("rwb", buffering=0)
        self.screen("技能", "个人 · 1 个技能")
        self.press("nav-mcp")
        self.screen("资源库", "资源库中", "添加服务器")

    def close(self):
        if self.process:
            self.stream.close()
            self.sock.close()
            self.process.terminate()
            logs = self.process.communicate(timeout=10)[0]
            self.f.redact(logs.decode(errors="replace"))
            self.process = None

    def reopen(self):
        self.close()
        self.start()

    def observe(self, path, labels):
        deadline = time.monotonic() + 8
        while True:
            self.request("idle")
            nodes = self.request("tree")["nodes"]
            visible = [n for n in nodes if "offscreen" not in n.get("states", [])]
            shown = [n.get("label", "") for n in visible]
            if all(label in shown for label in labels) or time.monotonic() >= deadline:
                break
        controls = {n["key"]: dict(label=n.get("label", ""), value=n.get("value", ""),
                                    checked="checked" in n.get("states", [])) for n in visible if n.get("key")}
        windows = self.request("windows")["windows"]
        require(len(windows) == 1 and windows[0]["visible"] and windows[0]["kind"] == "content", "不是单个可见主窗口")
        summary = self.f.redact(json.dumps(dict(labels=shown, controls=controls), ensure_ascii=False))
        png = base64.b64decode(self.request("capture")["png"])
        path.write_bytes(png)
        return dict(json.loads(summary), image=digest(png))

    def screen(self, title, *labels):
        self.number += 1
        path = self.t.output / f"{self.t.scenario}-{self.number:02d}-{title}.png"
        seen = self.t.take(["screen", path.name], lambda: self.observe(path, labels))
        png = path.read_bytes()
        require(png.startswith(b"\x89PNG\r\n\x1a\n") and digest(png) == seen["image"], f"{title} 截图不符")
        require(all(label in seen["labels"] for label in labels), f"{title} 缺少预期文案")
        require(not any("调用成功" in label or "已连接" in label for label in seen["labels"]), "窗口误报调用成功")
        return seen["controls"]

    def press(self, key):
        if self.f:
            self.request("idle")
            self.request("act", key=key, action="press")

    def fill(self, **values):
        if self.f:
            for field, value in values.items():
                self.request("idle")
                self.request("act", key="mcp-" + field, action="setValue", text=value.replace("@/", str(self.f.home) + "/"))

    def form(self, data, edit=False):
        self.press("mcp-edit-" + self.t.identity if edit else "mcp-create")
        if not edit:
            controls = self.screen("新建", "新的 MCP 服务器", "Claude Code · 个人",
                                   "分配并启用后，Claude Code 会在新会话中运行此命令。请只添加可信命令。")
            require(controls["mcp-assigned"]["checked"], "默认分配未选中")
            if not data["Assigned"]:
                self.press("mcp-assigned")
        self.fill(name=data["Name"], command=data["CommandLine"], env=data["Environment"])
        controls = self.screen("填写", "保存" if edit else "添加")
        require(controls["mcp-command"]["value"] == data["CommandLine"] and
                controls["mcp-env"]["value"] == data["Environment"] and
                controls["mcp-name"]["value"] == data["Name"], "表单值不符")
        if not edit:
            require(controls["mcp-assigned"]["checked"] == data["Assigned"], "分配选择不符")

    def submit(self, kind, **params):
        if kind in ("add", "edit"):
            before = self.t.disk()
            self.form(params["Draft"], kind == "edit")
            require(self.t.disk() == before, "提交前已启动或写入")
            self.press("mcp-save")
        else:
            control = "enable" if kind in ("pause", "resume") else "assign"
            self.press("mcp-" + control + "-" + self.t.identity)
        self.screen("提交", "资源库中", "添加服务器")

    def row(self, name, assigned, enabled):
        label = "已暂停" if not enabled else "已写入 Claude Code" if assigned else "仅在资源库"
        controls = self.screen("列表", label, "编辑 " + name, "分配给 Claude Code · " + name, "启用 " + name)
        require(controls["mcp-assign-" + self.t.identity]["checked"] == assigned and
                controls["mcp-enable-" + self.t.identity]["checked"] == enabled, "行内开关或分配不符")
