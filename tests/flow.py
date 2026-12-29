"""Offline coordinator contract: no network or model processes."""
import json
import os
from pathlib import Path
import shutil
import runpy
import subprocess
import sys
import tempfile

FAKE = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
a = sys.argv
if a[1] == "flow":
    os.execv(sys.executable, [sys.executable, "-I", str(Path(a[0]).with_name("fcc-flow")), *a[2:]])
if a[1] == "_flow_task":
    print("translation" if "translate" in sys.stdin.read() else a[2])
    sys.exit()
if a[1] == "_flow_candidates":
    print("a/one b/two")
    sys.exit()
if a[1] == "_flow_classify":
    print("visual" if "landing page" in sys.stdin.read() else "simple")
    sys.exit()
def opt(flag):
    return a[a.index(flag)+1]
paid = os.getenv("FLOW_TEST_PAID")
assert opt("-F") == ("on" if paid else "off")
assert opt("-k") == ("planned" if paid else "lean")
root = Path(os.environ["FCC_WORKER_DIR"])
if opt("-n").startswith("orphan-"):
    with (root/"orphan-launches").open("a") as out:
        print("started", file=out)
    sys.exit()
w = root / ("0101-000000-" + opt("-n") + "-1")
w.mkdir()
if opt("-a") == "write":
    assert os.getenv("FCC_FREE_RETRIES") == "0"
    with (Path(opt("-d"))/"README.md").open("a") as doc:
        doc.write("change\n")
(w/"attempts.log").write_text("12:00 lane=fcc reason=ok code=0")
model = opt("-m") if "-m" in a else "a/one"
prompt = sys.stdin.read()
with (root/"calls").open("a") as out:
    print(opt("-a"), model, file=out)
result = "README.md changed"
if prompt.startswith("probe"):
    result = "NEEDS_REVIEW: check the adjacent entry"
if prompt.startswith("Read-only evidence check"):
    result = "VERIFIED: README.md:2 changed" if "reject" not in prompt else "PASS"
    if "one disputed" in prompt and "Find existing regression coverage" in prompt:
        result = "PASS"
if os.getenv("EXACT_GOAL") and not prompt.startswith("Read-only"):
    assert json.dumps(os.environ["EXACT_GOAL"], ensure_ascii=False) in prompt
if prompt.startswith("consumer"):
    assert "README.md:2 changed" in prompt and "check the adjacent entry" not in prompt
if prompt.startswith("after-write"):
    assert "Review passed: README.md" in prompt and "README.md changed" not in prompt
if prompt.startswith("Read-only independent review"):
    assert "Untrusted cumulative diff" in prompt and "+change" in prompt
    if "mutate-review" in prompt:
        (Path(opt("-d"))/"README.md").write_text("unexpected edit\n")
    if "self-review" in prompt:
        model = "alias/one:free"
    flag = root/"once"
    result = "PASS" if flag.exists() else "REPAIR: README.md:2 fix typo"
    flag.touch()
if "multiple-authors" in prompt:
    if prompt.startswith("Verify the finding"):
        model = "c/three"
    elif prompt.startswith("Read-only"):
        marker = root/"repaired"
        if marker.exists():
            model = "alias/one:free"
        else:
            result = "REPAIR: README.md:2 fix typo"
            marker.touch()
if prompt.startswith("inspect"):
    assert "README.md changed" in prompt
(w/"meta").write_text(("account=" if model.startswith(("codex:", "claude")) else "model=") + model)
edit = dict(type="item.completed", item=dict(type="file_change", status="completed", changes=[dict(path="README.md")]))
events = json.dumps(edit) + "\n" if opt("-a") == "write" else ""
if prompt.startswith("fix typo"):
    events = "".join(json.dumps(event) + "\n" for event in [
        {"tool_use_result": "unrelated", "message": {"content": [{"type":"tool_result","tool_use_id":"read"}]}},
        {"message": {"content": [{"type":"tool_use","id":"edit","name":"Edit","input":{"file_path":"README.md"}}]}},
        {"message": {"content": [{"type":"tool_result","tool_use_id":"edit","is_error":False}]}}
    ])
(w/"out.json").write_text(events + json.dumps(dict(type="result", result=result)))
if "both jobs fail" in prompt or (prompt.startswith("Find existing regression coverage") and "partial failure" in prompt):
    (w/"exit").write_text("126")
elif prompt == "repeat" and model != "a/one":
    (w/"exit").write_text("125")
