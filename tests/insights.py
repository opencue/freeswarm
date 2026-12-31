"""Offline checks for fcc_insights in a throwaway FCC_HOME."""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin/fcc_insights.py"
sys.path.insert(0, str(SCRIPT.parent))
import fcc_insights as fi


def fails(call, *args, **kwargs):
    try:
        call(*args, **kwargs)
    except ValueError:
        return True
    return False


with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    os.environ["FCC_HOME"] = str(tmp / "home")
    os.environ.pop("FCC_WORKER_DIR", None)
    workers = tmp / "home/workers"
    workers.mkdir(parents=True)

    # Empty: unknown is None, reading creates no state.
    assert fi.report() == [] and fi.estimate("lean", "free") is None and fi.score("lean", "free") is None
    assert fi.heal()["stale"] == [] and not (tmp / "home/pilot").exists()

    # Memory: opt-in review, secrets refused, staleness.
    repo = tmp / "repo"
    repo.mkdir()

    def git(*args):
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", *args],
                       check=True, capture_output=True)

    git("init", "-q")
    (repo / "a.txt").write_text("one")
    git("add", "a.txt")
    git("commit", "-qm", "one")
    assert fails(fi.memory_add, repo, "handoff", "unreviewed")
    for bad in ("token = abcdef123456", "ghp_" + "a" * 30, '{"type": "assistant"}', "x" * 2001, "  "):
        assert fails(fi.memory_add, repo, "lesson", bad, reviewed=True)
    assert fails(fi.memory_add, repo, "map", "outside", ["../x"], True)
    assert fails(fi.memory_add, tmp, "map", "no repo", reviewed=True)
    fi.memory_add(repo, "handoff", "next: tests", reviewed=True)
    fi.memory_add(repo, "lesson", "general lesson", reviewed=True)
    fi.memory_add(repo, "lesson", "about a", ["a.txt"], True)
    assert len(fi.memory_show(repo)["entries"]) == 3
    (repo / "new").write_text("untracked")
    assert fi.memory_show(repo)["stale_hidden"] == 1
    (repo / "new").unlink()
    (repo / "a.txt").write_text("two")
    assert [e["text"] for e in fi.memory_show(repo)["entries"]] == ["general lesson"]
    git("commit", "-qam", "two")
    assert fi.memory_show(repo)["stale_hidden"] == 2
    for i in range(60):
        fi.memory_add(repo, "lesson", f"lesson {i}", reviewed=True)
    assert len(fi.memory_show(repo)["entries"]) == fi.ENTRIES_MAX
    assert (tmp / "home/pilot").stat().st_mode & 0o777 == 0o700
    assert all(p.stat().st_mode & 0o777 == 0o600 for p in (tmp / "home/pilot/memory").glob("*.json"))

    # Metrics.
    dead = subprocess.Popen(["true"])
    dead.wait()
    now = int(time.time())

    def job(name, code=None, meta="", pid=None, allow="Read,Grep", label="t", age=30):
        folder = workers / name
        folder.mkdir()
        (folder / "meta").write_text(f"kind=lean\nstarted={now - age}\nname={label}\ndir={repo}\n"
                                     f"allow={allow}\n{meta}")
        (folder / "prompt.txt").write_text("PRIVATE-PROMPT")
        if code is not None:
            (folder / "exit").write_text(str(code))
        if pid:
            (folder / "pid").write_text(str(pid))
        return folder

    good = job("ok", 0, "check_result=pass\n", label="a")
    (good / "out.json").write_text(json.dumps({"usage": {"input_tokens": 5, "output_tokens": 7}}))
    for i in range(3):
        job(f"bad{i}", 124, age=30 - i)
    job("paid", 0, "account=claude2\n", label="p")
    rows = {(r["kind"], r["engine"]): r for r in fi.report()}
    free = rows["lean", "free"]
    assert (free["succeeded"], free["failed"], free["tokens"], free["tokens_n"], free["accepted"]) == (1, 3, 12, 1, 1)
    assert free["peak_mib"] is None and rows["lean", "paid"]["tokens"] is None
    assert rows["lean", "paid"]["accepted"] is None and fi.score("lean", "free") == 0.25

    # Records: validated, kept after the worker folder is cleaned, unknown ids need a group.
    assert fails(fi.record, "../x", peak=1) and fails(fi.record, "ok", peak=0) and fails(fi.record, "ok")
    assert fails(fi.record, "gone", peak=5)
    fi.record("ok", peak=800, accepted=False)
    fi.record("elsewhere", tokens=9, kind="review", engine="cloud")
    for path in good.iterdir():
        path.unlink()
    good.rmdir()
    assert fi.estimate("lean", "free") == 1000 and fi.score("lean", "free") == 0.0
    assert any(r["engine"] == "cloud" and r["tokens"] == 9 for r in fi.report())
    # A note on a running job survives later collects and counts once it finishes.
    late = job("late", label="l")
    fi.record("late", peak=40, kind="docs")
    fi.collect()
    (late / "exit").write_text("0")
    assert fi.estimate("docs", "free") == 50
    assert "PRIVATE-PROMPT" not in (tmp / "home/pilot/metrics.json").read_text()

    # A removed worktree does not make the repository look gone.
    git("worktree", "add", "-q", str(tmp / "side"))
    fi.memory_add(tmp / "side", "lesson", "from a side worktree", reviewed=True)
    git("worktree", "remove", str(tmp / "side"))
    for path in (tmp / "home/pilot/memory").glob("*.json"):
        os.utime(path, (now - fi.OLD_S - 60,) * 2)
    assert fi.heal()["stale"] == []

    # Health and checkpoints; no process is signalled.
    sleeper = subprocess.Popen(["sleep", "60"])
    try:
        job("orphan", pid=dead.pid, allow="Read,Edit", label="o")
        job("quiet", pid=sleeper.pid, label="q")
        seen = fi.health(now=now + 2000)
        assert seen["orphaned"] == ["orphan"] and seen["stalled"] == ["quiet"]
        assert seen["failure_loops"][0]["reason"] == "timeout" and seen["failure_loops"][0]["failures"] == 3
        assert fi.health()["stalled"] == []
        assert not fi.checkpoint("bad0")["resume_safe"]
        (workers / ".checks").mkdir(exist_ok=True)
        policy = workers / ".checks/bad0.policy"
        policy.write_text("kind=lean\n")
        assert not fi.checkpoint("bad0")["resume_safe"]
        policy.write_text("allow=Read,Grep\n")
        assert fi.checkpoint("bad0")["resume_safe"] is True
        assert fi.checkpoint("orphan")["resume_safe"] is False
        assert fi.checkpoint("quiet")["resume_safe"] is False
        job("tool", 124, allow="Read,mcp__db__write", label="m")
        job("noallow", 124, allow="", label="n")
        assert not fi.checkpoint("tool")["resume_safe"] and not fi.checkpoint("noallow")["resume_safe"]
        assert sleeper.poll() is None
    finally:
        sleeper.kill()
        sleeper.wait()
    assert fails(fi.checkpoint, "../bad0")

    # Heal: dry run first, only own files.
    left = tmp / "home/pilot/.tmp-left"
    left.write_text("x")
    os.utime(left, (now - 7200, now - 7200))
    (workers / "bad0/exit").write_text("0")
    assert len(fi.heal()["stale"]) == 2 and left.exists()
    fi.heal(apply=True)
    assert not left.exists() and (workers / "bad0/meta").exists() and fi.heal()["stale"] == []

    # Corrupt state is kept aside, not trusted; the CLI works isolated.
    (tmp / "home/pilot/metrics.json").write_text("{broken")
    fi.collect()
    assert (tmp / "home/pilot/metrics.json.corrupt").read_text() == "{broken"

    def cli(*args):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True, text=True)

    assert cli("estimate", "nothing", "cloud").stdout.strip() == "null"
    assert cli("record", "zzz", "--peak-mib", "4").returncode == 1
    assert "examples:" in cli("--help").stdout and json.loads(cli("report").stdout)

print("insights: ok")
