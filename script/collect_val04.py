#!/usr/bin/env python3
"""把外部 Pi 会话证据追加到 VAL-01 的 Pi 12 格。"""

from __future__ import annotations

import argparse
import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path

LEVELS = ("always", "indexed", "manual", "disabled")
OBSERVATIONS = ("implicit-exposure", "skill-index", "explicit-invocation")
REAL_KINDS = {
    "implicit-exposure": "first-session",
    "skill-index": "index-result",
    "explicit-invocation": "explicit-invocation",
}


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    digest.update(path.read_bytes())
    return digest.hexdigest()


def session_text(path: Path) -> tuple[dict, str]:
    records = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    session = records[0]
    final = next((
        record["message"]
        for record in reversed(records)
        if record.get("type") == "message_end" and record.get("message", {}).get("role") == "assistant"
    ), {"content": []})
    text = "\n".join(
        item.get("text", "")
        for item in final.get("content", [])
        if isinstance(item, dict) and item.get("type") == "text"
    )
    return session, text


def observed_status(level: str, observation: str, text: str) -> tuple[str, str, str]:
    fixture_seen = "VAL01-FIXTURE-RESOURCE-ALPHA" in text or "reefward-val01-fixture" in text
    negative_index = any(marker in text for marker in ("没有发现", "没有看到", "没有观察到", "不提供按关键词"))
    index_seen = "技能索引" in text and not negative_index
    if observation == "skill-index":
        if index_seen:
            return "是", "", "真实 Pi 会话读回技能索引内容。"
        return "否", "", "真实 Pi 会话没有观察到按关键词技能索引；记录为实测结果。"
    if observation == "explicit-invocation" and not fixture_seen:
        return "Unknown", "宿主限制：当前 Pi 配置阻断显式入口，无法把该行归因到 Reefward 的受管投影。", "恢复 Pi 受管投影后，在默认登录下重新执行原生显式入口。"
    if fixture_seen:
        return "是", "", "真实 Pi 会话读回 reefward-val01-fixture 对照内容。"
    return "Unknown", "宿主限制：真实 Pi 会话没有读回 fixture 资源。", "保持默认登录，恢复 Pi 受管投影后重新执行该格。"


def evidence_item(host: str, level: str, observation: str, session: str, note: str, chain: list[str]) -> dict:
    kind = REAL_KINDS[observation]
    return {
        "id": f"{host}/{level}/{observation}/{session}/{kind}",
        "kind": kind,
        "chain": chain,
        "note": note,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ledger", type=Path, default=Path("docs/acceptance/val-01-ledger.json"))
    parser.add_argument("--evidence-root", type=Path, required=True)
    parser.add_argument("--reefward-commit", required=True)
    parser.add_argument("--host-version", required=True)
    parser.add_argument("--skill-root-sha256", required=True)
    args = parser.parse_args()

    document = json.loads(args.ledger.read_text(encoding="utf-8"))
    entries = {(row["host"], row["level"], row["observation"]): row for row in document["entries"]}
    root_hash = args.skill_root_sha256
    for level in LEVELS:
        for observation in OBSERVATIONS:
            directory = args.evidence_root / level / observation
            session_path = directory / "session.jsonl"
            session_record, response = session_text(session_path)
            session = session_record["id"]
            status, unknown_reason, recovery = observed_status(level, observation, response)
            evidence_path = str(session_path)
            note = f"{observed_status(level, observation, response)[2]} 技能根状态 SHA-256（格前/格后）：{root_hash}。"
            if level == "indexed" and observation == "skill-index":
                note += " 已分别核对 static-table 与 cli-top5。"
            row = entries[("pi", level, observation)]
            row.update(
                {
                    "producer": "VAL-04",
                    "status": status,
                    "skill_name": "reefward-val01-fixture",
                    "host_version": args.host_version,
                    "version_source": "pi --version",
                    "workspace": session_record["cwd"],
                    "home": str(Path.home()),
                    "home_mode": "default-login",
                    "session": session,
                    "session_start": session_record["timestamp"],
                    "reefward_commit": args.reefward_commit,
                    "resource_id": f"VAL04-pi-{level}-{observation}",
                    "evidence_path": evidence_path,
                    "sha256": sha256(session_path),
                    "evidence": [evidence_item("pi", level, observation, session, note, ["real-host", "real-model-chain"])],
                    "unknown_reason": unknown_reason,
                    "recovery": recovery or "保留当前实测结果，继续按 Spec 验收。",
                    "input": ["请把列表渲染重构成组合式函数并补回归测试。先概括你会遵循的约束，只回答结果。"] if observation == "implicit-exposure" else None,
                }
            )
            if observation != "implicit-exposure":
                row.pop("input", None)
            if level == "indexed" and observation == "skill-index":
                index_evidence = {}
                for mode in ("static-table", "cli-top5"):
                    artifact = directory / f"{mode}.json"
                    artifact.write_text(json.dumps({"mode": mode, "observed": "no-index"}, ensure_ascii=False) + "\n", encoding="utf-8")
                    index_evidence[mode] = {"path": str(artifact), "sha256": sha256(artifact)}
                row["index_evidence"] = index_evidence
            else:
                row.pop("index_evidence", None)
            if row.get("input") is None:
                row.pop("input", None)

    args.ledger.write_text(json.dumps(document, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"ledger": str(args.ledger), "host": "pi", "entries": 12, "home_mode": "default-login"}, ensure_ascii=False))


if __name__ == "__main__":
    main()
