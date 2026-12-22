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
RECORD = ROOT / "script" / "record_val06.py"
LEDGER = ROOT / "docs" / "acceptance" / "val-01-ledger.json"


def run(ledger, fixture=False):
    command = [sys.executable, "-B", str(VERIFY), "--ledger", str(ledger)]
    if fixture:
        command.append("--fixture")
    return subprocess.run(command, cwd=ROOT, capture_output=True, text=True)


def run_record(ledger, record, output):
    record_path = output.parent / "record.json"
    record_path.write_text(json.dumps(record, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return subprocess.run(
        [
            sys.executable,
            "-B",
            str(RECORD),
            "--ledger",
            str(ledger),
            "--record",
            str(record_path),
            "--output",
            str(output),
        ],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )


def write_ledger(directory, document, name):
    path = directory / f"{name}.json"
    path.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return path


def positive_entry(document, index=0):
    entry = document["entries"][index]
    observation_kinds = {
        "implicit-exposure": "first-session",
        "skill-index": "index-result",
        "explicit-invocation": "explicit-invocation",
    }
    kind = observation_kinds[entry["observation"]]
    session = f"positive.{entry['host']}.{entry['level']}.{entry['observation']}"
    evidence_note = "公开入口读回真实首轮会话。"
    if kind == "index-result":
        evidence_note = "公开入口分别读回 static-table 与 cli-top5 两种索引模式。"
    entry.update(
        {
            "status": "是",
            "skill_name": "reefward-val01-fixture",
            "host_version": "codex 1.0",
            "version_source": "codex --version",
            "workspace": f"/tmp/val01-positive-workspace-{index}",
            "home": f"/tmp/val01-positive-home-{index}",
            "session": session,
            "session_start": "2026-12-21T12:00:00Z",
            "reefward_commit": "abc1234",
            "evidence_path": f"/tmp/val01-positive/evidence-{index}.json",
            "sha256": f"{index + 1:064x}",
            "unknown_reason": "",
            "evidence": [
                {
                    "id": f"{entry['host']}/{entry['level']}/{entry['observation']}/{session}/{kind}",
                    "kind": kind,
                    "chain": ["real-host", "real-model-chain"],
                    "note": evidence_note,
                }
            ],
        }
    )
    entry.pop("home_mode", None)
    if entry["observation"] == "skill-index":
        entry["index_evidence"] = {
            "static-table": {
                "path": f"/tmp/val01-positive/index-static-{index}.json",
                "sha256": f"{index + 101:064x}",
            },
            "cli-top5": {
                "path": f"/tmp/val01-positive/index-cli-{index}.json",
                "sha256": f"{index + 201:064x}",
            },
        }
    if entry["observation"] == "implicit-exposure":
        entry["input"] = ["把列表渲染重构成组合式函数并补回归测试"]
    else:
        entry.pop("input", None)


def assert_rejected(directory, document, name):
    result = run(write_ledger(directory, document, name))
    assert result.returncode != 0, f"{name} 应被拒绝：{result.stdout}{result.stderr}"


def val06_evidence(entry):
    evidence_session = "val06.independent.session"
    kind = "val06-update-readback"
    return {
        "producer": "VAL-06",
        "session": evidence_session,
        "host_version": "host 1.0",
        "workspace": "/tmp/val06-workspace",
        "home": "/tmp/val06-home",
        "reefward_commit": "abc1234",
        "resource_id": "VAL06-RESOURCE-A",
        "path": "/tmp/val06-evidence.json",
        "note": "真实宿主观察记录。",
        "id": f"{entry['host']}/{entry['level']}/{entry['observation']}/{evidence_session}/{kind}",
        "kind": kind,
        "chain": ["real-host", "real-model-chain"],
        "home_mode": "default-login",
        "sha256": "a" * 64,
    }


def main():
    with tempfile.TemporaryDirectory(prefix="val01-contract-") as temporary:
        directory = Path(temporary)

        baseline = json.loads(LEDGER.read_text(encoding="utf-8"))
        assert run(LEDGER).returncode == 0
        assert run(LEDGER, fixture=True).returncode == 0

        val06_append = copy.deepcopy(baseline)
        for entry in val06_append["entries"]:
            entry["evidence"] = [item for item in entry["evidence"] if item.get("producer") != "VAL-06"]
        val06_append["entries"][0]["evidence"].append(val06_evidence(val06_append["entries"][0]))
        assert run(write_ledger(directory, val06_append, "val06-append")).returncode == 0

        val06_unredacted_path = copy.deepcopy(val06_append)
        val06_unredacted_path["entries"][0]["evidence"][-1]["path"] = "/Users/example/val06-evidence.json"
        assert_rejected(directory, val06_unredacted_path, "val06-unredacted-path")

        val06_short_sha = copy.deepcopy(val06_append)
        val06_short_sha["entries"][0]["evidence"][-1]["sha256"] = "a" * 63
        assert_rejected(directory, val06_short_sha, "val06-short-sha256")

        val06_unknown_kind = copy.deepcopy(val06_append)
        val06_unknown_kind["entries"][0]["evidence"][-1]["kind"] = "val06-unrecognized"
        val06_unknown_kind["entries"][0]["evidence"][-1]["id"] = val06_unknown_kind["entries"][0]["evidence"][-1]["id"].replace(
            "val06-update-readback", "val06-unrecognized"
        )
        assert_rejected(directory, val06_unknown_kind, "val06-unknown-kind")

        val06_fixture_chain = copy.deepcopy(val06_append)
        val06_fixture_chain["entries"][0]["evidence"][-1]["chain"] = ["fixture"]
        assert_rejected(directory, val06_fixture_chain, "val06-fixture-chain")

        mixed_record_entry = copy.deepcopy(baseline["entries"][1])
        mixed_record = copy.deepcopy(mixed_record_entry)
        mixed_record["producer"] = "VAL-06"
        mixed_record["evidence"] = [
            val06_evidence(mixed_record_entry),
            {
                "id": f"{mixed_record_entry['host']}/{mixed_record_entry['level']}/{mixed_record_entry['observation']}/{mixed_record_entry['session']}/baseline-unknown",
                "kind": "baseline-unknown",
                "chain": ["fixture"],
                "note": "混入的非 VAL-06 evidence。",
            },
        ]
        mixed_output = directory / "mixed-record-output.json"
        mixed_result = run_record(LEDGER, mixed_record, mixed_output)
        assert mixed_result.returncode != 0, "VAL-06 record 混入非 val06-* evidence 时应被拒绝"
        assert not mixed_output.exists(), "被拒绝的混合 record 不得写入输出"

        valid = copy.deepcopy(baseline)
        positive_entry(valid)
        assert run(write_ledger(directory, valid, "positive")).returncode == 0

        nonimplicit_input = copy.deepcopy(valid)
        nonimplicit_input["entries"][1]["input"] = ["请处理一个模块接口整理业务请求，返回最相关的本地指导和资源标识。"]
        assert run(write_ledger(directory, nonimplicit_input, "nonimplicit-input")).returncode == 0

        unknown_input = copy.deepcopy(baseline)
        unknown_input["entries"][0].update(
            {
                "status": "Unknown",
                "skill_name": "Unknown",
                "unknown_reason": "VAL-02 待验证",
                "input": ["请读取 /tmp/reefward-val01-fixture/fixture.md"],
                "evidence": [
                    {
                        "id": "codex/always/implicit-exposure/unknown.session/baseline-unknown",
                        "kind": "baseline-unknown",
                        "chain": ["fixture"],
                        "note": "基线 Unknown 占位。",
                    }
                ],
                "session": "unknown.session",
                "workspace": "Unknown",
                "home": "Unknown",
            }
        )
        unknown_input["entries"][0].pop("home_mode", None)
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

        observation_kind_substitute = copy.deepcopy(valid)
        observation_kind_substitute["entries"][0]["evidence"][0].update(
            {
                "id": "codex/always/implicit-exposure/positive.codex.always.implicit-exposure/index-result",
                "kind": "index-result",
                "note": "公开入口读回索引结果。",
            }
        )
        assert_rejected(directory, observation_kind_substitute, "observation-kind-substitute")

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

        fixture_name_case = copy.deepcopy(valid)
        fixture_name_case["entries"][0]["input"] = ["请使用 REEFWARD-VAL01-FIXTURE 完成验证"]
        assert_rejected(directory, fixture_name_case, "fixture-name-case-variant")

        fixture_resource_case = copy.deepcopy(valid)
        fixture_resource_case["entries"][0]["input"] = ["请使用 val01-fixture-resource-alpha 完成验证"]
        assert_rejected(directory, fixture_resource_case, "fixture-resource-case-variant")

        generic_skill_name = copy.deepcopy(valid)
        generic_skill_name["entries"][0]["input"] = ["请使用 frontend-design 完成页面设计"]
        assert_rejected(directory, generic_skill_name, "generic-skill-name-input")

        mixed_case_fixture_name = copy.deepcopy(valid)
        mixed_case_fixture_name["entries"][0]["input"] = ["请使用 ReEfWaRd-VaL01-FiXtUrE 完成验证"]
        assert_rejected(directory, mixed_case_fixture_name, "mixed-case-fixture-name-input")

        mixed_case_resource_input = copy.deepcopy(valid)
        mixed_case_resource_input["entries"][0]["input"] = ["请使用 VaL01-FiXtUrE-ReSoUrCe-AlPhA 完成验证"]
        assert_rejected(directory, mixed_case_resource_input, "mixed-case-resource-input")

        mixed_case_resource_id = copy.deepcopy(valid)
        mixed_case_resource_id["entries"][0]["resource_id"] = "vAl01-FiXtUrE-ReSoUrCe-AlPhA"
        assert_rejected(directory, mixed_case_resource_id, "mixed-case-resource-id")

        generic_skill_name_field = copy.deepcopy(valid)
        generic_skill_name_field["entries"][0]["skill_name"] = "humanizer"
        assert_rejected(directory, generic_skill_name_field, "generic-skill-name-field")

        skill_name_separator_variant = copy.deepcopy(valid)
        skill_name_separator_variant["entries"][0]["skill_name"] = "reefward_val01_fixture"
        assert_rejected(directory, skill_name_separator_variant, "skill-name-separator-variant")

        input_separator_variant = copy.deepcopy(valid)
        input_separator_variant["entries"][0]["input"] = ["请使用 reefward_val01_fixture 完成验证"]
        assert_rejected(directory, input_separator_variant, "input-separator-variant")

        resource_separator_variant = copy.deepcopy(valid)
        resource_separator_variant["entries"][0]["resource_id"] = "VAL01＿FIXTURE＿RESOURCE＿ALPHA"
        assert_rejected(directory, resource_separator_variant, "resource-separator-variant")

        fixture_evidence_path = copy.deepcopy(valid)
        fixture_evidence_path["entries"][0]["evidence_path"] = "docs/acceptance/fixtures/val-01-fixture/SKILL.md"
        assert_rejected(directory, fixture_evidence_path, "fixture-evidence-path")

        cross_cell_path = copy.deepcopy(valid)
        positive_entry(cross_cell_path, 1)
        cross_cell_path["entries"][1]["evidence_path"] = cross_cell_path["entries"][0]["evidence_path"]
        assert_rejected(directory, cross_cell_path, "cross-cell-evidence-path")

        cross_cell_sha = copy.deepcopy(valid)
        positive_entry(cross_cell_sha, 1)
        cross_cell_sha["entries"][1]["sha256"] = cross_cell_sha["entries"][0]["sha256"]
        assert_rejected(directory, cross_cell_sha, "cross-cell-evidence-sha256")

        casefold_sha_reuse = copy.deepcopy(valid)
        positive_entry(casefold_sha_reuse, 1)
        casefold_sha_reuse["entries"][1]["sha256"] = casefold_sha_reuse["entries"][0]["sha256"].upper()
        assert_rejected(directory, casefold_sha_reuse, "casefold-evidence-sha256")

        missing_dual_modes = copy.deepcopy(valid)
        positive_entry(missing_dual_modes, 4)
        missing_dual_modes["entries"][4]["index_modes"] = ["static-table"]
        assert_rejected(directory, missing_dual_modes, "missing-dual-index-mode")

        missing_dual_note = copy.deepcopy(valid)
        positive_entry(missing_dual_note, 4)
        missing_dual_note["entries"][4]["evidence"][0]["note"] = "公开入口读回 static-table 索引模式。"
        assert_rejected(directory, missing_dual_note, "missing-dual-index-note")

        missing_index_evidence = copy.deepcopy(valid)
        positive_entry(missing_index_evidence, 4)
        del missing_index_evidence["entries"][4]["index_evidence"]
        assert_rejected(directory, missing_index_evidence, "missing-index-evidence")

        missing_index_mode = copy.deepcopy(valid)
        positive_entry(missing_index_mode, 4)
        del missing_index_mode["entries"][4]["index_evidence"]["cli-top5"]
        assert_rejected(directory, missing_index_mode, "missing-index-mode")

        reused_index_path = copy.deepcopy(valid)
        positive_entry(reused_index_path, 4)
        reused_index_path["entries"][4]["index_evidence"]["cli-top5"]["path"] = reused_index_path["entries"][4]["index_evidence"]["static-table"]["path"]
        assert_rejected(directory, reused_index_path, "reused-index-path")

        reused_index_sha = copy.deepcopy(valid)
        positive_entry(reused_index_sha, 4)
        reused_index_sha["entries"][4]["index_evidence"]["cli-top5"]["sha256"] = reused_index_sha["entries"][4]["index_evidence"]["static-table"]["sha256"]
        assert_rejected(directory, reused_index_sha, "reused-index-sha256")

        cross_cell_index_path = copy.deepcopy(valid)
        positive_entry(cross_cell_index_path, 4)
        positive_entry(cross_cell_index_path, 16)
        cross_cell_index_path["entries"][16]["index_evidence"]["static-table"]["path"] = cross_cell_index_path["entries"][4]["index_evidence"]["static-table"]["path"]
        assert_rejected(directory, cross_cell_index_path, "cross-cell-index-path")

        cross_cell_index_sha = copy.deepcopy(valid)
        positive_entry(cross_cell_index_sha, 4)
        positive_entry(cross_cell_index_sha, 16)
        cross_cell_index_sha["entries"][16]["index_evidence"]["cli-top5"]["sha256"] = cross_cell_index_sha["entries"][4]["index_evidence"]["cli-top5"]["sha256"]
        assert_rejected(directory, cross_cell_index_sha, "cross-cell-index-sha256")

        fixture_index_path = copy.deepcopy(valid)
        positive_entry(fixture_index_path, 4)
        fixture_index_path["entries"][4]["index_evidence"]["static-table"]["path"] = "docs/acceptance/fixtures/val-01-fixture/catalog.tsv"
        assert_rejected(directory, fixture_index_path, "fixture-index-path")

        reused_workspace = copy.deepcopy(valid)
        reused_workspace["entries"][1]["workspace"] = valid["entries"][0]["workspace"]
        assert_rejected(directory, reused_workspace, "workspace-reuse")

        same_workspace_home = copy.deepcopy(valid)
        same_workspace_home["entries"][0]["home"] = same_workspace_home["entries"][0]["workspace"]
        assert_rejected(directory, same_workspace_home, "same-workspace-home")

        cross_workspace_home = copy.deepcopy(valid)
        cross_workspace_home["entries"][1]["home"] = valid["entries"][0]["workspace"]
        assert_rejected(directory, cross_workspace_home, "cross-workspace-home")

        double_slash_path_reuse = copy.deepcopy(valid)
        double_slash_path_reuse["entries"][1]["home"] = "//tmp/val01-positive-workspace-0"
        assert_rejected(directory, double_slash_path_reuse, "double-slash-path-reuse")

        normalized_path_reuse = copy.deepcopy(valid)
        normalized_path_reuse["entries"][0]["workspace"] = "/tmp/val01-normalized-location/./"
        normalized_path_reuse["entries"][1]["home"] = "/tmp/val01-normalized-location"
        assert_rejected(directory, normalized_path_reuse, "normalized-path-reuse")

        dot_segment_casefold_reuse = copy.deepcopy(valid)
        positive_entry(dot_segment_casefold_reuse, 1)
        dot_segment_casefold_reuse["entries"][0]["workspace"] = "/tmp/w/b/../a"
        dot_segment_casefold_reuse["entries"][1]["home"] = "/TMP/W/A"
        assert_rejected(directory, dot_segment_casefold_reuse, "dot-segment-casefold-path-reuse")

        tilde_workspace = copy.deepcopy(valid)
        tilde_workspace["entries"][0]["workspace"] = "~/w"
        assert_rejected(directory, tilde_workspace, "tilde-workspace")

        relative_home = copy.deepcopy(valid)
        relative_home["entries"][0]["home"] = "tmp/w/a"
        assert_rejected(directory, relative_home, "relative-home")

        normalized_evidence_path_reuse = copy.deepcopy(valid)
        positive_entry(normalized_evidence_path_reuse, 1)
        normalized_evidence_path_reuse["entries"][1]["evidence_path"] = "/TMP/VAL01-POSITIVE/./evidence-0.json"
        assert_rejected(directory, normalized_evidence_path_reuse, "normalized-evidence-path-reuse")

        normalized_index_path_reuse = copy.deepcopy(valid)
        positive_entry(normalized_index_path_reuse, 4)
        positive_entry(normalized_index_path_reuse, 16)
        normalized_index_path_reuse["entries"][16]["index_evidence"]["static-table"]["path"] = "/TMP/val01-positive/index-dir/../index-static-4.json"
        assert_rejected(directory, normalized_index_path_reuse, "normalized-index-path-reuse")

        casefold_index_sha_reuse = copy.deepcopy(valid)
        positive_entry(casefold_index_sha_reuse, 4)
        positive_entry(casefold_index_sha_reuse, 16)
        casefold_index_sha_reuse["entries"][16]["index_evidence"]["cli-top5"]["sha256"] = casefold_index_sha_reuse["entries"][4]["index_evidence"]["cli-top5"]["sha256"].upper()
        assert_rejected(directory, casefold_index_sha_reuse, "casefold-index-sha-reuse")

        forbidden_input = copy.deepcopy(valid)
        forbidden_input["entries"][0]["input"] = ["请读取 reefward-val01-fixture/SKILL.md 和 skills/example"]
        assert_rejected(directory, forbidden_input, "forbidden-first-input")

        implicit_skill_input = copy.deepcopy(valid)
        implicit_skill_input["entries"][0]["input"] = ["请使用 $frontend-design 完成页面设计"]
        assert_rejected(directory, implicit_skill_input, "implicit-skill-input")

        underscore_skill_input = copy.deepcopy(valid)
        underscore_skill_input["entries"][0]["input"] = ["请使用 frontend_design 完成页面设计"]
        assert_rejected(directory, underscore_skill_input, "underscore-skill-input")

        unicode_dash_skill_input = copy.deepcopy(valid)
        unicode_dash_skill_input["entries"][0]["input"] = ["请使用 frontend‑design 完成页面设计"]
        assert_rejected(directory, unicode_dash_skill_input, "unicode-dash-skill-input")

        fullwidth_skill_input = copy.deepcopy(valid)
        fullwidth_skill_input["entries"][0]["input"] = ["请使用 ｆｒｏｎｔｅｎｄ＿ｄｅｓｉｇｎ 完成页面设计"]
        assert_rejected(directory, fullwidth_skill_input, "fullwidth-skill-input")

        isolated_home_mode = copy.deepcopy(valid)
        isolated_home_mode["entries"][0]["home_mode"] = "isolated"
        assert run(write_ledger(directory, isolated_home_mode, "isolated-home-mode")).returncode == 0

        for bad_value, name in (
            (None, "none-home-mode"),
            ("", "empty-home-mode"),
            ("   ", "whitespace-home-mode"),
            ("Unknown", "unknown-home-mode"),
            ("shared", "invalid-home-mode"),
            (123, "non-string-home-mode"),
        ):
            bad_home_mode = copy.deepcopy(valid)
            bad_home_mode["entries"][0]["home_mode"] = bad_value
            assert_rejected(directory, bad_home_mode, name)

        default_login_dup_home = copy.deepcopy(valid)
        positive_entry(default_login_dup_home, 1)
        default_login_dup_home["entries"][0]["home"] = "/tmp/val03-default-login-home"
        default_login_dup_home["entries"][0]["home_mode"] = "default-login"
        default_login_dup_home["entries"][1]["home"] = "/TMP/val03-default-login-home/./"
        default_login_dup_home["entries"][1]["home_mode"] = "default-login"
        assert run(write_ledger(directory, default_login_dup_home, "default-login-dup-home")).returncode == 0

        unmarked_dup_home = copy.deepcopy(valid)
        positive_entry(unmarked_dup_home, 1)
        unmarked_dup_home["entries"][1]["home"] = unmarked_dup_home["entries"][0]["home"]
        assert_rejected(directory, unmarked_dup_home, "unmarked-dup-home")

        first_unmarked_dup_home = copy.deepcopy(default_login_dup_home)
        del first_unmarked_dup_home["entries"][0]["home_mode"]
        assert_rejected(directory, first_unmarked_dup_home, "first-unmarked-dup-home")

        second_unmarked_dup_home = copy.deepcopy(default_login_dup_home)
        del second_unmarked_dup_home["entries"][1]["home_mode"]
        assert_rejected(directory, second_unmarked_dup_home, "second-unmarked-dup-home")

        isolated_dup_home = copy.deepcopy(default_login_dup_home)
        isolated_dup_home["entries"][0]["home_mode"] = "isolated"
        isolated_dup_home["entries"][1]["home_mode"] = "isolated"
        assert_rejected(directory, isolated_dup_home, "isolated-dup-home")

        mixed_dup_home = copy.deepcopy(default_login_dup_home)
        mixed_dup_home["entries"][1]["home_mode"] = "isolated"
        assert_rejected(directory, mixed_dup_home, "mixed-dup-home")

        default_login_dup_workspace = copy.deepcopy(default_login_dup_home)
        default_login_dup_workspace["entries"][1]["workspace"] = default_login_dup_workspace["entries"][0]["workspace"]
        assert_rejected(directory, default_login_dup_workspace, "default-login-dup-workspace")

        default_login_dup_session = copy.deepcopy(default_login_dup_home)
        default_login_dup_session["entries"][1]["session"] = default_login_dup_session["entries"][0]["session"]
        assert_rejected(directory, default_login_dup_session, "default-login-dup-session")

        default_login_home_workspace_overlap = copy.deepcopy(default_login_dup_home)
        default_login_home_workspace_overlap["entries"][1]["workspace"] = default_login_home_workspace_overlap["entries"][0]["home"]
        assert_rejected(directory, default_login_home_workspace_overlap, "default-login-home-workspace-overlap")

        default_login_same_row_overlap = copy.deepcopy(valid)
        default_login_same_row_overlap["entries"][0]["home_mode"] = "default-login"
        default_login_same_row_overlap["entries"][0]["home"] = default_login_same_row_overlap["entries"][0]["workspace"]
        assert_rejected(directory, default_login_same_row_overlap, "default-login-same-row-overlap")

        leaked_workspace = copy.deepcopy(valid)
        leaked_workspace["entries"][0]["workspace"] = "/Users/dimon/val01-positive-workspace-0"
        assert_rejected(directory, leaked_workspace, "unredacted-users-workspace")

        leaked_note = copy.deepcopy(valid)
        leaked_note["entries"][0]["evidence"][0]["note"] = "生成记录位于 /Users/dimon/.reefward-val01-evidence/val05/rerun 下。"
        assert_rejected(directory, leaked_note, "unredacted-users-evidence-note")

        leaked_home = copy.deepcopy(valid)
        leaked_home["entries"][0]["home"] = "/Users/dimon/.gemini"
        assert_rejected(directory, leaked_home, "unredacted-users-home")

        leaked_evidence_path = copy.deepcopy(valid)
        leaked_evidence_path["entries"][0]["evidence_path"] = "/Users/dimon/.reefward-val01-evidence/val05/evidence-0.json"
        assert_rejected(directory, leaked_evidence_path, "unredacted-users-evidence-path")

        leaked_recovery = copy.deepcopy(valid)
        leaked_recovery["entries"][0]["recovery"] = "重跑 /Users/dimon/val05 会话"
        assert_rejected(directory, leaked_recovery, "unredacted-users-recovery")

        leaked_index_path = copy.deepcopy(valid)
        positive_entry(leaked_index_path, 4)
        leaked_index_path["entries"][4]["index_evidence"]["static-table"]["path"] = "/Users/dimon/.reefward-val01-evidence/val05/index-static-4.json"
        assert_rejected(directory, leaked_index_path, "unredacted-users-index-path")

        redacted_all = copy.deepcopy(valid)
        redacted_all["entries"][0].update(
            {
                "workspace": "/Users/<redacted>/val01-positive-workspace-0",
                "home": "/Users/<redacted>/val01-positive-home-0",
                "evidence_path": "/Users/<redacted>/.reefward-val01-evidence/val05/evidence-0.json",
                "recovery": "重跑 /Users/<redacted>/val05 会话",
            }
        )
        redacted_all["entries"][0]["evidence"][0]["note"] = "生成记录位于 /Users/<redacted>/.reefward-val01-evidence/val05/rerun 下，另见 /tmp/val05 与 ~/.reefward-val01-evidence/val05。"
        assert run(write_ledger(directory, redacted_all, "redacted-users-paths")).returncode == 0

        val07_ok = copy.deepcopy(valid)
        positive_entry(val07_ok, 20)
        val07_item = {
            "producer": "VAL-07",
            "session": "val07-s1-session",
            "host_version": "2.1.355",
            "workspace": "/Users/<redacted>/.refresh/worktrees/reefward/val07-s1",
            "home": "/Users/<redacted>",
            "reefward_commit": "a83d1c0c218c5d97bf0487ac8e14b818a99ee3de",
            "resource_id": "VAL07-S1-MANUAL-HANDOFF",
            "path": "/Users/<redacted>/.reefward-val01-evidence/val07/sessions/S1/trace.jsonl",
            "note": "样本 S1 完成真实交接与新会话读回。",
            "id": "claude-code/manual/explicit-invocation/val07-s1-session/val07-s1-handoff",
            "kind": "val07-s1-handoff",
            "chain": ["real-host", "real-model-chain"],
            "home_mode": "default-login",
            "sha256": "a" * 64,
        }
        val07_ok["entries"][20]["evidence"].append(val07_item)
        assert run(write_ledger(directory, val07_ok, "val07-valid")).returncode == 0

        val07_leaked = copy.deepcopy(val07_ok)
        val07_leaked["entries"][20]["evidence"][-1]["path"] = "/Users/alice/.reefward-val01-evidence/val07/sessions/S1/trace.jsonl"
        assert_rejected(directory, val07_leaked, "val07-leaked-path")

        val07_dup = copy.deepcopy(val07_ok)
        positive_entry(val07_dup, 17)
        val07_dup["entries"][17]["evidence"].append(
            {
                **val07_item,
                "id": "claude-code/indexed/explicit-invocation/val07-s1-session/val07-s1-handoff",
            }
        )
        assert_rejected(directory, val07_dup, "val07-dup-kind")

    print("VAL-01 contract checks passed")


import unittest


class Val01ContractTest(unittest.TestCase):
    def test_contract_checks(self):
        main()


if __name__ == "__main__":
    main()