elif prompt in ("silent", "denial", "stop", "repeat") and model == "a/one":
    assert os.getenv("FCC_FAST_START") == "1" and os.getenv("FCC_FREE_RETRIES") == "0"
    (w/"meta").write_text("model=a/one\nreason=stalled\n")
    (w/"exit").write_text("126" if prompt == "denial" else "125")
    if prompt == "stop":
        (w/"ctl.stop").touch()
elif prompt == "hold":
    (root/"holding").write_text(str(w))
else:
    (w/"exit").write_text("75" if prompt == "retry" and model == "a/one" else "0")
if prompt.startswith("Read-only") and "second-writer" in prompt and not (root/"failed-once").exists():
    (root/"failed-once").touch()
    (w/"exit").write_text("124")
print("lost receipt" if prompt == "lost" else w.name)
'''

with tempfile.TemporaryDirectory() as temp:
    base = Path(temp)
    root = base/"workers"
    (base/"work").mkdir()
    for name in ("fcc", "codex-free-swarm", "fcc-flow", "fcc_graph.py", "fcc_quality.py"):
        shutil.copy(Path(__file__).resolve().parents[1]/"bin"/name, base/name)
    worker = base/"fcc-worker"
    worker.write_text(FAKE)
    worker.chmod(0o700)
    auto_plan = runpy.run_path(str(base/"fcc-flow"))["auto_plan"]
    for focus, goals in [
        ("Trace the hot path and identify a measurable bottleneck.", ("Slow checkout", "Lassú a webshop")),
        ("Trace the failure path and identify a falsifiable root cause.", ("Checkout error", "Nem működik a kosár")),
        ("Trace the relevant implementation and its callers.", ("Map debug logging", "Kosár áttekintése")),
    ]:
        for goal in goals:
            trace, checks = auto_plan(goal)["jobs"]
            assert trace["name"] == "trace" and trace["task"].startswith(focus)
            assert checks["name"] == "checks" and checks["task"].startswith(
                "Find existing regression coverage and one missing test case.")
            assert all(j["task"].endswith(json.dumps(goal, ensure_ascii=False)) for j in (trace, checks))
    plan = base/"plan.json"

    def run(action, key, *opts, rc=0, paid=""):
        result = subprocess.run([sys.executable, "-I", base/"fcc-flow", action, key, plan, *opts],
                                env={**os.environ, "FCC_WORKER_DIR": str(root), "FCC_ROUTE_ID": "local",
                                     "FLOW_TEST_PAID": paid}, timeout=25)
        assert result.returncode == rc, result

    def manifest(*jobs):
        for job in jobs:
            if job.get("access") == "write":
                job["files"] = ["README.md"]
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
    target = base/"work/README.md"
    mode = target.stat().st_mode & 0o777
    target.chmod(mode ^ 0o100)
    run("resume", "docs", rc=1)
    target.chmod(mode)
    target.write_text("unexpected edit\n")
    run("resume", "docs", rc=1)
    manifest(dict(name="x", task="retry"), dict(name="y", task="inspect", after=["x"]))
    run("resume", "docs", rc=2)
    run("start", "retry", rc=1)
    assert json.loads((root/".flows/retry/state.json").read_text())["jobs"]["y"]["status"] == "blocked"
    run("resume", "retry", "--retry-reads")
    assert (root/"calls").read_text().splitlines()[-2:] == ["read b/two", "read a/one"]
    manifest(dict(name="x", task="inspect", route="codex"))
    run("start", "forbidden", rc=2)
    assert not (root/".flows/forbidden").exists()
    accounts = base/"fcc-accounts"
    accounts.write_text('print("reserved overflow")')
    manifest(dict(name="x", task="fix", access="write"))
    run("start", "turbo", "--mode", "turbo", "--capacity-wait", "0", rc=1, paid="yes")
    accounts.write_text('''import sys
