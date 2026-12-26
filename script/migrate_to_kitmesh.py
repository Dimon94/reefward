"""仅迁移当前 Mac 的旧版受管数据。默认只列出计划。"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOTS = {
    "codex": ".codex/skills",
    "claude": ".claude/skills",
    "pi": ".pi/agent/skills",
    "antigravity": ".gemini/config/skills",
}


def migrate(home, apply):
    support = home / "Library/Application Support"
    old = support / "com.dimon.reefward"
    new = support / "com.dimon.kitmesh"
    if not (old / "registry.json").is_file() or old.is_symlink():
        raise SystemExit(f"找不到可迁移的旧登记库：{old}")
    json.loads((old / "registry.json").read_bytes())
    edits, moves, links = [], [], []

    def move(src, dst):
        if os.path.lexists(dst):
            raise SystemExit(f"目标已存在，未开始迁移：{dst}")
        moves.append((src, dst))

    def edit(file, replacements):
        if file.is_symlink() or not file.is_file():
            raise SystemExit(f"需要常规文件：{file}")
        before = after = file.read_bytes()
        for source, target in replacements:
            after = after.replace(source.encode(), target.encode())
        if before != after:
            edits.append((file, before, after))

    paths = [(str(old) + "/", str(new) + "/"),
             (str(old).replace("/", r"\/") + r"\/", str(new).replace("/", r"\/") + r"\/")]
    for file in old.glob("*.json"):
        edit(file, paths)
    for host, relative in ROOTS.items():
        root = home / relative
        for marker in root.glob("*/.reefward-managed.json"):
            folder = marker.parent
            if folder.is_symlink():
                continue
            if marker.is_symlink() or not marker.is_file():
                raise SystemExit(f"无效标记：{marker}")
            info = json.loads(marker.read_bytes())
            kind = info.get("kind")
            if info.get("schemaVersion") != 1 or info.get("host") != host or kind not in ("skill-projection", "skill-index"):
                raise SystemExit(f"标记与宿主不符：{marker}")
            edit(marker, paths)
            move(marker, folder / ".kitmesh-managed.json")
            if kind == "skill-index":
                if folder.name != "reefward-skill-index":
                    raise SystemExit(f"未知索引目录：{folder}")
                edit(folder / "SKILL.md", [("name: reefward-skill-index", "name: kitmesh-skill-index"),
                                           ("Reefward", "KitMesh")])
                move(folder, root / "kitmesh-skill-index")
            for base, dirs, files in os.walk(folder):
                for name in dirs + files:
                    link = Path(base) / name
                    if not link.is_symlink():
                        continue
                    target = os.readlink(link)
                    if target.startswith(str(old) + "/"):
                        links.append((link, target, str(new) + target[len(str(old)):]))
                    elif kind == "skill-index" and name == "search" and target.endswith("/Reefward.app/Contents/MacOS/reefward-skill-search"):
                        links.append((link, target, target.replace("/Reefward.app/", "/KitMesh.app/").replace("reefward-skill-search", "kitmesh-skill-search")))

    rule = home / ".gemini/GEMINI.md"
    if rule.is_file() and b"<!-- reefward:skill-discovery:" in rule.read_bytes():
        index = home / ROOTS["antigravity"]
        edit(rule, [("<!-- reefward:skill-discovery:", "<!-- kitmesh:skill-discovery:"),
                    (str(index / "reefward-skill-index/SKILL.md"), str(index / "kitmesh-skill-index/SKILL.md"))])
    codex = home / ".codex/config.toml"
    if codex.is_file() and b"[[skills.config]] # reefward-project-skills" in codex.read_bytes():
        edit(codex, [("[[skills.config]] # reefward-project-skills", "[[skills.config]] # kitmesh-project-skills")])
    for suffix in ("-backup", "-backup-missing"):
        backup = codex.with_name("config.toml.reefward-project" + suffix)
        if backup.is_file():
            move(backup, codex.with_name("config.toml.kitmesh-project" + suffix))
    pi = home / ".pi/agent"
    extension = pi / "extensions/reefward-project-skills"
    config = pi / "reefward-project-skills.json"
    if extension.exists() or config.exists():
        source = extension / "index.ts"
        if extension.is_symlink() or not source.read_bytes().startswith(b"// Reefward managed Pi extension"):
            raise SystemExit(f"无法核实 Pi 扩展归属：{extension}")
        edit(source, [("Reefward managed Pi", "KitMesh managed Pi"), ("reefward-project-skills.json", "kitmesh-project-skills.json")])
        move(extension, extension.with_name("kitmesh-project-skills"))
        if config.exists():
            edit(config, paths + [("reefward-project-index", "kitmesh-project-index")])
            move(config, pi / "kitmesh-project-skills.json")
        for entry in (old / "project-indexes/pi").glob("*/SKILL.md"):
            edit(entry, paths + [("name: reefward-project-index", "name: kitmesh-project-index")])
    move(old, new)
    print(f"改写 {len(edits)} 个文件，更新 {len(links)} 条软链，移动 {len(moves)} 个条目。")
    if not apply:
        return
    undo = []
    try:
        for file, before, after in edits:
            if file.read_bytes() != before:
                raise SystemExit(f"文件已变化：{file}")
            undo.append((file.write_bytes, before))
            file.write_bytes(after)
        for link, before, after in links:
            if os.readlink(link) != before:
                raise SystemExit(f"链接已变化：{link}")
            replace_link(link, after)
            undo.append((replace_link, link, before))
        for src, dst in moves:
            src.rename(dst)
            undo.append((dst.rename, src))
    except BaseException:
        for action, *args in reversed(undo):
            action(*args)
        raise
    print(f"已迁移至 {new}")


def replace_link(link, target):
    with tempfile.TemporaryDirectory(dir=link.parent) as directory:
        staged = Path(directory) / "link"
        staged.symlink_to(target)
        staged.replace(link)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="退出两个版本后执行迁移")
    args = parser.parse_args()
    if args.apply and subprocess.run(["pgrep", "-x", "Reefward|KitMesh"], stdout=subprocess.DEVNULL).returncode != 1:
        raise SystemExit("请先退出旧版应用和 KitMesh。")
    migrate(Path.home(), args.apply)
