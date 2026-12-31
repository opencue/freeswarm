#!/usr/bin/env python3
"""Aggregate recurring signals, never job names, paths, prompts or output."""


def recommend(states):
    repairs = blockers = recovery = 0
    for state in states:
        if not isinstance(state, dict) or not isinstance(state.get("jobs"), dict):
            continue
        jobs = [job for job in state["jobs"].values() if isinstance(job, dict)]
        repairs += any(type(j.get("repairs")) is int and j["repairs"] > 0 for j in jobs)
        blockers += state.get("status") == "blocked" or any(j.get("status") == "blocked" for j in jobs)
        recovery += state.get("status") == "recovery"
    signals = [
        (repairs, "required repairs: specify acceptance criteria before assigning writers"),
        (blockers, "blocked: check ownership and dependencies before starting"),
        (recovery, "needed publication recovery: inspect remote refs and PR access before publishing"),
    ]
    return [f"{count} missions {advice}" for count, advice in signals if count >= 2]
