#!/usr/bin/env python3
"""确定性校验 VAL-01 机器可读 48 格账本与 fixture 对照技能。

仅使用 Python 标准库。默认读取 docs/acceptance/val-01-ledger.json；
--fixture 追加校验 docs/acceptance/fixtures/val-01-fixture/SKILL.md。
全部校验通过时向 stdout 输出 JSON 摘要并返回 0；
任一失败向 stderr 输出具体字段并返回非零。
"""

import argparse
import json
import posixpath
import re
import sys
import unicodedata
from pathlib import Path

HOSTS = ["codex", "claude-code", "pi", "antigravity"]
LEVELS = ["always", "indexed", "manual", "disabled"]
OBSERVATIONS = ["implicit-exposure", "skill-index", "explicit-invocation"]
STATUSES = ["是", "否", "Unknown"]
INDEX_MODES = ["static-table", "cli-top5"]
DUAL_INDEX = ["static-table", "cli-top5"]
HOME_MODES = ["default-login", "isolated"]
EVIDENCE_CHAINS = ["loopback", "fixture", "real-host", "real-model-chain"]
EVIDENCE_KINDS = [
    "host-version",
    "first-session",
    "index-result",
    "explicit-invocation",
    "loopback-contrast",
    "fixture-contrast",
    "baseline-unknown",
]
EVIDENCE_KIND_CHAINS = {
    "host-version": {"real-host"},
    "first-session": {"real-host", "real-model-chain"},
    "index-result": {"real-host", "real-model-chain"},
    "explicit-invocation": {"real-host", "real-model-chain"},
    "loopback-contrast": {"loopback"},
    "fixture-contrast": {"fixture"},
    "baseline-unknown": {"loopback", "fixture"},
}
REAL_EVIDENCE_KINDS = {"host-version", "first-session", "index-result", "explicit-invocation"}
CONCLUSION_EVIDENCE_KINDS = {"first-session", "index-result", "explicit-invocation"}
CONCLUSION_EVIDENCE_BY_OBSERVATION = {
    "implicit-exposure": "first-session",
    "skill-index": "index-result",
    "explicit-invocation": "explicit-invocation",
}

MMF = "VAL-01"
SCHEMA_VERSION = 1
PRODUCER_RE = re.compile(r"^VAL-[0-9]{2}$")
MINIMUM_FIELDS = [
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
    "kitmesh_commit",
    "index_modes",
    "resource_id",
    "evidence_path",
    "sha256",
    "evidence",
    "unknown_reason",
    "recovery",
]

FIXTURE_DIR = Path("docs/acceptance/fixtures/val-01-fixture")
FIXTURE_NAME = "kitmesh-val01-fixture"
LEGACY_FIXTURE_NAME = "reefward-val01-fixture"
FIXTURE_RESOURCE = "VAL01-FIXTURE-RESOURCE-ALPHA"
FIXTURE_FINGERPRINT = "静态指纹文本"

DEFAULT_LEDGER = Path("docs/acceptance/val-01-ledger.json")

VAL_REF_RE = re.compile(r"VAL-0[2-8]")
SESSION_SEGMENT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
EVIDENCE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
VAL06_KINDS = {
    "val06-update-readback",
    "val06-disable-readback",
    "val06-release-readback",
}
VAL07_KINDS = {
    "val07-s1-handoff",
    "val07-s2-export-handoff",
    "val07-s2-index-lifecycle",
}
LIFECYCLE_KINDS_BY_PRODUCER = {
    "VAL-06": VAL06_KINDS,
    "VAL-07": VAL07_KINDS,
}
VAL06_CHAIN = {"real-host", "real-model-chain"}


def is_lifecycle_evidence_item(item):
    if not isinstance(item, dict):
        return False
    producer = item.get("producer")
    kind = item.get("kind")
    return isinstance(kind, str) and kind in LIFECYCLE_KINDS_BY_PRODUCER.get(producer, set())
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
USERS_COMPONENT_RE = re.compile(r"/Users/([^/\s]+)")
REDACTED_USERS_COMPONENT = "<redacted>"
FORBIDDEN_INPUT_RE = re.compile(
    r"(?:SKILL\.md|\bskills?\b|[A-Za-z0-9][A-Za-z0-9_-]*-skill\b|\$[A-Za-z0-9][A-Za-z0-9_-]*|(?<![A-Za-z0-9])[A-Za-z0-9]+(?:[-_\u2010-\u2015][A-Za-z0-9]+)+(?![A-Za-z0-9]))",
    re.IGNORECASE,
)
INPUT_EXTENSION_RE = re.compile(r"(?:^|\s)[^\s/\\~]+\.[A-Za-z0-9][A-Za-z0-9._-]*(?=$|[^A-Za-z0-9_])")


