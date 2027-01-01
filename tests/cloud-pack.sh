#!/usr/bin/env bash
# How many tests share a test machine: the fullest one is filled before another opens, small tests come on top, and a test for which the
# memory is not free yet is held there. Claude is a fake and GitHub a local repository: no network, no model.
# With a folder as its argument it only counts, with the fcc-cloud in there: so the numbers of another version can be seen.
set -euo pipefail
only=${1:-}; bin=$(realpath "${1:-$(dirname "$0")/../bin}")
[[ -n $only || -n ${CLOUD_TEST_NET:-} ]] || ! unshare --net true 2> /dev/null || CLOUD_TEST_NET=1 exec unshare --net bash "$0"
mkdir -p /fcc-cloud/cache && chmod 1777 /fcc-cloud/cache && tmp=$(mktemp -d /fcc-cloud/cache/cloud-pack.XXXXXX)
cloud=$tmp/jobs/.cloud; : > "$tmp/briefs"
cleanup() {
  git --git-dir="$tmp/hub.git" for-each-ref --format='delete %(refname)' refs/heads/fcc-cloud | git --git-dir="$tmp/hub.git" update-ref --stdin || true
  while read -r h; do
    for _ in {1..100}; do [[ -d /fcc-cloud/$h && ! -e /fcc-cloud/$h/end ]] || break; sleep .2; done
    rm -rf -- "/fcc-cloud/${h:?}"
  done < "$tmp/briefs"
  rm -rf -- "$tmp"
}
trap cleanup EXIT
unset "${!FCC_@}" TMUX TMUX_PANE CODEX_THREAD_ID CODEX_HOME CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID
export PATH="$tmp:$(getconf PATH)" HOME=$tmp FCC_GALLERY=off FCC_LANG=en FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FAKE=$tmp
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_TEST_POLL=.2 FCC_CLOUD_TEST_GONE=1 FCC_CLOUD_SESSIONS=28 FCC_CLOUD_CREW=1
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
sed '/^case \${1:-} in$/,$d' "$bin/fcc-cloud" > "$tmp/lib.sh"   # the functions alone
git init -q --bare "$tmp/hub.git"; git -C "$tmp/hub.git" config uploadpack.allowAnySHA1InWant true
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
git commit -q --allow-empty -m first; git remote add origin "$tmp/hub.git"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"mine","organizationUuid":"o"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
mkdir -p "$cloud"

