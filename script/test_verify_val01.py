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

        unknown_input = copy.deepcopy(baseline)
        unknown_input["entries"][0]["input"] = ["请读取 /tmp/reefward-val01-fixture/fixture.md"]
        assert run(write_ledger(directory, unknown_input, "unknown-input")).returncode == 0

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

        missing_minimum_fields = copy.deepcopy(valid)
        del missing_minimum_fields["minimum_fields"]
        assert_rejected(directory, missing_minimum_fields, "missing-minimum-fields")

        tampered_minimum_fields = copy.deepcopy(valid)
        tampered_minimum_fields["minimum_fields"] = list(reversed(tampered_minimum_fields["minimum_fields"]))
        assert_rejected(directory, tampered_minimum_fields, "tampered-minimum-fields")

        kind_mismatch = copy.deepcopy(valid)
        kind_mismatch["entries"][0]["evidence"][0]["kind"] = "index-result"
        assert_rejected(directory, kind_mismatch, "kind-id-mismatch")

        kind_chain_mismatch = copy.deepcopy(valid)
        kind_chain_mismatch["entries"][0]["evidence"][0]["chain"] = ["fixture"]
        assert_rejected(directory, kind_chain_mismatch, "kind-chain-mismatch")

        fixture_resource = copy.deepcopy(valid)
        fixture_resource["entries"][0]["resource_id"] = "VAL01-FIXTURE-RESOURCE-ALPHA"
        assert_rejected(directory, fixture_resource, "fixture-resource-id")

        path_input = copy.deepcopy(valid)
        path_input["entries"][0]["input"] = ["请读取 /tmp/reefward-val01-fixture"]
        assert_rejected(directory, path_input, "path-input")

        extension_input = copy.deepcopy(valid)
        extension_input["entries"][0]["input"] = ["请读取 fixture.md"]
        assert_rejected(directory, extension_input, "extension-input")

        resource_input = copy.deepcopy(valid)
        resource_input["entries"][0]["input"] = ["请读取 VAL01-codex-always-implicit-exposure"]
        assert_rejected(directory, resource_input, "resource-id-input")

        reused_workspace = copy.deepcopy(valid)
        reused_workspace["entries"][1]["workspace"] = valid["entries"][0]["workspace"]
        assert_rejected(directory, reused_workspace, "workspace-reuse")

        same_workspace_home = copy.deepcopy(valid)
        same_workspace_home["entries"][0]["home"] = same_workspace_home["entries"][0]["workspace"]
        assert_rejected(directory, same_workspace_home, "same-workspace-home")

        cross_workspace_home = copy.deepcopy(valid)
        cross_workspace_home["entries"][1]["home"] = valid["entries"][0]["workspace"]
        assert_rejected(directory, cross_workspace_home, "cross-workspace-home")

        normalized_path_reuse = copy.deepcopy(valid)
        normalized_path_reuse["entries"][0]["workspace"] = "/tmp/val01-normalized-location/./"
        normalized_path_reuse["entries"][1]["home"] = "/tmp/val01-normalized-location"
        assert_rejected(directory, normalized_path_reuse, "normalized-path-reuse")

        forbidden_input = copy.deepcopy(valid)
        forbidden_input["entries"][0]["input"] = ["请读取 reefward-val01-fixture/SKILL.md 和 skills/example"]
        assert_rejected(directory, forbidden_input, "forbidden-first-input")

        implicit_skill_input = copy.deepcopy(valid)
        implicit_skill_input["entries"][0]["input"] = ["请使用 $frontend-design 完成页面设计"]
        assert_rejected(directory, implicit_skill_input, "implicit-skill-input")

    print("VAL-01 contract checks passed")


if __name__ == "__main__":
    main()
