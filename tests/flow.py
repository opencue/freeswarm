"""Offline coordinator contract: no network or model processes."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

FAKE = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
a = sys.argv
if a[1] == "_flow_candidates":
    print("a/one b/two")
    sys.exit()
def opt(flag):
    return a[a.index(flag)+1]
assert opt("-F") == "off" and opt("-k") == "lean"
root = Path(os.environ["FCC_WORKER_DIR"])
w = root / ("0101-000000-" + opt("-n") + "-1")
w.mkdir()
model = opt("-m") if "-m" in a else "a/one"
prompt = sys.stdin.read()
with (root/"calls").open("a") as out:
    print(opt("-a"), model, file=out)
result = "README.md changed"
if prompt.startswith("Read-only independent review"):
    flag = root/"once"
    result = "PASS" if flag.exists() else "REPAIR: README.md:2 fix typo"
    flag.touch()
if prompt.startswith("inspect"):
    assert "README.md changed" in prompt
(w/"meta").write_text("model=" + model)
(w/"out.json").write_text(json.dumps(dict(type="result", result=result)))
(w/"exit").write_text("75" if prompt == "retry" and model == "a/one" else "0")
print(w.name)
'''

with tempfile.TemporaryDirectory() as temp:
    base = Path(temp)
    root = base/"workers"
    root.mkdir()
    (base/"work").mkdir()
    for name in ("fcc-flow", "fcc_graph.py", "fcc_quality.py"):
        shutil.copy(Path(__file__).resolve().parents[1]/"bin"/name, base/name)
    worker = base/"fcc-worker"
    worker.write_text(FAKE)
    worker.chmod(0o700)
    plan = base/"plan.json"

    def run(action, key, *opts, rc=0):
        result = subprocess.run([sys.executable, "-I", base/"fcc-flow", action, key, plan, *opts],
                                env={**os.environ, "FCC_WORKER_DIR": str(root)}, timeout=25)
        assert result.returncode == rc, result

    def manifest(*jobs):
        plan.write_text(json.dumps({"jobs": [dict(j, dir="work") for j in jobs]}))

    manifest(dict(name="x", task="fix typo", access="write"),
             dict(name="y", task="inspect", after=["x"]))
    run("start", "docs")
    checkpoint = root/".flows/docs/state.json"
    data = json.loads(checkpoint.read_text())
    job = data["jobs"]["y"]
    job.update(status="starting", attempts=[])
    del job["worker"]
    checkpoint.write_text(json.dumps(data))
    run("resume", "docs")
    run("resume", "docs")
    assert (root/"calls").read_text().splitlines() == ["write a/one", "read b/two"] * 2 + ["read a/one"]
    manifest(dict(name="x", task="retry"), dict(name="y", task="inspect", after=["x"]))
    run("resume", "docs", rc=2)
    run("start", "retry", rc=1)
    assert json.loads((root/".flows/retry/state.json").read_text())["jobs"]["y"]["status"] == "blocked"
    run("resume", "retry", "--retry-reads")
    assert (root/"calls").read_text().splitlines()[-2:] == ["read b/two", "read a/one"]
    manifest(dict(name="x", task="inspect", route="codex"))
    run("start", "forbidden", rc=2)
    assert not (root/".flows/forbidden").exists()
