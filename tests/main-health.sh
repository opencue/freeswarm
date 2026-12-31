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
printf '%s\n' "$*" >> "$tmp/launcher-calls"
echo "stub-id"
STUB
chmod +x "$tmp/bin/fcc-worker"
fail() { echo "FAIL: $*"; exit 1; }
refuse() { PATH="$tmp/bin:$PATH" bash "$launcher" "$@" >/dev/null 2>&1 || return 0;
  echo "FAIL: accepted: $*"; exit 1; }

# A clean git worktree on an agent/*main-health* branch.
git init -q "$tmp/repo"
git -C "$tmp/repo" commit -q --allow-empty -m root
sha=$(git -C "$tmp/repo" rev-parse HEAD)
git -C "$tmp/repo" worktree add -q "$tmp/wt" -b agent/main-health-1
wt_sha=$(git -C "$tmp/wt" rev-parse HEAD)

PATH="$tmp/bin:$PATH" bash "$launcher" "$wt_sha" typecheck "$tmp/wt" > "$tmp/out" ||
  fail "launch failed: $(cat "$tmp/out")"
[[ $(cat "$tmp/out") == "stub-id" ]] || fail "wrong id: $(cat "$tmp/out")"
grep -qF "run -F off -d $tmp/wt -n main-health -a Read,Glob,Grep,Edit,Write" "$tmp/launcher-calls" ||
  fail "wrong fcc-worker call: $(cat "$tmp/launcher-calls")"
grep -q 'typecheck' "$tmp/launcher-calls" || fail "KIND not interpolated"
claim=$tmp/state/gitguardex/main-health/$wt_sha.worker
[[ -d $claim ]] || fail "claim dir missing"
[[ $(stat -c %a "$claim") == 700 ]] || fail "claim dir not private (700)"

# Never replay, even though the fake worker "succeeded".
if PATH="$tmp/bin:$PATH" bash "$launcher" "$wt_sha" typecheck "$tmp/wt" >/dev/null 2>&1; then
  fail "a replayed launch was not refused"
fi

# Invalid inputs are refused.
refuse deadbeef typecheck "$tmp/wt"
refuse "$wt_sha" bogus "$tmp/wt"
refuse "$wt_sha" typecheck "$tmp/no-such-dir"
refuse "$sha" typecheck "$tmp/repo"   # right SHA, wrong branch (not agent/*main-health*)
touch "$tmp/wt/dirty"
refuse "$wt_sha" typecheck "$tmp/wt"   # dirty worktree

[[ $(wc -l < "$tmp/launcher-calls") == 1 ]] || fail "launched more than one worker"
printf '{"base":"%s","status":"AUTO_FIXING","kind":"docs","owner":"repair","updatedAt":%s}\n' "$wt_sha" "$(date +%s000)" > "$tmp/state/gitguardex/main-health/$wt_sha.json"
hud=$(printf '{"session_id":"fixture"}' | "$bin/claude-fcc-hud")
[[ $hud == *AUTO_FIXING*docs*repair* ]] || fail "missing shared incident in HUD"
echo "ok: main-health stub"
