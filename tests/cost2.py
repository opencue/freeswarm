#!/usr/bin/env python3
"""Checks for bin/fcc_cost2.py; everything stays in a temporary folder."""
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin/fcc_cost2.py"
spec = importlib.util.spec_from_file_location("fcc_cost2", SCRIPT)
cost = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(cost)


def run(*args, code=0):
    done = subprocess.run([sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True)
    assert done.returncode == code, (done.returncode, done.stderr)
    return done


def job(root, name, meta, code=None, attempts=("fcc",), events=()):
    path = root / name
    path.mkdir()
    (path / "meta").write_text("".join(f"{k}={v}\n" for k, v in meta.items()))
    if code is not None:
        (path / "exit").write_text(f"{code}\n")
    (path / "attempts.log").write_text("".join(f"10:00:00 lane={lane} reason=ok code=0\n" for lane in attempts))
    (path / "out.json").write_text("".join(json.dumps(e) + "\n" for e in events))


def result(tokens, charge):
    return {"type": "result", "total_cost_usd": charge, "usage": {"input_tokens": tokens, "output_tokens": 0}}


assert "--jobs-root" in run("--help").stdout
run(code=2)

# Unknown is not zero, and a partly measured group has no total.
base = {"route": "codex", "task_type": "write", "status": "done", "attempts": 1}
full = cost.clean({**base, "tokens": 300, "cost_usd": 0, "accepted_commits": 2})
group = cost.report([full])["groups"][0]
assert group["cost_usd"]["total"] == 0 and group["tokens_per_accepted_commit"] == 150
group = cost.report([full, cost.clean({**base, "status": "failed"})])["groups"][0]
assert group["tokens"] == {"total": None, "known": 1, "of": 2, "known_sum": 300}
assert group["success_rate"] == 0.5 and group["tokens_per_accepted_commit"] is None
empty = cost.report([])["total"]
assert empty["tokens"]["total"] is None and empty["success_rate"] is None
for bad in (True, -1, "5", float("nan"), float("inf")):
    row = cost.clean({"tokens": bad, "cost_usd": bad})
    assert "tokens" not in row and "cost_usd" not in row, bad
assert cost.report([cost.clean({**base, "accepted_commits": 0, "tokens": 5})])["total"][
    "tokens_per_accepted_commit"] is None

with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    root = tmp / "jobs"
    root.mkdir()
    secret = "/home/alice/secret-project"
    meta = {"started": 86400, "project": secret, "name": "alice-job", "session": "sess-123",
            "account": "codex:alice", "actual_route": "codex", "task_class": "write"}
    job(root, "0101-000000-alice", meta, 0, events=[result(100, 0.5)])
    job(root, "retried", {**meta, "actual_route": "claude"}, 0, ("fcc", "claude"), [result(9, 9)])
    job(root, "free", {**meta, "actual_route": "free", "task_class": "alice@example.com"}, 1,
        events=[result(7, 3)])
    job(root, "partial", {**meta, "task_class": "read"}, 0,
        events=[{"type": "assistant", "usage": {"input_tokens": 1, "output_tokens": 1}}])
    job(root, "other-kind", {"script": "x", "since": 1}, 0)
    rows = {(g["route"], g["task_type"]): g for g in cost.report(cost.collect([root], []))["groups"]}
    assert set(rows) == {("codex", "write"), ("mixed", "write"), ("free", "other"), ("codex", "read")}
    assert rows["codex", "write"]["tokens"]["total"] == 100
    assert rows["codex", "write"]["cost_usd"]["total"] == 0.5
    assert rows["mixed", "write"]["tokens"]["total"] is None
    assert rows["mixed", "write"]["attempts"]["total"] == 2
    assert rows["free", "other"]["tokens"]["total"] == 7
    assert rows["free", "other"]["cost_usd"]["total"] == 0
    free = tmp / "free"
    free.mkdir()
    free_meta = {**meta, "actual_route": "free"}
    job(free, "retried", free_meta, 0, ("fcc", "fcc"))
    job(free, "running", free_meta)
    job(free, "left-free", free_meta, 0, ("claude",))
    costs = {name: cost.job_record(free / name).get("cost_usd") for name in ("retried", "running", "left-free")}
    assert costs == {"retried": 0, "running": None, "left-free": None}, costs

    # No log, no proof that the attempts were free.
    job(free, "no-log", free_meta, 0)
    (free / "no-log" / "attempts.log").unlink()
    job(free, "empty-log", free_meta, 0, ())
    assert all("cost_usd" not in cost.job_record(free / name) for name in ("no-log", "empty-log"))

    # A log longer than what is read: earlier attempts are hidden, so nothing about them is reported.
    for name, route in (("long-free", "free"), ("long-paid", "claude")):
        job(free, name, {**meta, "actual_route": route}, 0, ("claude",), [result(9, 9)])
        log = free / name / "attempts.log"
        lane = "fcc" if route == "free" else route
        log.write_text("10:00:00 lane=codex reason=ok code=0\n" + "10:00:00 check code=0\n" * 4000
                       + f"10:00:00 lane={lane} reason=ok code=0\n")
        row = cost.job_record(free / name)
        assert not {"attempts", "tokens", "cost_usd", "route"} & set(row), row

    # One job name in two roots is ambiguous; the same root twice is not.
    twin = tmp / "twin"
    twin.mkdir()
    job(twin, "retried", free_meta, 0)
    assert len(cost.collect([free, free], [])) == len(cost.collect([free], []))
    assert "retried" not in run("--jobs-root", free, "--jobs-root", twin, code=2).stderr

    # A later null or invalid measurement makes the older one unknown; a missing key keeps it.
    later = tmp / "later.json"
    old = {"id": "a", "tokens": 5, "cost_usd": 1, "attempts": 2, "accepted_commits": 1}
    later.write_text(json.dumps([old, {"id": "a", "tokens": None, "cost_usd": -1, "attempts": "2"}]))
    assert cost.collect([], [later]) == [{"accepted_commits": 1}]
    assert rows["codex", "read"]["tokens"]["total"] is None

    # A record with a job's id adds what the folder lacks, without counting it twice.
    records, limits = tmp / "records.json", tmp / "limits.json"
    records.write_text(json.dumps({"records": [{"id": "0101-000000-alice", "accepted_commits": 1}]}))
    out = json.loads(run("--jobs-root", root, "--records", records).stdout)
    assert out["total"]["jobs"] == 4 and out["total"]["accepted_commits"]["known"] == 1
    assert out["daily"] is None and out["projects"] == []

    records.write_text(json.dumps([{"project": secret, "day": "2030-01-02", "tokens": 40}]))
    limits.write_text(json.dumps({"daily": {"tokens": 100, "cost_usd": 5},
                                  "projects": {secret: {"tokens": 30}}}))
    args = ("--records", records, "--limits", limits, "--day", "2030-01-02")
    done = run(*args)
    out = json.loads(done.stdout)
    assert out["daily"]["tokens"]["headroom"] == 60
    assert out["daily"]["cost_usd"] == {"limit": 5, "spent": None, "headroom": None}
    assert out["projects"][0]["tokens"]["headroom"] == -10
    assert "alice" not in done.stdout and "secret" not in done.stdout
    # A job of unknown day or project could belong to any: no headroom.
    records.write_text(json.dumps([{"project": secret, "day": "2030-01-02", "tokens": 40}, {"tokens": 1}]))
    out = json.loads(run(*args).stdout)
    assert out["daily"]["tokens"]["headroom"] is None
    assert out["projects"][0]["tokens"]["headroom"] is None

    # Every job classified and none on that day or in that project: nothing was spent.
    other = cost.clean({"project": "other", "day": "2030-01-03", "tokens": 1})
    out = cost.report([other], {"daily": {"tokens": 100}, "projects": {"p": {"cost_usd": 5}}}, "2030-01-02")
    assert out["daily"]["tokens"] == {"limit": 100, "spent": 0, "headroom": 100}
    assert out["projects"][0]["cost_usd"] == {"limit": 5, "spent": 0, "headroom": 5}

    run("--records", records, "--limits", limits, code=2)
    for bad in ({"daily": {"token": 1}}, {"daily": {"tokens": -1}}, {"weekly": {}}, []):
        limits.write_text(json.dumps(bad))
        run(*args, code=2)
    run("--records", records, "--day", "2030-13-01", code=2)
    for text in ("{", "[1]", "{}"):
        records.write_text(text)
        run("--records", records, code=2)
    assert "alice" not in run("--records", tmp / "alice.json", code=2).stderr
    out = run("--jobs-root", root).stdout
    assert not any(word in out for word in ("alice", "sess-123", "secret"))

print("cost2 ok")
