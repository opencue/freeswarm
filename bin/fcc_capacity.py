#!/usr/bin/env python3
"""Select a wave size without translating subscription percentages into slots."""
import math


def choose(requested, stats, active, env):
    def threshold(name, default, parse=int):
        try:
            value = parse(env.get(name, default))
            if value >= 0 and math.isfinite(value):
                return value
        except (ValueError, TypeError, OverflowError):
            pass
        return default

    remaining = threshold("FCC_MAX_ACTIVE", 6) - max(0, active)
    max_load = threshold("FCC_MAX_LOAD_PER_CPU", 2.5, float)
    min_mb = threshold("FCC_MIN_FREE_MB", 3072)
    slots = max(0, min(requested, 16, remaining))
    reason = "ok" if slots else "active"
    if (max_load and not {"load_1m", "cpus"} <= stats.keys()) or (min_mb and "available_mb" not in stats):
        return dict(slots=0, reason="unavailable", quota=stats.get("quota", {}))
    if max_load and stats.get("load_1m", 0) > max_load * (stats.get("cpus") or 1):
        slots, reason = 0, "load"
    if min_mb and stats.get("available_mb", 0) < min_mb:
        slots, reason = 0, "memory"
    return dict(slots=slots, reason=reason, quota=stats.get("quota", {}))