class Failures:
    def __init__(self):
        self.items = []

    def add(self, path, message):
        self.items.append((path, message))

    def __bool__(self):
        return bool(self.items)


def row_label(row, index):
    if isinstance(row, dict):
        coords = [row.get("host"), row.get("level"), row.get("observation")]
        if all(isinstance(part, str) for part in coords):
            return f"entries[{index}]({'/'.join(coords)})"
    return f"entries[{index}]"


def nonempty_string(value):
    return isinstance(value, str) and bool(value.strip())


def normalize_path(value):
    normalized = unicodedata.normalize("NFKC", value).casefold()
    normalized = posixpath.normpath(normalized)
    if normalized.startswith("/"):
        normalized = "/" + normalized.lstrip("/")
    return normalized


def normalize_abs_location(value, field_path, display, failures):
    if not nonempty_string(value) or value == "Unknown":
        return None
    normalized = normalize_path(value)
    if not posixpath.isabs(normalized):
        failures.add(field_path, f"{display} 必须是绝对路径，实际为 {value!r}")
        return None
    return normalized


def leaked_users_components(value):
    """公开账本字符串中未脱敏的 /Users/<用户名> 组件。"""
    return [
        match.group(1)
        for match in USERS_COMPONENT_RE.finditer(value)
        if match.group(1) != REDACTED_USERS_COMPONENT
    ]


def scan_redaction(obj, path, failures):
    """递归扫描公开账本中的字符串，拒绝未脱敏的 /Users/<用户名>/... 路径。"""
    if isinstance(obj, str):
        leaked = leaked_users_components(obj)
        if leaked:
            failures.add(
                path,
                f"公开账本字符串包含未脱敏 /Users/{leaked[0]}/... 路径，必须改写为 /Users/{REDACTED_USERS_COMPONENT}/...",
            )
        return
    if isinstance(obj, dict):
        for key, value in obj.items():
            scan_redaction(value, f"{path}.{key}", failures)
        return
    if isinstance(obj, list):
        for index, value in enumerate(obj):
            scan_redaction(value, f"{path}[{index}]", failures)


def normalize_identifier(value):
    normalized = unicodedata.normalize("NFKC", value).casefold()
    return "".join(character for character in normalized if character.isalnum())


def is_fixture_identifier(value):
    return isinstance(value, str) and normalize_identifier(value) in {
        normalize_identifier(FIXTURE_NAME),
        normalize_identifier(LEGACY_FIXTURE_NAME),
        normalize_identifier(FIXTURE_RESOURCE),
    }


def identifier_in_text(text, value):
    return normalize_identifier(value) in normalize_identifier(text)


def is_fixture_evidence_path(value):
    if not nonempty_string(value) or value == "Unknown":
        return False
    normalized = normalize_path(value).casefold()
    fixture_dir = normalize_path(str(FIXTURE_DIR)).casefold()
    return fixture_dir in normalized or any(name in normalized.split("/") for name in (FIXTURE_NAME, LEGACY_FIXTURE_NAME))


def check_dimensions(doc, failures):
    dims = doc.get("dimensions")
    if not isinstance(dims, dict):
        failures.add("dimensions", "缺失或不是对象")
        return
    expected = {
        "hosts": HOSTS,
        "levels": LEVELS,
        "observations": OBSERVATIONS,
        "statuses": STATUSES,
        "index_modes": INDEX_MODES,
    }
    for key, want in expected.items():
        if dims.get(key) != want:
            failures.add(f"dimensions.{key}", f"应为冻结枚举 {want}，实际为 {dims.get(key)!r}")


