#!/usr/bin/env bash
# The page of a swarm shows its pull request and keeps up with it. haszno, gh and claude are fakes.
set -euo pipefail
here=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp/fake:$(getconf PATH)" HOME=$tmp FCC_GALLERY_DIR="$tmp/store" FCC_WORKER_DIR="$tmp/jobs" FCC_LANG=en FAKE=$tmp TMPDIR=$tmp
export FCC_ASKS=0 FCC_SESSION_ID=owner FCC_CLAUDE_BIN="$tmp/fake/claude"
unset FCC_HOME FCC_BIN_DIR FREESWARM_BIN CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID
fail() { echo "FAIL: $*"; cat "$tmp/out" "$tmp/err" 2>/dev/null; exit 1; }
mkdir -p "$tmp/fake" "$tmp/jobs"
cat > "$tmp/fake/haszno" <<'SH'
#!/bin/sh
[ "$2" = get ] && [ -e "$FAKE/refuses" ] && { cat "$FAKE/refuses" >&2; exit 1; }
if [ "$2" = get ]; then [ -e "$FAKE/sent.json" ] && echo '{"revision":3}' || exit 1
else echo put >> "$FAKE/puts"; for last in "$@"; do case $last in @*) cp "${last#@}" "$FAKE/sent.json";; esac; done; echo '{"url":"https://haszno.com/app/sajat-oldalak?ownPage=x"}'; fi
SH
cat > "$tmp/fake/gh" <<'SH'
#!/bin/sh
echo "$*" >> "$FAKE/gh.log"
[ -e "$FAKE/pulls.json" ] && cat "$FAKE/pulls.json" || exit 1
SH
cat > "$tmp/fake/claude" <<'SH'
#!/bin/sh
cat > /dev/null; echo '1: The basket is <i>nicer</i> and easier to use now.'
SH
printf '#!/bin/sh\ntouch "$FAKE/shown"\n' > "$tmp/fake/ego-browser"
chmod +x "$tmp"/fake/*
git init -q -b feat/basket "$tmp/tree"; git -C "$tmp/tree" remote add origin git@github.com:acme/shop.git
git -C "$tmp/tree" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m start
id=0101-000001-basket; mkdir -p "$tmp/jobs/$id"
printf 'name=basket\nmodel=claude\nsession=owner\ndir=%s\n' "$tmp/tree" > "$tmp/jobs/$id/meta"
echo 'Make the basket nicer' > "$tmp/jobs/$id/prompt.txt"; echo 0 > "$tmp/jobs/$id/exit"
python3 - > "$tmp/jobs/$id/out.json" <<'PY'
import json
print(json.dumps({"is_error": False, "result": "Blue basket.\n\nCHECKS:\n- unit tests: exit 0\n- lint: exit 1\n\nDECISIONS:\n- blue\n\nASSUMPTIONS:\n- a phone\n\nLOAD (made up):\n- none\n\nNot tested: the <u>phone</u>."}))
PY
pull() {  # STATE GATE MERGEABLE
  printf '[{"number":7,"title":"Nicer <b>basket</b>","url":"https://evil.example/","state":"%s","isDraft":false,"mergeable":"%s","reviewDecision":"","statusCheckRollup":[{"context":"shop/gate","state":"%s"},{"name":"lint","conclusion":"FAILURE"}],"additions":12,"deletions":3,"changedFiles":2,"headRefName":"feat/basket","baseRefName":"main"}]' "$1" "$3" "$2" > "$tmp/pulls.json"
}
holds() { python3 - "$tmp/sent.json" "$@" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))["html"]
for word in sys.argv[2:]:
    assert (word[1:] not in h) if word[0] == "!" else (word in h), word
PY
}
puts() { wc -l < "$tmp/puts"; }

echo '[]' > "$tmp/pulls.json"
"$here/fcc-swarm-page" --no-show "$id" > "$tmp/out" 2> "$tmp/err" || fail "a page without a pull request"
holds 'No pull request yet' 'https://github.com/acme/shop/pulls?q=is%3Apr+head%3Afeat%2Fbasket' || fail "what it says without one"
holds 'The basket is &lt;i&gt;nicer' '!<i>nicer' '1 green · 1 failed' 'A check did not pass' 'Not checked or unsure' '&lt;u&gt;phone' '!<u>phone' || fail "the answer"
python3 - "$tmp/sent.json" <<'PY' || fail "one heading for one kind"
import json, sys
h = json.load(open(sys.argv[1]))["html"]
assert h.count("Decisions and assumptions") == 1 and h.count("made up") == 1 and "<li>blue</li><li>a phone</li>" in h
PY
grep -q -- '--repo acme/shop --head feat/basket' "$tmp/gh.log" || fail "asked about something else"

pull OPEN PENDING MERGEABLE
"$here/fcc-swarm-page" --refresh > "$tmp/out" 2> "$tmp/err" || fail "refresh"
holds 'Checks are running' 'href="https://github.com/acme/shop/pull/7"' 'Nicer &lt;b&gt;basket' '!evil.example' '2 files, +12 −3 lines' || fail "the pull request that came later"
[[ $(puts) == 2 ]] || fail "one new version"
"$here/fcc-swarm-page" --refresh; [[ $(puts) == 2 ]] || fail "nothing moved, and yet a new version"

pull OPEN SUCCESS UNKNOWN; "$here/fcc-swarm-page" --refresh; [[ $(puts) == 2 ]] || fail "GitHub does not know yet"
mv "$tmp/pulls.json" "$tmp/kept"; "$here/fcc-swarm-page" --refresh; [[ $(puts) == 2 ]] || fail "GitHub gave no answer"
mv "$tmp/kept" "$tmp/pulls.json"
pull OPEN SUCCESS MERGEABLE; "$here/fcc-swarm-page" --refresh; holds 'Ready to merge' 'Your call: the change can be merged' 'data-pull href="https://github.com/acme/shop/pull/7"' || fail "the gate alone decides"
pull OPEN FAILURE MERGEABLE; "$here/fcc-swarm-page" --refresh; holds 'A check failed' 'The change is stuck: a check did not pass' '!Your call' || fail "a red gate"
pull OPEN SUCCESS CONFLICTING; "$here/fcc-swarm-page" --refresh; holds 'Conflict' || fail "a conflict"

rm -rf "$tmp/tree" "$tmp/jobs/$id"   # the folder and the worker are long gone when it is merged
pull MERGED SUCCESS UNKNOWN; "$here/fcc-swarm-page" --refresh; holds '>Merged</span>' 'Blue basket.' || fail "merged"
before=$(wc -l < "$tmp/gh.log"); "$here/fcc-swarm-page" --refresh
[[ $(wc -l < "$tmp/gh.log") == "$before" && $(puts) == 6 ]] || fail "a merged one is asked about for ever"
[[ ! -e $tmp/shown ]] || fail "a refresh opened the browser"

# A renewal never takes away what the page had, and a window of somebody else does not get the page.
note() { python3 - "$tmp/.fcc/workers/.asks/pages.json" "$tmp/jobs/.asks/pages.json" "$@" <<'PY'
import json, os, sys
path = next(p for p in sys.argv[1:3] if os.path.exists(p)); d = json.load(open(path)); page = next(iter(d.values()))
if len(sys.argv) > 4: page[sys.argv[3]] = json.loads(sys.argv[4]); json.dump(d, open(path, "w"))
else: print(json.dumps(page.get(sys.argv[3])))
PY
}
note pulls '[["acme/shop", 7, "open", 0, 0]]'; note pictures 2; before=$(puts)
FCC_SESSION_ID=stranger "$here/fcc-swarm-page" --refresh; [[ $(puts) == "$before" ]] || fail "a page lost its pictures"
note pictures 0; "$here/fcc-swarm-page" --refresh; [[ $(puts) == "$before" ]] || fail "tried again at once"
note tried null; FCC_SESSION_ID=stranger "$here/fcc-swarm-page" --refresh
[[ $(puts) == $((before + 1)) && $(note session) == '"owner"' && $(note tried) == null ]] || fail "renewed, for its own window"

# A page the owner deleted stays deleted; a Haszno that does not answer is no deleted page.
note pulls '[["acme/shop", 7, "open", 0, 0]]'; before=$(puts)
echo '{"error":"down","status":503}' > "$tmp/refuses"; "$here/fcc-swarm-page" --refresh
[[ $(puts) == "$before" && $(note session) == '"owner"' && $(note tried) == null ]] || fail "forgot a page that could not be asked about"
echo '{"error":"no such page","status":404}' > "$tmp/refuses"; "$here/fcc-swarm-page" --refresh
[[ $(puts) == "$before" && $(note tried) != null ]] || fail "a deleted page came back"
rm "$tmp/refuses"; note tried null; "$here/fcc-swarm-page" --refresh
[[ $(puts) == $((before + 1)) ]] || fail "it is there again, and yet not renewed"
echo "ok: the pull request on the page, and it keeps up"
