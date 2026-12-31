#!/usr/bin/env python3
"""Read a worker folder's final JSONL result and build handoff context."""
import json
import os
import re
import shlex
import hashlib
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import fcc_quality as quality

# Tail bound for the worker out.json log, matching a bounded read of the
# final JSONL result line.
_TAIL = 64 * 1024


def reviewed_result(stream, expected):
    """Bind the final result to the complete staged diff in that same attempt."""
    matched = False
    invalid = False
    result = None
    for line in stream:
        if not line.strip():
            continue
        event = json.loads(line)
        if not isinstance(event, dict):
            return None
        result = None
        kind = event.get("type")
        if kind == "result":
            if matched and not invalid and len(line.rstrip(b"\r\n")) <= _TAIL:
                result = event
            invalid = matched = False
        elif kind in ("thread.started", "turn.started"):
            invalid = matched = False
        elif kind in ("turn.failed", "error"):
            invalid = True
        elif kind == "item.completed":
            item = event.get("item")
            if not isinstance(item, dict):
                return None
            if item.get("type") in ("agent_message", "reasoning"):
                continue
            if matched or item.get("type") != "command_execution":
                invalid = True
                continue
            output = item.get("aggregated_output")
            if not isinstance(output, str) or item.get("exit_code") != 0 or item.get("status") != "completed":
                invalid = True
                continue
            args = shlex.split(str(item.get("command", "")))
            if len(args) == 3 and Path(args[0]).name in ("sh", "bash", "zsh", "dash") and args[1] in ("-c", "-lc"):
                args = shlex.split(args[2])
            matched = (args == shlex.split(quality.REVIEW_DIFF)
                       and hashlib.sha256(output.encode()).digest() == expected)
            if not matched:
                invalid = True
    return result


def read_note(folder, *, verdict=False, expected=None):
    """Return the final result note from folder/out.json, or '' on failure.

    Fail closed to '' for missing/unreadable files, oversize payloads,
    malformed JSONL, non-result events, non-string results, or secrets.
    """
    try:
        folder = Path(folder)
        with (folder / "out.json").open("rb") as stream:
            if verdict:
                event = reviewed_result(stream, expected)
            else:
                offset = max(0, os.fstat(stream.fileno()).st_size - _TAIL - 1)
                stream.seek(offset)
                data = stream.read(_TAIL + 1)
                if offset or len(data) > _TAIL:
                    data = data.partition(b"\n")[2]
                lines = data.rstrip().split(b"\n")
                event = json.loads(lines[-1]) if lines else None
    except (OSError, ValueError, UnicodeDecodeError, IndexError):
        return ""
    if not isinstance(event, dict) or event.get("type") != "result" or event.get("is_error"):
        return ""
    result = event.get("result")
    if not isinstance(result, str):
        return ""
    if verdict:
        return result if quality.verdict(result) != "blocked" else ""
    if (re.search(r"\b(?:blocked|needs[_ ]review)\b", result, re.I)
            or re.search(r"\bREPAIR\b|(?i:\brepair\s*(?::|required\b|needed\b))", result)):
        return ""
    return quality.clean_note(result)


def handoff(job, notes):
    """Return fcc_quality.context for only the job's 'after' dependency keys.

    No persistence; notes outside job.get('after', []) are never forwarded.
    """
    after = job.get("after", []) or []
    subset = {key: notes[key] for key in after if key in notes}
    return quality.context(subset, required=True)


if __name__ == "__main__":
    sys.exit(0 if read_note(sys.argv[1]) else 1)
