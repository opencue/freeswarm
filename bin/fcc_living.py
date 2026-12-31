#!/usr/bin/env python3
"""Bind a follow-up publication to an existing, unmodified swarm draft."""
import json
import re
import subprocess


def verify(previous, current, expected=None):
    if (previous.get("status") != "published" or
            any(previous.get(k) != current.get(k) for k in ("session", "origin", "repo", "base", "checkout"))):
        raise ValueError("not a published mission in this session and repository")
    branch = previous.get("branch", "")
    tip = expected or previous.get("tip", "")
    url = previous.get("pr", "")
    if (not re.fullmatch(r"swarm/[a-zA-Z0-9_-]+", branch)
            or not re.fullmatch(r"[a-f0-9]{40,64}", tip)
            or not re.fullmatch(r"https://[\w.-]+/[\w.-]+/[\w.-]+/pull/\d+", url)):
        raise ValueError("missing prior publication receipt")
    required = dict(state="OPEN", isDraft=True, isCrossRepository=False, url=url,
                    baseRefName=current["base"], headRefName=branch, headRefOid=tip)
    data = json.loads(subprocess.check_output(["gh", "pr", "view", url, "--json", ",".join(required)]))
    if data != required:
        raise ValueError("draft base, ownership, or head changed")
    return branch, tip, url
