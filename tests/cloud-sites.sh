#!/usr/bin/env bash
# The sites a cloud task names are on the allowed list before the swarm starts.
# The browser, Claude and GitHub are fakes: no network, no account.
set -euo pipefail
export FCC_CLOUD_CREW=1   # a session for each job; those that share a machine: cloud-crew.sh
OLD_PATH=$PATH
bin=$(realpath "$(dirname "$0")/../bin") worker=$(realpath "$(dirname "$0")/../bin/fcc-worker")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp" 2>/dev/null || { sleep 2; rm -rf -- "$tmp"; }' EXIT   # a job that is just being looked at may still write
export FCC_GALLERY=off; unset FCC_GALLERY_DIR FCC_HOME FCC_CLOUD_SITES
export PATH="$tmp/bin:$(getconf PATH)" HOME=$tmp FCC_WORKER_DIR="$tmp/jobs" FCC_BIN_DIR="$bin" FCC_SESSION_ID=test FCC_SERVER_POLL=0 FCC_LANG=en FCC_SITES_DNS=off
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_CLAUDE_BIN="$tmp/bin/claude" FCC_CLOUD_ANY_REMOTE=1 FCC_CLOUD_PUMP=1 FAKE=$tmp
unset CLAUDE_CONFIG_DIR TMUX TMUX_PANE FCC_CLOUD_MODEL FCC_CLOUD_MAX CODEX_THREAD_ID
mkdir -p "$tmp/bin" "$tmp/jobs/.cloud/old" "$tmp/.fcc"; echo 9 > "$tmp/jobs/.cloud/.max"
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
echo session=session_01Known > "$tmp/jobs/.cloud/old/job"
fail() { echo "FAIL: $*"; exit 1; }
copy=$tmp/.fcc/cloud-sites.txt sites=$bin/fcc-sites
git init -q --bare "$tmp/hub.git"
repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; git remote add origin "$tmp/hub.git"; git push -q origin main
printf '{"hasCompletedOnboarding":true,"oauthAccount":{"accountUuid":"a"},"projects":{"%s":{"hasTrustDialogAccepted":true}}}' "$repo" > "$tmp/.claude.json"
cat > "$tmp/bin/claude" <<'STUB'
#!/usr/bin/env bash
[ -t 1 ] || exit 1
echo started >> "$FAKE/started"
echo "View: https://claude.ai/code/session_01Fake$RANDOM?from=cli"
STUB
# The page: its list is the file `live`. It takes what the script was given, as the real one would.
cat > "$tmp/bin/ego-browser" <<'STUB'
#!/usr/bin/env python3
import json, os, re, sys
fake = os.environ["FAKE"]; script = sys.stdin.read()
data = json.loads(re.search(r"^const \{ add, drop, copy, sessions \} = (.*)$", script, re.M)[1])
open(fake + "/calls", "a").write(json.dumps(data) + "\n")
if os.path.exists(fake + "/half"):   # saved, and then nothing could be read back
    print('FCC-SITES {"ok": false, "saved": true, "error": "could not be read back"}'); sys.exit()
if os.path.exists(fake + "/refuse"):   # the names of claude.ai itself have become more
    os.remove(fake + "/refuse"); print('FCC-SITES {"ok": false, "saved": false, "error": "too large. Remove at least 5 bytes of it"}'); sys.exit()
if os.path.exists(fake + "/signed-out"):
    print('noise\nFCC-SITES {"ok": false, "error": "not signed in"}'); sys.exit()
live = [n for n in open(fake + "/live").read().split() if n not in data["drop"]]; new = [n for n in data["add"] if n not in live]
open(fake + "/live", "w").write("\n".join(live + new))
print("noise\nFCC-SITES " + json.dumps({"ok": True, "session": data["sessions"][0], "list": live + new, "added": new}))
STUB
chmod +x "$tmp/bin/claude" "$tmp/bin/ego-browser"
printf 'a.com\nb.org\n*.wild.net\n' | tee "$copy" > "$tmp/live"
calls() { [ ! -e "$tmp/calls" ] || wc -l < "$tmp/calls"; }
row() { printf 'cloud | look | %s | read | %s\n' "$repo" "$1" > "$tmp/tasks"; }
swarm() { "$worker" swarm -f "$tmp/tasks" -t 1200 > "$tmp/out" 2>&1; }