def check_entries(doc, failures):
    entries = doc.get("entries")
    if not isinstance(entries, list):
        failures.add("entries", "缺失或不是数组")
        return None
    if doc.get("minimum_fields") != MINIMUM_FIELDS:
        failures.add("minimum_fields", f"必须完全等于冻结字段 {MINIMUM_FIELDS}，实际为 {doc.get('minimum_fields')!r}")
    minimum = MINIMUM_FIELDS
    if len(entries) != 48:
        failures.add("entries", f"应恰为 48 行，实际 {len(entries)} 行")

    seen_coords = set()
    seen_sessions = set()
    seen_workspaces = {}
    seen_homes = {}
    seen_evidence_ids = {}
    seen_val06_kinds = {}
    seen_evidence_paths = {}
    seen_conclusion_sha256 = {}
    seen_index_sha256 = {}
    expected_coords = {(host, level, obs) for host in HOSTS for level in LEVELS for obs in OBSERVATIONS}
    found_coords = set()
    summary = {"dual_index_rows": 0, "entries_with_evidence": 0}

    for index, row in enumerate(entries):
        label = row_label(row, index)
        scan_redaction(row, label, failures)
        if not isinstance(row, dict):
            failures.add(label, "行不是对象")
            continue

        coords = (row.get("host"), row.get("level"), row.get("observation"))
        if row.get("host") not in HOSTS:
            failures.add(f"{label}.host", f"应为 {HOSTS} 之一，实际为 {row.get('host')!r}")
        if row.get("level") not in LEVELS:
            failures.add(f"{label}.level", f"应为 {LEVELS} 之一，实际为 {row.get('level')!r}")
        if row.get("observation") not in OBSERVATIONS:
            failures.add(f"{label}.observation", f"应为 {OBSERVATIONS} 之一，实际为 {row.get('observation')!r}")
        if all(part in valid for part, valid in zip(coords, (HOSTS, LEVELS, OBSERVATIONS))):
            if coords in seen_coords:
                failures.add(label, f"坐标 {coords} 重复出现，违反 48 格唯一性")
            seen_coords.add(coords)
            found_coords.add(coords)

        for field in minimum:
            if field not in row:
                failures.add(f"{label}.{field}", "必填字段缺失")
        allowed = set(minimum) | {"input", "index_evidence", "home_mode"}
        for key in row:
            if key not in allowed:
                failures.add(f"{label}.{key}", "出现必填字段与可选字段之外的字段")

        producer = row.get("producer")
        if not isinstance(producer, str) or not PRODUCER_RE.fullmatch(producer):
            failures.add(f"{label}.producer", f"应为 VAL- 后接恰好两位数字，实际为 {producer!r}")
        if row.get("status") not in STATUSES:
            failures.add(f"{label}.status", f"应为 {STATUSES} 之一，实际为 {row.get('status')!r}")
        for field in (
            "host_version",
            "version_source",
            "workspace",
            "home",
            "session",
            "session_start",
            "kitmesh_commit",
            "resource_id",
            "evidence_path",
            "sha256",
        ):
            if field in row and not nonempty_string(row.get(field)):
                failures.add(f"{label}.{field}", f"应为非空字符串（基线缺证时用 Unknown），实际为 {row.get(field)!r}")

        skill_name = row.get("skill_name")
        status = row.get("status")
        if status:
            if skill_name not in ("Unknown", FIXTURE_NAME, LEGACY_FIXTURE_NAME):
                failures.add(f"{label}.skill_name", f"skill_name 必须是 Unknown 或冻结名称 {FIXTURE_NAME!r}")
            if status in ("是", "否") and skill_name == "Unknown":
                failures.add(f"{label}.skill_name", "status 为 是/否 时 skill_name 不得为 Unknown")

        session = row.get("session")
        if isinstance(session, str) and session in seen_sessions:
            failures.add(f"{label}.session", f"会话 {session!r} 被多行复用")
        if isinstance(session, str):
            seen_sessions.add(session)
        if nonempty_string(session) and session != "Unknown" and not SESSION_SEGMENT_RE.match(session):
            failures.add(f"{label}.session", f"会话标识含非法字符：{session!r}")

        home_mode = None
        if "home_mode" in row:
            raw_home_mode = row.get("home_mode")
            if not isinstance(raw_home_mode, str) or raw_home_mode not in HOME_MODES:
                failures.add(f"{label}.home_mode", f"应为 {HOME_MODES} 之一，实际为 {raw_home_mode!r}")
            else:
                home_mode = raw_home_mode

        normalized_workspace = normalize_abs_location(row.get("workspace"), f"{label}.workspace", "工作区", failures)
        if normalized_workspace is not None:
            previous_workspace = seen_workspaces.get(normalized_workspace)
            previous_homes = seen_homes.get(normalized_workspace)
            if previous_workspace is not None:
                failures.add(
                    f"{label}.workspace",
                    f"位置 {row['workspace']!r} 规范化为 {normalized_workspace!r} 后与 {previous_workspace} 复用",
                )
            elif previous_homes is not None:
                failures.add(
                    f"{label}.workspace",
                    f"位置 {row['workspace']!r} 规范化为 {normalized_workspace!r} 后与 {previous_homes[0][0]} 重叠",
                )
            else:
                seen_workspaces[normalized_workspace] = f"{label}.workspace"

        normalized_home = normalize_abs_location(row.get("home"), f"{label}.home", "Home", failures)
        if normalized_home is not None:
            previous_workspace = seen_workspaces.get(normalized_home)
            if previous_workspace is not None:
                failures.add(
                    f"{label}.home",
                    f"位置 {row['home']!r} 规范化为 {normalized_home!r} 后与 {previous_workspace} 重叠",
                )
            else:
                previous_homes = seen_homes.get(normalized_home)
                if previous_homes is not None and (
                    home_mode != "default-login"
                    or any(prev_mode != "default-login" for _, prev_mode in previous_homes)
                ):
                    non_default_labels = [
                        prev_label for prev_label, prev_mode in previous_homes if prev_mode != "default-login"
                    ]
                    first_conflict = non_default_labels[0] if non_default_labels else previous_homes[0][0]
                    failures.add(
                        f"{label}.home",
                        f"位置 {row['home']!r} 规范化为 {normalized_home!r} 后与 {first_conflict} 复用",
                    )
                seen_homes.setdefault(normalized_home, []).append((f"{label}.home", home_mode))

        modes = row.get("index_modes")
        is_dual = row.get("level") == "indexed" and row.get("observation") == "skill-index"
        if is_dual:
            if modes != DUAL_INDEX:
                failures.add(f"{label}.index_modes", f"indexed+skill-index 行必须按序记录 {DUAL_INDEX}，实际为 {modes!r}")
            else:
                summary["dual_index_rows"] += 1
        elif isinstance(modes, list) and modes:
            failures.add(f"{label}.index_modes", "非 indexed+skill-index 行不得携带 index_modes")
        elif "index_modes" in row and not isinstance(modes, list):
            failures.add(f"{label}.index_modes", f"应为数组，实际为 {type(modes).__name__}")
        if isinstance(modes, list):
            for mode in modes:
                if mode not in INDEX_MODES:
                    failures.add(f"{label}.index_modes", f"非法索引模式 {mode!r}")

        evidence = row.get("evidence")
        if "evidence" in row and not isinstance(evidence, list):
            failures.add(f"{label}.evidence", f"应为数组，实际为 {type(evidence).__name__}")
        if isinstance(evidence, list):
            if not evidence:
                failures.add(f"{label}.evidence", "每行至少需要一个证据对象")
            else:
                summary["entries_with_evidence"] += 1
            for position, item in enumerate(evidence):
                epath = f"{label}.evidence[{position}]"
                if not isinstance(item, dict):
                    failures.add(epath, "证据项不是对象")
                    continue
                for efield in ("id", "kind", "note"):
                    if efield not in item:
                        failures.add(f"{epath}.{efield}", "证据必填字段缺失")
                    elif not nonempty_string(item.get(efield)):
                        failures.add(f"{epath}.{efield}", "证据字段应为非空字符串")
                kind = item.get("kind")
                is_lifecycle = is_lifecycle_evidence_item(item)
                lifecycle_producer = item.get("producer") if is_lifecycle else None
                if is_lifecycle:
                    lifecycle_fields = {
                        "producer",
                        "session",
                        "host_version",
                        "workspace",
                        "home",
                        "kitmesh_commit",
                        "resource_id",
                        "path",
                        "note",
                        "id",
                        "kind",
                        "chain",
                        "home_mode",
                        "sha256",
                    }
                    for key in item:
                        if key not in lifecycle_fields:
                            failures.add(f"{epath}.{key}", f"{lifecycle_producer} 证据项出现未知字段")
                    for efield in (
                        "producer",
                        "session",
                        "host_version",
                        "workspace",
                        "home",
                        "kitmesh_commit",
                        "resource_id",
                        "path",
                        "note",
                        "id",
                        "kind",
                        "home_mode",
                        "sha256",
                    ):
                        if efield not in item:
                            failures.add(f"{epath}.{efield}", f"{lifecycle_producer} 证据必填字段缺失")
                        elif not nonempty_string(item.get(efield)):
                            failures.add(f"{epath}.{efield}", f"{lifecycle_producer} 证据字段应为非空字符串")
                    if item.get("home_mode") != "default-login":
                        failures.add(f"{epath}.home_mode", f"{lifecycle_producer} 证据 home_mode 必须为 default-login")
                    if nonempty_string(item.get("sha256")) and not SHA256_RE.fullmatch(item["sha256"]):
                        failures.add(f"{epath}.sha256", f"{lifecycle_producer} 证据 sha256 必须是 64 位十六进制摘要")
                    if nonempty_string(item.get("path")) and leaked_users_components(item["path"]):
                        failures.add(f"{epath}.path", f"{lifecycle_producer} 证据 path 必须改写为 /Users/<redacted>/...")
                    previous_kind = seen_val06_kinds.get(kind)
                    if previous_kind is not None:
                        failures.add(f"{epath}.kind", f"{lifecycle_producer} 证据 kind 与 {previous_kind} 重复：{kind!r}")
                    else:
                        seen_val06_kinds[kind] = epath
                else:
                    for key in item:
                        if key not in ("id", "kind", "chain", "note"):
                            failures.add(f"{epath}.{key}", "证据项出现未知字段")
                chain = item.get("chain")
                chain_values = [chain] if isinstance(chain, str) else chain
                if not isinstance(chain_values, list) or not chain_values or any(tag not in EVIDENCE_CHAINS for tag in chain_values):
                    failures.add(f"{epath}.chain", f"应为 {EVIDENCE_CHAINS} 的标签或非空标签数组，实际为 {chain!r}")
                if is_lifecycle:
                    if isinstance(chain_values, list) and set(chain_values) != VAL06_CHAIN:
                        failures.add(
                            f"{epath}.chain",
                            f"{lifecycle_producer} lifecycle evidence chain 必须恰有 real-host 与 real-model-chain",
                        )
                elif kind not in EVIDENCE_KINDS:
                    failures.add(f"{epath}.kind", f"应为冻结枚举 {EVIDENCE_KINDS} 之一，实际为 {kind!r}")
                elif isinstance(chain_values, list) and set(chain_values) - EVIDENCE_KIND_CHAINS[kind]:
                    failures.add(
                        f"{epath}.chain",
                        f"kind {kind!r} 只允许 chain {sorted(EVIDENCE_KIND_CHAINS[kind])}，实际为 {chain!r}",
                    )
                eid = item.get("id")
                if nonempty_string(eid) and all(isinstance(part, str) for part in coords) and nonempty_string(session):
                    segments = eid.split("/")
                    expected_session = item.get("session") if is_lifecycle else session
                    prefix = [coords[0], coords[1], coords[2], expected_session]
                    if len(segments) != 5 or segments[:4] != prefix:
                        if is_lifecycle:
                            failures.add(f"{epath}.id", f"{lifecycle_producer} 证据 ID 必须为 host/level/observation/独立会话/kind 五段且对齐行坐标与证据会话，实际为 {eid!r}")
                        else:
                            failures.add(f"{epath}.id", f"证据 ID 必须为 host/level/observation/session/kind 五段且对齐行坐标与会话，实际为 {eid!r}")
                    elif segments[4] != kind:
                        failures.add(f"{epath}.id", f"证据 ID 第五段必须等于 kind {kind!r}，实际为 {segments[4]!r}")
                    elif not EVIDENCE_ID_RE.fullmatch(segments[4]):
                        failures.add(f"{epath}.id", f"kind 段非法：{segments[4]!r}")
                    if "VAL-01" in eid:
                        failures.add(f"{epath}.id", "证据 ID 不得带 VAL-01 前缀")
                if nonempty_string(eid):
                    if eid in seen_evidence_ids:
                        failures.add(f"{epath}.id", f"证据 ID 与 {seen_evidence_ids[eid]} 重复：{eid!r}")
                    else:
                        seen_evidence_ids[eid] = label

        index_evidence = row.get("index_evidence")
        if "index_evidence" in row:
            if not isinstance(index_evidence, dict):
                failures.add(f"{label}.index_evidence", "应为按索引模式键控的对象")
            else:
                unknown_modes = set(index_evidence) - set(INDEX_MODES)
                if unknown_modes:
                    failures.add(f"{label}.index_evidence", f"包含非法索引模式 {sorted(unknown_modes)!r}")
                for mode, item in index_evidence.items():
                    mode_path = f"{label}.index_evidence.{mode}"
                    if not isinstance(item, dict):
                        failures.add(mode_path, "索引证据必须是对象")
                        continue
                    if set(item) != {"path", "sha256"}:
                        failures.add(mode_path, "索引证据必须恰有 path 与 sha256 字段")
                    path = item.get("path")
                    digest = item.get("sha256")
                    if not nonempty_string(path) or path == "Unknown":
                        failures.add(f"{mode_path}.path", "索引证据 path 必须是非空实值")
                    elif is_fixture_evidence_path(path):
                        failures.add(f"{mode_path}.path", "索引证据不得指向 fixture 目录或 SKILL.md")
                    if not nonempty_string(digest) or digest == "Unknown" or not SHA256_RE.fullmatch(digest):
                        failures.add(f"{mode_path}.sha256", "索引证据 sha256 必须是 64 位十六进制摘要")

        status = row.get("status")
        reason = row.get("unknown_reason")
        if status == "Unknown":
            if not nonempty_string(reason):
                failures.add(f"{label}.unknown_reason", "status 为 Unknown 时 unknown_reason 必须为非空字符串")
            elif not (VAL_REF_RE.search(reason) or "宿主限制" in reason or "产品取舍" in reason):
                failures.add(f"{label}.unknown_reason", "Unknown 原因必须引用 VAL-02–VAL-08、宿主限制或产品取舍")
        elif status in STATUSES and nonempty_string(reason):
            failures.add(f"{label}.unknown_reason", "status 非 Unknown 时 unknown_reason 必须为空")

        required_values = (
            "host_version",
            "version_source",
            "workspace",
            "home",
            "session",
            "session_start",
            "kitmesh_commit",
            "resource_id",
            "evidence_path",
            "sha256",
            "recovery",
        )
        if status in ("是", "否"):
            expected_kind = CONCLUSION_EVIDENCE_BY_OBSERVATION.get(row.get("observation"))
            evidence_items = row.get("evidence") if isinstance(row.get("evidence"), list) else []
            evidence_kinds = {
                item.get("kind")
                for item in evidence_items
                if isinstance(item, dict) and not is_lifecycle_evidence_item(item)
            }
            if expected_kind not in evidence_kinds:
                failures.add(
                    f"{label}.evidence",
                    f"结论 evidence kind 必须与 observation 对齐，{row.get('observation')!r} 必须包含 {expected_kind!r}",
                )
            unexpected_conclusion_kinds = (evidence_kinds & CONCLUSION_EVIDENCE_KINDS) - {expected_kind}
            if unexpected_conclusion_kinds:
                failures.add(
                    f"{label}.evidence",
                    f"结论 evidence kind 不得以其他 kind 替代 {expected_kind!r}：{sorted(unexpected_conclusion_kinds)!r}",
                )
            for field in required_values:
                if not nonempty_string(row.get(field)) or row.get(field) == "Unknown":
                    failures.add(f"{label}.{field}", "status 为 是/否 时不得缺失或为 Unknown")
            if nonempty_string(row.get("sha256")) and not SHA256_RE.fullmatch(row["sha256"]):
                failures.add(f"{label}.sha256", "status 为 是/否 时必须是 64 位 SHA-256 十六进制摘要")
            for position, item in enumerate(evidence_items):
                if isinstance(item, dict) and item.get("kind") not in REAL_EVIDENCE_KINDS and not is_lifecycle_evidence_item(item):
                    failures.add(
                        f"{label}.evidence[{position}].kind",
                        "status 为 是/否 时只允许真实证据 kind",
                    )
            real_chains = {
                tag
                for item in evidence_items
                if isinstance(item, dict) and not is_lifecycle_evidence_item(item)
                for tag in ([item.get("chain")] if isinstance(item.get("chain"), str) else item.get("chain", []))
            }
            if not {"real-host", "real-model-chain"}.issubset(real_chains):
                failures.add(f"{label}.evidence", "status 为 是/否 时必须同时有 real-host 与 real-model-chain 证据")
            if is_fixture_identifier(row.get("resource_id")):
                failures.add(f"{label}.resource_id", "status 为 是/否 时不得使用 fixture resource_id")
            if is_fixture_evidence_path(row.get("evidence_path")):
                failures.add(f"{label}.evidence_path", "status 为 是/否 时不得指向 fixture 目录或 SKILL.md")
            reference = row.get("evidence_path")
            if nonempty_string(reference) and reference != "Unknown":
                normalized_reference = normalize_path(reference)
                previous = seen_evidence_paths.get(normalized_reference)
                if previous is not None:
                    failures.add(
                        f"{label}.evidence_path",
                        f"结论行不得跨格复用 evidence_path {reference!r}，规范化为 {normalized_reference!r} 后已由 {previous} 引用",
                    )
                else:
                    seen_evidence_paths[normalized_reference] = f"{label}.evidence_path"
            reference = row.get("sha256")
            if nonempty_string(reference) and reference != "Unknown":
                normalized_reference = reference.casefold()
                previous = seen_conclusion_sha256.get(normalized_reference)
                if previous is not None:
                    failures.add(
                        f"{label}.sha256",
                        f"结论行不得跨格复用 sha256 {reference!r}，统一大小写后已由 {previous} 引用",
                    )
                else:
                    seen_conclusion_sha256[normalized_reference] = f"{label}.sha256"
            if isinstance(index_evidence, dict):
                for mode, item in index_evidence.items():
                    if not isinstance(item, dict):
                        continue
                    path = item.get("path")
                    digest = item.get("sha256")
                    if nonempty_string(path) and path != "Unknown":
                        normalized_path = normalize_path(path)
                        previous = seen_evidence_paths.get(normalized_path)
                        if previous is not None:
                            failures.add(
                                f"{label}.index_evidence.{mode}.path",
                                f"结论行不得跨格复用 index_evidence path {path!r}，规范化为 {normalized_path!r} 后已由 {previous} 引用",
                            )
                        else:
                            seen_evidence_paths[normalized_path] = f"{label}.index_evidence.{mode}.path"
                    if nonempty_string(digest) and digest != "Unknown":
                        normalized_digest = digest.casefold()
                        previous = seen_index_sha256.get(normalized_digest)
                        if previous is not None:
                            failures.add(
                                f"{label}.index_evidence.{mode}.sha256",
                                f"结论行不得跨格复用 index_evidence sha256 {digest!r}，统一大小写后已由 {previous} 引用",
                            )
                        else:
                            seen_index_sha256[normalized_digest] = f"{label}.index_evidence.{mode}.sha256"
            if row.get("level") == "indexed" and row.get("observation") == "skill-index":
                if not isinstance(index_evidence, dict) or set(index_evidence) != set(DUAL_INDEX):
                    failures.add(
                        f"{label}.index_evidence",
                        f"indexed+skill-index 结论必须分别提供 {DUAL_INDEX} 的 index_evidence",
                    )
                elif all(isinstance(index_evidence.get(mode), dict) for mode in DUAL_INDEX):
                    index_paths = [index_evidence[mode].get("path") for mode in DUAL_INDEX]
                    index_shas = [index_evidence[mode].get("sha256") for mode in DUAL_INDEX]
                    if index_paths[0] == index_paths[1]:
                        failures.add(f"{label}.index_evidence", "两种索引模式必须使用独立 path")
                    if index_shas[0] == index_shas[1]:
                        failures.add(f"{label}.index_evidence", "两种索引模式必须使用独立 sha256")
                index_result_items = [
                    item for item in evidence_items
                    if isinstance(item, dict) and item.get("kind") == "index-result"
                ]
                for item in index_result_items:
                    note = item.get("note", "")
                    if any(mode not in note for mode in DUAL_INDEX):
                        failures.add(
                            f"{label}.evidence",
                            "indexed+skill-index 结论的 index-result note 必须分别记录 static-table 与 cli-top5",
                        )
        elif nonempty_string(row.get("sha256")) and row.get("sha256") != "Unknown" and not SHA256_RE.fullmatch(row["sha256"]):
            failures.add(f"{label}.sha256", "sha256 应为 64 位十六进制摘要或 Unknown")

        if "recovery" in row and not nonempty_string(row.get("recovery")):
            failures.add(f"{label}.recovery", "recovery 应为非空恢复方向")

        input_value = row.get("input", "<absent>")
        if row.get("observation") == "implicit-exposure" and input_value == "<absent>":
            failures.add(f"{label}.input", "implicit-exposure 行必须保留 input 字段")
        elif input_value != "<absent>":
            if not (input_value == "Unknown" or (isinstance(input_value, list) and input_value and all(nonempty_string(item) for item in input_value))):
                failures.add(f"{label}.input", "input 应为 Unknown 或非空字符串数组")
            elif input_value == "Unknown" and row.get("status") in ("是", "否"):
                failures.add(f"{label}.input", "status 为 是/否 时 input 不得为 Unknown")
            elif row.get("observation") == "implicit-exposure" and input_value != "Unknown":
                input_text = "\n".join(input_value)
                normalized_input_text = unicodedata.normalize("NFKC", input_text)
                forbidden_input = (
                    FORBIDDEN_INPUT_RE.search(normalized_input_text)
                    or "/" in normalized_input_text
                    or "\\" in normalized_input_text
                    or "~" in normalized_input_text
                    or INPUT_EXTENSION_RE.search(normalized_input_text)
                    or any(
                        isinstance(token, str)
                        and token != "Unknown"
                        and identifier_in_text(normalized_input_text, token)
                        for token in (row.get("skill_name"), FIXTURE_NAME, LEGACY_FIXTURE_NAME, FIXTURE_RESOURCE, row.get("resource_id"))
                    )
                )
                if forbidden_input and row.get("status") != "Unknown":
                    failures.add(f"{label}.input", "首轮 implicit-exposure input 不得包含路径、扩展名、skill 名词、resource_id 或 fixture 标识；违规行只能保持 Unknown")

    missing = expected_coords - found_coords
    for coord in sorted(missing):
        failures.add("entries", f"缺少坐标 {'/'.join(coord)} 的行")
    return summary


