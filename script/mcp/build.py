"""窗口和 MCP 分别取指定归档。只在临时目录构建和应用外部接线。"""
import json
import os
import shutil
import subprocess

from .fixture import ROOT, digest, require


WINDOW = "ef66cd58171b1dce24d3351a6e3204e22766dd2b"
MCP = "8caccfdab7679fa0e97cd5b9f074d854c87428e1"
PATCH = "87d3a5dcbceeaad4a5884d99d544a77a38f961993ca990f030946d13582cf884"


def sources(root):
    files = [root / "go.mod", root / "go.sum"]
    for directory in ["internal/mcp", "internal/personal"]:
        files.extend((root / directory).rglob("*.go"))
    return digest(json.dumps({str(p.relative_to(root)): digest(p.read_bytes()) for p in sorted(files)}).encode())


def build(fixture, wiring):
    root = fixture.root
    root.mkdir()
    for source in [[WINDOW], [MCP, "internal/mcp"]]:
        with subprocess.Popen(["git", "archive", *source], cwd=ROOT, stdout=subprocess.PIPE) as archive:
            subprocess.run(["tar", "-xf", "-"], cwd=root, stdin=archive.stdout, check=True)
            require(archive.wait() == 0, "导出指定提交失败")
    shutil.copytree(ROOT / "script/mcp", root / "script/mcp")
    env = {k: v for k, v in fixture.env.items() if k != "TEST_MODE"}
    env.update({key: os.environ[key] for key in ("PATH", "GOMODCACHE", "GOCACHE")})
    env.update(GOENV="off", GOPROXY="off", CGO_ENABLED="0")
    fixture.build_env = env
    subprocess.run(["go", "build", "-mod=readonly", "-o", fixture.panel, "./script/mcp"], env=env, cwd=root, check=True)
    if wiring:
        patch = wiring / "mcp-window.patch"
        require((wiring / "mcp-window.base").read_text().strip() == WINDOW and digest(patch.read_bytes()) == PATCH,
                "#193 窗口基线或补丁不匹配")
        subprocess.run(["git", "apply", "--whitespace=error", patch], cwd=root, check=True)
        binary = subprocess.check_output(["script/build_desktop.sh", "darwin/arm64", "--automation"],
                                         cwd=root, env=env, text=True).strip()
        fixture.binary = root / binary
    return sources(root)