task, provider = sys.argv[2:]
print("ok claude7 30" if provider == "claude" or task == "translation" else "ok codex:team 42")
''')
    run("resume", "turbo", "--mode", "turbo", paid="yes")
    assert (root/"calls").read_text().splitlines()[-2:] == ["write codex:team", "read claude7"]
    manifest(dict(name="x", task="translate labels"))
    run("start", "translate", "--mode", "turbo", paid="yes")
    assert (root/"calls").read_text().splitlines()[-1] == "read claude7"
    manifest(dict(name="x", task="silent"))
    run("start", "max", "--mode", "turbo-max", paid="yes")
    recovered = json.loads((root/".flows/max/state.json").read_text())["jobs"]["x"]
    assert recovered["rescue"] and len(recovered["attempts"]) == 2
    assert (root/"calls").read_text().splitlines()[-2:] == ["read a/one", "read codex:team"]
    selector = accounts.read_text()
    accounts.write_text('print("reserved overflow")')
    run("start", "pause", "--mode", "turbo-max", "--capacity-wait", "0", paid="yes", rc=1)
    accounts.write_text(selector)
    run("resume", "pause", "--mode", "turbo-max", paid="yes")
    assert len(json.loads((root/".flows/pause/state.json").read_text())["jobs"]["x"]["attempts"]) == 2
    assert (root/"calls").read_text().splitlines()[-2:] == ["read a/one", "read codex:team"]
    manifest(dict(name="x", task="repeat"))
    run("start", "repeat", "--mode", "turbo-max", paid="yes", rc=1)
    assert len(json.loads((root/".flows/repeat/state.json").read_text())["jobs"]["x"]["attempts"]) == 2
    for rejected in ("denial", "stop"):
        manifest(dict(name="x", task=rejected))
        run("start", rejected, "--mode", "turbo-max", paid="yes", rc=1)
        assert len(json.loads((root/(".flows/"+rejected+"/state.json")).read_text())["jobs"]["x"]["attempts"]) == 1
    manifest(dict(name="x", task="map", route="free"))
    run("start", "max-free", "--mode", "turbo-max")
    manifest(dict(name="x", task="fix", access="write"))
    run("start", "max-write", "--mode", "turbo-max", paid="yes")
    assert (root/"calls").read_text().splitlines()[-2:] == ["write codex:team", "read claude7"]
    manifest(dict(name="recover", task="lost"), dict(name="next", task="map"))
    run("start", "lost", "--jobs", "1")
    assert len(json.loads((root/".flows/lost/state.json").read_text())["jobs"]["recover"]["attempts"]) == 1
    manifest(dict(name="orphan", task="lost"), dict(name="second", task="map"))
    for action in ("start", "resume"):
        run(action, "missing", "--jobs", "1", rc=1)
        jobs = json.loads((root/".flows/missing/state.json").read_text())["jobs"]
        assert jobs["orphan"]["status"] == "uncertain" and not jobs["second"]["attempts"]
        assert (root/"orphan-launches").read_text() == "started\n"
    manifest(dict(name="x", task="map"))
    accounts.write_text('''from pathlib import Path
marker = Path(__file__).with_name("retry")
print("ok codex:team 42" if marker.exists() else "reserved overflow")
marker.touch()
''')
    run("start", "recovered", "--mode", "turbo", "--capacity-wait", "5", paid="yes")
    assert (root/"calls").read_text().splitlines()[-1] == "read codex:team"
    accounts.write_text('''from pathlib import Path
marker = Path(__file__).with_name("selector")
if not marker.exists():
    marker.touch()
    raise SystemExit(75)
print("ok codex:team 42")
''')
    run("start", "temporary", "--mode", "turbo", "--capacity-wait", "5", paid="yes")
    accounts.write_text('''from pathlib import Path
with Path(__file__).with_name("invalid-count").open("a") as out:
    print("probe", file=out)
