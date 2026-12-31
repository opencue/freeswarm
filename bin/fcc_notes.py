#!/usr/bin/env python3
"""Read a worker folder's final JSONL result and build handoff context."""
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import fcc_quality as quality

# Tail bound for the worker out.json log, matching a bounded read of the
# final JSONL result line.
_TAIL = 64 * 1024


def read_note(folder, *, verdict=False):
    """Return the final result note from folder/out.json, or '' on failure.

    Fail closed to '' for missing/unreadable files, oversize payloads,
    malformed JSONL, non-result events, non-string results, or secrets.
    """
    try:
        folder = Path(folder)
        with (folder / "out.json").open("rb") as stream:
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
    if re.search(r"\b(?:BLOCKED|REPAIR|NEEDS_REVIEW)\b", result, re.I):
        return ""
    return quality.clean_note(result)


def handoff(job, notes):
    """Return fcc_quality.context for only the job's 'after' dependency keys.

    No persistence; notes outside job.get('after', []) are never forwarded.
    """
    after = job.get("after", []) or []
    subset = {key: notes[key] for key in after if key in notes}
    return quality.context(subset)
