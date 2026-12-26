"""本机端点只发模型回复。工具发现、启动、执行和拒绝均由 Claude Code 完成。"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import secrets
import subprocess
import threading


def model(tool, challenge, offered):
    class Model(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            if self.path.partition("?")[0] != "/v1/messages":
                self.send_error(404)
                return
            payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            offered.append([t["name"] for t in payload.get("tools", [])].count(tool))
            call = len(offered) == 1
            block = ({"type": "tool_use", "id": "toolu_" + challenge, "name": tool, "input": {}}
                     if call else {"type": "text", "text": ""})
            delta = ({"type": "input_json_delta", "partial_json": json.dumps({"challenge": challenge})}
                     if call else {"type": "text_delta", "text": "done"})
            message = {"id": "msg_" + secrets.token_hex(8), "type": "message", "role": "assistant",
                       "model": payload["model"], "content": [], "stop_reason": None, "stop_sequence": None,
                       "usage": {"input_tokens": 10, "output_tokens": 1}}
            events = [
                {"type": "message_start", "message": message},
                {"type": "content_block_start", "index": 0, "content_block": block},
                {"type": "content_block_delta", "index": 0, "delta": delta},
                {"type": "content_block_stop", "index": 0},
                {"type": "message_delta", "delta": {"stop_reason": "tool_use" if call else "end_turn",
                                                     "stop_sequence": None}, "usage": {"output_tokens": 8}},
                {"type": "message_stop"}
            ]
            body = "".join(f"event: {e['type']}\ndata: {json.dumps(e)}\n\n" for e in events).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
    return Model


def session(cli, work, environment, name, expected):
    tool = f"mcp__{name}__echo"
    challenge = secrets.token_hex(12)
    offered = []
    key = secrets.token_hex(24)
    with ThreadingHTTPServer(("127.0.0.1", 0), model(tool, challenge, offered)) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = dict(environment, ANTHROPIC_BASE_URL=f"http://127.0.0.1:{server.server_port}",
                   ANTHROPIC_API_KEY=key, CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1",
                   DISABLE_AUTOUPDATER="1", ENABLE_TOOL_SEARCH="false", EXPECTED_FIRST=expected)
        version = subprocess.check_output([cli, "--version"], cwd=work, env=env, encoding="utf-8",
                                          stderr=subprocess.PIPE).strip()
        proc = subprocess.run([cli, "-p", "Call echo", "--output-format", "stream-json", "--verbose",
                               "--no-session-persistence", "--allowedTools", tool],
                              cwd=work, env=env, capture_output=True, encoding="utf-8", timeout=60)
        server.shutdown()
    if any(v in proc.stdout + proc.stderr + version for v in [key, env["TEST_MODE"]]):
        raise ValueError("Claude Code 输出含测试密值，已停止取证")
    events = [json.loads(line) for line in proc.stdout.splitlines()]
    init = next((e for e in events if e.get("subtype") == "init"), None)
    if not init:
        raise ValueError("Claude Code 未建立新会话，请检查隔离环境的 CLI 启动条件")
    uses = [b["id"] for e in events if e["type"] == "assistant" for b in e["message"]["content"]
            if b["type"] == "tool_use" and b["name"] == tool and b["input"] == {"challenge": challenge}]
    results = [b for e in events if e["type"] == "user" for b in e["message"]["content"]
               if b["type"] == "tool_result" and b["tool_use_id"] in uses]
    errors = sum(bool(b.get("is_error")) for b in results)
    answer = {}
    if len(results) == 1 and not errors:
        content = results[0]["content"]
        answer = json.loads(content if isinstance(content, str) else content[0]["text"])
    return dict(version=version, session=init["session_id"], exit=proc.returncode, challenge=challenge,
                servers=[s["status"] for s in init["mcp_servers"] if s["name"] == name],
                tools=[t for t in init["tools"] if t == tool], offered=offered, uses=uses,
                results=len(results), errors=errors, answer=answer)
