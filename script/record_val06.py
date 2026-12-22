#!/usr/bin/env python3
"""VAL-06 账本证据回写：把一份真实宿主观察记录并入 48 格账本。

仅使用 Python 标准库。读取 --ledger 账本与 --record 单条记录 JSON，
按 host/level/observation 定位唯一账本行。普通记录用记录字段整行替换该行，
VAL-06 evidence 记录只追加 evidence 并保留目标行字段（拒绝重复证据 ID），
其余行、dimensions 与 minimum_fields 原样保留。写入 --output 前先调用
script/verify_val01.py 校验；校验失败时退出非零且不写输出。输入账本永不修改。
"""

import argparse
import copy
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PRODUCER = "VAL-06"
REQUIRED_FIELDS = [
    "host",
    "level",
    "observation",
    "producer",
    "status",
    "skill_name",
    "host_version",
    "version_source",
    "workspace",
    "home",
    "session",
    "session_start",
    "reefward_commit",
    "index_modes",
    "resource_id",
    "evidence_path",
    "sha256",
    "evidence",
    "unknown_reason",
    "recovery",
]
OPTIONAL_FIELDS = ["input", "index_evidence", "home_mode"]
VAL06_KINDS = {
    "val06-update-readback",
    "val06-disable-readback",
    "val06-release-readback",
}
VAL06_CHAIN = {"real-host", "real-model-chain"}
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
VAL06_EVIDENCE_FIELDS = {
    "producer",
    "session",
    "host_version",
    "workspace",
    "home",
    "reefward_commit",
    "resource_id",
    "path",
    "note",
    "id",
    "kind",
    "chain",
    "home_mode",
    "sha256",
}

VERIFY_SCRIPT = Path(__file__).resolve().parent / "verify_val01.py"


def fail(message):
    print(message, file=sys.stderr)
    return 1


def load_json(path, label):
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None, fail(f"{label}不存在：{path}")
    except OSError as error:
        return None, fail(f"{label}读取失败：{error}")
    try:
        return json.loads(raw), None
    except ValueError:
        return None, fail(f"{label}不是合法 JSON")


def validate_record_shape(record):
    if not isinstance(record, dict):
        return "record 必须是 JSON 对象"
    missing = [field for field in REQUIRED_FIELDS if field not in record]
    if missing:
        return f"record 缺字段：{'、'.join(missing)}"
    unknown = sorted(key for key in record if key not in REQUIRED_FIELDS and key not in OPTIONAL_FIELDS)
    if unknown:
        return f"record 含未知字段：{'、'.join(unknown)}"
    for field in ("host", "level", "observation", "producer", "session"):
        if not isinstance(record[field], str) or not record[field]:
            return f"record 字段 {field} 必须是非空字符串"
    if not isinstance(record["evidence"], list):
        return "record evidence 必须是数组"
    for item in record["evidence"]:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not item["id"]:
            return "record evidence 项必须有非空 id"
        if item.get("producer") == PRODUCER:
            if item.get("kind") not in VAL06_KINDS:
                return f"VAL-06 record evidence kind 非法：{item.get('kind')!r}"
            missing_evidence = sorted(VAL06_EVIDENCE_FIELDS - set(item))
            if missing_evidence:
                return f"VAL-06 record evidence 缺字段：{'、'.join(missing_evidence)}"
            unknown_evidence = sorted(set(item) - VAL06_EVIDENCE_FIELDS)
            if unknown_evidence:
                return f"VAL-06 record evidence 含未知字段：{'、'.join(unknown_evidence)}"
            for field in VAL06_EVIDENCE_FIELDS - {"chain", "sha256"}:
                if not isinstance(item[field], str) or not item[field].strip():
                    return f"VAL-06 record evidence 字段 {field} 必须是非空字符串"
            if item["home_mode"] != "default-login":
                return "VAL-06 record evidence home_mode 必须为 default-login"
            if not SHA256_RE.fullmatch(item["sha256"]):
                return "VAL-06 record evidence sha256 必须是 64 位十六进制摘要"
            chain = [item["chain"]] if isinstance(item["chain"], str) else item["chain"]
            if not isinstance(chain, list) or set(chain) != VAL06_CHAIN:
                return "VAL-06 record evidence chain 必须恰有 real-host 与 real-model-chain"
    val06_items = [item for item in record["evidence"] if item.get("producer") == PRODUCER]
    if val06_items and len(val06_items) != len(record["evidence"]):
        return "VAL-06 record evidence 不得混入非 val06-* evidence"
    return None


