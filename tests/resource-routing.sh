#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ROOT=$tmp FCC_HOME=$tmp TMUX=stub
touch "$tmp/adaptive-memory"
mkdir "$tmp/one" "$tmp/two"
w=$tmp/one
waiting=("$tmp/two")
sessions=()
yielded=0
printf 'session=first\npane=%%1\n' > "$w/meta"
printf 'session=second\npane=%%2\n' > "$tmp/two/meta"
source <(sed -n '/^meta_get() {/,/^# UI language:/p' bin/fcc-worker)
is_queued() { return 0; }
tmux() { printf '20 %%2\n10 %%1\n'; }
yield_slot
yielded=1
if yield_slot; then exit 1; fi
yielded=0
touch "$w/ctl.priority"
if yield_slot; then exit 1; fi
rm "$w/ctl.priority"
tmux() { printf '20 %%2\n30 %%1\n'; }
if yield_slot; then exit 1; fi
echo 'ok: an active tmux pane gets at most one turn, never over manual priority'
python3 -I - <<'PY'
import os, runpy
from pathlib import Path
from unittest.mock import patch
floor = runpy.run_path("bin/fcc_gx.py")["reserve_mib"]
home = Path(os.environ["FCC_HOME"])
(home / ".gx-budget").write_bytes(b"\xff")
with patch("subprocess.check_output", return_value=b'{"enabled":true,"reserveBytes":6442450944,"activeNeedBytes":2147483648}') as gx:
    assert floor(home) == floor(home) == 8192
    gx.assert_called_once()
with patch("time.monotonic", return_value=140), patch("subprocess.check_output", side_effect=TimeoutError) as failed:
    (home / ".gx-budget").write_text("100 8192\n")
    assert floor(home) == floor(home) == 8192
    failed.assert_called_once()
    (home / ".gx-budget").write_text("1 8192\n")
    assert floor(home) == 8192
    with patch("time.monotonic", return_value=302):
        assert floor(home) == 0
(home / ".gx-budget").unlink()
with patch("subprocess.check_output", side_effect=FileNotFoundError):
    assert floor(home) == 0
(home / ".gx-budget").unlink()
os.mkfifo(home / ".gx-budget")
assert floor(home) == 0
PY
