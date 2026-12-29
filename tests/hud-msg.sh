#!/usr/bin/env bash
# What the HUD shows about a message to a worker and about a worker's open question.
set -euo pipefail
export LC_ALL=C.UTF-8
cd "$(dirname "$0")/.."
root=$(mktemp -d); trap 'rm -rf "$root"' EXIT
export HOME=$root FCC_WORKER_DIR=$root/w FCC_HOME=$root FCC_LANG=en NO_COLOR=1 FCC_HUD_FORCE_ALIVE=1 COLUMNS=120
unset FCC_HUD_ALL FCC_HUD_STEPS FCC_HUD_ROWS
w=$FCC_WORKER_DIR

worker() {  # name
  mkdir -p "$w/$1"; printf 'session=s\nname=%s\nkind=task\nmodel=gpt-oss\n' "$1" > "$w/$1/meta"
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"pnpm test"}}]}}' > "$w/$1/out.json"
}
hud() { echo '{"session_id":"s"}' | bin/claude-fcc-hud; }
has() { [[ "$out" == *"$1"* ]] || { printf 'missing: %s\n%s\n' "$1" "$out"; exit 1; }; }
hasnt() { [[ "$out" != *"$1"* ]] || { printf 'unexpected: %s\n%s\n' "$1" "$out"; exit 1; }; }
count() { [[ $(grep -cF -- "$1" <<< "$out") == "$2" ]] || { printf 'not %s times: %s\n%s\n' "$2" "$1" "$out"; exit 1; }; }
now() { date +%s; }
msg() {  # dir, id, state, age in seconds
  printf '{"id":"%s","at":%s,"from":"me","text":"hello","state":"%s"}\n' "$2" $(($(now) - ${4:-0})) "$3" >> "$1/messages"
}
ask() {  # dir, text as JSON string body, seconds left, age
  printf '{"id":"0000000a","at":%s,"text":"%s","until":%s}' $(($(now) - ${4:-0})) "$2" $(($(now) + $3)) > "$1/question"
}
fits() {  # no line wider than the pane, in terminal columns
  python3 -c 'import sys, unicodedata
for line in sys.stdin.read().splitlines():
    n = sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in line if not unicodedata.combining(c))
    if n > int(sys.argv[1]): sys.exit(f"too wide ({n} > {sys.argv[1]}): {line}")' "$1" <<< "$out"
}

worker one
msg "$w/one" 11111111 sent; out=$(hud)
has '✉ sent'; has 'pnpm test'
msg "$w/one" 11111111 arrived; out=$(hud)
has '✓ arrived'; hasnt '✉ sent'
: > "$w/one/messages"; msg "$w/one" 11111111 arrived 61; out=$(hud)
hasnt 'arrived'
msg "$w/one" 22222222 sent 3000; msg "$w/one" 22222222 failed 3000; out=$(hud)
has '✗ not confirmed'  # stays until the next message
msg "$w/one" 33333333 arrived; out=$(hud)
has '✓ arrived'; hasnt 'not confirmed'
out=$(FCC_LANG=hu hud); has '✓ megérkezett'
# Nothing to read, or nothing readable.
for content in '' '{"id":"4","at":1,"sta' 'not json' '[1,2]' '{"id":[1],"state":"failed"}' '{"id":"a","state":{}}'; do
  printf '%s' "$content" > "$w/one/messages"; out=$(hud); hasnt 'arrived'; hasnt 'confirmed'; has 'pnpm test'
  printf '%s' "$content" > "$w/one/question"; out=$(hud); hasnt '❓'; has 'pnpm test'