# Known names, a parent wildcard, GitHub: the browser is not opened.
"$sites" check a.com x.wild.net api.github.com > /dev/null || fail "known sites are missing"
! "$sites" check wild.net > /dev/null || fail "a wildcard covers its own name"
row 'read it. SITES: a.com, x.wild.net. Then https://b.org/page?x=1'
swarm || fail "start: $(cat "$tmp/out")"
[ -z "$(calls)" ] || fail "the browser was opened for nothing"

# Missing ones: named inline. Prose, private and odd names stay out; one that is only in an address is told, not added.
row 'SITES: new.com, `www.Two.org`, 10.0.0.1, *.all.com, box.local and three.net. Write it. See https://four.io/x), http://localhost:3000 http://192.168.1.1/ https://user@evil.com/ https://$HOST.io/ https://h1.io, https://h2.io.'
swarm || fail "start: $(cat "$tmp/out")"
[ "$(calls)" = 1 ] || fail "one visit to the browser"
python3 - "$tmp/calls" <<'PY' || fail "what was added: $(cat "$tmp/calls")"
import json, sys
d = json.loads(open(sys.argv[1]).read())
assert d.pop("sessions")[-1] == "session_01Known"
assert d == {"add": ["new.com", "www.two.org", "three.net"], "drop": [], "copy": ["a.com", "b.org", "*.wild.net"]} or sys.exit(1)
PY
[ "$(tr '\n' ' ' < "$copy")" = "a.com b.org *.wild.net new.com www.two.org three.net " ] || fail "the copy: $(cat "$copy")"
grep -q "SITES: four.io, h1.io, h2.io" "$tmp/out" || fail "no word about the addresses: $(cat "$tmp/out")"
swarm || fail "again"; [ "$(calls)" = 1 ] || fail "the second time needs no browser"

# Without a sign-in: a SITES: name stops its row before any worker, an address does not.
touch "$tmp/signed-out"; before=$(ls "$tmp/jobs" | wc -l)
row 'SITES: later.com'
! swarm || fail "started without its site"
grep -q 'later.com' "$tmp/out" && [ "$(ls "$tmp/jobs" | wc -l)" = "$before" ] || fail "a worker was made: $(cat "$tmp/out")"
! grep -q later.com "$copy" || fail "the copy claims a site that was not added"
# Only the row that names it stays behind; the others start, and the end code still tells it.
printf 'cloud | %s | %s | read | %s\n' blocked "$repo" 'SITES: later.com' free "$repo" 'SITES: a.com' plain "$repo" 'read the file' > "$tmp/tasks"
! swarm || fail "a row that did not start is no success"
grep -q '^cloud blocked FAILED-TO-START' "$tmp/out" && grep -qE '^cloud +free +[0-9]' "$tmp/out" && grep -qE '^cloud +plain +[0-9]' "$tmp/out" ||
  fail "one blocked site held back the others: $(cat "$tmp/out")"
# The check itself broke and no row is to blame: nothing starts.
mv "$tmp/.fcc/cloud-sites.lock" "$tmp/lock"; mkdir "$tmp/.fcc/cloud-sites.lock"; before=$(ls "$tmp/jobs" | wc -l)
printf 'cloud | %s | %s | read | %s\n' one "$repo" 'SITES: a.com' two "$repo" 'read the file' > "$tmp/tasks"
! swarm || fail "started after a broken check"
grep -q 'nothing was started' "$tmp/out" && [ "$(ls "$tmp/jobs" | wc -l)" = "$before" ] || fail "a worker after a broken check: $(cat "$tmp/out")"
rmdir "$tmp/.fcc/cloud-sites.lock"; mv "$tmp/lock" "$tmp/.fcc/cloud-sites.lock"
row 'SITES: later.com'; FCC_CLOUD_SITES=off swarm || fail "the switch"
row 'see https://later.com/x'; swarm || fail "an address stopped the swarm: $(cat "$tmp/out")"
grep -q 'SITES: later.com' "$tmp/out" || fail "no warning"
seq -f 'https://n%g.com' 100 | "$sites" _swarm 2> /dev/null || fail "many addresses stopped it"

# Two at once add one after the other and lose nothing.
rm "$tmp/signed-out"
"$sites" add p1.com 2> /dev/null & "$sites" add p2.com 2> /dev/null & wait
"$sites" check p1.com p2.com new.com > /dev/null || fail "lost: $(cat "$copy")"

