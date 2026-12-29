"""Offline planner routing; no real accounts or model calls."""
import os
import runpy
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

accounts = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-accounts"))
overflow = accounts["overflow"]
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


with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, FCC_CLAUDE_MAX_USE="90"):
    root = Path(tmp)
    now = int(time.time())
    near, late = now + 3600, now + 3 * 86400
    judge, quota, pick = accounts["judge"], accounts["quota"], accounts["pick"]
    assert judge([], False) == "unknown"
    assert judge([(40, near, False), (60, late, False)], False) == f"ok 60 {late}"
    assert judge([(90, near, False)], False) == f"full {near}"
    assert judge([(89.6, near, False)], False) == f"ok 89 {near}"

    def no_probe(*args):
        raise AssertionError("unexpected live quota probe")

    def every(codex=True, claude=True):
        names = (["codex:a", "codex:b"] if codex else []) + (["own", "a", "b"] if claude else [])
        return [(name, root / name) for name in names]

    def cache(name, text):
        path = root / (".quota-" + accounts["slug"](name))
        path.write_text(text)
        return path

    quota.__globals__.update(ROOT=root, every=every, own_account=lambda: "own", ask_codex=no_probe, ask_claude=no_probe)
    cache("own", "ok 0")
    assert quota() == {"codex": None, "claude": None}
    for prefix, route in [("", "claude-auto"), ("codex:", "codex:auto")]:
        cache(prefix + "a", f"ok 31 {late}")
        cache(prefix + "b", f"ok 35 {near}")
        assert pick(route) == f"ok {prefix}b 35"
        cache(prefix + "b", f"ok 91 {near}")
        assert pick(route) == f"ok {prefix}a 31"
    assert quota() == {"codex": 69, "claude": 69}
    stale = cache("a", "ok 10")
    os.utime(stale, (now - 600, now - 600))
    assert quota()["claude"] == 0
    reset = cache("b", f"full {now - 1}")
    os.utime(reset, (now - 30, now - 30))
    assert quota()["claude"] is None
