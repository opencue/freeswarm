#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unset FCC_MIN_FREE_MB FCC_GX_RESERVE_MB FCC_RAM_KIND FCC_RAM_PATH FCC_LOAD_WAIT_MAX
export HOME=$tmp FCC_HOME=$tmp FCC_PROC_MEMINFO=$tmp/mem FCC_PROC_PRESSURE=$tmp/psi FCC_PROC_DISK=$tmp/disk
touch "$tmp/adaptive-memory"
echo 100000 > "$tmp/disk"
# A copy without a sibling estimator, so an installed one cannot change the numbers.
export LIB=$tmp/lib
mkdir "$LIB"
cp bin/fcc_ram.py "$LIB/"
# Each new reading starts a new scenario: forget the samples, or it looks like a sudden drop.
mem() { rm -f "$tmp/.ram-samples"; echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/mem"; }
guard() { python3 -I "$LIB/fcc_ram.py" "$tmp" "$@" 3072; }
mem 5000
[[ $(guard check) == *hold* ]]
mem 3500
[[ $(guard check) == *critical* ]]
mem 16000
echo 'full avg10=6.00 avg60=0.00 avg300=0.00 total=1' > "$tmp/psi"
[[ $(guard check) == *PSI* ]]
echo 'full avg10=0.00 avg60=0.00 avg300=0.00 total=1' > "$tmp/psi"
[[ -z $(guard check) ]]
mem 7500
for i in 1 2 3; do guard start > "$tmp/out$i" & done
wait
[[ $(grep -l 'low memory' "$tmp"/out* | wc -l) == 2 ]]
[[ $(guard status) == *'1G'* ]]
mem 17000
[[ -z $(guard check) ]]
mem 9500
[[ $(guard status) == *gradual* ]]
export ROOT=$tmp/workers HELPERS=$LIB FCC_WORKER_DIR=$tmp/workers
mkdir -p "$ROOT/job"
echo model=local > "$ROOT/job/meta"
source <(sed -n '/^meta_get() {/,/^# UI language:/p; /^room_here() {/,/^}/p' bin/fcc-worker)
mem 5000
if room_here 0 || mem_step "$ROOT/job" || mem_start; then exit 1; fi
grep -q 'low memory: hold' "$ROOT/job/meta"
mem 16000
room_here 0
mem_step "$ROOT/job"
mem_start
echo 99999999 > "$ROOT/job/pid"
echo $$ > "$ROOT/job/child"
echo sample > "$ROOT/job/prompt.txt"
status=$(bin/fcc-worker status)
[[ $status == *"possible orphan PID/PGID $$"* ]]
kill -0 $$
mem 11000
python3 -I - <<'PY'
import os, runpy
from pathlib import Path
from unittest.mock import patch
budget = runpy.run_path(os.environ["LIB"] + "/fcc_ram.py")["budget"]
home = Path(os.environ["FCC_HOME"]) / "spacing"
home.mkdir()
with patch("time.monotonic") as clock:
    clock.return_value = 100
    assert not budget(home, "start", 3072)
    clock.return_value = 104
    assert "gradual wait" in budget(home, "check", 3072)
    clock.return_value = 105
    assert not budget(home, "check", 3072)
    Path(os.environ["FCC_PROC_MEMINFO"]).write_text("MemAvailable: 20000000 kB")
    Path(os.environ["FCC_PROC_PRESSURE"]).write_text("full avg10=2.50")
    clock.return_value = 119
    assert "single wait" in budget(home, "check", 3072)
    clock.return_value = 120
    assert "0G booked" in budget(home, "status", 3072)
    assert not budget(home, "start", 3072)
    clock.return_value = 121
    Path(os.environ["FCC_PROC_PRESSURE"]).write_text("full avg10=0.00")
    with patch("os.replace", side_effect=OSError("disk full")):
        try:
            budget(home, "start", 3072)
        except OSError:
            pass
        else:
            raise AssertionError("write unexpectedly succeeded")
    assert "1G booked" in budget(home, "status", 3072)
PY
python3 -I - <<'PY'
from pathlib import Path
path = Path("bin/claude-fcc-hud")
src = path.read_text().split("def ram_summary():", 1)[1].split("def capacity_line", 1)[0]
import os, re
FCC_HOME = Path(os.environ["FCC_HOME"])
__file__ = os.environ["LIB"] + "/claude-fcc-hud"
exec("def ram_summary():" + src)
assert "PSI" in ram_summary()
PY
python3 -I - <<'PY'
import os, runpy, shutil, subprocess, sys, time
from pathlib import Path
from unittest.mock import patch
tmp = Path(os.environ["FCC_HOME"])
script = os.environ["LIB"] + "/fcc_ram.py"
budget = runpy.run_path(script)["budget"]
meminfo, psi, disk = (Path(os.environ[f"FCC_PROC_{n}"]) for n in ("MEMINFO", "PRESSURE", "DISK"))

def mem(mib):
    meminfo.write_text(f"MemAvailable: {mib * 1024} kB\n")

def fresh(name):
    home = tmp / name
    home.mkdir()
    return home

with patch("time.monotonic") as clock:
    # A fast drop brakes although the level itself would still allow a start.
    home = fresh("falling")
    clock.return_value = 100
    mem(20000)
    assert not budget(home, "check", 3072)
    clock.return_value = 104
    mem(12000)
    assert "falling hold" in budget(home, "start", 3072)
    assert not (home / ".ram-starts").exists()
    clock.return_value = 131  # The high sample is stale.
    assert not budget(home, "check", 3072)
    # A slow or small drop does not brake.
    home = fresh("slow")
    for when, mib in ((200, 12000), (204, 11100), (229, 9000)):
        clock.return_value = when
        mem(mib)
        assert not budget(home, "check", 3072), (when, mib)
    # Disk: below 10 GiB spaces starts out, below 4 GiB holds them.
    home = fresh("low-disk")
    mem(20000)
    disk.write_text("10239")
    clock.return_value = 300
    assert not budget(home, "start", 3072)
    clock.return_value = 319
    assert "single wait" in budget(home, "check", 3072)
    clock.return_value = 320
    assert not budget(home, "check", 3072)
    disk.write_text("4095")
    assert "disk hold" in budget(home, "check", 3072)
    assert "disk 4.0G free" in budget(home, "status", 3072)
    disk.write_text("100000")
    assert "disk" not in budget(home, "status", 3072).split("·", 1)[1]
    # Without the test file the real path is measured.
    with patch.dict(os.environ, {"FCC_PROC_DISK": "", "FCC_RAM_PATH": str(home)}):
        with patch("shutil.disk_usage") as usage:
            usage.return_value.free = 1048576
            assert "disk hold" in budget(home, "check", 3072)
            usage.assert_called_with(str(home))
        # The booking is stamped after measuring, not before it.
        def slow(path):
            clock.return_value = 407
            return shutil._ntuple_diskusage(0, 0, 100000 * 1048576)
        clock.return_value = 400
        with patch("shutil.disk_usage", slow):
            assert not budget(home, "start", 3072)
        assert (home / ".ram-starts").read_text() == "407\n"
        def pressure_during_probe(path):
            mem(6300)
            return slow(path)
        with patch("shutil.disk_usage", pressure_during_probe):
            assert "hold" in budget(fresh("slow-disk"), "check", 3072)
        mem(20000)
        for bad in ("407 -100", "407 0", "junk"):
            (home / ".ram-starts-mib").write_text(bad)
            with patch("shutil.disk_usage", slow):
                assert "1G booked" in budget(home, "status", 3072)
    # An extra reserve can only raise the floor.
    home = fresh("reserve")
    mem(9000)
    clock.return_value = 500
    for reserve, held in (("", False), ("junk", False), ("100", False), ("8000", True)):
        with patch.dict(os.environ, {"FCC_GX_RESERVE_MB": reserve}):
            assert ("hold" in budget(home, "check", 3072)) == held, reserve

home = fresh("psi-display")
assert "PSI 0.0%" in budget(home, "status", 3072)
psi.write_text("some avg10=1.00\n")
assert "PSI unknown" in budget(home, "status", 3072)
psi.unlink()
assert "PSI unknown" in budget(home, "status", 3072)

# The estimator is the one beside this file, also under -I, never one in the caller's directory.
lib, elsewhere = fresh("estimator"), fresh("elsewhere")
shutil.copy(script, lib)
(elsewhere / "fcc_resources.py").write_text("def estimate(home, kind):\n    return 1\n")
(lib / "fcc_resources.py").write_text(
    "def estimate(home, kind):\n    return {'free': 3000, 'codex': 2048}[kind]\n")
home = fresh("sized")
mem(20000)

def cli(action, kind=None):
    env = dict(os.environ, FCC_RAM_KIND=kind) if kind else dict(os.environ)
    return subprocess.run([sys.executable, "-I", str(lib / "fcc_ram.py"), str(home), action, "3072"],
                          cwd=elsewhere, env=env, capture_output=True, text=True, check=True).stdout

# An old ledger line counts 1 GiB; new bookings keep their own size; the ledger stays bare times.
(home / ".ram-starts").write_text(f"{time.monotonic() - 6}\n")
assert not cli("start", "codex")
assert "3G booked" in cli("status")
assert [len(line.split()) for line in (home / ".ram-starts").read_text().splitlines()] == [1, 1]
# 20000 - 3 GiB booked - 3000 of the default kind leaves 13928: a floor between that and 14880 holds.
with patch.dict(os.environ, {"FCC_GX_RESERVE_MB": "14000"}):
    assert "hold" in cli("check")
    assert "hold" not in cli("check", "codex")
# A missing, broken or nonsensical estimate counts 1024 MiB.
for n, body in enumerate((None, "raise RuntimeError", "def estimate(h, k):\n    return None",
                          "def estimate(h, k):\n    return -5",
                          "def estimate(h, k):\n    return float('nan')")):
    (lib / "fcc_resources.py").unlink(missing_ok=True)
    if body:
        (lib / "fcc_resources.py").write_text(body + "\n")
    home = fresh(f"broken{n}")
    assert not cli("start"), body
    assert "1G booked" in cli("status"), body
PY
echo 'ok: adaptive pressure, shared start reservations and recovery'