# A name that does not exist is not put on the list, and does not stop the swarm.
n=$(calls)
FCC_SITES_DNS=on "$sites" add no-such-name-fcc.invalidtld 2> "$tmp/out" || fail "a wrong name stopped it"
[ "$(calls)" = "$n" ] && grep -q 'not added' "$tmp/out" || fail "a name that does not exist"
! "$sites" add '*.com' 2> /dev/null || fail "a wildcard"
seq -f 'n%g.com' 100 | xargs "$sites" add 2> /dev/null && fail "a hundred at once"

# A full list: the name asked for longest ago makes room; not a kept one, nor what a job that waits has named. It comes back when it is named.
(
  export FCC_HOME=$tmp/full FCC_WORKER_DIR=$tmp/full/workers; mkdir -p "$FCC_HOME/workers/.cloud/w"
  printf 'session=session_01Known\n' > "$FCC_HOME/workers/.cloud/w/job"; echo 'SITES: busy.com' > "$FCC_HOME/workers/.cloud/w/task"
  printf 'own.com\n*.own.com\nbusy.com\nold.com\nnewer.com\n' | tee "$FCC_HOME/cloud-sites.txt" > "$tmp/live"; echo own.com > "$FCC_HOME/cloud-sites.keep"
  export FCC_SITES_BYTES=$(( $(tr '\n' ' ' < "$tmp/live" | wc -c) - 1 ))
  "$sites" add newer.com 2> /dev/null
  "$sites" add in.com 2> "$tmp/out" || fail "a full list: $(cat "$tmp/out")"
  [ "$(tr '\n' ' ' < "$FCC_HOME/cloud-sites.txt")" = "own.com *.own.com busy.com newer.com in.com " ] || fail "who left: $(cat "$FCC_HOME/cloud-sites.txt")"
  grep -q 'left it.*: old.com$' "$tmp/out" && grep -q '"old.com"' "$FCC_HOME/cloud-sites-all.json" || fail "nobody is told, or it is forgotten"
  "$sites" add old.com 2> /dev/null; "$sites" check old.com x.own.com busy.com in.com > /dev/null || fail "it did not come back"
  ! "$sites" check newer.com > /dev/null || fail "the oldest left is newer.com"
  before=$(cat "$tmp/live"); ! "$sites" add "$(printf 'long%.0s' $(seq 12)).com" 2> "$tmp/out" || fail "more than there is room for"
  grep -q 'the list is full' "$tmp/out" && [ "$(cat "$tmp/live")" = "$before" ] || fail "it changed the list: $(cat "$tmp/out")"
  # A kept wildcard, a kept name behind a wildcard, and what a task has only in an address stay.
  fill() { rm -f "$FCC_HOME/cloud-sites-all.json"; printf '%s\n' "$@" | tee "$FCC_HOME/cloud-sites.txt" > "$tmp/live"; FCC_SITES_BYTES=$(( $(tr '\n' ' ' < "$tmp/live" | wc -c) - 1 )); }
  printf '*.Kept.com\nwww.deep.org\n' > "$FCC_HOME/cloud-sites.keep"; fill leaves.com url.com '*.deep.org' '*.kept.com'
  echo 'SITES: fresh.com see https://url.com/x' | "$sites" _swarm 2> /dev/null || fail "a swarm on a full list"
  [ "$(tr '\n' ' ' < "$FCC_HOME/cloud-sites.txt")" = "url.com *.deep.org *.kept.com fresh.com " ] || fail "who was kept: $(cat "$FCC_HOME/cloud-sites.txt")"
  # claude.ai wants it shorter: more leave, and it is tried once more.
  fill one.com two.com six.com; touch "$tmp/refuse"; "$sites" add ten.com 2> "$tmp/out" || fail "no second try: $(cat "$tmp/out")"
  [ "$(tr '\n' ' ' < "$FCC_HOME/cloud-sites.txt")" = "one.com ten.com " ] || fail "after the second try: $(cat "$FCC_HOME/cloud-sites.txt")"
  # Saved, but not read back: what was to leave no longer counts as allowed.
  fill one.com two.com; touch "$tmp/half"; ! "$sites" add ten.com 2> /dev/null || fail "not read back, and yet good"; rm "$tmp/half"
  "$sites" check one.com > /dev/null && ! "$sites" check two.com > /dev/null || fail "the copy after a half save: $(cat "$FCC_HOME/cloud-sites.txt")"
  # A damaged full list is set aside, not written over.
  echo '{' > "$FCC_HOME/cloud-sites-all.json"; "$sites" add one.com 2> /dev/null; [ -s "$FCC_HOME/cloud-sites-all.json.broken" ] || fail "the damaged list is gone"
)
cp "$copy" "$tmp/live"