print("ok codex:team invalid")
''')
    run("start", "invalid", "--mode", "turbo", paid="yes", rc=1)
    invalid = json.loads((root/".flows/invalid/state.json").read_text())["jobs"]["x"]
    assert invalid["reason"] == "invalid subscription routing" and not invalid["attempts"]
    assert (base/"invalid-count").read_text() == "probe\n"
    manifest(dict(name="x", task="map"))
    run("start", "balanced", "--mode", "balanced", paid="yes")
    assert (root/"calls").read_text().splitlines()[-1] == "read a/one"
    manifest(dict(name="x", task="probe"), dict(name="y", task="consumer", after=["x"]))
    run("start", "super", "--mode", "balanced", "--supervise", paid="yes")
    assert (root/"calls").read_text().splitlines()[-3:] == ["read a/one", "read codex:auto", "read a/one"]
    run("resume", "super", "--mode", "balanced", rc=2)
    manifest(dict(name="x", task="probe reject", route="free"), dict(name="y", task="consumer", after=["x"]))
    run("start", "reject", "--mode", "balanced", "--supervise", rc=1)
    assert (root/"calls").read_text().splitlines()[-2:] == ["read a/one", "read b/two"]
    assert json.loads((root/".flows/reject/state.json").read_text())["jobs"]["y"]["status"] == "blocked"
    (root/"once").unlink()
    for mode, route in (("economy", "free"), ("balanced", "auto"), ("turbo", "claude")):
        manifest(dict(name="x", task="redesign landing page", access="write", route=route))
        run("start", "visual", "--supervise", "--mode", mode, rc=2)
        assert not (root/".flows/visual").exists()
    manifest(dict(name="x", task="fix typo", access="write"))
    run("start", "terminal", "--supervise", rc=1)
    assert (root/"calls").read_text().splitlines()[-2:] == ["write a/one", "read b/two"]
    (root/"once").unlink()
    manifest(dict(name="x", task="fix typo", access="write"),
             dict(name="y", task="after-write", after=["x"]))
    run("start", "once", "--supervise", rc=1)
    assert (root/"calls").read_text().splitlines()[-2:] == ["write a/one", "read b/two"]
    assert json.loads((root/".flows/once/state.json").read_text())["jobs"]["y"]["status"] == "blocked"
    run("start", "published", "--supervise")
    assert (root/"calls").read_text().splitlines()[-3:] == ["write a/one", "read b/two", "read a/one"]
    for rejected in ("self-review", "mutate-review"):
        manifest(dict(name="x", task=rejected, access="write"),
                 dict(name="y", task="after-write", after=["x"]))
        run("start", "guard-" + rejected, "--supervise", rc=1)
        jobs = json.loads((root/".flows"/("guard-" + rejected)/"state.json").read_text())["jobs"]
        assert jobs["y"]["status"] == "blocked" and not jobs["y"]["attempts"]
    # Keep one detached job busy for four reservation polls, then release it.
    accounts.write_text('''from pathlib import Path
import os
root = Path(os.environ["FCC_WORKER_DIR"])
hold = root/"holding"
if hold.exists():
    counter = root/"polls"
    count = int(counter.read_text()) + 1 if counter.exists() else 1
    counter.write_text(str(count))
    if count == 4:
        (Path(hold.read_text())/"exit").write_text("0")
        hold.unlink()
    print("unknown overflow")
else:
    print("ok codex:team 42")
