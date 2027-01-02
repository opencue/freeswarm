#!/usr/bin/env bash
# main-health stub regression: fcc-main-health refuses bad inputs, claims
# SHA.worker once with private permissions, and launches exactly one
# fcc-worker run. fcc-worker is faked, so no worker is really launched.
set -euo pipefail
export LC_ALL=C.UTF-8
bin=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export tmp
export HOME=$tmp XDG_STATE_HOME=$tmp/state
git config --global user.name t
git config --global user.email t@t
mkdir -p "$tmp/bin"
launcher=$tmp/bin/fcc-main-health
cp "$bin/fcc-main-health" "$launcher"
cat > "$tmp/bin/fcc-worker" <<'STUB'
#!/usr/bin/env bash
[[ $6 == -d && -s $7/api/src/a.ts && ! -e $7/.git ]] || exit 1
printf '%s\n' "$*" >> "$tmp/launcher-calls"
[[ ${EMPTY_ID:-0} != 1 ]] || exit 0
echo "stub-id"
STUB
chmod +x "$tmp/bin/fcc-worker"
fail() { echo "FAIL: $*"; exit 1; }
refuse() { PATH="$tmp/bin:$PATH" bash "$launcher" "$@" >/dev/null 2>&1 || return 0;
  echo "FAIL: accepted: $*"; exit 1; }

# A clean git worktree on an agent/*main-health* branch.
git init -q "$tmp/repo"
mkdir -p "$tmp/repo/api/src"
echo "export const x = 1" > "$tmp/repo/api/src/a.ts"
git -C "$tmp/repo" add api/src/a.ts
git -C "$tmp/repo" commit -q --allow-empty -m root
sha=$(git -C "$tmp/repo" rev-parse HEAD)
git -C "$tmp/repo" worktree add -q "$tmp/wt" -b agent/main-health-1
wt_sha=$(git -C "$tmp/wt" rev-parse HEAD)

refuse deadbeef typecheck "$tmp/wt" api/src/a.ts
refuse "$sha" bogus "$tmp/wt" api/src/a.ts
refuse "$sha" tests "$tmp/repo" api/src/a.ts
refuse "$sha" tests "$tmp/wt"
refuse "$sha" tests "$tmp/wt" api/src/a.test.ts
refuse "$sha" tests "$tmp/wt" api/src/missing.ts
touch "$tmp/wt/dirty"
refuse "$sha" tests "$tmp/wt" api/src/a.ts
rm "$tmp/wt/dirty"
claim=$tmp/state/gitguardex/main-health/$wt_sha.worker
bash "$launcher" "$wt_sha" typecheck "$tmp/wt" api/src/a.ts > "$tmp/out" ||
  fail "launch failed: $(cat "$tmp/out")"
[[ $(cat "$tmp/out") == "stub-id" ]] || fail "wrong id: $(cat "$tmp/out")"
grep -qF "run -F off -k lean -d $claim/source -n main-health -a Read,Glob,Grep,Edit" "$tmp/launcher-calls" ||
  fail "wrong fcc-worker call: $(cat "$tmp/launcher-calls")"
grep -q 'typecheck' "$tmp/launcher-calls" || fail "KIND not interpolated"
claim=$tmp/state/gitguardex/main-health/$wt_sha.worker
cmp "$tmp/wt/api/src/a.ts" "$claim/source/api/src/a.ts"
grep -qF "OWNS: api/src/a.ts" "$tmp/launcher-calls"
[[ -d $claim ]] || fail "claim dir missing"
[[ $(stat -c %a "$claim") == 700 ]] || fail "claim dir not private (700)"

# Never replay, even though the fake worker "succeeded".
if PATH="$tmp/bin:$PATH" bash "$launcher" "$wt_sha" typecheck "$tmp/wt" api/src/a.ts >/dev/null 2>&1; then
  fail "a replayed launch was not refused"
fi

