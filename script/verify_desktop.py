"""用 MyGo 的原生窗口自动化协议复跑 #193 的主窗场景。"""

import base64
from contextlib import contextmanager
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def write_skill(directory, name, summary):
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "SKILL.md").write_text(
        f"---\nname: {name}\ndescription: {summary}\n---\n# {summary}\n", encoding="utf-8"
    )


def fixture(home, env):
    for repo, rows in {
        "Demo/one": [("release", "整理提交记录"), ("review", "检查改动")],
        "Demo/two": [("outline", "提取文章提纲")],
        "North/book": [("release", "撰写公告")],
    }.items():
        root = home / ".agents/skills" / repo
        for name, summary in rows:
            write_skill(root / name, name, summary)
        subprocess.run(["git", "init", "-q", root], env=env, check=True)
        subprocess.run(["git", "-C", root, "remote", "add", "origin",
                        f"https://github.com/{repo}.git"], env=env, check=True)


def exercise(stream, home, config, output):
    def request(method, **params):
        stream.write((json.dumps(dict(id=1, method=method, params=params)) + "\n").encode())
        reply = json.loads(stream.readline())
        if "error" in reply:
            raise RuntimeError(reply)
        return reply["result"]

    def expect(*labels):
        deadline = time.monotonic() + 10
        while True:
            request("idle")
            nodes = request("tree")["nodes"]
            shown = [n.get("label", "") for n in nodes if "offscreen" not in n.get("states", [])]
            if all(label in shown for label in labels):
                print(json.dumps(shown, ensure_ascii=False), flush=True)
                return shown
            if time.monotonic() >= deadline:
                raise AssertionError((labels, nodes))

    def capture(name):
        (output / f"{name}.png").write_bytes(base64.b64decode(request("capture")["png"]))

    def key(name):
        request("input", events=[dict(type="key", key=name)])

    def press(name):
        request("act", key=name, action="press")

    def search(query, count, rows):
        key("CmdOrCtrl+F")
        request("idle")
        key("CmdOrCtrl+A")
        request("input", events=[dict(type="text", text=query)])
        shown = expect(f"找到 {count} 个技能", *rows)
        assert sorted(s for s in shown if s in {"release", "review", "outline"}) == sorted(rows), shown
        field = next(n for n in request("tree")["nodes"] if n.get("key") == "lookup")
        assert field["value"] == query, field

    windows = request("windows")["windows"]
    print(sys.platform, windows, flush=True)
    assert len(windows) == 1 and windows[0]["kind"] == "content" and windows[0]["visible"]
    total = "个人 · 4 个技能"
    owner = "Demo　2 个仓库 · 3 个技能"
    repo = "Demo/one　2 个技能"
    start = expect(total, owner, "North/book　1 个技能", "目录情况　1 个目录可用 · 4 个尚未创建")
    assert repo not in start and "release" not in start
    request("act", key="owner:Demo", action="focus")
    key("Enter")
    expect(repo, "Demo/two　1 个技能")
    press("repo:Demo/one")
    expect("release", "review", "Codex · Pi · Antigravity")
    capture("groups")
    press("owner:Demo")
    assert "review" not in expect(owner)
    press("owner:Demo")
    expect("review")
    search("demo", 3, ["release", "review", "outline"])
    search("one", 2, ["release", "review"])
    search("ReLeAsE", 2, ["release", "release"])
    capture("lookup")
    for summary in ("整理提交记录", "撰写公告"):
        key("Tab")
        if summary == "整理提交记录":
            key("Tab")
            key("Tab")
        request("idle")
        tree = request("tree")
        focused = next(n for n in tree["nodes"] if n["id"] == tree["focus"])
        assert "release" in focused["label"] and summary in focused["label"], focused
        print("同名行", focused["key"], focused["label"], flush=True)
    search("提纲", 1, ["outline"])
    search("找不到", 0, [])
    expect("没有匹配的技能。试试其他名称或简介。")
    key("Escape")
    restored = expect(total, "review", "release")
    assert "outline" not in restored
    press("roots")
    expect(str(home / ".claude/skills") + " 尚未创建。创建后重新扫描即可。")
    capture("roots")
    press("roots")
    bad = home / ".agents/skills/bad"
    bad.mkdir()
    (bad / "SKILL.md").write_text("invalid")
    press("scan")
    expect("扫描不完整。请检查目录情况，修复后重新扫描。", total)
    write_skill(bad, "fixed", "修复后重扫")
    press("scan")
    expect("个人 · 5 个技能", "本机　1 个技能")
    registry = config / "com.dimon.kitmesh/registry.json"
    registry.parent.mkdir(parents=True, exist_ok=True)
    for data, reason in [
        ("{", "登记已损坏，请修复文件后重新扫描。"),
        ('{"schemaVersion":4}', "登记版本过高，请升级 KitMesh 后重新扫描。"),
    ]:
        registry.write_text(data)
        press("scan")
        blocked = expect(reason + "文件位置为 " + str(registry))
        assert "我的技能" not in blocked and registry.read_text() == data
    if os.name == "nt":
        subprocess.run(["icacls", registry, "/deny", "*S-1-1-0:(RD)"], check=True)
    else:
        registry.chmod(0)
    try:
        press("scan")
        expect("无法读取登记，请检查文件和读取权限后重新扫描。文件位置为 " + str(registry))
    finally:
        if os.name == "nt":
            subprocess.run(["icacls", registry, "/remove:d", "*S-1-1-0"], check=True)
        else:
            registry.chmod(0o600)
    registry.write_text('{"schemaVersion":1,"projectScanRoots":[],"sourceMappings":{},"checkoutObservations":{}}')
    press("scan")
    expect("个人 · 5 个技能", owner)
    root = home / ".agents/skills"
    root.rename(home / "outside")
    press("scan")
    expect("还没有个人技能。添加技能后重新扫描。", "个人 · 0 个技能")
    root.write_text("not a directory")
    press("scan")
    expect("扫描失败。请检查目录和读取权限后重新扫描。", "个人 · 0 个技能")


