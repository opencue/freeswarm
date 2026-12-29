"""Read bounded FCC telemetry. The stream and prompt never leave the host."""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import stat
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

CONFIG = Path.home() / ".config/swarm-board"
CLI = Path(__file__).resolve().with_name("swarm-board")
FCC = Path.home() / ".local/bin/fcc-worker"


def metadata(path: Path, limit: int = 8192) -> bytes:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if stat.S_ISREG(info.st_mode):
                stream.seek(max(0, info.st_size - limit))
                return stream.read(limit)
    except OSError:
        pass
    return b""


def iso(stamp: int) -> str:
    return datetime.fromtimestamp(stamp, timezone.utc).isoformat()


def details(path: Path, meta: dict[str, str], old: dict, config: dict) -> dict:
    item: dict[str, Any] = {}
    start = meta.get("started", "")
    if start.isdecimal() and len(start) == 10:
        item["startedAt"] = iso(int(start))
    root = Path(meta.get("dir", ""))
    project = config.get("projects", {}).get(str(root))
    item["project"] = project or "FCC"
    model = meta.get("model", "").split("/")[-1]
    if re.fullmatch(r"[a-zA-Z0-9._:-]{1,60}", model):
        item["model"] = model
    stream = path / "out.json"
    try:
        item["activityAt"] = iso(int(stream.lstat().st_mtime))
    except OSError:
        pass
    files = set(old.get("files", []))
    calls = {}
    for raw in metadata(stream, 131072).splitlines():
        try:
            event = json.loads(raw)
            kind = event.get("type")
            usage = (
                event.get("usage")
                or event.get("turn", {}).get("usage")
                or event.get("message", {}).get("usage")
                or {}
            )
            if kind in ("result", "turn.completed", "assistant") and usage:
                inp = usage["input_tokens"] + sum(
                    usage.get(k, 0)
                    for k in ("cache_creation_input_tokens", "cache_read_input_tokens")
                )
                out = usage["output_tokens"]
                if all(type(v) is int and 0 <= v < 10**15 for v in (inp, out)):
                    item.update(inputTokens=inp, outputTokens=out)
            if not project:
                continue
            acknowledged = []
            action = event.get("item", {})
            if (
                kind == "item.completed"
                and action.get("type") == "file_change"
                and action.get("status") == "completed"
            ):
                acknowledged = [c["path"] for c in action["changes"]]
            for block in event.get("message", {}).get("content", []):
                if not isinstance(block, dict):
                    continue
                if block.get("type") == "tool_use" and block.get("name") in (
                    "Edit",
                    "Write",
                    "MultiEdit",
                ):
                    calls[block["id"]] = block["input"]["file_path"]
                if (
                    block.get("type") == "tool_result"
                    and block.get("is_error") is False
                ):
                    acknowledged.append(calls.pop(block["tool_use_id"]))
            for filename in acknowledged:
                relative = (root / filename).relative_to(root)
                if (
                    len(str(relative)) <= 150
                    and str(relative).isprintable()
                    and not any(p.startswith(".") for p in relative.parts)
                    and not re.search(
                        r"secret|credentials|token|password|\.(pem|key)$",
                        str(relative),
                        re.I,
                    )
                ):
                    files.add(str(relative))
        except (ValueError, TypeError, AttributeError, KeyError, RecursionError):
            continue
    if project and files:
        item["files"] = sorted(files)[:50]
    if "inputTokens" not in item:
        item.update({k: old[k] for k in ("inputTokens", "outputTokens") if k in old})
    if (
        meta.get("takeover") == "off"
        and meta.get("kind") == "lean"
        and meta.get("model")
        and meta.get("model") != "claude"
    ):
        item["costUsd"] = 0
    rates = config.get("comparisonPerMillion", [])
    if (
        "inputTokens" in item
        and len(rates) == 2
        and all(
            isinstance(v, (int, float)) and math.isfinite(v) and 0 <= v < 1e6
            for v in rates
        )
    ):
        item["baselineUsd"] = (
            item["inputTokens"] * rates[0] + item["outputTokens"] * rates[1]
        ) / 1_000_000
    return item


def authorized(path: Path) -> bool:
    if not re.fullmatch(r"[a-zA-Z0-9_.-]{4,150}", path.name) or path.is_symlink():
        return False
    grant = metadata(CONFIG / "controls" / path.name)
    if not grant:
        return False
    policy = metadata(path.parent / ".checks" / (path.name + ".policy"), 65536)
    return (
        hashlib.sha256(policy).hexdigest().encode() == grant
        and b"takeover=off" in policy.splitlines()
        and b"kind=lean" in policy.splitlines()
        and b"model=claude" not in policy.splitlines()
    )


def unit(path: Path) -> str | None:
    pid = metadata(path / "pid").strip()
    if not pid.isdigit() or len(pid) > 8:
        return None
    scope = "fcc-worker-" + path.name + ".scope"
    group = metadata(Path("/proc") / pid.decode() / "cgroup").decode(errors="ignore")
    return scope if group.strip().endswith("/" + scope) else None