[[ $(wc -l < "$tmp/launcher-calls") == 1 ]] || fail "launched more than one worker"
printf '{"base":"%s","status":"AUTO_FIXING","kind":"docs","owner":"repair","updatedAt":%s}\n' "$wt_sha" "$(date +%s000)" > "$tmp/state/gitguardex/main-health/$wt_sha.json"
hud=$(printf '{"session_id":"fixture"}' | "$bin/claude-fcc-hud")
[[ $hud != *AUTO_FIXING* ]] || fail "a shared incident is on the HUD of a window"
hud=$(printf '{"session_id":"*"}' | FCC_HUD_ALL=1 "$bin/claude-fcc-hud")
[[ $hud == *AUTO_FIXING*docs*repair* ]] || fail "missing shared incident in the view of all sessions"
# A window of the repository concerned is told, in words; others are not.
health=$tmp/state/gitguardex/main-health
record() { printf '{"base":"%s","status":"%s","kind":"%s","owner":"%s","updatedAt":%s}\n' "$1" "$2" "$3" "$4" "$(($(date +%s) - $5))000" > "$health/$1.json"; }
mkdir -p "$tmp/.claude"; unset CLAUDE_CONFIG_DIR
echo '{"statusLine":{"type":"command","command":"x","refreshInterval":10}}' > "$tmp/.claude/settings.json"
window() { printf '{"session_id":"win","workspace":{"current_dir":"%s"}}' "$1" |
  FCC_WORKER_DIR=$tmp/hb FCC_LANG=${2:-en} NO_COLOR=1 COLUMNS=160 "$bin/claude-fcc-hud"; }
git init -q "$tmp/other repo"
git -C "$tmp/other repo" commit -q --allow-empty -m elsewhere
other=$(git -C "$tmp/other repo" rev-parse HEAD)
record "$wt_sha" MAIN_BLOCKED tests repair 60
record "$other" AUTO_FIXING typecheck theirs 0
short=${wt_sha:0:8}
[[ $(window "$tmp/repo") == "⚠ main is broken · tests · $short · repair · fcc-worker main take" ]] || fail "window of the repository: $(window "$tmp/repo")"
[[ $(window "$tmp/repo/api/src" hu) == "⚠ a main hibás · tesztek · $short · repair · fcc-worker main take" ]] || fail "Hungarian line: $(window "$tmp/repo/api/src" hu)"
[[ $(window "$tmp/other repo") == "🔧 main is being repaired · typecheck · ${other:0:8} · theirs" ]] ||
  fail "window of the other repository: $(window "$tmp/other repo")"
[[ $(window "$tmp/other repo" hu) == "🔧 a main javítása folyik · típusellenőrzés"* ]] || fail "Hungarian repair line"
hud=$(printf '{"session_id":"win","cwd":"%s"}' "$tmp/repo" | FCC_WORKER_DIR=$tmp/hb FCC_LANG=en "$bin/claude-fcc-hud")
[[ $hud == *"main is broken"* ]] || fail "cwd is not used: $hud"
for folder in "$tmp/gone" "$tmp/bin" ""; do
  [[ -z $(window "$folder") ]] || fail "incident on a window of '$folder'"
done
# Without git the window is not concerned, and the line does not break.
mkdir "$tmp/nogit"; ln -s "$(command -v python3)" "$(command -v env)" "$tmp/nogit/"
hud=$(PATH=$tmp/nogit window "$tmp/repo") || fail "HUD failed without git"
[[ -z $hud ]] || fail "incident without git: $hud"
# Good again at a later commit: the older fault is over. A fault after that counts.
git -C "$tmp/repo" -c commit.gpgsign=false commit -q --allow-empty -m later; later=$(git -C "$tmp/repo" rev-parse HEAD)
record "$wt_sha" MAIN_BLOCKED tests repair 60; record "$later" READY gate Haszno 0
[[ -z $(window "$tmp/repo") ]] || fail "an old fault is shown though main is good again"
record "$later" READY gate Haszno 90
[[ $(window "$tmp/repo") == *"main is broken"* ]] || fail "a fault after a good main is hidden"
rm "$health/$later.json"
record "$wt_sha" RECHECK tests repair 0
[[ -z $(window "$tmp/repo") ]] || fail "a running check is on a window"
printf 'broken' > "$health/$wt_sha.json"
[[ -z $(window "$tmp/repo") ]] || fail "a broken record is on a window"

