import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import time


def skill(path, name, description, body):
    path.mkdir(parents=True, exist_ok=True)
    (path / "SKILL.md").write_text(
        f"---\nname: {name}\ndescription: {description}\n---\n{body}\n", encoding="utf-8"
    )


def load_rows(path, mode):
    if mode == "cliTop5":
        rows = json.loads(path.read_text(encoding="utf-8"))
    else:
        with path.open(encoding="utf-8") as catalog:
            rows = list(csv.DictReader(catalog, delimiter="\t"))
    return {row["name"]: row for row in rows}


def start_and_read(app, home, log, index, mode, witness):
    binary = str(app / "Contents/MacOS/Reefward")
    proc = subprocess.Popen([
        "/usr/bin/open", "-n", "-W", "--env", f"HOME={home}", "--env", f"CFFIXED_USER_HOME={home}",
        "--stdout", str(log), "--stderr", str(log), app,
    ])
    pid = None
    try:
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline and proc.poll() is None:
            if pid is None:
                running = subprocess.check_output(["/bin/ps", "-axo", "pid=,comm="], text=True)
                for line in running.splitlines():
                    process_id, command = line.strip().split(maxsplit=1)
                    if command == binary:
                        pid = int(process_id)
                        break
            if pid is not None and index.is_file():
                rows = load_rows(index, mode)
                if rows.get("startup-witness", {}).get("description") == witness:
                    return pid, rows
            time.sleep(0.05)
        raise RuntimeError(f"Reefward 启动证据未出现：{log}")
    finally:
        if proc.poll() is None:
            if pid is not None:
                os.kill(pid, signal.SIGTERM)
            else:
                proc.terminate()
            proc.wait(timeout=5)


def run_case(app, home, mode, install_a):
    originals = home / "originals"
    originals.mkdir(parents=True)
    registry = home / "Library/Application Support/com.dimon.reefward/registry.json"
    registry.parent.mkdir(parents=True)
    git_env = {
        **os.environ,
        "HOME": str(home),
        "XDG_CONFIG_HOME": str(home),
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": "/dev/null",
    }

    def git(*args):
        subprocess.run(["/usr/bin/git", "-C", originals, *args], env=git_env, check=True, stdout=subprocess.DEVNULL)

    names = (["a"] if install_a else []) + ["b", "startup-witness"]
    git("init", "-b", "main")
    for name in names:
        skill(originals / name, name, "before startup", f"Original {name}")
    git("add", "--all")
    git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-m", "Cold start fixture")

    identity = [{"skillSourceKey": str(originals), "repositoryRelativePath": name} for name in names]
    registry.write_text(json.dumps({
        "schemaVersion": 3,
        "projectScanRoots": [
            {"canonicalPath": str(originals / name), "asFoundPath": str(originals / name)} for name in names
        ],
        "sourceMappings": {},
        "checkoutObservations": {},
        "managedSkills": [
            {**item, "upstreamCheckoutCanonicalPath": str(originals), "directorySlug": item["repositoryRelativePath"]}
            for item in identity
        ],
        "visibilityClaims": [{**item, "host": "codex", "exposureLevel": "indexed"} for item in identity],
        "indexModes": {"codex": mode},
    }), encoding="utf-8")
    host = home / ".codex/skills"
    index = host / "reefward-skill-index" / ("catalog.tsv" if mode == "catalog" else "index.json")
    first_pid, before = start_and_read(app, home, home / "initial.log", index, mode, "before startup")
    body = host / "b/SKILL.md"
    marker = host / "b/.reefward-managed.json"
    body.write_bytes(body.read_bytes() + b"\nmanual edit\n")
    expected_body, expected_marker = body.read_bytes(), marker.read_bytes()
    original_b = (originals / "b/SKILL.md").read_bytes()
    registry_bytes = registry.read_bytes()
    sentinel = home / ".pi/agent/skills/sentinel"
    sentinel.parent.mkdir(parents=True)
    sentinel.write_text("unselected host", encoding="utf-8")
    skill(originals / "startup-witness", "startup-witness", "after startup", "Only upstream changed")
    second_pid, after = start_and_read(app, home, home / "restart.log", index, mode, "after startup")

    assert first_pid != second_pid
    assert {**before, "startup-witness": after["startup-witness"]} == after
    assert set(after) == set(names)
    assert body.read_bytes() == expected_body
    assert marker.read_bytes() == expected_marker
    assert (originals / "b/SKILL.md").read_bytes() == original_b
    assert registry.read_bytes() == registry_bytes
    assert list(sentinel.parent.iterdir()) == [sentinel] and sentinel.read_text(encoding="utf-8") == "unselected host"
    if mode == "cliTop5":
        index_dir = index.parent
        matches = subprocess.check_output([index_dir / "search", "b"], cwd=index_dir, text=True).splitlines()
        assert str(body) in matches

    return {
        "mode": mode,
        "A": install_a,
        "pids": [first_pid, second_pid],
        "B_protected_body": hashlib.sha256(expected_body).hexdigest(),
        "B_marker": hashlib.sha256(expected_marker).hexdigest(),
        "B_row": after["b"],
        "startup_witness": after["startup-witness"],
    }


def main():
    parser = argparse.ArgumentParser(description="用独立 Reefward 进程重开隔离 S10 家目录。")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True)
    built = Path(".build/DerivedData/Build/Products/Debug/Reefward.app").resolve(strict=True)
    bundle = output / "Reefward.app"
    shutil.copytree(built, bundle, symlinks=True)
    results = [
        run_case(bundle, output / f"{mode}-A-{install}", mode, install)
        for mode in ("catalog", "cliTop5") for install in (False, True)
    ]
    evidence = output / "readback.json"
    evidence.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(evidence)


if __name__ == "__main__":
    main()
