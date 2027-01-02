#!/usr/bin/env bash
# HUDs of many windows: a brief shared adaptive status, one RSS scan at a time, safe reads, CPU and swap hold reasons.
set -euo pipefail
export LC_ALL=C.UTF-8
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" FCC_HOME="$tmp/fcc" FCC_WORKER_DIR="$tmp/workers" FCC_LANG=en NO_COLOR=1 COLUMNS=110
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID FCC_HUD_ALL FCC_HUD_FORCE_ALIVE FCC_HUD_COMPACT FCC_HUD_SAMPLE_CLOUD TMUX TMUX_PANE
unset FCC_MIN_FREE_MB FCC_RAM_PATH FCC_RAM_KIND FCC_GX_RESERVE_MB
mkdir -p "$tmp/bin" "$FCC_HOME" "$FCC_WORKER_DIR"
cp bin/claude-fcc-hud "$tmp/bin/"

# the HUD runs on import, so only its resource functions are loaded, with stub siblings that count their calls
python3 -I - "$tmp" <<'PY'
import contextlib, fcntl, hashlib, json, os, re, stat, subprocess, sys, time
from pathlib import Path
tmp = Path(sys.argv[1])
home, root, binary = tmp / "fcc", tmp / "workers", tmp / "bin"
(binary / "fcc_ram.py").write_text('''import os, time
def budget(home, action, minimum, planned=0):
    with open(os.environ["HOME"] + "/status-calls", "a") as log:
        log.write(action + "\\n")
    time.sleep(float(os.getenv("STUB_SLEEP", "0")))
    return os.getenv("STUB_MODE", "full") + " · 15.6G free"
''')
(binary / "fcc_resources.py").write_text('''import os
def rss_mib(pid, snapshot):
    with open(os.environ["HOME"] + "/rss-calls", "a") as log:
        log.write(f"{pid}\\n")
    return 512
''')
source = (binary / "claude-fcc-hud").read_text()
body = "def ram_summary():" + source.split("def ram_summary():", 1)[1].split("def capacity_line(", 1)[0]
(tmp / "part.py").write_text(f'''import contextlib, fcntl, hashlib, json, os, re, stat, sys, time
from pathlib import Path
__file__ = {str(binary / "claude-fcc-hud")!r}
FCC_HOME, ROOT = Path({str(home)!r}), Path({str(root)!r})
def L(hu, en): return hu if os.environ["FCC_LANG"] == "hu" else en
''' + body)
space = {}
exec((tmp / "part.py").read_text(), space)
ram, rss = space["ram_summary"], space["worker_rss"]
target = tmp / "collision"
occupied = tmp / f"collision.{os.getpid()}"
occupied.write_text("not ours")
space["write_cache"](target, [1, "new"])
assert occupied.read_text() == "not ours"
def calls(name="status-calls"):
    path = tmp / name
    return len(path.read_text().split()) if path.exists() else 0
def caches():
    return [p for p in home.glob(".hud-ram-*") if not p.name.endswith(".lock")]

assert ram() == "" and calls() == 0  # no marker: nothing measured, nothing cached
(home / "adaptive-memory").touch()
os.environ["STUB_MODE"] = "hold"
assert ram() == "hold · 15.6G free" and ram() == "hold · 15.6G free" and calls() == 1
other = subprocess.run([sys.executable, "-I", "-c", f"exec(open({str(tmp / 'part.py')!r}).read()); print(ram_summary())"],
                       capture_output=True, text=True, check=True).stdout
assert other.strip() == "hold · 15.6G free" and calls() == 1, "another window shares it"

# settings and the measured filesystem each have their own value
os.environ["FCC_MIN_FREE_MB"] = "4096"
ram(); assert calls() == 2
os.environ["FCC_GX_RESERVE_MB"] = "8192"
ram(); assert calls() == 3
os.environ["FCC_RAM_PATH"] = os.getcwd()
ram(); assert calls() == 4, "a setting of the guard is part of the key"
before = calls(); ram(); assert calls() == before
if os.stat("/proc").st_dev != os.stat(tmp).st_dev:
    os.environ["FCC_RAM_PATH"] = "/proc"
    ram(); assert calls() == before + 1, "another filesystem"
for name in ("FCC_MIN_FREE_MB", "FCC_GX_RESERVE_MB", "FCC_RAM_PATH"):
    del os.environ[name]
for path in caches():
    path.unlink()

# expired, future, malformed, oversized, unprintable, pipe and link caches are measured again
ram()
cache, = caches()
bad = [json.dumps([10**400, "overflow"]), json.dumps([time.time() - 60, "old"]), json.dumps([time.time() + 60, "future"]), "{", "null", "{}",
       '["x","y"]', json.dumps([time.time(), 5]), json.dumps([time.time(), "\x1b[2J"]),
       json.dumps([time.time(), "big"]) + " " * 70000, "[" * 60000]
for text in bad:
    cache.write_text(text)
    before = calls()
    assert ram() == "hold · 15.6G free" and calls() == before + 1, text[:40]
