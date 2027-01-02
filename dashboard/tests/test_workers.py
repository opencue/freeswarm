"""Run with pytest from dashboard/ on a check server."""

import hashlib
import os
from pathlib import Path

from local import workers
from local.lanes import in_checkout

NOW = 2_000_000_000


def record(root: Path, ident: str, **fields: str) -> None:
    (root / ".server").mkdir(exist_ok=True)
    (root / ".server" / ident).write_text("".join(f"{k}={v}\n" for k, v in fields.items()))
    # NOW is not the clock of the test machine, and only a record of the last day is listed.
    os.utime(root / ".server" / ident, (NOW - 1000, NOW - 1000))


def test_cloud_jobs_say_why_in_our_words_only(tmp_path: Path) -> None:
    record(tmp_path, "one", script="/x/fcc-cloud", name="secret-customer", state="lost", since="1999999000", dir="/x")
    (tmp_path / ".cloud/one").mkdir(parents=True)
    (tmp_path / ".cloud/one/why").write_text("silent for 20 min at /home/me/a@b.hu\n")
    record(tmp_path, "old-done", script="/x/fcc-cloud", state="done")
    [row] = workers.server_rows(tmp_path, {}, {}, [], in_checkout, NOW - 100)
    assert row["status"] == "blocked" and row["note"] == "Elnémult, nem ad életjelet."
    assert row["title"] == "Felhős ügynökfeladat" and row["controls"] == []
    assert "/home" not in str(row) and "secret" not in str(row)


def test_a_lane_checkout_gives_no_right_to_show_a_name(tmp_path: Path) -> None:
    lane = str(tmp_path / "lane")
    record(tmp_path, "one", script="/x/fcc-cloud", name="private-job", state="running", dir=lane)
    config = {"lanes": {"run": "Lanes"}, "repo": "me/shop", "projects": {}}
    [row] = workers.server_rows(tmp_path, {}, config, [lane], in_checkout, NOW)
    assert row["project"] == "me/shop" and row["title"] == "Felhős ügynökfeladat"
    assert "private" not in str(row)
    config["projects"][lane] = "Shop"
    [row] = workers.server_rows(tmp_path, {}, config, [lane], in_checkout, NOW)
    assert row["title"] == "private-job"


def test_a_job_that_left_is_not_shown_running(tmp_path: Path) -> None:
    key = "fcc-cloud-" + hashlib.sha256(b"gone").hexdigest()[:20]
    [row] = workers.server_rows(tmp_path, {key: dict(id=key, status="running")}, {}, [], in_checkout, NOW)
    assert row["status"] == "blocked"


def test_one_worker_is_restarted_once(tmp_path: Path, monkeypatch) -> None:
    config, root = tmp_path / "config", tmp_path / "workers"
    config.mkdir()
    for name in ("job1", "job2"):
        (root / name).mkdir(parents=True)
        (root / name / "meta").write_text(f"name={name}\ndir=/x\nstarted=1999999000\n")
        (root / name / "exit").write_text("1\n")
    calls = []
    monkeypatch.setattr(workers, "CONFIG", config)
    monkeypatch.setattr(workers, "authorized", lambda path: True)
    monkeypatch.setattr(workers.subprocess, "run", lambda cmd, **kw: calls.append(cmd) or type("R", (), {"returncode": 1})())
    assert workers.controls(root / "job1", "blocked", "") == ["retry"]
    workers.execute(root / "job1", "retry", "")
    assert not workers.execute(root / "job1", "retry", "") and len(calls) == 1
    assert workers.controls(root / "job1", "blocked", "") == []
    (root / "job3").mkdir()
    (root / "job3/meta").write_text("name=job2-r\ndir=/x\nstarted=1999999500\n")
    assert workers.controls(root / "job2", "blocked", "") == []
    # Restarted by hand after the board was last synced: the command itself looks again.
    assert not workers.execute(root / "job2", "retry", "") and len(calls) == 1
