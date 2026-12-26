import hashlib
import json
import os
from pathlib import Path, PureWindowsPath
import secrets
import shutil
import subprocess
import sys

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
    command = "@/missing" if first == "failed" else "@/echo"
    return dict(type="stdio", command=command + (".exe" if os.name == "nt" else ""),
                args=[first, ""], env={"MODE": "${TEST_MODE}"})


def draft(name="demo", first=BLUE, assigned=True):
    return dict(Name=name, CommandLine=f'"{stdio(first)["command"]}" "{first}" ""', Environment=REF, Assigned=assigned)


def strings(value, transform):
    if isinstance(value, str):
        return transform(value)
    if isinstance(value, list):
        return [strings(item, transform) for item in value]
    if isinstance(value, dict):
        return {transform(key): strings(item, transform) for key, item in value.items()}
    return value


def command_text(path):
    return path.replace("\\", "\\\\").replace('"', '\\"')


def prefix(home):
    return str(home) + ("\\" if isinstance(home, PureWindowsPath) else "/")


def environment(home, config):
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), USERPROFILE=str(home),
               APPDATA=str(config), LOCALAPPDATA=str(home / "Local"), XDG_CONFIG_HOME=str(config),
               XDG_DATA_HOME=str(home / ".local/share"), XDG_CACHE_HOME=str(home / ".cache"),
               XDG_STATE_HOME=str(home / ".local/state"), TMPDIR=str(home), TEMP=str(home), TMP=str(home),
               LANG="zh_CN.UTF-8", TZ="Asia/Shanghai", TEST_MODE=secrets.token_hex(24))
    if os.name == "nt":
        system = Path(os.environ["SystemRoot"])
        env.update(SystemRoot=str(system), WINDIR=str(system), HOMEDRIVE=home.drive, HOMEPATH=str(home)[2:],
                   PATH=os.pathsep.join(map(str, [system / "System32", system, Path(sys.executable).parent])))
    else:
        env["PATH"] = os.defpath
    return env


class Fixture:
    def __init__(self, home, panel):
        self.home, self.panel = home, panel
        self.root = ROOT
        home.mkdir(mode=0o700)
        self.work = home / "work"
        self.work.mkdir()
        self.starts = home / "starts"
        self.host = home / ".claude.json"
        self.config = home / ("Library/Application Support" if sys.platform == "darwin" else ".config")
        self.private = self.config / "com.dimon.kitmesh/mcp"
        self.registry = self.private / "library/registry.json"
        self.env = environment(home, self.config)
        echo = home / ("echo.py" if os.name == "nt" else "echo")
        shutil.copyfile(ROOT / "script/mcp/echo.py", echo)
        self.samples = [echo]
        if os.name == "nt":
            self.samples.append(home / "echo.exe")
        else:
            echo.chmod(0o700)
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
            file.write_text(content, encoding="utf-8")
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
            if os.name != "nt":
                directory.chmod(0o500 if action == "lock" else 0o700)
            elif action == "lock":
                self.stage_lock = (directory / "stage.json").open("rb")
            else:
                self.stage_lock.close()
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

    def expand(self, value):
        directory = prefix(self.home)
        if isinstance(self.home, PureWindowsPath):
            return strings(value, lambda text: text.replace("@/", directory))

        def replace(text):
            return text.replace('"@/', '"' + command_text(directory)).replace("@/", directory)

        return strings(value, replace)

    def redact(self, value):
        directory = prefix(self.home)

        def replace(text):
            require(self.env["TEST_MODE"] not in text, "输出含展开值，已停止取证")
            return (text.replace(command_text(directory), "@/").replace(directory, "@/")
                    .replace(command_text(str(self.home)), "@")
                    .replace(str(self.home), "@").replace(self.home.as_posix(), "@"))

        return strings(value, replace)

    def disk(self):
        facts = dict(host=stamp(self.host), registry=stamp(self.registry),
                     starts=len(self.starts.read_text().splitlines()) if self.starts.exists() else 0,
                     samples=[stamp(p) for p in self.samples])
        if self.host.exists():
            try:
                doc = json.loads(self.host.read_bytes(), object_pairs_hook=unique)
            except json.JSONDecodeError:
                return dict(facts, damaged=True)
            servers = doc["mcpServers"]
            targets = {k: servers.pop(k) for k in ("demo", "green", "second", "taken") if k in servers}
            facts["targets"] = self.redact(targets)
            require(self.expand(facts["targets"]) == targets, "个人入口命令路径转义不一致")
            neighbors = json.dumps(doc, sort_keys=True)
            require(self.env["TEST_MODE"] not in neighbors, "输出含展开值，已停止取证")
            facts["neighbors"] = digest(neighbors.encode())
        return facts

    def submit(self, request):
        raw = json.dumps(self.expand(request))
        proc = subprocess.run([self.panel], cwd=self.work, env=self.env, input=raw,
                              encoding="utf-8", capture_output=True, timeout=10)
        if request.get("Interrupt"):
            require(proc.returncode == 73, "未在真实替换后中断")
            return {"interrupted": proc.returncode}
        require(proc.returncode == 0, "Panel 调用失败")
        snapshot = json.loads(proc.stdout)
        redacted = self.redact(snapshot)
        for index, entry in enumerate(snapshot.get("Entries") or []):
            require(self.expand(redacted["Entries"][index]["Server"]) == entry["Server"],
                    "资源库命令路径转义不一致")
        return redacted

    def call(self, name, first):
        cli = shutil.which("claude")
        require(cli, "未找到 Claude Code，完整调用验收需要安装 Claude Code")
        return self.redact(session(cli, self.work, self.env, name, first))
