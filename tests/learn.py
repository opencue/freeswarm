"""Offline ranking fixtures; only caller-supplied free candidates may win."""
import json
import os
import runpy
import tempfile
import time
from pathlib import Path

prefer = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-learn"))["prefer"]
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    now = int(time.time())
    prefix = time.strftime("%m%d-%H%M%S")

    def job(model, code=0, duration=10, count=100, extra=""):
        folder = root / f"{prefix}-job-{len(list(root.iterdir()))}"
        folder.mkdir()
        (folder / "meta").write_text(f"kind=planned\ntask_class=write\nmodel={model}\n{extra}")
        (folder / "exit").write_text(str(code))
        (folder / "start.mark").touch()
        os.utime(folder / "exit", (now, now))
        os.utime(folder / "start.mark", (now - duration, now - duration))
        usage = {"input_tokens": count, "output_tokens": 10}
        (folder / "out.json").write_text(json.dumps({"usage": usage}))
        return folder

    def pick():
        return prefer(root, "write", ["a", "b"], "local")

    for _ in range(3):
        job("a", duration=20)
        job("b", duration=1, extra="phase=claude")
        job("b", duration=1, extra="endpoint=elsewhere")
        job("b", duration=1, extra="task_class=read")
        job("b", duration=1, extra="planned_route=codex")
        job("b", duration=1, code=130)
        (job("b", duration=1) / "fcc.json").touch()
    assert pick() == ""
    for _ in range(3):
        job("b", duration=20, count=200)
    assert pick() == "a"
    job("b", duration=1)
    assert pick() == "b"
    job("b", code=1, extra="reason=missing-edit")
    assert pick() == "a"
    job("a", code=1)
    job("a", duration=20)
    assert pick() == "a"  # same success rate; fewer failed edits
    assert prefer(root, "write", ["a", "unknown"], "local") == ""

    def project_pick(project):
        return prefer(root, "write", ["a", "b"], "local", project)

    for _ in range(3):
        job("a", duration=20, extra="project=alpha")
        job("b", duration=1, extra="project=beta")
    assert project_pick("alpha") == project_pick("beta") == ""
    for _ in range(3):
        job("b", duration=1, extra="project=alpha")
    assert project_pick("alpha") == "b"
    assert project_pick("beta") == ""
    startup = prefer.__globals__["startup"]
    for model, first in (("fast", 3), ("mid", 12), ("slow", 24)):
        for i in range(3):
            job(model, duration=35, extra=f"project=alpha\nfirst_progress={first}")
    assert [startup(root, "write", m, "local", "alpha") for m in ("fast", "mid", "slow")] == [15, 20, 30]
    assert startup(root, "write", "slow", "local", "beta") == 25
    assert startup(root, "write", "fast", "remote", "alpha") == 25
    assert startup(root, "read", "fast", "local", "alpha") == 25
    for i in range(3):
        job("failed", code=1, extra="project=alpha\nfirst_progress=3")
    assert startup(root, "write", "failed", "local", "alpha") == 25
    job("fast", code=1, extra="project=alpha\nreason=stalled\nstartup_limit=15")
    assert startup(root, "write", "fast", "local", "alpha") == 25
    for i in range(5):
        job("fast", extra="project=alpha\nfirst_progress=3").rename(root/f"{prefix}-recent-{i}")
        assert startup(root, "write", "fast", "local", "alpha") == (25 if i < 4 else 15)
    for i in range(90):
        job("burst", extra="project=alpha\nfirst_progress=3")
    assert startup(root, "write", "burst", "local", "alpha") == 15
    job("burst", code=1, extra="project=alpha\nreason=stalled\nstartup_limit=15").rename(root/f"{prefix}-zz-stall")
    assert startup(root, "write", "burst", "local", "alpha") == 25
    for i in range(6):
        job("burst", extra="project=alpha").rename(root/f"{prefix}-zz-unmeasured-{i}")
    assert startup(root, "write", "burst", "local", "alpha") == 25
    for i in range(6):
        job("burst", duration=20, extra="project=alpha\nfirst_progress=18").rename(root/f"{prefix}-zzz-{i}")
        assert startup(root, "write", "burst", "local", "alpha") > 18