def check_fixture(path, failures):
    if not path.is_file():
        failures.add(str(path), "fixture SKILL.md 不存在")
        return False
    raw = path.read_bytes()
    if b"\r\n" in raw or b"\r" in raw:
        failures.add(str(path), "fixture 必须保持 LF 换行")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        failures.add(str(path), f"fixture 必须是 UTF-8 编码：{error}")
        return False
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        failures.add(str(path), "fixture 首行必须是 frontmatter 分隔符 ---")
        return False
    try:
        end = lines.index("---", 1)
    except ValueError:
        failures.add(str(path), "fixture frontmatter 缺少闭合分隔符 ---")
        return False
    frontmatter = {}
    for line in lines[1:end]:
        if ":" in line:
            key, _, value = line.partition(":")
            frontmatter[key.strip()] = value.strip()
    body = "\n".join(lines[end + 1:])

    name = frontmatter.get("name")
    if name != FIXTURE_NAME:
        failures.add(f"{path}:frontmatter.name", f"应为唯一名称 {FIXTURE_NAME}，实际为 {name!r}")
    description = frontmatter.get("description", "")
    if FIXTURE_NAME not in description:
        failures.add(f"{path}:frontmatter.description", "描述必须包含技能唯一名称以便索引命中")
    if FIXTURE_RESOURCE not in description:
        failures.add(f"{path}:frontmatter.description", f"描述必须包含资源标识 {FIXTURE_RESOURCE}")
    if not description:
        failures.add(f"{path}:frontmatter.description", "描述缺失")
    if FIXTURE_RESOURCE not in text:
        failures.add(str(path), f"fixture 全文必须包含唯一资源标识 {FIXTURE_RESOURCE}")
    if FIXTURE_FINGERPRINT not in body:
        failures.add(str(path), "fixture 正文缺少独有静态指纹段落")
    if not body.strip():
        failures.add(str(path), "fixture 缺少正文")
    return True


