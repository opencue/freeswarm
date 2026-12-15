#!/usr/bin/env python3
"""Offline ranking and preference parsing; never touch the user's FCC files."""
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
from unittest.mock import patch

if not __debug__:
    raise SystemExit("Run diagnostic tests without Python optimization (-O)")

with tempfile.TemporaryDirectory() as home:
    jobs = Path(home, "jobs")
    os.environ.update(HOME=home, FCC_WORKER_DIR=str(jobs), FCC_LANG="en")
    os.environ.pop("FCC_URL", None)
    os.environ.pop("FCC_HOME", None)
    os.environ.pop("FCC_DIAG_CACHE", None)
    diag = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-diag"))
    for bad_days in ("", "None", "-1", "nan", "inf"):
        with patch.dict(os.environ, FCC_DIAG_HISTORY_DAYS=bad_days):
            assert runpy.run_path(diag["__file__"])["HISTORY_DAYS"] == 7
    with patch.dict(diag["ENV_CACHE"], NVIDIA_NIM_API_KEY='[{"value":"sample"}]'), \
            patch("urllib.request.urlopen", side_effect=AssertionError("unsafe redirect")) as unsafe, \
            patch.dict(diag["probe"].__globals__, direct_request=lambda *_a, **_kw: io.BytesIO(b'{}')):
        assert diag["probe"]("nvidia_nim/example")[1] == "bad-output"
        unsafe.assert_not_called()
    custom = {"fixture": {"api_format": diag["FREELLMAPI_FORMAT"], "base_url": "https://fixture.invalid",
                          "api_keys": ["test"]}}
    with patch.dict(diag["probe"].__globals__, custom_providers=lambda: custom,
                    direct_request=lambda *_a, **_kw: io.BytesIO(b'{"choices":[null]}')):
        assert diag["probe"]("fixture/model")[1] == "bad-output"
    # Even a cold streak on every live model isn't a provider outage.
    live = {"first": ("ok", 1, ""), "second": ("slow", 2, ""), "dead": ("down", 1, "")}
    hist = {"first": (0, 10), "second": (1, 10)}
    assert diag["bench_models"](live, hist) == {"first"}
    assert diag["bench_models"](live, {"first": (0, 10)}) == {"first"}
    assert diag["bench_models"]({"dead": live["dead"]}, hist) == set()
    job = jobs / "a"
    job.mkdir(parents=True)
    (job / "meta").write_text("model=first\nswitched_from=first (check)\nmodel=second\n")
    (job / "attempts.log").write_text(
        "12:00:00 lane=fcc reason=ok code=0\n12:00:01 check code=1\n"
        "12:00:02 lane=fcc reason=ok code=0\n12:00:03 check code=0\n"
        "12:00:04 lane=claude reason=ok code=0\n"
    )
    stats = diag["history_stats"]()
    assert stats == {"first": (0, 1), "second": (1, 1)}, stats
    assert diag["history_score"](stats, "first") < diag["history_score"](stats, "second")
    (job / "attempts.log").write_text(
        "12:00:00 lane=fcc reason=failed code=1\n12:00:01 check code=1 reason=check-error\n")
    assert diag["history_stats"]() == {"first": (0, 1)}
    (job / "attempts.log").write_text(
        "12:00:00 lane=fcc reason=ok code=0\n12:00:01 check code=124 reason=check-error\n"
        "12:00:02 lane=fcc reason=ok code=0\n12:00:03 check code=1 reason=check-error\n"
    )
    assert diag["history_stats"]() == {}
    (job / "attempts.log").write_text(
        "12:00:00 lane=fcc reason=ok code=0\n12:00:01 check code=0 reason=stopped\n")
    assert diag["history_stats"]() == {}
    (job / "meta").write_text("model=first\ncheck=1\n")
    (job / "attempts.log").write_text("12:00:00 lane=fcc reason=ok code=0\n")
    assert diag["history_stats"]() == {}
    (job / "meta").write_text("model=first\nendpoint=remote\n")
    assert diag["history_stats"]() == {}
    (job / "meta").write_text("model=\nreserved_model=first\ncheck=1\n")
    (job / "attempts.log").write_text(
        "12:00:00 lane=fcc reason=ok code=0\n12:00:01 check code=0\n"
        "12:00:02 check code=1 reason=check-error\n")
    assert diag["history_stats"]() == {"first": (1, 1)}
    (job / "attempts.log").write_text("12:00:00 lane=fcc reason=failed code=1\n")
    assert diag["history_stats"]() == {"first": (0, 1)}
    bad = [None, 42, [], {}, {"model": False}, {"model": []}, "", " "]
    fallbacks = diag["fallback_models"]
    assert fallbacks(json.dumps(bad + [{"model": "a/b"}, "x/y"])) == ["a/b", "x/y"]
    assert fallbacks("a/b, x/y") == ["a/b", "x/y"]
    assert fallbacks("[invalid") == []
    route = diag["reroute_fallbacks"]
    assert route("a/b,x/y", ["x/y", "a/b"]) == "x/y,a/b"
    row = {"model": "a/b", "reasoning": "inherit", "api_key_number": 1}
    assert json.loads(route(json.dumps([row]), ["x/y", "a/b"])) == [{"model": "x/y"}, row]
    for entries in ([row, row], [dict(row, reasoning="high")], [dict(row, api_key_number=2)],
                    [dict(row, new_option=True)], bad):
        assert route(json.dumps(entries), ["x/y"]) is None
    assert route("[invalid", []) is None
    good = {"provider_id": "custom_test", "base_url": "http://127.0.0.1:3001/v1"}
    diag["ENV_CACHE"]["FCC_CUSTOM_PROVIDERS"] = json.dumps(
        bad + [{"provider_id": "incomplete"}, {"provider_id": [], "base_url": "x"}, good]
    )
    assert diag["custom_providers"]() == {"custom_test": good}
    router = dict(good, display_name="FreeLLMAPI", api_format="openai_chat")
    for bad_router in (dict(router, base_url="https://unrelated.invalid/v1"), dict(router, api_format="other")):
        diag["ENV_CACHE"]["FCC_CUSTOM_PROVIDERS"] = json.dumps([bad_router])
        assert not diag["freellmapi_models"]()
        assert diag["probe"]("custom_test/auto")[1] == "skip"
    diag["ENV_CACHE"]["FCC_CUSTOM_PROVIDERS"] = json.dumps([router])
    assert "custom_test/auto" in diag["freellmapi_models"]()
    diag["ENV_CACHE"]["FCC_CUSTOM_PROVIDERS"] = json.dumps([dict(router, model_ids=["auto"])])
    assert diag["freellmapi_models"]() == ["custom_test/auto"]
    listener = 'LISTEN 0 128 127.0.0.1:3001 0.0.0.0:* users:(("node",pid=2468,fd=3))'
    with patch("subprocess.check_output", side_effect=["2468", listener]):
        assert diag["listener_pid"]("freellmapi", 3001) == "2468"
    with patch("urllib.request.build_opener") as client:
        for provider in [dict(router, api_keys="fixture"),
                         dict(good, api_keys="fixture", api_format="other", base_url="https://unused.invalid"),
                         dict(good, api_format="openai_chat", base_url="https://anonymous.invalid"),
                         dict(good, api_keys="fixture", api_format="openai_chat", base_url="http://unused.invalid")]:
            diag["ENV_CACHE"]["FCC_CUSTOM_PROVIDERS"] = json.dumps([provider])
            with patch("subprocess.check_output", side_effect=["1234", listener]):
                assert diag["probe"]("custom_test/auto")[1] == "skip"
        client.assert_not_called()
    assert diag["first_key"]([{"value": None}]) == ""
    # An unprobeable custom route is not proof of an outage.
    cache = Path(home, "diag.json")
    env = {"MODEL": "custom_test/auto",
           "FCC_CUSTOM_PROVIDERS": json.dumps([dict(good, api_format="other")])}
    with patch.dict(diag["main"].__globals__, CACHE=cache, QUALITY=[], server_ok=lambda: True,
                    env_values=lambda: env), patch("sys.argv", ["fcc-diag", "--auto"]), \
            patch("subprocess.run"), patch("sys.stdout", new=io.StringIO()):
        assert diag["main"]() == 0
    result = json.loads(cache.read_text())
    assert result["suspect"] and not result["healthy"] and result["endpoint"] == "local"
    worker = Path(__file__).resolve().parents[1] / "bin/fcc-worker"
    def check_worker_cache(expected=""):
        subprocess.run(["bash", "-ec", """source <(sed -n '/^free_all_down() {/,/^}/p; /^candidates() {/,/^}/p' "$1")
            declare -F free_all_down candidates >/dev/null
            if free_all_down; then exit 1; fi
            models=$(candidates)
            [[ $models == "$2" ]]""", "_", worker, expected], check=True,
            env=dict(HOME=home, PATH=os.confstr("CS_PATH"), FCC_DIAG_CACHE=str(cache), FCC_ROUTE_ID="local", route_home=home))
    check_worker_cache()
    # A missing local default must not block a healthy free provider.
    applied = []
    def local_probe(model):
        state = "ok" if model == "cerebras/fixture" else "no-key"
        return model, state, 0.1, ""
    with patch.dict(diag["main"].__globals__, CACHE=cache, QUALITY=["cerebras/fixture"], server_ok=lambda: True,
                    env_values=lambda: {"MODEL": "nvidia_nim/absent"}, probe=local_probe,
                    apply=lambda config: applied.append(config) or True), patch("sys.argv", ["fcc-diag", "--auto"]), \
            patch("subprocess.run"), patch("sys.stdout", new=io.StringIO()):
        assert diag["main"]() == 0
    assert len(applied) == 1 and applied[0]["MODEL"] == "cerebras/fixture"
    check_worker_cache("cerebras/fixture")
    # Protect a configured fallback's preferences even when its bare model
    # probes fastest. Never expose a candidate from an unapplied ranking.
    for reason in ("custom", "report", "invalid", "rejected", "offline"):
        config = {"MODEL": "nvidia_nim/absent", "PROVIDER_MAX_CONCURRENCY": "not-a-number"}
        if reason in ("custom", "report"):
            config["MODEL_FALLBACKS"] = '[{"model":"cerebras/fixture","api_key_number":2}]'
        if reason == "invalid":
            config["MODEL_FALLBACKS"] = '[bad'
        cache.write_text('{"previous":true}')
        def decline(values):
            assert reason not in ("custom", "report", "invalid")
            assert json.loads(cache.read_text()) == {"previous": True}
            if reason == "offline":
                raise OSError("offline")
            return False
        with patch.dict(diag["main"].__globals__, CACHE=cache, QUALITY=["cerebras/fixture"], server_ok=lambda: True,
                        env_values=lambda: config, probe=local_probe, apply=decline), \
                patch("sys.argv", ["fcc-diag"] if reason == "report" else ["fcc-diag", "--auto"]), \
                patch("subprocess.run"), patch("sys.stdout", new=io.StringIO()):
            status = diag["main"]()
            assert status == {"custom": 2, "invalid": 2, "report": 0}.get(reason, 1)
        check_worker_cache()
    profile = Path(home, "custom")
    with patch.dict(os.environ, FCC_HOME=str(profile), FCC_WORKER_DIR=""):
        custom = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-diag"))
        assert custom["ENV"] == profile / ".env" and custom["CACHE"] == profile / "diag.json"
        assert custom["WORKERS"] == profile / "workers"
    with patch.dict(os.environ, FCC_URL="http://127.0.0.1:9999/"):
        other = runpy.run_path(str(Path(__file__).resolve().parents[1] / "bin/fcc-diag"))
        assert other["HOST"] == "http://127.0.0.1:9999"
        assert other["ENV"] != diag["ENV"] and other["CACHE"] != diag["CACHE"]
        with patch.dict(other["main"].__globals__, server_ok=lambda: True), \
                patch("sys.argv", ["fcc-diag", "--auto"]), patch("subprocess.run"), \
                patch("sys.stdout", new=io.StringIO()):
            assert other["main"]() != 0
        assert not other["CACHE"].exists()
        other["CACHE"].parent.mkdir(parents=True, exist_ok=True)
        other["CACHE"].write_text(json.dumps({ "endpoint": other["ENDPOINT"], "states": {"old": {"state":"ok"}} }))
        with patch.dict(other["main"].__globals__, server_ok=lambda: True), \
                patch("sys.argv", ["fcc-diag", "--auto"]), patch("subprocess.run"), \
                patch("sys.stdout", new=io.StringIO()):
            assert other["main"]() != 0
        assert not other["CACHE"].exists() or not json.loads(other["CACHE"].read_text())["states"]
        # A remote proxy can have its own credentials. Its local route
        # file need not contain any provider secrets at all.
        other["ENV"].write_text("MODEL=nvidia_nim/example\n")
        with patch.dict(other["main"].__globals__, server_ok=lambda: True, QUALITY=[]), \
                patch("sys.argv", ["fcc-diag", "--auto"]), patch("subprocess.run"), \
                patch("sys.stdout", new=io.StringIO()):
            other["main"]()
        remote = json.loads(other["CACHE"].read_text())
        assert remote["states"]["nvidia_nim/example"]["state"] == "no-key"
        assert remote["suspect"] and not remote["healthy"]
    for reply, ok in [({"applied": True, "errors": []}, True),
                      ({"applied": True, "errors": ["MODEL"]}, False),
                      ({"applied": ["MODEL"]}, False), ({"applied": False}, False)]:
        with patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(reply).encode())):
            assert diag["apply"]({"MODEL": "a/b"}) is ok
print("diagnostics: ok")
