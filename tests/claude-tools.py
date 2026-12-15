#!/usr/bin/env python3
"""Exercise the installed Claude CLI with a loopback-only fake FCC endpoint."""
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


class Probe(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"data":[]}')

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if "tools" in body:
            seen.append({tool["name"] for tool in body["tools"]})
        # Terminate the request before any generation or tool operation.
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
        job = subprocess.check_output(
            [worker, "run", "-F", "off", "-k", kind, "-a", access, "-t", "20",
             "-d", root / "task", "--", "Local startup test only."],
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
    api.shutdown()
print("Claude CLI: lean read/write and regular writer tool sets verified")
