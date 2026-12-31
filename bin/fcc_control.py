"""Mission dashboard renderer for terminal display."""
from __future__ import annotations


def render(state: dict) -> str:
    """Return a compact human-readable multiline mission dashboard string.

    Args:
        state: Dict with keys:
            - status: overall mission status (str)
            - wave: current wave number (int)
            - jobs: dict mapping job name to dict with:
                - status: job status (str)
                - id: optional job identifier (str)
                - repairs: optional repair attempt count (int)
            - pr: optional PR link (str)

    Returns:
        Multiline string suitable for terminal display.
    """
    lines = []

    # Header with overall status and wave
    status = state.get("status", "unknown")
    wave = state.get("wave", 0)
    lines.append(f"Mission: {status} | Wave: {wave}")

    jobs = state.get("jobs", {})
    if jobs:
        # Count jobs by status
        status_counts = {}
        for job_name, job_info in jobs.items():
            job_status = job_info.get("status", "unknown")
            status_counts[job_status] = status_counts.get(job_status, 0) + 1

        # Progress summary
        total = len(jobs)
        done = status_counts.get("done", 0) + status_counts.get("complete", 0) + status_counts.get("success", 0)
        lines.append(f"Jobs: {total} total | {done} done")

        # Job details
        for job_name, job_info in sorted(jobs.items()):
            job_status = job_info.get("status", "unknown")
            job_id = job_info.get("id")
            repairs = job_info.get("repairs")

            parts = [f"  {job_name}: {job_status}"]
            if job_id:
                parts.append(f"id={job_id}")
            if repairs is not None and repairs > 0:
                parts.append(f"repairs={repairs}")
            lines.append(" ".join(parts))
    else:
        lines.append("Jobs: 0 total | 0 done")

    # PR link if available
    pr = state.get("pr")
    if pr:
        lines.append(f"PR: {pr}")

    return "\n".join("".join(c for c in line if c.isprintable()) for line in lines)
