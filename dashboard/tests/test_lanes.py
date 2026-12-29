"""Run with pytest from dashboard/ on a check server."""

from collections import Counter
from pathlib import Path

from local.lanes import in_checkout, lane_rows

REPO = "example/shop"
BRANCH = "agent/codex/shipping-2026-01-02-10-30"


def test_checkout_boundaries(tmp_path: Path) -> None:
    roots = [str(tmp_path / "shop"), str(tmp_path / "other-worktree")]
    assert in_checkout(str(tmp_path / "other-worktree/web"), roots)
    assert not in_checkout(str(tmp_path / "shop-copy"), roots)
    assert not in_checkout("", roots)


def test_locks_and_pr_share_one_task_without_granting_controls() -> None:
    locks = Counter({BRANCH: 3})
    pr = dict(headRefName=BRANCH, isCrossRepository=False, number=42, state="OPEN")
    [active] = lane_rows(REPO, "Shop", locks, [], {})
    assert active["agent"] == "Codex" and active["title"] == "shipping"
    assert "controls" not in active and "files" not in active
    [review] = lane_rows(REPO, "Shop", locks, [pr], {active["id"]: active})
    assert review["id"] == active["id"] and review["status"] == "review"
    previous = {review["id"]: review}
    [merged] = lane_rows(REPO, "Shop", Counter(), [dict(pr, state="MERGED")], previous)
    assert merged["status"] == "done"
    assert not lane_rows(REPO, "Shop", locks, [], {merged["id"]: merged})
    [latest] = lane_rows(REPO, "Shop", locks, [dict(pr, number=43), pr], previous)
    assert latest["pr"] == 43
    [lost] = lane_rows(REPO, "Shop", Counter(), [], previous)
    assert lost["status"] != "done"
    assert not lane_rows(
        REPO, "Shop", Counter(), [dict(pr, isCrossRepository=True)], {}
    )