for make in (os.mkfifo, lambda p: os.symlink("/etc/hostname", p)):
    cache.unlink()
    make(cache)
    before = calls()
    assert ram() == "hold · 15.6G free" and calls() == before + 1
lock = cache.with_name(cache.name + ".lock")
lock.unlink(); os.mkfifo(lock); cache.write_text("{")
assert ram() == "hold · 15.6G free", "a pipe as the lock does not stop the HUD"
lock.unlink()

# while another HUD measures, a slightly old value is shown instead of measuring twice
cache.write_text(json.dumps([time.time() - 5, "gradual · earlier"]))
with open(lock, "a") as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    before = calls()
    assert ram() == "gradual · earlier" and calls() == before
    cache.unlink()
    assert ram() == "measuring…" and calls() == before

for mode, hu, en in (("CPU hold", "CPU-korlát", "CPU hold"), ("swap hold", "swap-korlát", "swap hold")):
    os.environ["STUB_MODE"] = mode
    for lang, want in (("hu", hu), ("en", en)):
        cache.unlink(missing_ok=True)
        os.environ["FCC_LANG"] = lang
        assert ram() == want + " · 15.6G free", ram()
os.environ["FCC_LANG"] = "en"

# RSS: a pipe, a link, an oversized or a malformed child marker is skipped
def worker(name, child=None):
    folder = root / name
    folder.mkdir()
    if child is not None:
        (folder / "child").write_text(child)
    return folder
good = worker("good", "4242\n")
odd = [worker("junk", "12x"), worker("huge", "4" * 100000), worker("binary", "\u00e9"), worker("init", "1"),
       worker("pipe"), worker("link")]
os.mkfifo(root / "pipe" / "child")
(root / "link" / "child").symlink_to(good / "child")
assert rss([good, *odd]) == {"good": 512} and calls("rss-calls") == 1
for text in ("[1]", "{", "[" * 60000, '{"good":["4242",1,1e999]}', "x" * 70000):
    (root / ".hud-rss").write_text(text)
    before = calls("rss-calls")
    assert rss([good]) == {"good": 512} and calls("rss-calls") == before + 1, text[:40]

# while another HUD scans /proc, this one shows what is cached and scans nothing
(root / ".hud-rss").write_text(json.dumps({"good": ["4242", 100, time.time() - 30]}))
new = worker("new", "4343")
with open(root / ".hud-rss.lock", "a") as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    before = calls("rss-calls")
    assert rss([good, new]) == {"good": 100} and calls("rss-calls") == before
assert rss([good, new]) == {"good": 512, "new": 512}

# two windows at once: one status measurement
for path in home.glob(".hud-ram-*"):
    path.unlink()
before = calls()
command = [sys.executable, "-I", "-c", f"exec(open({str(tmp / 'part.py')!r}).read()); ram_summary()"]
first = subprocess.Popen(command, env={**os.environ, "STUB_SLEEP": "2"})
deadline = time.monotonic() + 10
while calls() == before and first.poll() is None and time.monotonic() < deadline:
    time.sleep(0.05)
assert calls() > before, "the first HUD did not start measuring"
cache = home / next(p.name for p in home.glob(".hud-ram-*.lock")).removesuffix(".lock")
cache.write_text(json.dumps([time.time() - 5, "earlier"]))
second = subprocess.run(command, env={**os.environ, "STUB_SLEEP": "2"}, timeout=10)
assert first.wait(10) == 0 and second.returncode == 0 and calls() == before + 1, calls() - before
PY

# display: the waiting cause of a row, in both languages and within the width
now=$(date +%s)
wave=777-$now
for hold in CPU swap; do
  w=$FCC_WORKER_DIR/held-$hold
  mkdir -p "$w"
  printf 'session=s\nname=%s\nkind=lean\nmodel=gpt-oss\nstarted=%s\nhud_wave=%s\nwaiting_reason=low memory: %s hold · 15.6G free\n' \
    "${hold,,}" "$now" "$wave" "$hold" > "$w/meta"
  echo $$ > "$w/pid"; echo "$now" > "$w/queued"; : > "$w/out.json"
done
frame() { "$tmp/bin/claude-fcc-hud" --frame "$wave" <<< '{"session_id":"s"}' | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["lines"]))'; }
row() { grep -E "^. $1 " <<< "$out"; }
for width in 110 60; do
  out=$(COLUMNS=$width frame)
  [[ $(row cpu) == *'wait: CPU hold'* && $(row swap) == *'wait: swap hold'* ]]
  out=$(COLUMNS=$width FCC_LANG=hu frame)
  [[ $(row cpu) == *'vár: CPU-korlát'* && $(row swap) == *'vár: swap-korlát'* ]]
  while IFS= read -r line; do (( ${#line} <= width - 4 )); done <<< "$out"
done
echo 'ok: shared adaptive status, single RSS scan, safe reads and CPU/swap hold reasons'
