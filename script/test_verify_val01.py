#!/usr/bin/env python3
"""VAL-01 公开校验入口的合同回归检查。"""

import copy
import json
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
VERIFY = ROOT / "script" / "verify_val01.py"
LEDGER = ROOT / "docs" / "acceptance" / "val-01-ledger.json"


def run(ledger, fixture=False):
    command = [sys.executable, "-B", str(VERIFY), "--ledger", str(ledger)]
    if fixture:
        command.append("--fixture")
    return subprocess.run(command, cwd=ROOT, capture_output=True, text=True)


def write_ledger(directory, document, name):
    path = directory / f"{name}.json"
    path.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return path


def positive_entry(document):
    entry = document["entries"][0]
    entry.update(
        {
            "status": "是",
            "host_version": "codex 1.0",
            "version_source": "codex --version",
            "workspace": "/tmp/val01-positive-workspace",
            "home": "/tmp/val01-positive-home",
            "session": "positive.codex.always.implicit-exposure",
            "session_start": "2026-12-21T12:00:00Z",
            "reefward_commit": "abc1234",
            "evidence_path": "/tmp/val01-positive/evidence.json",
            "sha256": "a" * 64,
            "unknown_reason": "",
            "input": ["把列表渲染重构成组合式函数并补回归测试"],
            "evidence": [
                {
                    "id": "codex/always/implicit-exposure/positive.codex.always.implicit-exposure/first-session",
                    "kind": "first-session",
                    "chain": ["real-host", "real-model-chain"],
                    "note": "公开入口读回真实首轮会话。",
                }
            ],
        }
    )


def assert_rejected(directory, document, name):
    result = run(write_ledger(directory, document, name))
    assert result.returncode != 0, f"{name} 应被拒绝：{result.stdout}{result.stderr}"


def main():
    with tempfile.TemporaryDirectory(prefix="val01-contract-") as temporary:
        directory = Path(temporary)

        baseline = json.loads(LEDGER.read_text(encoding="utf-8"))
        assert run(LEDGER, fixture=True).returncode == 0

        valid = copy.deepcopy(baseline)
        positive_entry(valid)
        assert run(write_ledger(directory, valid, "positive")).returncode == 0

        unknown_recovery = copy.deepcopy(valid)
        unknown_recovery["entries"][0]["recovery"] = "Unknown"
        assert_rejected(directory, unknown_recovery, "unknown-recovery")

        for chain, name in ((["loopback"], "loopback-only"), (["fixture"], "fixture-only")):
            rejected = copy.deepcopy(valid)
            rejected["entries"][0]["evidence"][0]["chain"] = chain
            assert_rejected(directory, rejected, name)

        missing = copy.deepcopy(valid)
        del missing["entries"][0]["version_source"]
        assert_rejected(directory, missing, "missing-version-source")

        kind_mismatch = copy.deepcopy(valid)
        kind_mismatch["entries"][0]["evidence"][0]["kind"] = "index-result"
        assert_rejected(directory, kind_mismatch, "kind-id-mismatch")

        reused_workspace = copy.deepcopy(valid)
        reused_workspace["entries"][1]["workspace"] = valid["entries"][0]["workspace"]
        assert_rejected(directory, reused_workspace, "workspace-reuse")

        forbidden_input = copy.deepcopy(valid)
        forbidden_input["entries"][0]["input"] = ["请读取 reefward-val01-fixture/SKILL.md 和 skills/example"]
        assert_rejected(directory, forbidden_input, "forbidden-first-input")

    print("VAL-01 contract checks passed")


if __name__ == "__main__":
    main()
