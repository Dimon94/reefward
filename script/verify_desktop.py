"""用 MyGo 的原生窗口自动化协议复跑 #193 的主窗场景。"""

import base64
from contextlib import contextmanager, ExitStack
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


def choose_file(request, key, *moves):
    request("act", key="file", action="focus")
    key("Enter")
    for move in moves:
        key(move)
    key("Enter")


def unavailable(expect, path, previous):
    reason = f'在 {path.parent} 中找不到 "{path.name}"。请恢复文件或选择同目录的文件后重试'
    shown = expect("重试", "关闭", reason)
    assert previous not in shown and "复制路径" not in shown and "显示位置" not in shown, shown
    print("S11 读取失败，旧正文已清除", path, flush=True)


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
    hosted = os.getenv("RUNNER_ENVIRONMENT") == "github-hosted"
    demo = home / ".agents/skills/Demo/one/release"
    readme = demo / "README"
    guide = demo / "guide.txt"
    readme.write_text("版本说明的准备工作", encoding="utf-8")
    guide.write_text("核对版本范围。", encoding="utf-8")
    for repo_name, summary, body in [
        ("Demo/one", "整理提交记录", "选定两个版本。"),
        ("North/book", "撰写公告", "说明升级步骤。"),
    ]:
        directory = home / ".agents/skills" / repo_name / "release"
        original = directory / "SKILL.md"
        with original.open("a", encoding="utf-8") as f:
            f.write(f"\n{body}\n")
            if directory == demo:
                f.write("\n分段阅读。\n" * 40 + "\n## 文末核对\n")
        before = original.read_bytes()
        key("Tab")
        if directory == demo:
            key("Tab")
            key("Tab")
        request("idle")
        tree = request("tree")
        focused = next(n for n in tree["nodes"] if n["id"] == tree["focus"])
        assert "release" in focused["label"] and summary in focused["label"], focused
        print("同名行", focused["key"], focused["label"], flush=True)
        key("Enter")
        shown = expect("关闭", str(original), body, "复制路径", "显示位置",
                       f"name: release\ndescription: {summary}", f"{repo_name}　·　{summary}")
        assert "文末核对" not in shown
        print("S9/S12 打开", repo_name, body, original, flush=True)
        capture("reader-" + repo_name.split("/")[0])
        if directory == demo:
            key("End")
            expect("文末核对")
            capture("reader-end")
            press("locations")
            expect("来源　github.com/Demo/one", "检出　" + str(directory.parent),
                   "Codex · Pi · Antigravity　" + str(directory))
            capture("reader-locations")
            press("locations")
            choose_file(request, key, "Down")
            expect(str(readme), "版本说明的准备工作")
            choose_file(request, key, "End")
            expect(str(guide), "核对版本范围。")
            print("S10 滚动、来源、检出、安装、README、文本", guide, flush=True)
            capture("reader-text")
            if hosted:
                press("copy")
                expect("已复制路径")
            else:
                print("S10 剪贴板 Unknown，保留本机剪贴板", flush=True)
            if sys.platform == "darwin":
                press("show")
                expect("已请求显示文件位置", str(guide))
                print("S10 Finder 已接受显示请求", guide, flush=True)
            assert guide.read_text(encoding="utf-8") == "核对版本范围。"
            assert readme.read_text(encoding="utf-8") == "版本说明的准备工作"
            readme.unlink()
            choose_file(request, key, "Home", "Down")
            unavailable(expect, readme, "核对版本范围。")
            capture("reader-unavailable")
            press("retry")
            unavailable(expect, readme, "核对版本范围。")
            readme.write_text("恢复后的版本说明", encoding="utf-8")
            press("retry")
            expect(str(readme), "恢复后的版本说明")
            capture("reader-recovered")
            print("S11 重试仍失败，恢复后重试读到新正文", readme, flush=True)
        key("Escape")
        shown = expect("找到 2 个技能", "release")
        assert "关闭" not in shown and shown.count("release") == 2
        field = next(n for n in request("tree")["nodes"] if n.get("key") == "lookup")
        assert field["value"] == "ReLeAsE" and original.read_bytes() == before
        print("S9/S12 关闭", field["value"], "两条同名行，原件未变", flush=True)
        if directory == demo:
            original.unlink()
            press(focused["key"])
            unavailable(expect, original, body)
            capture("reader-missing")
            press("close")
            original.write_bytes(before)
            assert expect("找到 2 个技能", "release").count("release") == 2
            print("S11 原文缺失，关闭后仍有两条结果", flush=True)
    capture("reader-closed")
    if hosted:
        key("CmdOrCtrl+F")
        key("CmdOrCtrl+A")
        key("CmdOrCtrl+V")
        expect("找到 0 个技能")
        field = next(n for n in request("tree")["nodes"] if n.get("key") == "lookup")
        assert field["value"] == str(guide), field
        print("S10 粘贴读回", field["value"], flush=True)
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
    with ExitStack() as cleanup:
        if os.name == "nt":
            import _winapi
            import msvcrt

            original_registry = registry.read_bytes()
            locked = cleanup.enter_context(registry.open("rb"))
            msvcrt.locking(locked.fileno(), msvcrt.LK_NBLCK, 1)
            cleanup.callback(msvcrt.locking, locked.fileno(), msvcrt.LK_UNLCK, 1)
            share_read_write = 0x1 | 0x2
            backup_semantics = 0x02000000
            probe = _winapi.CreateFile(
                str(registry), _winapi.GENERIC_READ, share_read_write, 0,
                _winapi.OPEN_EXISTING, backup_semantics, 0
            )
            cleanup.callback(_winapi.CloseHandle, probe)
            try:
                first_byte, status = _winapi.ReadFile(probe, 1)
            except OSError as error:
                if error.winerror != 33:
                    raise
                print(f"S3 登记首字节拒读 WinError={error.winerror}", registry, flush=True)
            else:
                raise AssertionError(
                    f"S3 登记首字节读取返回 {first_byte!r}，WinError={status}。请检查文件锁。文件位置为 {registry}"
                )
        else:
            registry.chmod(0)
            cleanup.callback(registry.chmod, 0o600)
        press("scan")
        expect("无法读取登记，请检查文件和读取权限后重新扫描。文件位置为 " + str(registry))
    if os.name == "nt":
        assert registry.read_bytes() == original_registry, registry
        print("S3 解锁后读回登记，原件未变", registry, flush=True)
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
