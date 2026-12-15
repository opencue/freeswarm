#!/usr/bin/env python3
"""Exercise the installed CLI, including an actual Write + local check, over loopback.

tests/lean-swarm.sh covers retry, recovery, denial, exhaustion and summaries
without requiring a CLI; tests/scheduler.sh tests check startup and cancellation.
"""
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time

cli = Path(os.environ.get("FCC_CLAUDE_BIN", Path.home() / ".local/bin/claude"))
if not cli.is_file():
    print("Claude tool probe: skipped (set FCC_CLAUDE_BIN to an installed CLI)")
    raise SystemExit(0)

worker = Path(__file__).resolve().parents[1] / "bin/fcc-worker"
seen = []


def reply(model, result):
    """Two deterministic Messages turns: ask for a Write, then acknowledge its result."""
    events = []
    def emit(event, **data):
        events.append(f"event: {event}\ndata: {json.dumps(dict(type=event, **data))}\n\n")

    emit("message_start", message=dict(id=f"msg_{int(result)}", type="message", role="assistant", model=model,
                                       content=[], stop_reason=None, stop_sequence=None,
                                       usage=dict(input_tokens=1, output_tokens=0)))
    if result:
        block = dict(type="text", text="")
        delta = dict(type="text_delta", text="done")
    else:
        block = dict(type="tool_use", id="toolu_fixture", name="Write", input={})
        args = dict(file_path=str(root / "task/marker"), content="synthetic\n")
        delta = dict(type="input_json_delta", partial_json=json.dumps(args))
    emit("content_block_start", index=0, content_block=block)
    emit("content_block_delta", index=0, delta=delta)
    emit("content_block_stop", index=0)
    emit("message_delta", delta=dict(stop_reason="end_turn" if result else "tool_use", stop_sequence=None),
         usage=dict(output_tokens=1))
    emit("message_stop")
    return "".join(events).encode()


class Probe(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[]}')

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path.split("?")[0] == "/v1/messages" and "tools" in body:
            seen.append({tool["name"] for tool in body["tools"]})
            if run_write and len(seen) <= 2:
                results = [block for message in body["messages"] for block in message["content"]
                           if isinstance(block, dict) and block.get("tool_use_id") == "toolu_fixture"]
                if len(seen) == 1 or (results and not results[-1].get("is_error")):
                    data = reply(body["model"], bool(results))
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
        # Other modes only probe tool availability.
        self.send_response(400)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"type":"error","error":{"type":"invalid_request_error","message":"probe"}}')


with tempfile.TemporaryDirectory() as home, http.server.ThreadingHTTPServer(("127.0.0.1", 0), Probe) as api:
    threading.Thread(target=api.serve_forever, daemon=True).start()
    root = Path(home)
    (root / ".fcc").mkdir()
    (root / "task").mkdir()
    for name in ("systemd-run", "fcc-serverstate", "tmux"):
        (root / name).symlink_to("/bin/false")
    (root / ".fcc/diag.json").write_text(json.dumps({
        "ts": time.time(), "states": {"test/free": {"state": "ok"}}
    }))
    env = dict(HOME=home, PATH=home + ":" + os.confstr("CS_PATH"), FCC_CLAUDE_BIN=str(cli.resolve()),
               FCC_BIN_DIR=home, FCC_URL=f"http://127.0.0.1:{api.server_port}", FCC_FREE_RETRIES="0")
    read = {"Read", "Glob", "Grep"}
    write = read | {"Edit", "Write"}
    for kind, access in [("lean", "read"), ("lean", "write"), ("task", "write")]:
        seen.clear()
        run_write = kind == "lean" and access == "write"
        check = ["-c", "test -s marker"] if run_write else []
        job = subprocess.check_output(
            [worker, "run", "-F", "off", "-k", kind, "-a", access, "-t", "20",
             "-d", root / "task", *check, "--", "Write marker." if run_write else "Local startup test only."],
            env=env, text=True, timeout=10,
        ).strip()
        done = root / ".fcc/workers" / job / "exit"
        for _ in range(300):
            if done.exists():
                break
            time.sleep(.1)
        assert done.exists() and seen, (kind, access, "no request")
        expected = read if access == "read" else write
        assert seen[0] == expected if kind == "lean" else expected <= seen[0], (kind, access, seen)
        if run_write:
            log = (done.parent / "attempts.log").read_text()
            assert done.read_text().strip() == "0" and len(seen) == 2, log
            assert (root / "task/marker").read_text() == "synthetic\n"
            assert "check_result=pass" in (done.parent / "meta").read_text().splitlines()
            assert log.count("lane=") == 1 and "lane=fcc reason=ok code=0" in log
    api.shutdown()
print("Claude CLI: lean and regular tool sets, real Write and passing local check verified")
