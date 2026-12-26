"""在当前检出构建 Panel，用同一次 CI 构建的自动化主窗口取证。"""
import json
import os
import subprocess

from .fixture import ROOT, digest, require


def sources():
    files = [ROOT / name for name in ("go.mod", "go.sum", "script/verify_mcp.py", "script/build_desktop.sh")]
    for directory in ("cmd", "internal", "script/mcp"):
        files.extend(p for p in (ROOT / directory).rglob("*") if p.suffix in (".go", ".py", ".png"))
    return digest(json.dumps({p.relative_to(ROOT).as_posix(): digest(p.read_bytes()) for p in sorted(files)}).encode())


def window(binary, env):
    require(binary.is_file(), "找不到主窗口，请传入当前 checkout 的 --automation 构建")
    info = json.loads(subprocess.check_output(["go", "version", "-m", "-json", binary], cwd=ROOT, env=env,
                                              stderr=subprocess.PIPE))
    settings = {s["Key"]: s["Value"] for s in info["Settings"]}
    require(info["Path"] == "github.com/Dimon94/kitmesh/cmd/kitmesh" and
            "kitmesh_automation" in settings.get("-tags", "").split(","), "请用 --automation 构建 KitMesh 主窗口")
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, env=env, text=True).strip()
    changes = subprocess.check_output(["git", "status", "--porcelain", "--", "cmd", "internal", "go.mod", "go.sum"],
                                      cwd=ROOT, env=env, stderr=subprocess.PIPE)
    require(not changes and settings.get("vcs.revision") == head and settings.get("vcs.modified") == "false",
            "窗口构建与当前提交不符，请在干净检出重新构建")
    return dict(sha256=digest(binary.read_bytes()), revision=head, target=settings["GOOS"] + "/" + settings["GOARCH"])


def build(fixture):
    env = {k: v for k, v in fixture.env.items() if k != "TEST_MODE"}
    env.update({k: os.environ[k] for k in ("PATH", "GOMODCACHE", "GOCACHE") if k in os.environ})
    env.update(GOENV="off", GOPROXY="off", CGO_ENABLED="0", GOFLAGS="-tags=mygo_nowebview -mod=readonly")
    fixture.build_env = env

    def compile_tool(output, package):
        proc = subprocess.run(["go", "build", "-buildvcs=false", "-o", output, package],
                              env=env, cwd=ROOT, capture_output=True)
        require(proc.returncode == 0, f"{package} 构建失败，请检查 Go 工具链和 GOMODCACHE 中的项目依赖")

    compile_tool(fixture.panel, "./script/mcp")
    if os.name == "nt":
        compile_tool(fixture.home / "echo.exe", "./script/mcp/echo")
