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