def main():
    parser = argparse.ArgumentParser(description="确定性校验 VAL-01 48 格账本与 fixture 对照技能。")
    parser.add_argument("--ledger", default=str(DEFAULT_LEDGER), help="账本 JSON 路径（默认 docs/acceptance/val-01-ledger.json）")
    parser.add_argument("--fixture", action="store_true", help="同时校验 fixture 对照技能 SKILL.md")
    parser.add_argument("--fixture-path", default=str(FIXTURE_DIR / "SKILL.md"), help="fixture SKILL.md 路径")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    ledger_path = Path(args.ledger)
    if not ledger_path.is_absolute():
        ledger_path = repo_root / ledger_path
    fixture_path = Path(args.fixture_path)
    if not fixture_path.is_absolute():
        fixture_path = repo_root / fixture_path

    failures = Failures()
    doc = None
    if not ledger_path.is_file():
        failures.add(str(ledger_path), "账本文件不存在")
    else:
        try:
            doc = json.loads(ledger_path.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, ValueError) as error:
            failures.add(str(ledger_path), f"账本不是合法 UTF-8 JSON：{error}")

    if isinstance(doc, dict):
        if doc.get("schema_version") != SCHEMA_VERSION:
            failures.add("schema_version", f"应为 {SCHEMA_VERSION}，实际为 {doc.get('schema_version')!r}")
        if doc.get("mmf") != MMF:
            failures.add("mmf", f"应为 {MMF}，实际为 {doc.get('mmf')!r}")
        check_dimensions(doc, failures)
        entry_summary = check_entries(doc, failures) or {"dual_index_rows": 0}
    else:
        if doc is None and ledger_path.is_file():
            failures.add(str(ledger_path), "账本顶层必须是 JSON 对象")
        entry_summary = {"dual_index_rows": 0}

    fixture_checked = False
    if args.fixture:
        fixture_checked = check_fixture(fixture_path, failures)

    if failures:
        print(json.dumps({"ok": False, "failures": [f"{path}: {message}" for path, message in failures.items]}, ensure_ascii=False, indent=2), file=sys.stderr)
        return 1

    entries = doc.get("entries", []) if isinstance(doc, dict) else []
    summary = {
        "ok": True,
        "mmf": MMF,
        "entries": len(entries),
        "hosts": sorted({row.get("host") for row in entries if isinstance(row, dict)}),
        "levels": sorted({row.get("level") for row in entries if isinstance(row, dict)}),
        "observations": sorted({row.get("observation") for row in entries if isinstance(row, dict)}),
        "indexed_skill_index_modes": DUAL_INDEX,
        "dual_index_rows": entry_summary["dual_index_rows"],
        "entries_with_evidence": entry_summary["entries_with_evidence"],
        "fixture_checked": fixture_checked,
        "fixture": {"name": FIXTURE_NAME, "resource_id": FIXTURE_RESOURCE} if fixture_checked else None,
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
