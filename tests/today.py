"""Offline checks for `fcc-worker today` over made-up job records in a throwaway folder."""
import datetime
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

BIN = Path(__file__).resolve().parents[1] / "bin"
loader = importlib.machinery.SourceFileLoader("fcc_today", str(BIN / "fcc-today"))
today = importlib.util.module_from_spec(importlib.util.spec_from_loader("fcc_today", loader))
sys.dont_write_bytecode = True
loader.exec_module(today)

noon = int(datetime.datetime.combine(datetime.date.today(), datetime.time(12)).timestamp())
yesterday = noon - 86400


def make(cloud, ident, state="", end=noon, lines=(), why=None, beat=None, usage=None, queued=False):
    folder = cloud / ident
    folder.mkdir(parents=True)
    (folder / "job").write_text("".join(f"{line}\n" for line in lines))
    for name, text in (("why", why), ("beat", beat), ("usage", usage)):
        if text is not None:
            (folder / name).write_text(text)
    if queued:
        (folder / "queued").touch()
    if state:
        (folder / "state").write_text(state + "\n")
        os.utime(folder / "state", (end, end))


def record(name, waited=0, ran=600, end=noon, session="session_x", **more):
    first = end - ran - waited
    return [f"name={name}", "model=sonnet", "access=write", f"started={first}", f"started={first + waited}",
            f"session={session}", "lean=1"] + [f"{k}={v}" for k, v in more.items()]


with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    cloud = tmp / "workers/.cloud"
    meminfo = tmp / "meminfo"
    meminfo.write_text("MemAvailable:  2097152 kB\n")
    today.MEMINFO = str(meminfo)

    empty = today.collect(cloud, now=noon)
    assert (empty["finished"], empty["lost"], empty["lost_percent"], empty["wait_minutes"]["p90"]) == (0, 0, 0, None)
    assert "Ma még egy munkás sem végzett." in today.lines(empty)
    assert not cloud.exists(), "reading creates nothing"

    for n in range(1, 10):
        make(cloud, f"0101-120000-review-{n}", "done", lines=record(f"review-{n}", waited=60, ran=600),
             usage="USAGE messages=2 output=100 input=1\n")
    make(cloud, "fix-a", "failed", lines=record("fix-1", waited=1800, ran=1200, again="abc"))
    # Lost with a reason that carries things which must not be shown, and one that never gave a sign of life.
    make(cloud, "lost-a", "lost", lines=record("docs", ran=3000, task="secret task"),
         why="nincs memória someone@example.com https://example.com/x /home/someone/y\nsecond line\n",
         beat="is=session_x abc123 \nlooked=1\n")
    make(cloud, "lost-b", "lost", lines=record("docs", ran=3000), beat="is=session_x  \nlooked=1\n")
    # Refused at the start: lost, though its state is `failed`.
    make(cloud, "refused", "failed", lines=record("docs", session=""))
    # Still "running" without a sign of life for an hour; one just started is left alone; one waits in the line.
    make(cloud, "silent", lines=record("slow", ran=3600), beat="is=session_x  \n")
    make(cloud, "young", lines=record("new", ran=60), beat="is=session_x  \n")
    make(cloud, "line", queued=True, lines=["name=wait", f"started={noon - 1380}", "model=opus"])
    make(cloud, "old", "done", end=yesterday, lines=record("old", end=yesterday))
    make(cloud, "t1", "done", lines=record("t", kind="test"))
    make(cloud, "t2", "lost", lines=record("t", kind="test"))
    make(cloud, "h1", lines=record("h", kind="host"))
    make(cloud, "half", lines=[])
    make(cloud, "cut", "done", lines=["name=x", "started=17"])
    make(cloud, "odd", "nonsense", lines=record("x"))
    (cloud / "only-new").mkdir()
    (cloud / "only-new/job.new").write_text("name=x\n")
    (cloud / "dir-as-job/job").mkdir(parents=True)
    (cloud / ".plan").mkdir()
    (cloud / ".plan/abc").write_text(f"10 {noon + 3600} 90 {noon + 5 * 86400}\n")

    data = today.collect(cloud, now=noon)
    assert (data["finished"], data["failed"], data["lost"]) == (10, 1, 3), data
    assert data["lost_percent"] == 23.1
    assert data["previous"]["finished"] == 1 and data["previous"]["lost"] == 0
    assert data["lost_reasons"] == {"ismeretlen": 2, "nincs memória": 1}, data["lost_reasons"]
    assert (data["never_started"], data["never_started_running"]) == (2, 1), data
    assert data["wait_minutes"] == {"p50": 1, "p90": 1}, data["wait_minutes"]
    assert data["run_minutes"] == {"p50": 10, "p90": 10}, data["run_minutes"]
    assert (data["running"], data["queued"], data["oldest_queued_minutes"]) == (2, 1, 23), data
    assert data["tests"] == {"finished": 1, "lost": 1} and data["hosts"] == 1
    assert data["names"]["review"] == 9 and data["output_tokens"] == 900
    assert data["plan"]["week_percent"] == 90 and data["plan"]["tight"]
    assert data["memory_gb"] == 2.0 and data["skipped"] == 5, data["skipped"]
    assert sum(h["finished"] for h in data["hours"]) == 10 and sum(h["lost"] for h in data["hours"]) == 3
    assert len(data["advice"]) == 2 and "el sem indul" in data["advice"][0]

    slow = dict(data, lost_percent=5, memory_gb=3, wait_minutes={"p50": 2, "p90": 16})
    assert today.advice(slow) == ["Sokat várnak az indulásra: ne adj ki egyszerre ennyi feladatot."]
    assert today.advice(dict(slow, wait_minutes={"p50": 2, "p90": 15})) == []

    text = today.lines(data)
    assert len(text) <= 15, text
    assert text[0] == "Ma 10 munkás végzett, 3 elveszett (23,1%).", text[0]
    assert "10 végzett, 3 elveszett, 1 újraindult" in text[1] and "ismeretlen 2" in text[1] and len(data["top_reasons"]) == 2, text
    assert any("El sem indult" in line and "2" in line for line in text), text

    week = today.collect(cloud, days=2, now=noon)
    assert week["finished"] == 11 and today.lines(week)[0].startswith("Az elmúlt 2 napban")

    page = today.page(data)
    for secret in ("secret task", "example.com", "someone", "http", "<script"):
        assert secret not in page + "\n".join(text) + json.dumps(data), secret
    assert 'name="viewport"' in page and "prefers-color-scheme:dark" in page and page.count('class="col"') == 24

    env = dict(os.environ, FCC_WORKER_DIR=str(tmp / "workers"))
    env.pop("FCC_HOME", None)
    run = lambda *a: subprocess.run(["bash", str(BIN / "fcc-worker"), "today", *a], env=env, capture_output=True, text=True)
    out = run("--json", "--html", str(tmp / "page.html"))
    assert out.returncode == 0, out.stderr
    assert json.loads(out.stdout)["finished"] == 10 and (tmp / "page.html").read_text().startswith("<!doctype html>")
    assert "munkás végzett" in run().stdout
    assert run("--days", "0").returncode == 2
    assert run("--html", str(tmp / "no/such/page.html")).returncode == 1

    # Many records stay quick.
    for n in range(1500):
        make(cloud, f"many-{n}", "done", lines=record("many"))
    began = datetime.datetime.now()
    assert today.collect(cloud, now=noon)["finished"] == 1510
    assert (datetime.datetime.now() - began).total_seconds() < 5

print("today: ok")