def worker_status(path: Path, old: bool) -> tuple[str, str] | None:
    code = metadata(path / "exit").strip()
    pid = metadata(path / "pid").strip()
    if code.isdigit():
        status = "done" if code == b"0" else "blocked"
        note = (
            "Befejeződött."
            if status == "done"
            else "Hibával vagy megszakítással állt le."
        )
    elif pid.isdigit() and len(pid) <= 8 and Path("/proc", pid.decode()).is_dir():
        queued = (path / "queued").exists() and not (path / "active").exists()
        status, note = (
            ("queued", "Szabad helyre vár.") if queued else ("running", "Dolgozik.")
        )
    elif old:
        status, note = "blocked", "A folyamat eredmény nélkül leállt."
    else:
        return None
    scope = unit(path) if status in ("running", "queued") else None
    if scope:
        frozen = (
            metadata(Path("/proc") / pid.decode() / "cgroup")
            .decode()
            .strip()
            .split("::")[-1]
        )
        if (
            frozen.startswith("/")
            and metadata(Path("/sys/fs/cgroup" + frozen) / "cgroup.freeze").strip()
            == b"1"
        ):
            status, note = "paused", "Szünetel."
    return status, note


def controls(path: Path, status: str, engine: str) -> list[str]:
    if not authorized(path):
        return []
    if status == "blocked" and metadata(path / "exit").strip().isdigit():
        return ["retry"]
    if status not in ("running", "queued", "paused"):
        return []
    ops = ["message"] if engine == "claude" and status == "running" else []
    if unit(path):
        ops.append("resume" if status == "paused" else "pause")
    return ops


def execute(path: Path, op: str, message: str) -> bool:
    if not authorized(path):
        return False
    if op in ("pause", "resume"):
        scope = unit(path)
        if not scope:
            return False
        timer = "swarm-thaw-" + path.name
        if op == "pause":
            # Safety valve if the network or dashboard goes away while paused.
            subprocess.run(
                [
                    "systemd-run",
                    "--user",
                    "--quiet",
                    "--collect",
                    "--unit=" + timer,
                    "--on-active=10m",
                    "/usr/bin/systemctl",
                    "--user",
                    "thaw",
                    scope,
                ],
                check=True,
                timeout=5,
            )
        if op == "resume":
            subprocess.run(
                ["systemctl", "--user", "thaw", scope], check=True, timeout=5
            )
            result = subprocess.run(
                ["systemctl", "--user", "stop", timer + ".timer"], timeout=5
            )
            if result.returncode:
                state = subprocess.check_output(
                    [
                        "systemctl",
                        "--user",
                        "show",
                        "--value",
                        "-p",
                        "LoadState",
                        timer + ".timer",
                    ],
                    timeout=5,
                )
                return state.strip() == b"not-found"
            return True
        try:
            subprocess.run(
                ["systemctl", "--user", "freeze", scope], check=True, timeout=5
            )
        except subprocess.SubprocessError:
            # Leave the safety timer in place unless we confirmed a thaw.
            subprocess.run(
                ["systemctl", "--user", "thaw", scope], check=True, timeout=5
            )
            subprocess.run(
                ["systemctl", "--user", "stop", timer + ".timer"], check=True, timeout=5
            )
            return False
        return True
    elif (
        op == "retry"
        and metadata(path / "exit").strip().isdigit()
        and metadata(path / "exit").strip() != b"0"
    ):
        cmd = [str(FCC), "retry", path.name]
    elif op == "message" and message and len(message) <= 240:
        # msg resolves by substring; refuse any ambiguous target.
        if len([p for p in path.parent.iterdir() if path.name in p.name]) != 1:
            return False
        cmd = [str(FCC), "msg", path.name, message]
    else:
        return False
    return (
        subprocess.run(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=12,
            env={**os.environ, "FCC_MSG_WAIT": "5"},
        ).returncode
        # 75: the message is in the inbox of a worker that has not taken it yet.
        in ((0, 75) if op == "message" else (0,))
    )


def rpc(action: str, task: str, payload: dict) -> dict:
    return json.loads(
        subprocess.run(
            [CLI, action, task],
            input=json.dumps(payload).encode(),
            capture_output=True,
            check=True,
            timeout=18,
        ).stdout
    )


def dispatch(targets: dict[str, tuple[Path, list[str]]]) -> None:
    if not targets:
        return
    pending = json.loads(subprocess.check_output([CLI, "commands"], timeout=18))
    for request in [r for r in pending if r["id"] in targets][:16]:
        task = request["id"]
        path, allowed = targets[task]
        try:
            action = rpc("consume", task, {"nonce": request["nonce"]})
        except (OSError, ValueError, subprocess.SubprocessError):
            continue
        ok = False
        try:
            fields = dict(
                line.split("=", 1)
                for line in metadata(path / "meta")
                .decode(errors="replace")
                .splitlines()
                if "=" in line
            )
            started = fields.get("started", "").encode()
            current = worker_status(path, False)
            if (
                current
                and current[0] == action.get("state")
                and action["op"] in allowed
                and action["op"] in controls(path, current[0], fields.get("engine", ""))
                and started.isdigit()
                and len(started) == 10
                and iso(int(started)) == action.get("start")
            ):
                ok = execute(path, action["op"], action.get("message", ""))
        except (OSError, subprocess.SubprocessError):
            ok = False
        finally:
            try:
                rpc("receipt", task, {"nonce": request["nonce"], "ok": ok})
            except (OSError, subprocess.SubprocessError):
                print("Worker acknowledgement unavailable; no replay")
