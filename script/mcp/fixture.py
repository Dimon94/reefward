import hashlib
import json
from pathlib import Path
import secrets
import shutil
import subprocess

from .session import session


ROOT = Path(__file__).resolve().parents[2]
BLUE = "blue sky"
REF = "MODE=${TEST_MODE}"


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def stamp(path):
    if not path.exists():
        return None
    info = path.stat()
    return [info.st_ino, info.st_mtime_ns, digest(path.read_bytes())]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def unique(pairs):
    require(len(pairs) == len(dict(pairs)), "个人文件包含重名键")
    return dict(pairs)


def stdio(first=BLUE):
    return dict(type="stdio", command="@/missing" if first == "failed" else "@/echo",
                args=[first, ""], env={"MODE": "${TEST_MODE}"})


def draft(name="demo", first=BLUE, assigned=True):
    return dict(Name=name, CommandLine=f'{stdio(first)["command"]} "{first}" ""', Environment=REF, Assigned=assigned)


class Fixture:
    def __init__(self, home, panel):
        self.home, self.panel = home, panel
        self.root = panel.parent / "src"
        self.work = home / "work"
        self.work.mkdir(parents=True)
        self.host = home / ".claude.json"
        self.config = home / "Library/Application Support"
        self.private = self.config / "com.dimon.kitmesh/mcp"
        self.registry = self.private / "library/registry.json"
        self.env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), PATH="/usr/bin:/bin",
                        XDG_CONFIG_HOME=str(self.config), LANG="zh_CN.UTF-8", TZ="Asia/Shanghai",
                        TEST_MODE=secrets.token_hex(24), TMPDIR=str(home))
        echo = home / "echo"
        shutil.copyfile(ROOT / "script/mcp/echo.py", echo)
        echo.chmod(0o700)
        self.samples = [echo]
        for path, content in {
            ".codex/config.toml": 'model = "fixture"',
            ".pi/agent/settings.json": "{}",
            ".gemini/settings.json": "{}",
            ".claude/skills/sample/SKILL.md": "---\nname: sample\ndescription: 样本\n---\n# 样本\n",
            ".claude/plugins/sample/.mcp.json": '{"mcpServers":{}}',
            "other/.mcp.json": '{"mcpServers":{"project":{"command":"sample"}}}',
        }.items():
            file = home / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(content)
            self.samples.append(file)
        self.replace({"projects": {str(home / "other"): {"allowedTools": ["Read"]}},
                      "unknown": {"nested": [True, 7]}, "mcpServers": {"manual": {"command": "/usr/bin/false"}}})

    def replace(self, doc):
        temp = self.host.with_suffix(".new")
        temp.write_text(json.dumps(doc, indent=2))
        temp.replace(self.host)

    def change(self, action):
        directory = self.private / "projection"
        if action in ("lock", "unlock"):
            directory.chmod(0o500 if action == "lock" else 0o700)
        elif action == "block-slot":
            (directory / "slot.json").mkdir(parents=True)
        elif action == "free-slot":
            (directory / "slot.json").rmdir()
        elif action == "missing":
            self.host.unlink()
        elif action == "damage":
            self.saved = self.host.read_bytes()
            self.host.write_text("{")
        elif action == "repair":
            self.host.write_bytes(self.saved)
        elif action == "same":
            temp = self.host.with_suffix(".new")
            temp.write_bytes(self.host.read_bytes())
            temp.replace(self.host)
        else:
            doc = json.loads(self.host.read_bytes())
            servers = doc["mcpServers"]
            if action == "neighbors":
                unknown = doc.setdefault("unknown", {})
                unknown["revision"] = unknown.get("revision", 0) + 1
                key = f"latest-{unknown['revision']}"
                doc.setdefault("projects", {})[key] = {"allowedTools": []}
                servers[key] = {"command": "/usr/bin/false"}
            elif action == "drift":
                self.saved = self.host.read_bytes()
                servers["demo"]["command"] = "external"
            elif action == "occupy":
                servers["taken"] = servers["demo"]
            elif action == "release":
                del servers["taken"]
            else:
                raise ValueError(action)
            self.replace(doc)
        return self.disk()

    def redact(self, raw):
        require(self.env["TEST_MODE"] not in raw, "输出含展开值，已停止取证")
        return raw.replace(str(self.home), "@")

    def disk(self):
        starts = self.home / "starts"
        facts = dict(host=stamp(self.host), registry=stamp(self.registry),
                     starts=len(starts.read_text().splitlines()) if starts.exists() else 0,
                     samples=[stamp(p) for p in self.samples])
        if self.host.exists():
            try:
                doc = json.loads(self.redact(self.host.read_text()), object_pairs_hook=unique)
            except json.JSONDecodeError:
                return dict(facts, damaged=True)
            servers = doc["mcpServers"]
            facts["targets"] = {k: servers.pop(k) for k in ("demo", "green", "second", "taken") if k in servers}
            facts["neighbors"] = digest(json.dumps(doc, sort_keys=True).encode())
        return facts

    def submit(self, request):
        raw = json.dumps(request).replace("@/", str(self.home) + "/")
        proc = subprocess.run([self.panel], cwd=self.work, env=self.env, input=raw,
                              text=True, capture_output=True, timeout=10)
        if request.get("Interrupt"):
            require(proc.returncode == 73, "未在真实替换后中断")
            return {"interrupted": proc.returncode}
        require(proc.returncode == 0, "Panel 调用失败")
        return json.loads(self.redact(proc.stdout))

    def call(self, name, first):
        answer = session(shutil.which("claude"), self.work, self.env, name, first)
        self.redact(json.dumps(answer))
        return answer