# The heartbeat: one file per real window, old ones swept at most once a day.
beat() { printf '%s' "$1" | sha256sum | cut -c1-32; }
[[ -f $tmp/hb/.windows/$(beat win) ]] || fail "no heartbeat"
stale=$tmp/hb/.windows/$(beat stale)
touch -d '15 days ago' "$stale" "$tmp/hb/.windows/$(beat win)"
window "$tmp/repo" >/dev/null
[[ -f $stale ]] || fail "swept twice a day"
[[ -n $(find "$tmp/hb/.windows/$(beat win)" -mmin -1) ]] || fail "heartbeat not renewed"
touch -d '2 days ago' "$tmp/hb/.windows/.swept"
window "$tmp/repo" >/dev/null
[[ ! -e $stale ]] || fail "old heartbeat not removed"
# Without a refresh interval a resting window is silent: it must stay unknown, never look closed.
for settings in '{"statusLine":{"type":"command","command":"x"}}' '{"statusLine":{"refreshInterval":900}}' '[]' broken; do
  touch "$tmp/hb/.windows/$(beat win)"; echo "$settings" > "$tmp/.claude/settings.json"; window "$tmp/repo" >/dev/null
  [[ ! -e $tmp/hb/.windows/$(beat win) ]] || fail "a heartbeat although the line is not redrawn at rest: $settings"
done
echo '{"statusLine":{"refreshInterval":10}}' > "$tmp/.claude/settings.json"
printf '{"session_id":"*"}' | FCC_WORKER_DIR=$tmp/hb2 "$bin/claude-fcc-hud"
printf '{"session_id":"top"}' | FCC_WORKER_DIR=$tmp/hb2 FCC_HUD_ALL=1 "$bin/claude-fcc-hud" >/dev/null
printf '{"session_id":"frame"}' | FCC_WORKER_DIR=$tmp/hb2 "$bin/claude-fcc-hud" --frame 1-1 >/dev/null
FCC_SESSION_ID=report FCC_WORKER_DIR=$tmp/hb2 "$bin/claude-fcc-hud" --report stats >/dev/null
printf '{"session_id":"codex"}' | FCC_WORKER_DIR=$tmp/hb2 "$bin/claude-fcc-hud"   # as `fcc-worker hud` calls it
[[ ! -e $tmp/hb2/.windows ]] || fail "heartbeat for what is no window"
: > "$tmp/blocked"
printf '{"session_id":"win"}' | FCC_WORKER_DIR=$tmp/blocked "$bin/claude-fcc-hud" || fail "a heartbeat error broke the status line"
record "$wt_sha" AUTO_FIXING docs repair 0

# Work that no window started: in the view of all sessions, on the HUD of no window. Its own window still sees its work.
jobs=$tmp/own; mkdir -p "$jobs/.server" "$jobs/.cloud/.waits"; touch "$jobs/.server/.asked"
for who in "" mine; do
  printf 'script=/x/fcc-cloud\nname=job%s\nsession=%s\nstate=running\nsince=%s\n' "$who" "$who" "$(date +%s)" > "$jobs/.server/job$who"
  printf 'owner=%s\nstarted=%s\ncmd=check%s\n' "$who" "$(date +%s)" "$who" > "$jobs/.cloud/.waits/w$who"
done
own() { printf '{"session_id":"%s"}' "$1" | FCC_WORKER_DIR=$jobs FCC_LANG=en NO_COLOR=1 COLUMNS=160 "$bin/claude-fcc-hud"; }
[[ -z $(own other) ]] || fail "an idle window shows work of nobody: $(own other)"
hud=$(own mine); [[ $hud == *jobmine*checkmine* && $hud == *"1 Claude · 1 waiting"* ]] || fail "a window lost its own work, or has more: $hud"
hud=$(FCC_HUD_ALL=1 own '*'); [[ $hud == *"2 Claude · 2 waiting"* ]] || fail "work of nobody is not in the view of all sessions: $hud"
echo "ok: main-health stub"

# A lost launch acknowledgement must not cause another attempt.
export XDG_STATE_HOME="$tmp/empty-id-state" EMPTY_ID=1
refuse "$wt_sha" typecheck "$tmp/wt" api/src/a.ts
refuse "$wt_sha" typecheck "$tmp/wt" api/src/a.ts
[[ $(wc -l < "$tmp/launcher-calls") == 2 ]] || fail "replayed an unacknowledged launch"