# A text for `add` counts like a row: an address in it is not added.
n=$(calls); echo 'see https://quoted.com/x' | "$sites" add 2> /dev/null || fail "add with a text"
[ "$(calls)" = "$n" ] && ! grep -q quoted.com "$copy" || fail "add took an address from a text"

# A task that reads the web without naming its sites is told so; one that names them, or does not read the web, is not.
row 'Search the web for prices and cite your sources.'; swarm || fail "a warning stopped it"
grep -q 'look reads the web but has no line SITES' "$tmp/out" || fail "no word about the missing line: $(cat "$tmp/out")"
row 'Search the web. SITES: a.com'; swarm; ! grep -q 'no line SITES' "$tmp/out" || fail "told although it names them"
row 'Rename the file.'; swarm; ! grep -q 'no line SITES' "$tmp/out" || fail "told although it reads no web"

# A long task that writes gets a hint and still starts; one that only reads does not.
long=$(printf 'word %.0s' $(seq 1300))
printf 'cloud | big | %s | write | %s\n' "$repo" "$long" > "$tmp/tasks"; swarm || fail "a long task did not start: $(cat "$tmp/out")"
grep -q 'the task big is long' "$tmp/out" || fail "no hint for a long task: $(cat "$tmp/out")"
row "$long"; swarm; ! grep -q 'is long' "$tmp/out" || fail "a hint for a task that only reads"

# What a finished worker could not open is named, without the ones that are allowed by now.
job=$(basename "$(ls -td "$tmp"/jobs/.cloud/*-look-* | head -1)"); store=$(sed -n 's/^store=//p' "$tmp/jobs/.cloud/$job/job")
answer=$(printf 'done\n\nBLOCKED: a.com\nBLOCKED: 10.0.0.1\nBLOCKED: example.com\nBLOCKED: stopped.org\nBLOCKED: not a site\n' | git --git-dir="$store" commit-tree "$(git rev-parse 'main^{tree}')" -p "$(git rev-parse main)")
git --git-dir="$store" update-ref "refs/fcc-cloud/$job" "$answer"
"$bin/fcc-cloud" blocked "$job" > "$tmp/out" || fail "blocked: exit $?"
[ "$(cat "$tmp/out")" = "blocked sites, look at them and allow those that the work needs: fcc-worker sites add stopped.org" ] || fail "the blocked site is not named: $(cat "$tmp/out")"
echo done > "$tmp/jobs/.cloud/$job/state"; "$worker" result "$job" > "$tmp/out" 2>&1 || true
[ "$(grep -c 'sites add stopped.org$' "$tmp/out")" = 1 ] || fail "result does not name it once: $(cat "$tmp/out")"

# The reason why claude.ai refused the list is kept, whatever the answer looks like, and the page still gets its answer.
python3 - "$sites" > "$tmp/wrap.mjs" <<'PY'
import re, sys
print("const window = globalThis;")
print("const wrap =" + re.search(r"page\.evaluate\((\(\) => \{\n\s+const send.*?\n    \})\)", open(sys.argv[1]).read(), re.S)[1])
print("""for (const [body, want] of [['{"error":{"message":"too long"}}', 'too long'], ['{"detail":"x"}', 'HTTP 400'], ['{"error":"x"}', 'HTTP 400'], ['<html>', 'HTTP 400']]) {
  window.fetch = async () => Object.defineProperty(new Response(body, { status: 400 }), 'url', { value: 'https://claude.ai/v1/environments/e' })
  window.fccRefused = ''; wrap()
  const r = await window.fetch('x')
  if (r.status !== 400 || window.fccRefused !== want) throw new Error(body + ' gave ' + window.fccRefused)
}""")
PY
if PATH=$OLD_PATH command -v node > /dev/null; then PATH=$OLD_PATH node "$tmp/wrap.mjs" || fail "the reason of a refusal"; fi

# Rows that are not in the cloud ask nothing.
printf 'SITES: elsewhere.com' | FCC_CLOUD_SITES=off "$sites" _swarm || fail "off"
# An installed copy has the helper too.
grep -qw fcc-sites "$bin/../scripts/commands.sh" || fail "not installed"
echo "ok: cloud sites"