@contextmanager
def automation_stream(process, address):
    family = socket.AF_INET if isinstance(address, tuple) else socket.AF_UNIX
    deadline = time.monotonic() + 15
    while process.poll() is None and time.monotonic() < deadline:
        with socket.socket(family) as conn:
            conn.settimeout(15)
            try:
                conn.connect(address)
            except (FileNotFoundError, ConnectionRefusedError):
                try:
                    process.wait(timeout=0.02)
                except subprocess.TimeoutExpired:
                    pass
                continue
            with conn.makefile("rwb", buffering=0) as stream:
                yield stream
            return
    raise RuntimeError(f"无法连接原生窗口 {address}，请检查启动日志和 --automation 构建。")


def main():
    binary, output = (Path(arg).resolve() for arg in sys.argv[1:])
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        home = Path(temp).resolve()
        config = home / ("Library/Application Support" if sys.platform == "darwin" else ".config")
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), USERPROFILE=str(home),
                   APPDATA=str(config), LOCALAPPDATA=str(home / "Local"), XDG_CONFIG_HOME=str(config),
                   XDG_DATA_HOME=str(home / ".local/share"), XDG_CACHE_HOME=str(home / ".cache"),
                   LANG="zh_CN.UTF-8", TZ="Asia/Shanghai")
        fixture(home, env)
        if os.name == "nt":
            with socket.socket() as port:
                port.bind(("127.0.0.1", 0))
                address = port.getsockname()
            env["MYGO_AUTOMATION"] = f"tcp:{address[0]}:{address[1]}"
        else:
            address = env["MYGO_AUTOMATION"] = str(home / "app.sock")
        print("启动", binary, env["MYGO_AUTOMATION"], flush=True)
        with subprocess.Popen([binary], env=env, cwd=home) as process:
            try:
                with automation_stream(process, address) as stream:
                    exercise(stream, home, config, output)
            finally:
                process.terminate()


if __name__ == "__main__":
    main()