done
rm "$w/one/messages" "$w/one/question"; mkfifo "$w/one/messages" "$w/one/question"; out=$(timeout 10 bash -c 'echo "{\"session_id\":\"s\"}" | bin/claude-fcc-hud'); has 'pnpm test'
rm "$w/one/messages" "$w/one/question"
# A line of 1 MB before the last message: only the end of the file is read. Half a line after it is skipped.
{ printf '{"id":"9","at":1,"state":"sent","text":"'; head -c 1048576 /dev/zero | tr '\0' x; printf '"}\n'; } > "$w/one/messages"
msg "$w/one" 44444444 failed; printf '{"id":"5","sta' >> "$w/one/messages"; out=$(hud)
has '✗ not confirmed'
# A clock that runs ahead does not keep a mark for ever.
rm "$w/one/messages"; msg "$w/one" 55555555 arrived -3600; out=$(hud)
has '✓ arrived'
touch -d '-2 minutes' "$w/one/messages"; out=$(hud); hasnt 'arrived'
# A question takes the place of the activity and of the mark, with the command once under the block.
msg "$w/one" 66666666 arrived
ask "$w/one" 'Which port should I use?' 300 20; out=$(hud)
has '❓ Which port should I use?'; hasnt 'arrived'; hasnt '▸ running'
has 'answer: fcc-worker answer one "…"'
[[ $(tail -n 1 <<< "$out") == 'answer: fcc-worker answer one "…"' ]]
out=$(FCC_LANG=hu hud); has 'válasz: fcc-worker answer one "…"'
out=$(FCC_HUD_ROWS=3 hud); has '❓ Which port'; has 'answer: fcc-worker answer one'
[[ $(wc -l <<< "$out") -le 3 ]]
ask "$w/one" 'Too late?' -1; out=$(hud); hasnt '❓'; hasnt 'fcc-worker answer'; has '✓ arrived'
# Escape codes and control characters never reach the terminal.
ask "$w/one" 'Red\u001b[31m or\u0007 \u001b]0;title\u0007blue\n\ud800?' 300; out=$(hud)
has '❓ Red or blue ?'
[[ $out != *$'\e'* && $out != *$'\a'* ]]
# Several workers: one row each, the oldest question is answered below, and its row comes first.
for n in two three four five; do worker "$n"; done
ask "$w/one" 'Newer?' 300 5; ask "$w/four" 'Older?' 300 50; msg "$w/two" 77777777 failed; out=$(hud)
has '❓ Older?'; has '❓ Newer?'; has '✗ not confirmed · running pnpm test'
count 'fcc-worker answer' 1; has 'fcc-worker answer four "…"'
[[ $(sed -n 2p <<< "$out") == *four* ]]
out=$(FCC_HUD_ROWS=4 hud); has '❓ Older?'; has 'fcc-worker answer four'
[[ $(wc -l <<< "$out") -le 4 ]]
# Narrow panes and double-width text.
ask "$w/four" '漢字の質問です、どのポートを使いますか。長い長い長い長い長い長い長い長い長い長い長い長い' 300 50
for COLUMNS in 34 60 80 120; do export COLUMNS; out=$(hud); has '❓'; has 'fcc-worker '; fits "$COLUMNS"; done
export COLUMNS=34; out=$(hud); has '❓ 漢字'; has '✗ not'
rm "$w"/{two,three,five}/meta
for COLUMNS in 34 60 120; do export COLUMNS; out=$(hud); has '❓ 漢字'; fits "$COLUMNS"; done
out=$(FCC_HUD_ROWS=4 hud); has '❓'
export COLUMNS=120
# A job that ended shows neither.
msg "$w/one" 88888888 failed; echo 0 > "$w/one/exit"; echo 0 > "$w/four/exit"; out=$(hud)
hasnt '❓'; hasnt 'confirmed'; hasnt 'fcc-worker answer'
rm -r "$w"; mkdir -p "$w"
# A cloud job: its messages and question are in .cloud/ID.
id=1229-101010-shop-ab12
mkdir -p "$w/.server" "$w/.cloud/$id"; touch "$w/.server/.asked"
printf 'script=/x/fcc-cloud\nname=shop\nsession=s\nmodel=sonnet\nstate=running\nsince=%s\nseen=%s\n' "$(now)" "$(now)" > "$w/.server/$id"
msg "$w/.cloud/$id" 99999999 arrived; out=$(hud)
has '✓ arrived · working in the cloud'
ask "$w/.cloud/$id" 'Keep the old name?' 300; out=$(hud)
has '❓ Keep the old name?'; has "fcc-worker answer $id \"…\""; hasnt 'working in the cloud'
sed -i 's/state=running/state=done/' "$w/.server/$id"; out=$(hud)
hasnt '❓'; hasnt 'arrived'
# The pane view of a wave.
worker six; echo "hud_wave=7-$(now)" >> "$w/six/meta"; wave=$(sed -n 's/^hud_wave=//p' "$w/six/meta")
frame() {  # the lines of the pane, then what the detail view says
  FCC_HUD_FOCUS=six bin/claude-fcc-hud --frame "$wave" <<< '{"session_id":"s"}' |
    python3 -c 'import json,sys; d=json.load(sys.stdin); print(*d["lines"], dict(d["card"]["fields"])["Activity"], sep="\n")'
}
ask "$w/six" 'Which one?' 300; out=$(frame)
has '❓ Which one?'; has 'fcc-worker answer six'
rm "$w/six/question"; msg "$w/six" aaaaaaaa failed; out=$(frame)
has '✗ not confirmed · '
# A cloud job far above the usual: from ten finished jobs on, by its time, or by its tokens when it has reported some.
rm -r "$w"; mkdir -p "$w/.server" "$w/.cloud/$id"; touch "$w/.server/.asked"
finished() {  # number: a job that took 100 s and 1000 tokens
  local d; d=$w/.cloud/1228-101010-old-$(printf '%04d' "$1"); mkdir -p "$d"; echo done > "$d/state"; : > "$d/used-a"
  printf 'model=sonnet\naccess=write\nstarted=%s\n' $(($(now) - 100)) > "$d/job"; echo 'USAGE messages=1 output=1000' > "$d/usage"
}
running() {  # seconds at work
  printf 'script=/x/fcc-cloud\nname=shop\nsession=s\nmodel=sonnet\naccess=write\nstate=running\nsince=%s\nseen=%s\n' $(($(now) - $1)) "$(now)" > "$w/.server/$id"
}
for i in 1 2 3 4 5 6 7 8 9; do finished "$i"; done
running 1000; out=$(hud); has 'working in the cloud'; hasnt 'usual'
finished 10; out=$(hud); hasnt 'usual'  # the medians are kept for ten minutes
rm "$w/.cloud/.usual"; out=$(hud); has '× the usual time · working in the cloud'
out=$(FCC_LANG=hu hud); has '× a szokásos idő'
running 150; out=$(hud); hasnt 'usual'
running 1000; echo 'USAGE messages=1 output=4000' > "$w/.cloud/$id/usage"; out=$(hud); hasnt 'usual'
echo 'USAGE messages=1 output=2000' >> "$w/.cloud/$id/usage"; out=$(hud); has '6× the usual tokens'
sed -i 's/access=write/access=read/' "$w/.server/$id"; out=$(hud); hasnt 'usual'
echo 'HUD message checks passed'