def is_val06_evidence_append(record):
    return bool(record["evidence"]) and all(
        isinstance(item, dict)
        and item.get("producer") == PRODUCER
        and item.get("kind") in VAL06_KINDS
        for item in record["evidence"]
    )


def main():
    parser = argparse.ArgumentParser(
        description="把一份真实宿主观察记录并入 VAL-01 48 格账本，写入前先运行 verify_val01.py 校验。"
    )
    parser.add_argument("--ledger", required=True, help="输入账本 JSON 路径（只读）")
    parser.add_argument("--record", required=True, help="单条观察记录 JSON 路径（只读）")
    parser.add_argument("--output", required=True, help="合并后账本输出路径（校验通过才写入）")
    args = parser.parse_args()

    ledger, code = load_json(Path(args.ledger), "账本")
    if code is not None:
        return code
    record, code = load_json(Path(args.record), "record")
    if code is not None:
        return code

    shape_error = validate_record_shape(record)
    if shape_error:
        return fail(shape_error)
    if record["producer"] != PRODUCER:
        return fail(f"record producer 必须是 {PRODUCER}")
    if not isinstance(ledger, dict) or not isinstance(ledger.get("entries"), list):
        return fail("账本必须是含 entries 数组的 JSON 对象")

    coord = (record["host"], record["level"], record["observation"])
    matches = [
        index
        for index, entry in enumerate(ledger["entries"])
        if isinstance(entry, dict)
        and (entry.get("host"), entry.get("level"), entry.get("observation")) == coord
    ]
    if len(matches) != 1:
        return fail(f"账本未唯一命中 {coord[0]}/{coord[1]}/{coord[2]} 行")

    index = matches[0]
    target = copy.deepcopy(ledger["entries"][index])
    val06_evidence_append = is_val06_evidence_append(record)

    if not val06_evidence_append and record["session"] != target.get("session"):
        return fail("record session 与目标行 session 不一致")

    record_has_home_mode = "home_mode" in record
    target_has_home_mode = "home_mode" in target
    if val06_evidence_append:
        if not record_has_home_mode or not target_has_home_mode:
            return fail("VAL-06 evidence 追加要求 record 与目标行均有 home_mode")
        if record["home_mode"] != "default-login" or target["home_mode"] != "default-login":
            return fail("VAL-06 evidence 追加要求 record 与目标行的 home_mode 均为 default-login")
    else:
        if record_has_home_mode != target_has_home_mode:
            return fail("record 与目标行的 home_mode 字段存在性不一致")
        if record_has_home_mode and record["home_mode"] != "default-login":
            return fail("record 与目标行均有 home_mode 时必须为 default-login")
        if target_has_home_mode and target["home_mode"] != "default-login":
            return fail("record 与目标行均有 home_mode 时必须为 default-login")

    existing_evidence = target.get("evidence")
    if not isinstance(existing_evidence, list):
        return fail("目标行 evidence 必须是数组")
    existing_ids = {
        item.get("id")
        for item in existing_evidence
        if isinstance(item, dict) and isinstance(item.get("id"), str)
    }
    duplicates = [item["id"] for item in record["evidence"] if item["id"] in existing_ids]
    if duplicates:
        return fail(f"证据 ID 重复：{duplicates[0]}")

    merged_evidence = existing_evidence + copy.deepcopy(record["evidence"])
    if val06_evidence_append:
        target["evidence"] = merged_evidence
    else:
        for field in REQUIRED_FIELDS:
            if field == "evidence":
                target[field] = merged_evidence
            else:
                target[field] = copy.deepcopy(record[field])
        for field in OPTIONAL_FIELDS:
            if field in record:
                target[field] = copy.deepcopy(record[field])
            else:
                target.pop(field, None)

    output_doc = copy.deepcopy(ledger)
    output_doc["entries"][index] = target

    if not VERIFY_SCRIPT.is_file():
        return fail("缺少校验脚本 verify_val01.py")

    with tempfile.TemporaryDirectory(prefix="val06-record-") as temporary:
        candidate = Path(temporary) / "candidate.json"
        candidate.write_text(json.dumps(output_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        result = subprocess.run(
            [sys.executable, "-B", str(VERIFY_SCRIPT), "--ledger", str(candidate)],
            capture_output=True,
            text=True,
        )
    if result.returncode != 0:
        sys.stderr.write(result.stderr)
        return fail("账本校验失败，未写入输出")

    output_path = Path(args.output)
    try:
        output_path.write_text(json.dumps(output_doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    except OSError as error:
        return fail(f"输出写入失败：{error}")

    print(f"已回写 {coord[0]}/{coord[1]}/{coord[2]}：{output_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
