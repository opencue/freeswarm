#!/usr/bin/env bash
# fcc-swarm-page: a swarm becomes one page with its own link. haszno, ego-browser and the workers are fakes.
set -euo pipefail
here=$(realpath "$(dirname "$0")/../bin")
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export PATH="$tmp/fake:$(getconf PATH)" HOME=$tmp FCC_GALLERY_DIR="$tmp/store" FCC_WORKER_DIR="$tmp/jobs" FCC_LANG=en FAKE=$tmp TMPDIR=$tmp
export FCC_ASKS=0 FCC_SWARM_PAGE_POLL=0.2 FCC_SESSION_ID=owner FCC_CLAUDE_BIN="$tmp/fake/claude"
unset FCC_HOME FCC_BIN_DIR FREESWARM_BIN CLAUDE_CODE_SESSION_ID CODEX_THREAD_ID
fail() { echo "FAIL: $*"; cat "$tmp/out" "$tmp/err" 2>/dev/null; exit 1; }
mkdir -p "$tmp/fake" "$tmp/jobs"
cat > "$tmp/fake/haszno" <<'SH'
#!/bin/sh
echo "$*" >> "$FAKE/haszno.log"
[ ! -e "$FAKE/haszno.fail" ] || { echo 'no login' >&2; exit 1; }
if [ "$2" = get ]; then [ -e "$FAKE/sent.json" ] && echo '{"revision":3}' || exit 1
else for last in "$@"; do case $last in @*)
  [ ! -e "$FAKE/sent.json" ] || grep -q '"revision"' "${last#@}" || { echo '{"error":"changed","status":409}' >&2; exit 1; }
  cp "${last#@}" "$FAKE/sent.json";; esac; done; echo '{"url":"https://haszno.com/app/sajat-oldalak?ownPage=x"}'; fi
