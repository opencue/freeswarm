"""Offline planner routing; no real accounts or model calls."""
import runpy
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

overflow = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-accounts"))["overflow"]
with tempfile.TemporaryDirectory() as tmp:
    answers = {"codex:auto": "ok codex:fake 1", "claude-auto": "ok work 2"}
    overflow.__globals__.update(ROOT=Path(tmp), pick=answers.__getitem__)
    with ThreadPoolExecutor(8) as pool:
        routes = list(pool.map(lambda _: overflow(), range(16)))
    assert routes.count("ok codex:fake 1") == routes.count("ok work 2") == 8
    answers["codex:auto"] = "full codex:auto 1"
    assert overflow() == overflow() == "ok work 2"
    answers["claude-auto"] = "unknown claude-auto"
    assert overflow() == overflow() == "full codex:auto 1"
    answers["claude-auto"] = "full claude-auto 2"
    assert overflow() == overflow() == "full codex:auto 1"
    answers["claude-auto"] = "unknown claude-auto"
    answers["codex:auto"] = "ok codex:fake 1"
    assert overflow() == overflow() == "ok codex:fake 1"
    answers["codex:auto"] = "unknown codex:auto"
    answers["claude-auto"] = "login claude-auto"
    assert overflow() == overflow() == "login claude-auto"
