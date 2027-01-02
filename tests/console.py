"""Offline console test: stub scheduler and insights, temporary records, loopback only."""
import http.client
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

BIN = Path(__file__).resolve().parents[1] / "bin"
SCHEDULER = '''import json, sys
from pathlib import Path
HERE = Path(__file__).resolve().parent
def snapshot():
    return json.loads((HERE / "state.json").read_text())
if __name__ == "__main__":
    with (HERE / "calls").open("a") as f:
        f.write(json.dumps(sys.argv[1:]) + "\\n")
    sys.exit(1 if sys.argv[1:] == ["mode", "night"] else 0)
'''
INSIGHTS = '''def report():
    return [dict(engine="free", kind="simple", jobs=3, peak_mib=400, note="PRIVATE"), dict(engine="PRIVATE", kind="x")]
def estimate(kind, engine): return 512
def score(kind, engine): return 0.5
'''
STATE = dict(mode="eco", paused=False, history=[dict(time=1, free_mb=100, load=0.5)],
             queue=[dict(id="job-1", priority=2, state="queued", kind="simple", prompt="PRIVATE"),
                    dict(id="/PRIVATE/path", priority=1, state="queued", kind="simple")])


def check(stubs, tmp):
    app, root = tmp / "app", tmp / "home/workers"
    app.mkdir()
    for name in ("fcc_console.py", "fcc_board.py", "fcc_quality.py"):
        shutil.copy(BIN / name, app)
    if stubs:
        (app / "fcc_scheduler.py").write_text(SCHEDULER)
        (app / "fcc_insights.py").write_text(INSIGHTS)
        (app / "state.json").write_text(json.dumps(STATE))
        job = root / "PRIVATE-job"
        job.mkdir(parents=True)
        (job / "meta").write_text("session=PRIVATE\ndir=/PRIVATE\nmodel=free/one\nkind=simple\n"
                                  "waiting_reason=low memory PRIVATE\n")
        cloud = root / ".cloud/PRIVATE-cloud"
        cloud.mkdir(parents=True)
        (cloud / "job").write_text("session=PRIVATE\naccess=write\nafter=PRIVATE\nstarted=1\n")
        (cloud / "queued").touch()
    env = dict(HOME=str(tmp), FCC_HOME=str(tmp / "home"), PATH=os.defpath)
    server = subprocess.Popen([sys.executable, "-I", str(app / "fcc_console.py"), "serve", "--port", "0"],
                              env=env, stdout=subprocess.PIPE, text=True)
    try:
        url = server.stdout.readline().split()[-1]
        port, key = int(url.split(":")[2].split("/")[0]), url.split("#")[1]
        host = f"127.0.0.1:{port}"

        def call(method, path, body=None, **headers):
            connection = http.client.HTTPConnection("127.0.0.1", port, timeout=20)
            sent = {"Host": host, "X-FCC-Token": key}
            if method == "POST":
                sent.update({"Origin": "http://" + host, "Content-Type": "application/json"})
            sent.update({k.replace("_", "-"): v for k, v in headers.items()})
            connection.request(method, path, body, {k: v for k, v in sent.items() if v is not None})
            reply = connection.getresponse()
            return reply.status, reply.read().decode(), reply.headers

        def control(data, **headers):
            return call("POST", "/api/control", data if isinstance(data, str) else json.dumps(data), **headers)[0]

        def calls():
            path = app / "calls"
            return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

        status, page, headers = call("GET", "/", X_FCC_Token=None)
        assert status == 200 and "Mission Control" in page and key not in page
        assert "default-src 'none'" in headers["Content-Security-Policy"] and "NONCE" not in page
        assert "http://" not in page.replace("http://www.w3.org/2000/svg", "") and "innerHTML" not in page
        assert call("GET", "/", Host=f"localhost:{port}")[0] == 200
        for bad in ("evil.example", f"evil.example:{port}", "127.0.0.1", f"127.0.0.1:{port + 1}"):
            assert call("GET", "/", Host=bad)[0] == 403
            assert call("GET", "/api/state", Host=bad)[0] == 403
        assert call("GET", "/api/state", X_FCC_Token=None)[0] == 403
        assert call("GET", "/api/state", X_FCC_Token="x")[0] == 403
        assert call("GET", "/../etc/passwd")[0] == 404

        status, text, _ = call("GET", "/api/state")
        assert status == 200 and "PRIVATE" not in text and str(tmp) not in text
        data = json.loads(text)
        assert data["machine"]["cpus"] and data["board"] is not None
        if not stubs:
            assert data["scheduler"] is None and data["insights"] is None and data["jobs"] == []
            assert control({"action": "pause"}) == 503
            return
        assert [r["id"] for r in data["scheduler"]["queue"]] == ["job-1"]
        assert data["insights"] == [dict(engine="free", kind="simple", values=dict(jobs=3, peak_mib=400, estimate_mib=512, score=0.5))]
        waits = {j["where"]: (j["state"], j["wait"]) for j in data["jobs"]}
        assert waits["cloud"] == ("queued", "waiting for another job") and data["cloud"] == {"queued": 1}
        assert "local" not in waits  # no live process: not shown as open

        pause = {"action": "pause"}
        for refused in (dict(X_FCC_Token=None), dict(Origin=None), dict(Origin="http://evil.example"),
                        dict(Host="evil.example"), dict(Sec_Fetch_Site="cross-site")):
            assert control(pause, **refused) == 403, refused
        assert control(pause, Content_Type="text/plain") == 415
        for bad in ("{", "[]", "null", "x" * 1000, {"action": "stop"}, {"action": "pause", "extra": 1},
                    {"action": "mode", "value": "max"}, {"action": "mode", "value": ["eco"]},
                    {"action": "priority", "id": "--help", "value": 1},
                    {"action": "priority", "id": "a;b", "value": 1},
                    {"action": "priority", "id": "job-1", "value": "1"},
                    {"action": "priority", "id": "job-1", "value": True},
                    {"action": "priority", "id": "job-1", "value": 101},
                    {"action": "priority", "id": "job-1", "value": 10**9}):
            assert control(bad) in (400, 413), bad
        assert control({"action": "priority", "id": "gone", "value": 1}) == 404
        assert not calls()
        assert control(pause) == 200 and control({"action": "resume"}) == 200
        assert control({"action": "mode", "value": "cloud-first"}) == 200
        assert control({"action": "priority", "id": "job-1", "value": -5}) == 200
        assert control({"action": "mode", "value": "night"}) == 502
        assert calls() == [["pause"], ["resume"], ["mode", "cloud-first"], ["priority", "job-1", "-5"],
                           ["mode", "night"]]
        (app / "state.json").write_text(json.dumps(dict(STATE, paused=True)))
        time.sleep(2.1)
        events = " ".join(e["text"] for e in json.loads(call("GET", "/api/state")[1])["events"])
        assert "scheduler: paused" in events and "refused" in events and "PRIVATE" not in events
        (app / "state.json").write_text("broken")
        time.sleep(2.1)
        assert json.loads(call("GET", "/api/state")[1])["scheduler"] is None
    finally:
        server.terminate()
        server.wait(timeout=10)


for stubs in (False, True):
    with tempfile.TemporaryDirectory() as tmp:
        check(stubs, Path(tmp))
helped = subprocess.check_output([sys.executable, "-I", str(BIN / "fcc_console.py"), "--help"], text=True)
assert "examples:" in helped
print("console: ok")
