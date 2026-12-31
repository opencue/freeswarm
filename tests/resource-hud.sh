#!/usr/bin/env bash
# The live HUD frame under adaptive-memory: worker RSS from a stub fcc_resources.py, waiting causes, footer order.
set -euo pipefail
export LC_ALL=C.UTF-8
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp" FCC_HOME="$tmp/fcc" FCC_WORKER_DIR="$tmp/workers" FCC_LANG=en NO_COLOR=1 COLUMNS=110
unset FCC_SESSION_ID CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID FCC_HUD_ALL FCC_HUD_FORCE_ALIVE FCC_HUD_COMPACT FCC_HUD_SAMPLE_CLOUD TMUX TMUX_PANE
mkdir -p "$tmp/bin" "$FCC_HOME"
cp bin/claude-fcc-hud bin/fcc_ram.py "$tmp/bin/"
cat > "$tmp/bin/fcc_resources.py" <<'PY'
import os
def rss_mib(pid, snapshot):
    with open(os.environ["HOME"] + "/calls", "a") as log:
        log.write(f"{pid}\n")
    return {4242: 512}.get(pid, 0)
PY
now=$(date +%s)
wave=777-$now
worker() {  # name, child pid
  local w=$FCC_WORKER_DIR/$1
  mkdir -p "$w"
  printf 'session=s\nname=%s\nkind=lean\nmodel=gpt-oss\nstarted=%s\nhud_wave=%s\n' "$1" "$now" "$wave" > "$w/meta"
  echo $$ > "$w/pid"
  [[ -z ${2:-} ]] || echo "$2" > "$w/child"
  : > "$w/out.json"
}
worker big 4242
worker unknown 4343
worker nochild
worker disk 4444
worker psi
worker done-one 4242
echo 0 > "$FCC_WORKER_DIR/done-one/exit"
echo "$now" > "$FCC_WORKER_DIR/disk/queued"
echo "$now" > "$FCC_WORKER_DIR/psi/queued"
echo 'waiting_reason=low memory: disk hold · 15.6G free · 0G booked · PSI unknown · disk 1.0G free' >> "$FCC_WORKER_DIR/disk/meta"
echo 'waiting_reason=low memory: PSI hold · 15.6G free · 0G booked · PSI 6.0% · disk 7.0G free' >> "$FCC_WORKER_DIR/psi/meta"
frame() { "$tmp/bin/claude-fcc-hud" --frame "$wave" <<< '{"session_id":"s"}' | python3 -c 'import json,sys; print("\n".join(json.load(sys.stdin)["lines"]))'; }
row() { grep -E "^. $1 " <<< "$out"; }

# no marker: no memory column, /proc not asked, old waiting text
out=$(frame)
[[ $out != *MiB* && ! -e $tmp/calls ]]
[[ $(row psi) == *'waiting for memory'* ]]

touch "$FCC_HOME/adaptive-memory"
printf '{"big":["4242","bad",%s]}\n' "$(date +%s)" > "$FCC_WORKER_DIR/.hud-rss"
out=$(frame)
[[ $(row big) == *512MiB* ]]
[[ $(row unknown) != *MiB* && $(row nochild) != *MiB* && $(row done-one) != *MiB* && $(row disk) != *MiB* ]]
[[ $(row disk) == *'wait: disk'* ]]
[[ $(row psi) == *'wait: PSI 6.0%'* ]]
[[ $(sort "$tmp/calls" | tr '\n' ' ') == '4242 4343 ' ]]
out=$(frame)  # within 5 s: cached
[[ $(row big) == *512MiB* && $(wc -l < "$tmp/calls") == 2 ]]
out=$(unset NO_COLOR; frame)  # the waiting cause is highlighted
[[ $(grep -F 'wait: disk' <<< "$out") == *$'\033[1;33m⏳ wait: disk'* ]]
out=$(FCC_LANG=hu frame)
[[ $(row disk) == *'vár: lemez'* && $(row big) == *512MiB* ]]
out=$(COLUMNS=60 frame)
[[ $out != *MiB* && $(row disk) == *'wait: disk'* ]]
while IFS= read -r line; do (( ${#line} <= 56 )); done <<< "$out"

rm "$FCC_WORKER_DIR/.hud-rss"
mkfifo "$FCC_WORKER_DIR/.hud-rss"
out=$(frame)
[[ $(row big) == *512MiB* ]]
rm "$tmp/bin/fcc_resources.py" "$FCC_WORKER_DIR/.hud-rss"
out=$(frame)
[[ $out != *MiB* && $(row big) == *gpt-oss* ]]

# footer: the guard, cloud and queued counts survive an 80-column cut
python3 -I - "$tmp/bin/claude-fcc-hud" <<'PY'
import os, re, sys
from pathlib import Path
source = Path(sys.argv[1]).read_text()
body = "def capacity_line(" + source.split("def capacity_line(", 1)[1].split("def launcher_gone", 1)[0]
space = {"Path": Path, "re": re, "L": lambda hu, en: en,
         "ram_summary": lambda: "gradual wait · 15.6G free · 2G booked · PSI 2.5%"}
exec(body, space)
line, _ = space["capacity_line"]({"cloud": 3, "queued": 12}, {}, None)
assert all(s in line[:76] for s in ("RAM gradual wait", "PSI 2.5%", "☁ 3", "waiting 12")), line
PY
echo 'ok: worker RSS column, waiting causes and footer order under adaptive memory'