''')
    manifest(dict(name="first", task="hold"), dict(name="next", task="map"))
    run("start", "pressure", "--mode", "turbo", paid="yes")
    assert (root/"polls").read_text() == "4"
    manifest(dict(name="x", task="self-review", access="write"))
    run("start", "self", rc=1)
    assert json.loads((root/".flows/self/state.json").read_text())["jobs"]["x"]["reason"] == "reviewer not independent"
    manifest(dict(name="x", task="multiple-authors", access="write"))
    run("start", "multi", rc=1)
    multi = json.loads((root/".flows/multi/state.json").read_text())["jobs"]["x"]
    assert multi["reason"] == "reviewer not independent" and len(multi["attempts"]) == 4
    manifest(dict(name="first", task="first-writer", access="write"),
             dict(name="second", task="second-writer", access="write", after=["first"]),
             dict(name="other", task="inspect", after=["second"]))
    run("start", "ordered", rc=1)
    original = (base/"work/README.md").read_text()
    run("resume", "ordered", "--retry-reads")
    assert (base/"work/README.md").read_text() == original
    env = {**os.environ, "FCC_WORKER_DIR": str(root), "FCC_ROUTE_ID": "local", "FLOW_TEST_PAID": ""}
    before = (root/"calls").read_text()
    goal = "Miért lassú a webshop?"
    cli = base/"fcc"
    env.update(TMUX="", TMUX_PANE="")
    env.pop("FCC_AUTO_PROMPT_BUDGET", None)
    flows = set((root/".flows").iterdir())
    def no_dispatch():
        assert (root/"calls").read_text() == before
        assert set((root/".flows").iterdir()) == flows

    remote = subprocess.run([cli, "turbo", goal], cwd=base/"work", env={**env, "FCC_ROUTE_ID": "remote"},
                            capture_output=True, timeout=5)
    assert remote.returncode == 2 and b"subscription flows require local FCC" in remote.stderr
    no_dispatch()
    estimate = json.loads(subprocess.check_output([cli, "--preview", goal], cwd=base/"work", env=env,
                                                   timeout=5))["estimated_prompt_tokens"]
    for budget in (str(estimate - 1), "-1", "invalid", "", "1"*13, "١٢٣"):
        preview = subprocess.check_output([cli, "--preview", goal], cwd=base/"work",
                                          env={**env, "FCC_AUTO_PROMPT_BUDGET": budget}, timeout=5)
        assert json.loads(preview)["estimated_prompt_tokens"] == estimate
        limited = subprocess.run([cli, goal], cwd=base/"work", env={**env, "FCC_AUTO_PROMPT_BUDGET": budget},
                                 capture_output=True, timeout=5)
        assert limited.returncode == 2 and b"FCC_AUTO_PROMPT_BUDGET" in limited.stderr
        no_dispatch()
    for bad in ["   ", "a"*1601, "password=example"]:
        rejected = subprocess.run([cli, bad], cwd=base/"work", env=env, capture_output=True, timeout=5)
        assert rejected.returncode and b"non-sensitive goal" in rejected.stderr
        no_dispatch()
    subprocess.check_call([cli, "--preview", "a"*1600], cwd=base/"work", env=env, timeout=5)
    for flags, mode in [([], "economy"), (["turbo"], "turbo-max")]:
        preview = subprocess.check_output([cli, *flags, "--preview", goal], cwd=base/"work", env=env, text=True)
        info = json.loads(preview)
        assert info["mode"] == mode and info["access"] == "read" and info["reviews"] == 2
        assert info["estimated_prompt_tokens"] > 0
    assert (root/"calls").read_text() == before
    assert set((root/".flows").iterdir()) == flows
    result = subprocess.check_output([cli, goal], cwd=base/"work",
                                     env={**env, "FCC_AUTO_PROMPT_BUDGET": str(estimate)}, text=True, timeout=25)
    assert "README.md:2 changed" in result and "README.md changed" not in result
    assert sorted((root/"calls").read_text()[len(before):].splitlines()) == ["read a/one"]*2 + ["read b/two"]*2
    partial = subprocess.run([cli, "partial failure"], cwd=base/"work", env=env, text=True,
                             capture_output=True, timeout=25)
    assert partial.returncode == 1, partial
    assert "README.md:2 changed" in partial.stdout and "README.md changed" not in partial.stdout
    failed = subprocess.run([cli, "both jobs fail"], cwd=base/"work", env=env, text=True,
                            capture_output=True, timeout=25)
    assert failed.returncode == 1 and "Untrusted dependency evidence" not in failed.stdout
    failed_id = json.loads(failed.stdout.splitlines()[0])["id"]
    jobs = json.loads((root/".flows"/failed_id/"state.json").read_text())["jobs"]
    assert set(jobs) == {"trace", "checks"} and all(j["status"] == "failed" for j in jobs.values())
    for opts in (["--help"], ["turbo", "--help"]):
        assert b"usage:" in subprocess.check_output([cli, *opts], cwd=base/"work", env=env, timeout=5)
    start = len((root/"calls").read_text())
    special = """What's "slow"?
$(touch injected); `touch injected` | &"""
    for task in auto_plan(special)["jobs"]:
        assert task["task"].endswith(json.dumps(special, ensure_ascii=False))
    subprocess.check_output([cli, special], cwd=base/"work", env={**env, "EXACT_GOAL": special}, timeout=25)
    assert not (base/"work/injected").exists()
    assert sorted((root/"calls").read_text()[start:].splitlines()) == ["read a/one"]*2 + ["read b/two"]*2
    disputed = subprocess.run([cli, "one disputed"], cwd=base/"work", env=env, capture_output=True, text=True, timeout=25)
    assert disputed.returncode == 1 and disputed.stdout.count("README.md:2 changed") == 1
    assert '["trace",' in disputed.stdout and '["checks",' not in disputed.stdout
    start = len((root/"calls").read_text())
    paid = subprocess.check_output([cli, "turbo", goal], cwd=base/"work", env={**env, "FLOW_TEST_PAID": "yes"},
                                   text=True, timeout=25)
    assert json.loads(paid.splitlines()[0])["mode"] == "turbo-max"
    assert sorted((root/"calls").read_text()[start:].splitlines()) == ["read a/one"]*2 + ["read codex:team"]*2
    assert paid.count("README.md:2 changed") == 2 and "README.md changed" not in paid
    manifest(dict(name="x", task="map"))
    for action in ("start", "resume"):
        subprocess.check_call([sys.executable, "-I", base/"fcc-flow", action, "options", "--jobs", "1", plan],
                              env=env, timeout=15)
