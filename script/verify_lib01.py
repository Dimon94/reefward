import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
from verify_lib09 import test_cases


SCENARIOS = [f"S{number}" for number in range(1, 15)]
TEST_FILES = [
    "ReefwardTests/SourceInstallationTests.swift",
    "ReefwardTests/ControlPlaneE2ETests.swift",
    "ReefwardTests/MagpiePreviewFixtures.swift",
    "script/verify_lib01.py",
]


def capture(*args):
    return subprocess.check_output(args, text=True).strip()


def scenario_evidence(bundle, directory, identifier, case):
    if case is None:
        return {"result": "Unknown", "observations": []}
    directory.mkdir()
    subprocess.run([
        "xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
        "--test-id", case["nodeIdentifier"], "--output-path", str(directory),
    ], check=True)
    manifest_path = directory / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.is_file() else []
    observations = [
        {"path": item["exportedFileName"], "seen": (directory / item["exportedFileName"]).read_text(encoding="utf-8").strip()}
        for test in manifest for item in test["attachments"]
        if item["suggestedHumanReadableName"].startswith("LIB01-readback")
    ]
    return {"entry": identifier, "result": case["result"], "observations": observations}


def main():
    parser = argparse.ArgumentParser(description="运行 LIB-01 场景并导出隔离读回。")
    parser.add_argument("scenarios", choices=SCENARIOS, nargs="+")
    parser.add_argument("--public", action="store_true", help="用公开双 Skill 样本跑 S1，实际联系三家服务跑 S12")
    parser.add_argument("--output", required=True, type=Path, help="本次证据的新目录")
    args = parser.parse_args()

    output = args.output.resolve()
    output.mkdir(parents=True)
    host_home = output / "HostHome"
    host_home.mkdir()
    env = {
        **os.environ,
        "HOME": str(host_home),
        "CFFIXED_USER_HOME": str(host_home),
        "TEST_RUNNER_HOME": str(host_home),
        "TEST_RUNNER_CFFIXED_USER_HOME": str(host_home),
        "TEST_RUNNER_REEFWARD_LIB01_PUBLIC": "1" if args.public else "0",
    }
    identifiers = {s: f"ControlPlaneE2ETests/testLIB01{s}" for s in args.scenarios}
    bundle = output / "Test.xcresult"
    command = [
        "xcodebuild", "test", "-quiet", "-project", "Reefward.xcodeproj", "-scheme", "Reefward",
        "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", ".build/DerivedData",
        "CODE_SIGNING_ALLOWED=NO", "-parallel-testing-enabled", "NO", "-resultBundlePath", str(bundle),
        *(f"-only-testing:ReefwardTests/{identifier}" for identifier in identifiers.values()),
    ]
    report = {
        "public": args.public,
        "head": capture("git", "rev-parse", "HEAD"),
        "testBlobs": {path: capture("git", "hash-object", path) for path in TEST_FILES},
        "command": command,
        "scenarios": {},
    }
    with (output / "xcodebuild.log").open("w") as log:
        completed = subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT)
    report["exitCode"] = completed.returncode
    if bundle.is_dir():
        results = json.loads(capture("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle)))
        cases = {found["nodeIdentifier"].removesuffix("()"): found for found in test_cases(results["testNodes"])}
        for scenario, identifier in identifiers.items():
            report["scenarios"][scenario] = scenario_evidence(bundle, output / scenario, identifier, cases.get(identifier))
    (output / "readback.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(output / "readback.json")
    return 0 if completed.returncode == 0 and all(
        row["result"] == "Passed" and row["observations"] for row in report["scenarios"].values()
    ) and len(report["scenarios"]) == len(identifiers) else 1


if __name__ == "__main__":
    sys.exit(main())