SH
cat > "$tmp/fake/ego-browser" <<'SH'
#!/bin/sh
cat > "$FAKE/ego.js"
echo 'FCC_SWARM_PAGE {"space": 7, "name": "Haszno Artifactok", "tab": "T1", "url": "https://haszno.com/app/sajat-oldalak?ownPage=x"}'
SH
cat > "$tmp/fake/claude" <<'SH'
#!/bin/sh
cat > "$FAKE/asked"; echo x >> "$FAKE/claude.log"
[ -e "$FAKE/says" ] && cat "$FAKE/says" || exit 1
SH
chmod +x "$tmp"/fake/*
job() {  # ID TASK ANSWER [EXIT]
  mkdir -p "$tmp/jobs/$1"
  printf 'name=%s\nmodel=claude\nsession=owner\n' "${1#*-*-}" > "$tmp/jobs/$1/meta"
  printf '[swarm rules]\n- a rule nobody needs to read\n  and its second line\n\n%s' "$2" > "$tmp/jobs/$1/prompt.txt"
  python3 -c 'import json,sys; print(json.dumps({"result": sys.argv[1], "is_error": False}))' "$3" > "$tmp/jobs/$1/out.json"
  [[ -z ${4:-} ]] || echo "$4" > "$tmp/jobs/$1/exit"
}
job 0101-000001-one 'Make the <b>button</b> blue' 'It is blue. Key sk-ant-api03-abcdefghij0123456789, mail anna@example.com, PASSWORD=hunter2hunter2, skeleton-loading-state-is-fine' 0
job 0101-000002-two 'Look at the door' 'It is shut.' 1
"$here/fcc-swarm-page" 0101-000002-two 0101-000001-one > "$tmp/out" 2> "$tmp/err" || fail "no page"
grep -qx 'https://haszno.com/app/sajat-oldalak?ownPage=x' "$tmp/out" || fail "no link"
python3 - "$tmp/sent.json" <<'PY' || fail "what the page says"
import json, sys
d = json.load(open(sys.argv[1])); h = d["html"]
assert h.index("It is blue.") < h.index("It is shut.")
assert "revision" not in d and d["title"] == "Swarm: two, one", d["title"]
for word in ("It is blue.", "It is shut.", "Look at the door", "1 of 2 tasks are done", "skeleton-loading-state-is-fine", "&lt;b&gt;button"): assert word in h, word
for word in ("abcdefghij0123456789", "anna@example.com", "hunter2", "a rule nobody", "its second line", "<b>button"): assert word not in h, word
PY
! grep -q " get " "$tmp/haszno.log" || fail "asked for a page that is new"
grep -q 'ownPage=x' "$tmp/ego.js" || fail "not shown in ego-browser"
"$here/fcc-swarm-page" 0101-000002-two 0101-000001-one > "$tmp/out" 2> "$tmp/err" || fail "second time"
python3 -c 'import json,sys; h = json.load(open(sys.argv[1]))["html"]; assert h.index("It is blue.") < h.index("It is shut.")' "$tmp/sent.json" || fail "the same command turned the order round"
"$here/fcc-swarm-page" 0101-000001-one 0101-000002-two > "$tmp/out" 2> "$tmp/err" || fail "in another order"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["revision"] == 3' "$tmp/sent.json" || fail "not a new version"
[[ $(grep -o 'raj-[0-9a-f]*' "$tmp/haszno.log" | sort -u | wc -l) == 1 ]] || fail "another order made another page"
grep -q '"T1"' "$tmp/ego.js" || fail "does not look for its tab"
touch "$tmp/haszno.fail"
! "$here/fcc-swarm-page" 0101-000001-one > "$tmp/out" 2> "$tmp/err" || fail "a refused page is no success"
grep -q 'no login' "$tmp/err" || fail "why it was refused"
rm "$tmp/haszno.fail"
python3 - "$here/fcc-swarm-page" <<'PY' || fail "a secret stays readable, or a plain word does not"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("p", sys.argv[1]); p = importlib.util.module_from_spec(importlib.util.spec_from_loader("p", load)); load.exec_module(p)
for text in ("api_token: Bearer QQabcdef0123456", "AWS_SECRET_ACCESS_KEY=QQalrXUtnFEMI", "SECRET_KEY=QQcretvalue", "HASZNO_BASIC=owner:QQp3rsecret", "a Bearer QQabcdef0123456",
             "Authorization: Basic QQ3duZXI6c2VjcmV0", "--password QQp3rsecret", "ghr_QQ34567890abcdefgh", "hf_QQ34567890abcdefgh", "sbp_QQ34567890abcdefgh",
             '"password": "QQhunter2"', "https://me:QQpass@host/x", "eyJQQciOiJIUzI1NiJ9.eyJzdWIiOiIx.QQabc",
             "redis://:QQsecret1@host", "**Password:** QQhunter2", "| password | QQhunter2 |", "password=abc,QQdefghij", "DB_PASSWORD=ab;QQword123456", 'password: "QQab def ghi"',
             "pwd=QQ12345678", "Cookie: session=QQabc123", "secret key: QQabcdef", "a jelszava: QQabcdef", "password is QQhunter2", "run8 --password=QQhunter2"):
    assert "QQ" not in p.black_out(text), (text, p.black_out(text))
import os
os.makedirs(os.path.join(p.G.workers_root(), ".cloud", "b"), exist_ok=True)
open(os.path.join(p.G.workers_root(), ".cloud", "b", "why"), "w").write("did not start\nmore")
assert p.over({"a": "done", "c": "done"}) == "The swarm is over, all 2 jobs are done", p.over({"a": "done", "c": "done"})
assert p.over({"a": "done", "b": "lost"}) == "The swarm is over: 1 of 2 jobs are done (b: lost, did not start)", p.over({"a": "done", "b": "lost"})
assert p.over({"b": "failed"}) == "The worker ended without finishing (b: failed, did not start)", p.over({"b": "failed"})
assert p.over({"a": "done"}) == "The worker is done"
open(os.path.join(p.G.workers_root(), ".cloud", "b", "why"), "w").write("git: https://me:QQpass@host/x refused, to\x01ken=QQabcdef0123456")
assert "QQ" not in p.over({"b": "failed"}), p.over({"b": "failed"})
open(os.path.join(p.G.workers_root(), ".cloud", "b", "why"), "w").write("git: https://me:QQ" + "x" * 2000 + "@host/x")
assert "QQ" not in p.over({"b": "failed"}), p.over({"b": "failed"})
for text in ("the token is read once", "a secret page for the owner", "skeleton-loading-state-is-fine", "basic information about", "haszno_market_prices"):
    assert p.black_out(text) == text, p.black_out(text)
import time
for text in ("secret", "secret_", "secret ", "a", "-", "ab12", "a@", "a.", "sk-", "eyJ", "://a:", "basic ", "password:", "-----BEGIN ", " ", "|", "token=\""):
    start = time.monotonic(); p.black_out((text * p.TEXT_READ)[:p.TEXT_READ]); took = time.monotonic() - start
    assert took < 3, (text, took)
PY
echo "ok: one page, its own link, a new version, no secrets"

# It waits for a worker that still runs.
job 0101-000003-slow 'Wait' 'Late answer'; sleep 60 & echo $! > "$tmp/jobs/0101-000003-slow/pid"; sleeper=$!
( sleep 1.5; echo 0 > "$tmp/jobs/0101-000003-slow/exit"; touch "$tmp/ended" ) &
"$here/fcc-swarm-page" --no-show 0101-000003-slow > "$tmp/out" 2> "$tmp/err" || fail "waiting"
kill "$sleeper"; [[ -e $tmp/ended ]] || fail "did not wait"
! "$here/fcc-swarm-page" --no-wait 0101-999999-none > "$tmp/out" 2> "$tmp/err" || fail "a page of nothing"
[[ $("$here/fcc-worker" page auto) == off && $("$here/fcc-worker" page auto on) == on && $("$here/fcc-worker" page auto) == on && $("$here/fcc-worker" page auto off) == off ]] || fail "the switch"

# The title in words: asked once, without a secret in the question; anything that is no title leaves the names.
job 0101-000004-a 'Paint the door, token=QQhunter2hunter2' 'Red.' 0; job 0101-000005-b 'Paint the wall' 'Red.' 0
two=(0101-000004-a 0101-000005-b)
printf 'Sure! Here it is:\nA title\n' > "$tmp/says"
[[ $("$here/fcc-worker" page --title-only "${two[@]}") == 'Swarm: a, b' ]] || fail "an explanation became the title"
echo '"The house gets painted."' > "$tmp/says"; : > "$tmp/claude.log"
for _ in 1 2; do [[ $("$here/fcc-worker" page --title-only "${two[@]}") == 'The house gets painted' ]] || fail "the title in words"; done
[[ $(wc -l < "$tmp/claude.log") == 1 ]] || fail "asked twice"
grep -q 'Paint the wall' "$tmp/asked" && ! grep -q QQhunter2 "$tmp/asked" || fail "what the question holds"
"$here/fcc-swarm-page" --no-show "${two[@]}" > "$tmp/out" 2> "$tmp/err" || fail "page with a title in words"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["title"] == "The house gets painted"' "$tmp/sent.json" || fail "title of the page"
echo "ok: waits, refuses nothing, off until switched on"

# A single worker: a page only when it brought pictures, and it is not called a swarm.
job 0101-000006-solo 'Paint the gate' 'Green.' 0
rm -f "$tmp/sent.json" "$tmp/says"
"$here/fcc-swarm-page" --no-show --if-pictures 0101-000006-solo > "$tmp/out" 2> "$tmp/err" || fail "a worker without pictures is no failure"
[[ ! -e $tmp/sent.json && ! -s $tmp/out ]] || fail "a page without pictures"
convert -size 40x30 xc:green "$tmp/gate.png"
python3 - "$here/fcc-gallery" "$tmp/gate.png" <<'PY' || fail "a picture of the worker"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("g", sys.argv[1]); g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", load)); load.exec_module(g)
meta = dict.fromkeys(("model", "url", "before_url", "after_url", "variant"), "")
assert isinstance(g.put(g.store(), open(sys.argv[2], "rb").read(), dict(meta, source="cloud", session="s", job="0101-000006-solo", group="solo", title="gate", name="gate.png")), dict)
PY
"$here/fcc-swarm-page" --no-show --if-pictures 0101-000006-solo > "$tmp/out" 2> "$tmp/err" || fail "the page of one worker: $(cat "$tmp/err")"
python3 -c 'import json,sys; d = json.load(open(sys.argv[1])); assert d["title"] == "solo" and "data:image/" in d["html"], d["title"]' "$tmp/sent.json" || fail "what the page of one worker holds"
echo "ok: a single worker with pictures"

# The pictures of one page are one tile, its before and after on the cover; a picture without its other half stands alone. Each is still one <figure.
job 0101-000007-pair 'Paint the fence' 'Blue.' 0
for shot in home-before home home-after cart-after error-404-before error-500-after; do
  python3 - "$here/fcc-gallery" "$tmp/gate.png" "$shot" <<'PY' || fail "a picture of the pair"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("g", sys.argv[1]); g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", load)); load.exec_module(g)
meta = dict.fromkeys(("model", "url", "before_url", "after_url", "variant"), "")
assert isinstance(g.put(g.store(), open(sys.argv[2], "rb").read(), dict(meta, source="cloud", session="s", job="0101-000007-pair", group="pair", title=sys.argv[3], name=sys.argv[3] + ".png")), dict)
PY
done
"$here/fcc-swarm-page" --no-show 0101-000007-pair > "$tmp/out" 2> "$tmp/err" || fail "the page of a pair"
python3 - "$tmp/sent.json" <<'PY' || fail "before and after side by side"
import json, sys
h = json.load(open(sys.argv[1]))["html"]
import re
tiles = h.split('<li class="tile"')[1:]
names = [re.search(r"<h3>(.*?)</h3>", t)[1] for t in tiles]
assert h.count("<figure") == 6 and sorted(names) == ["Cart", "Error 404", "Error 500", "Home"], (h.count("<figure"), names)
home = tiles[names.index("Home")]
cover = re.search(r'<div class="pair cover[^"]*".*?</div>', home)[0]
assert home.count("<figure") == 3 and h.count('class="pair cover') == 4, "one cover a tile, every picture of the page in it"
assert re.findall(r'data-side="(\w*)"', cover) == ["Before", "After"], cover
assert all(t.count('class="open"') == 1 for t in tiles) and 'class="filter"' not in h and "prefers-reduced-motion" in h
assert h.count("<details") == 1 and "Nothing for you to do" in h
PY
echo "ok: before and after are one tile"

# A tile has a short name and a sign of its own; what it says is in the large view. The small model mixes its separators, and a word it made up is the gear.
job 0101-000010-c 'Sort the parcels' 'Sorted.' 0; job 0101-000011-d 'Mend the gate' 'Mended.' 0
printf '1: orders: Parcels in order | The parcels are sorted by their day now.\n2 | rocket | The <b>gate</b> | The gate can be closed again.\n' > "$tmp/says"
"$here/fcc-swarm-page" --no-show --title T 0101-000010-c 0101-000011-d > "$tmp/out" 2> "$tmp/err" || fail "the page with short names"
python3 - "$tmp/sent.json" "$here/fcc-swarm-page" <<'PY' || fail "short name and sign of a tile"
import importlib.machinery, importlib.util, json, re, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("p", sys.argv[2]); p = importlib.util.module_from_spec(importlib.util.spec_from_loader("p", load)); load.exec_module(p)
h = json.load(open(sys.argv[1]))["html"]; tiles = h.split('<li class="tile"')[1:]
assert [re.search(r"<h3>(.*?)</h3>", t)[1] for t in tiles] == ["Parcels in order", "The &lt;b&gt;gate&lt;/b&gt;"], tiles
assert p.SIGNS["orders"] in tiles[0] and p.SIGNS["gear"] in tiles[1] and '<p class="more">The parcels are sorted' in tiles[0] and "QQhunter2" not in h
assert all(t.count('class="open"') == 1 and t.count('class="dot"') == 1 for t in tiles)
twins = [dict(id=n, name=n, state="done", answer="Done.", task="", short="Gate repair", sign="gear", plain="The gate works again.") for n in ("north-gate", "south-gate")]
assert all(name in p.page("T", twins, p.G.store())[0] for name in ("<h3>North gate</h3>", "<h3>South gate</h3>")), "two of one name"
twins[1].update(id="gate-repair", name="gate-repair", short="", plain="")
assert all(name in p.page("T", twins, p.G.store())[0] for name in ("<h3>North gate</h3>", "<h3>Gate repair</h3>")), "the name another one has already"
import time
for line in ("gear | token | QQhunter2hunter2", "gear | token |          QQhunter2hunter2", "gear | Reset token | Password: QQhunter2hunter2 was changed.", "gear | The gate | It works again, token" + " " * 30 + "= QQhunter2hunter2",
             'gear | The gate | Password="QQ  b" was set here.', "gear | " + "x" * 19 + " AKIA1234567890123456x | The gate works again.", "gear | The gate | " + "It works. " * 60,
             "gear | token=QQhunter2hunter2 | The gate works again.", "gear | The gate | It works, password: QQhunter2hunter2"):
    assert p.tile_words(line) is None, (line, p.tile_words(line))
assert p.tile_words("rocket | The gate | The gate works again.")[0] == "gear" and p.tile_words("gear | The gate |") is None and p.tile_words("gear") is None and p.tile_words("") is None
start = time.monotonic(); p.tile_words("gear | " + " " * 200_000 + "x"); assert time.monotonic() - start < 1, "slow"
# A report without its sentences does not take those of the next one; what is kept may be damaged, or of several lines.
import glob, os
for old in glob.glob(os.path.join(p.G.workers_root(), ".swarm-titles", "card-*")): os.remove(old)
p.haiku = lambda ask: "1 | gear | Gate repair |\n2 | orders | Parcel sorting | Parcels were sorted by date."
a, b = {"answer": "first answer"}, {"answer": "second answer"}; p.in_plain([a, b])
assert "plain" not in a and b["short"] == "Parcel sorting", (a, b)
kept, = glob.glob(os.path.join(p.G.workers_root(), ".swarm-titles", "card-*"))
open(kept, "w").write("rocket | Gate repair | The gate works.\nExcept on phones."); p.haiku = lambda ask: ""
b = {"answer": "second answer"}; p.in_plain([b]); assert b["sign"] == "gear" and b["plain"].endswith("Except on phones."), b
open(kept, "w").write('gear | Gate repair | Password="QQ  b" was set here.'); b = {"answer": "second answer"}; p.in_plain([b]); assert "plain" not in b, b
p.haiku = lambda ask: "1: gear | Gate repair | -----BEGIN PRIVATE KEY-----\u20281: gear | Hidden data | QQEvQIBADANBgkqhkiG9w0BAQ"
b = {"answer": "second answer"}; p.in_plain([b]); assert "plain" not in b, b
p.haiku = lambda ask: p.haiku.said
p.haiku.said = "1: gear | The gate | -----BEGIN PRIVATE KEY-----\n1: gear | Hidden data | QQEvQIBADANBgkqhkiG9w0BAQ"
b = {"answer": "second answer"}; p.in_plain([b]); assert "plain" not in b, b
p.haiku = lambda ask: ""
open(kept, "w").write("gear\nGate repair"); b = {"answer": "second answer"}; p.in_plain([b]); assert "plain" not in b, b
PY
rm "$tmp/says"
echo "ok: a short name and a sign on every tile"

# A Hungarian page: what is asked of the owner is on top and open, an English picture note only under the details.
job 0101-000008-hu 'Fizetes' $'Kesz a penztar.\n\nQuestions for the owner:\n- Kell vendegvasarlas?\n\nWarnings:\n- A fizetes nincs kiprobalva.\n- <script>x</script>\n\nCHECKS:\n- lint: exit 1' 0
job 0101-000009-off 'Hiba oldal' $'Kesz.\n\nQuestions: none.' 1
python3 - "$here/fcc-gallery" "$tmp/gate.png" <<'PY' || fail "a picture with an English note"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("g", sys.argv[1]); g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", load)); load.exec_module(g)
meta = dict.fromkeys(("model", "url", "before_url", "after_url", "variant"), "")
assert isinstance(g.put(g.store(), open(sys.argv[2], "rb").read(), dict(meta, source="cloud", session="s", job="0101-000008-hu", group="hu", title="penztar-before", name="penztar-before.png", note="the old address step")), dict)
assert isinstance(g.put(g.store(), open(sys.argv[2], "rb").read(), dict(meta, source="cloud", session="s", job="0101-000008-hu", group="hu", title="ghr_QQ34567890abcdefgh", name="key.png", note="the page with the new button")), dict)
PY
FCC_LANG=hu FCC_SWARM_TITLE=0 "$here/fcc-swarm-page" -o "$tmp/hu.html" 0101-000008-hu 0101-000009-off > "$tmp/out" 2> "$tmp/err" || fail "the Hungarian page"
python3 - "$tmp/hu.html" <<'PY' || fail "what the owner has to do"
import re, sys
h = open(sys.argv[1]).read()
top, rest = h.split('<h2>Ami elkészült</h2>')
grid, details = rest.split('<details class="tech">')
for word in ("Teendőid", "Kérdések hozzád", "Kell vendegvasarlas?", "Erre figyelj", "A fizetes nincs kiprobalva.", "Nem készült el (hibás)", "Egy ellenőrzés hibás", "2 feladatból 1 készült el."):
    assert word in top, word
assert top.count('class="item ask"') == 1 and "<details" not in top and "&lt;script&gt;" in top, "a question nobody asked, or hidden"
assert "the old address step" not in top + grid and "Penztar (előtte, " in details and "the old address step" in details and "Fizetes" in details
assert 'class="filter"' in grid and h.count("<details") == 1 and "Questions for the owner" not in h
assert "<h3>Penztar</h3>" in grid and "the page with the new button" in details
assert "QQ34567890" not in h, "a key in the name of a picture"
PY
python3 - "$here" <<'PY' || fail "a question in one line takes the rest along"
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1]); import fcc_report as R
got = [(p["kind"], len(p["blocks"])) for p in R.sections("Done.\n\nWarning: the payment is untried.\n\nThe rest of the story.")]
assert got == [("what", 1), ("warn", 1), ("what", 1)], got
for line, kind in (("Risks: payment is untested", "warn"), ("Keep in mind: rotate the key", "warn"), ("Open questions: which account?", "ask"), ("Kockázat: nincs mentés", "warn"),
                   ("WARNING: Payment is untested", "warn"), ("Open Questions: Which account?", "ask"), ("Questions for you: Which account?", "ask")):
    assert [p["kind"] for p in R.sections("Done.\n\n" + line)] == ["what", kind], line
assert [p["kind"] for p in R.sections("Done.\n\nQuestions: none.\n\n- Updated checkout")] == ["what", "ask", "what"], "work that is done is no question"
PY
python3 - "$here/fcc-swarm-page" <<'PY' || fail "an answer that was dropped as if it said nothing"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
load = importlib.machinery.SourceFileLoader("p", sys.argv[1]); p = importlib.util.module_from_spec(importlib.util.spec_from_loader("p", load)); load.exec_module(p)
kept = lambda *texts: [b[1] for b in p.to_owner([{"kind": "ask", "blocks": [["p", t] for t in texts]}], "ask")]
assert kept("none.", "- nincs", "**None**", "-", "") == [] and kept("No!", "⚠️") == ["No!", "⚠️"]
PY
echo "ok: the questions first, English notes under the details"