# ── The places alone ──
# Forty tests come one after the other, none ends. What each took the last time has the sizes measured on 2027-01-01 (600 tests: half
# of them below 5.8 GB, nine of ten below 6.2, the most 6.6, small scripts 20 to 75 MB).
# asks COMMAND → a line `HOST NEW HELD`, or `none`. The record of a test that runs looks as its caller would have left it.
cat > "$tmp/places.sh" <<'E2'
set -u; bin=$1 tmp=$2 mine=$3; . "$tmp/lib.sh"
eval "$(grep -oE '(per|big)=\$\{FCC_CLOUD_PER_MACHINE:-[0-9]+\}' "$bin/fcc-cloud")"
declare -A load=() mem=(); declare -a machines=()
store=$tmp/repo/.git url=$tmp/hub.git account=mine config=$tmp/.claude model=haiku avoid="" sha=s secs=60 idle=1200 life=10800 beat=120
export FCC_CLOUD_ACCOUNT=own
ROOT=$tmp/$mine/.cloud; mkdir -p "$ROOT"
took() { mem_keys "$url" "$1"; learn_mb "$2" "${KEYS[@]}"; }
asks() {
  local id host new
  choice=$(take_test 0 "$1" 2> "$tmp/$mine/places.err") || { echo none; return; }
  read -r id host new <<< "$choice"
  (( ! new )) || echo "session=s" >> "$ROOT/$host/job"
  touch "$ROOT/$host/up"; [[ -n $(get "$id" extra) ]] || touch "$ROOT/$id/begun"
  echo "$host $new $(get "$id" extra)"
}
v="pnpm --filter web exec vitest run src"
E2
places() { bash -c '. "$1" "$2" "$3" "$5"; eval "$4"' "$bin/fcc-cloud" "$tmp/places.sh" "$bin" "$tmp" "$1" "places-$2"; }   # SCRIPT NAME
small='name() { [[ $2 != ?? ]] && echo "$v/$1.test.ts" || echo "bash scripts/small.sh $1"; }'
count() {  # FILE → REPLY: what became of the tests
  REPLY="$(grep -cE '^[^ ]+ [01] $' "$1" || true) run on $(grep -v none "$1" | cut -d' ' -f1 | sort -u | wc -l) machines, $(grep -c ' 1$' "$1" || true) held there, $(grep -c none "$1" || true) without a place"
}
( places "$small"'; sizes=(5800 5700 6100 new 5600 50 6200 6600 5800 20)
  for n in {0..39}; do mb=${sizes[n % 10]}; [[ $mb == new ]] || took "$(name $n $mb)" $mb; done
  for n in {0..39}; do asks "$(name $n ${sizes[n % 10]})"; done' mixed > "$tmp/mixed" ) & mixed=$!
( places 'for mb in 5800 5700 6100 5600 5900 6200 6600 5800 5500 5800; do took "$v/old$mb$RANDOM.test.ts" $mb; done
  for n in {0..39}; do asks "$v/$n.test.ts"; done' new > "$tmp/new" ) & new=$!
wait "$mixed" && wait "$new" || fail "the places could not be counted: $(cat "$tmp"/*/places.err)"
count "$tmp/mixed"; mixed=$REPLY; echo "40 tests, most of them known: $mixed"
count "$tmp/new"; new=$REPLY; echo "40 tests of test files that are new here: $new"
[[ -z $only ]] || exit 0
# Before (185bcac): 35 on 15 machines and 5 without a place; 15 on 15 machines and 25 without a place.
[[ $mixed == "38 run on 15 machines, 2 held there, 0 without a place" ]] || fail "known ones: $(cat "$tmp/mixed")"
[[ $new == "30 run on 15 machines, 10 held there, 0 without a place" ]] || fail "new ones: $(cat "$tmp/new")"
# Eight small ones on a machine, not nine. One that needs a machine for itself shares none and waits on none, nor does any beside it.
( places 'name() { echo "bash scripts/small.sh $1"; }; for n in {1..9}; do took "$(name $n)" 75; done; for n in {1..9}; do asks "$(name $n)"; done' small > "$tmp/small" ) & small=$!
( export FCC_CLOUD_MACHINES=1; places 'took "$v/a.test.ts" 20; FCC_CLOUD_WHOLE=1 asks "$v/b.test.ts"; asks "$v/a.test.ts"; asks "$v/b.test.ts"' whole > "$tmp/whole" ) & whole=$!
( export FCC_CLOUD_MACHINES=1; places 'for n in 1 2 3 4 5; do took "$v/$n.test.ts" 6600; done; for n in 1 2; do asks "$v/$n.test.ts"; done; FCC_CLOUD_WHOLE=1 asks "$v/3.test.ts"
  for n in 3 4 5; do asks "$v/$n.test.ts"; done; avoid=" x"; rm -r "$ROOT"/*-test-*; for n in 1 2 3; do asks "$v/$n.test.ts"; done' full > "$tmp/full" ) & full=$!
wait "$small" && wait "$whole" && wait "$full" || fail "the places of few tests could not be counted"
[[ $(cut -d' ' -f1 "$tmp/small" | uniq -c | awk '{print $1}' | xargs) == "8 1" ]] || fail "small ones: $(cat "$tmp/small")"
[[ $(cut -d' ' -f2- "$tmp/whole" | xargs) == "1 none none" ]] || fail "beside one that needs the whole machine: $(cat "$tmp/whole")"
[[ $(cut -d' ' -f2- "$tmp/full" | tr -s ' \n' ' ') == "1 0 none 0 1 0 1 none 0 0 none " ]] || fail "two more than fit, and none that was held already: $(cat "$tmp/full")"
echo "ok: the fullest machine is filled first, small tests come on top, two more may wait there"

# ── On a machine ──
unshare --mount --net --pid --fork --kill-child --mount-proc true || fail "this test needs unshare: run it as root, for example in a cloud session"
cat > "$tmp/claude" <<'STUB'
#!/usr/bin/env bash
branch=$(git branch --show-current); basename "$branch" >> "$FAKE/briefs"
trap '' HUP
vm=$(mktemp -d "$FAKE/vm.XXXX"); git clone -q --depth 1 -b "$branch" "file://$FAKE/hub.git" "$vm"
(cd "$vm" && setsid bash run.sh > "$vm.said" 2>&1 < /dev/null &)
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
chmod +x "$tmp/claude"
free() { echo "MemAvailable: $(($1 * 1024)) kB" > "$tmp/mem.new"; mv "$tmp/mem.new" "$tmp/mem"; }
soon() { for _ in $(seq 120); do ! eval "$1" || return 0; sleep .2; done; return 1; }
starts() { bash "$bin/fcc-cloud" test "${@:2}" > "$tmp/out.$1" 2> "$tmp/err.$1" & pid=$!; }   # NAME ARGUMENTS
says() { soon "grep -q '$2' '$tmp/err.$1'" || fail "$1 does not say '$2': $(cat "$tmp/err.$1")"; }
learned() { bash -c '. "$1"; mem_keys "$2" "$3"; learn_mb "$4" "${KEYS[0]}"' "$bin/fcc-cloud" "$tmp/lib.sh" "$tmp/hub.git" "$1" "$2"; }
export FCC_CLOUD_MEMINFO=$tmp/mem FCC_CLOUD_MACHINES=1 FCC_CLOUD_TEST_WARM=4 FCC_CLOUD_TEST_WAIT=40
free 15500; big='sleep 50 # pnpm gate'   # planned with 6500 MB, and takes next to nothing
starts first "$big"; first=$pid; says first 'has begun there'
# By the plans a second one fits, but something else has taken memory here: 6500 that the first may still take and 6500 of its own are not free.
free 12000; starts second -t 7 'sleep 2; echo ran # pnpm gate'; second=$pid; says second 'is held there'
# A small one passes it. The held one waits longer than it may run, and than a machine has to answer: it is neither stopped nor taken for dead.
learned 'echo small' 20; starts small 'echo small'; wait "$pid" && grep -qx small "$tmp/out.small" || fail "a small one: $(cat "$tmp/err.small")"
sleep 6; kill -0 "$second" && ! grep -q 'has begun there' "$tmp/err.second" || fail "it did not wait for memory: $(cat "$tmp/err.second")"
free 15500; rc=0; wait "$second" || rc=$?
[[ $rc == 0 && $(cat "$tmp/out.second") == ran && $(wc -l < "$tmp/briefs") == 1 ]] || fail "it did not run once there was memory: $rc $(cat "$tmp/out.second" "$tmp/err.second")"
# Two fill the machine, a third one is held until its caller takes it back: 75 where no other machine may open, else another one.
starts second "$big"; second=$pid; says second 'has begun there'
FCC_CLOUD_TEST_HOLD=3 starts third 'echo third # pnpm gate'; rc=0; wait "$pid" || rc=$?
[[ $rc == 75 ]] && grep -q 'is held there' "$tmp/err.third" && grep -q 'no place now' "$tmp/err.third" && [[ $(wc -l < "$tmp/briefs") == 1 ]] || fail "held too long: $rc $(cat "$tmp/err.third")"
FCC_CLOUD_TEST_HOLD=300 starts fourth 'echo fourth # pnpm gate'; fourth=$pid; says fourth 'is held there'
( export FCC_CLOUD_MACHINES=3; free 12000; kill "$second"; FCC_CLOUD_TEST_HOLD=3 starts fifth 'echo fifth # pnpm gate'; wait "$pid" ) || fail "another machine: $(cat "$tmp/err.fifth")"
[[ $(wc -l < "$tmp/briefs") == 2 && $(cat "$tmp/out.fifth") == fifth ]] || fail "it did not go to another machine: $(cat "$tmp/err.fifth")"
# A place that a test leaves is taken by the one that is held.
free 15500; wait "$fourth" && [[ $(cat "$tmp/out.fourth") == fourth ]] || fail "the held one: $(cat "$tmp/err.fourth")"
kill -0 "$first" && ! grep -q 'for itself' "$tmp"/err.* || fail "a neighbour had to go: $(cat "$tmp/err.first")"
kill "$first"; wait "$first" "$second" 2> /dev/null || true
echo "ok: a test is held on its machine until the memory is free"
