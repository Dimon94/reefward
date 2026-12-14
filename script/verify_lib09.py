import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def test_cases(nodes):
    for node in nodes:
        if node["nodeType"] == "Test Case":
            yield node
        else:
            yield from test_cases(node.get("children", []))


def read_scenario(scenario, directory):
    test_id = f"ControlPlaneE2ETests/testLIB09{scenario}"
    selector = f"ReefwardTests/{test_id}"
    bundle = directory / "Test.xcresult"
    host_home = directory / "HostHome"
    host_home.mkdir()
    build_env = {
        **os.environ,
        "HOME": str(host_home),
        "CFFIXED_USER_HOME": str(host_home),
        "TEST_RUNNER_HOME": str(host_home),
        "TEST_RUNNER_CFFIXED_USER_HOME": str(host_home),
    }
    build = subprocess.run([
        "xcodebuild", "test", "-quiet", "-project", "Reefward.xcodeproj", "-scheme", "Reefward",
        "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", str(directory / "DerivedData"),
        "CODE_SIGNING_ALLOWED=NO", "-parallel-testing-enabled", "NO", "-resultBundlePath", str(bundle),
        f"-only-testing:{selector}",
    ], env=build_env, stdout=sys.stderr)
    if not bundle.is_dir():
        return []

    result = json.loads(subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle),
    ]))
    cases = list(test_cases(result["testNodes"]))
    if len(cases) != 1 or cases[0]["nodeIdentifier"].removesuffix("()") != test_id:
        print(f"{selector} 必须且只能执行一个匹配的 XCTest。", file=sys.stderr)
        return []

    case = cases[0]
    attachments = directory / "Attachments"
    subprocess.run([
        "xcrun", "xcresulttool", "export", "attachments", "--path", str(bundle),
        "--test-id", case["nodeIdentifier"], "--output-path", str(attachments),
    ], check=True, stdout=sys.stderr)
    manifest = json.loads((attachments / "manifest.json").read_text(encoding="utf-8"))
    observations = [
        (attachments / attachment["exportedFileName"]).read_text(encoding="utf-8").strip()
        for test in manifest for attachment in test["attachments"]
        if attachment["suggestedHumanReadableName"].startswith("LIB09-readback")
    ]
    passed = build.returncode == 0 and case["result"] == "Passed"
    if not observations or not all(observations):
        print(f"{selector} 缺少实际读回附件。", file=sys.stderr)
        return [{"input": selector, "seen": case["result"], "ok": False}]
    return [{"input": selector, "seen": seen, "ok": passed} for seen in observations]


def main():
    parser = argparse.ArgumentParser(description="执行并读回一个 LIB-09 场景。")
    parser.add_argument("scenario", choices=[f"S{number}" for number in range(1, 14)])
    scenario = parser.parse_args().scenario
    try:
        with tempfile.TemporaryDirectory(prefix="reefward-lib09-") as directory:
            cases = read_scenario(scenario, Path(directory))
    except (subprocess.CalledProcessError, OSError, ValueError) as error:
        print(f"无法读回 {scenario} 的 XCTest 结果。{error}", file=sys.stderr)
        cases = []
    print(json.dumps({"scenario": scenario, "cases": cases}, ensure_ascii=False))
    return 0 if cases and all(case["ok"] for case in cases) else 1


if __name__ == "__main__":
    sys.exit(main())
