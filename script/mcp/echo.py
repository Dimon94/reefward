#!/usr/bin/python3
"""只返回挑战值和匹配结果，启动记录不含参数和环境值。"""
import json
import os
from pathlib import Path
import sys


with Path(__file__).with_name("starts").open("a") as stream:
    print("start", file=stream)

for line in sys.stdin:
    call = json.loads(line)
    if "id" not in call:
        continue
    method = call["method"]
    if method == "initialize":
        result = {"protocolVersion": call["params"]["protocolVersion"], "capabilities": {"tools": {}},
                  "serverInfo": {"name": "kitmesh-fixture", "version": "1"}}
    elif method == "tools/list":
        result = {"tools": [{"name": "echo", "description": "Echo challenge", "inputSchema": {
            "type": "object", "properties": {"challenge": {"type": "string"}}, "required": ["challenge"]}}]}
    elif method == "tools/call" and call["params"]["name"] == "echo":
        reply = {"challenge": call["params"]["arguments"]["challenge"],
                 "argsMatch": sys.argv[1:] == [os.environ["EXPECTED_FIRST"], ""],
                 "referenceMatch": os.environ.get("MODE") == os.environ["TEST_MODE"]}
        result = {"content": [{"type": "text", "text": json.dumps(reply)}]}
    else:
        result = {}
    print(json.dumps({"jsonrpc": "2.0", "id": call["id"], "result": result}), flush=True)
