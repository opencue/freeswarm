#!/usr/bin/env bash
# fcc-gallery: pictures come in once, stay until seen, and a hostile name stays text.
# ego-browser is a fake, the cloud job a local repository, the server on a free local port: no model.
set -euo pipefail
gallery=$(realpath "$(dirname "$0")/../bin/fcc-gallery")
tmp=$(mktemp -d)
server=
listener=
trap 'kill $server $listener 2>/dev/null || true; rm -rf -- "$tmp"' EXIT
export PATH="$tmp/fake:$(getconf PATH)" HOME=$tmp FCC_GALLERY_DIR="$tmp/store" FCC_WORKER_DIR="$tmp/jobs" FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_SESSION_ID=owner FAKE=$tmp
unset TMUX TMUX_PANE FCC_HOME FCC_GALLERY_MAX_BYTES PORT PORTLESS_URL PORTLESS_STATE_DIR
export TMPDIR=$tmp
export FCC_GALLERY=off PORTLESS=0
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
status() { "$gallery" status > "$tmp/status"; grep -qF -- "$1" "$tmp/status" || fail "$2: $(cat "$tmp/status")"; }

mkdir "$tmp/fake" "$tmp/pics"
printf '#!/bin/sh\necho "$*" >> "$FAKE/ego.log"\ncat > "$FAKE/ego.js"\necho '\''FCC_GALLERY {"space": 7, "name": "K\303\251pek", "tab": "T1"}'\''\n[ ! -e "$FAKE/ego.fail" ]\n' > "$tmp/fake/ego-browser"
chmod +x "$tmp/fake/ego-browser"
pic() { convert -size "${3:-40x30}" "xc:$2" "$tmp/pics/$1"; }

pic home.png red; pic other.png blue
"$gallery" add --group g "$tmp/pics/home.png"
"$gallery" add --group g "$tmp/pics/home.png"
status 'owner  1 new, 0 seen' "the same picture twice"
pic home.png green
"$gallery" add --group g "$tmp/pics/home.png" "$tmp/pics/other.png"
status 'owner  3 new, 0 seen' "both takes of one title are kept, only the same bytes are skipped"
"$gallery" add --group g --variant 1a "$tmp/pics/home.png"
status 'owner  4 new, 0 seen' "another query is another picture"
for i in $(seq 25); do
  convert -size 40x30 "xc:rgb($i,0,0)" "$tmp/pics/take.png"
  FCC_GALLERY_DIR="$tmp/takes" "$gallery" add --title one "$tmp/pics/take.png"
  [ "$i" != 1 ] || first=$(sha256sum "$tmp/pics/take.png" | cut -c1-16)
done
[ "$(ls "$tmp/takes/items"/*.json | wc -l)" = 20 ] || fail "more than 20 unseen takes of one thing"
last=$(sha256sum "$tmp/pics/take.png" | cut -c1-16)
ls "$tmp/takes/items" | grep -q "$first" && ls "$tmp/takes/items" | grep -q "$last" || fail "the first or the newest take went"
for look in home other home home; do
  cp "$tmp/pics/$look.png" "$tmp/pics/again.png"; FCC_GALLERY_DIR="$tmp/back" "$gallery" add --title one "$tmp/pics/again.png"
done
[ "$(ls "$tmp/back/items"/*.json | wc -l)" = 3 ] || fail "a page that went back to its earlier look is not the newest take"
echo "ok: add, keep both, cap in the middle"

# A phone shot of a sharp screen is twice as wide: the page asks its name too. A wide or an unnamed one stays a desktop shot.
python3 -I - "$gallery" <<'PY'
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("gallery", sys.argv[1])
gallery = importlib.util.module_from_spec(importlib.util.spec_from_loader("gallery", loader)); loader.exec_module(gallery)
for name, w, h, phone in (("page-390", 780, 1700, True), ("page-390", 390, 800, True), ("lap-telefonon", 1170, 2500, True),
                          ("page-1440", 1200, 5000, False), ("page", 780, 1700, False), ("page-390", 780, 500, False)):
    assert gallery.is_phone({"w": w, "h": h, "title": name}) == phone, (name, w, h)
PY
mkdir -p "$tmp/lang"; echo hu > "$tmp/lang/lang"
env -u FCC_LANG FCC_GALLERY_DIR="$tmp/lang" "$gallery" status > "$tmp/out"; grep -q 'kép' "$tmp/out" || fail "the language of the store: $(cat "$tmp/out")"
echo "ok: phone shots, language"

mkdir -m 700 "$tmp/fcc-shots-$(id -u)"
pic handed.png orange; cp "$tmp/pics/handed.png" "$tmp/fcc-shots-$(id -u)/x.png"
! FCC_GALLERY_DIR="$tmp/consume" "$gallery" add --consume "$tmp/pics/handed.png" 2>/dev/null || fail "--consume took a file from elsewhere"
[ -e "$tmp/pics/handed.png" ] || fail "--consume deleted a file from elsewhere"
FCC_GALLERY_DIR="$tmp/consume" "$gallery" add --consume "$tmp/fcc-shots-$(id -u)/x.png"
[ ! -e "$tmp/fcc-shots-$(id -u)/x.png" ] || fail "the handed-over file stayed"
echo "ok: consume"

ln -s "$tmp/pics/home.png" "$tmp/pics/link.png"
echo '<svg xmlns="http://www.w3.org/2000/svg"/>' > "$tmp/pics/vector.png"
head -c 100 /dev/urandom > "$tmp/pics/noise.png"
{ head -c 8 "$tmp/pics/home.png"; head -c 100 /dev/urandom; } > "$tmp/pics/broken.png"
cp "$tmp/pics/home.png" "$tmp/pics/big.png"; truncate -s 21M "$tmp/pics/big.png"
mkfifo "$tmp/pics/pipe.png"
for bad in link vector noise broken big pipe; do
  ! timeout 20 "$gallery" add "$tmp/pics/$bad.png" 2>/dev/null || fail "$bad was taken"
done
status 'owner  4 new, 0 seen' "a refused file was stored"
many=(); for i in $(seq 61); do cp "$tmp/pics/home.png" "$tmp/pics/n$i.png"; many+=("$tmp/pics/n$i.png"); done
! FCC_GALLERY_DIR="$tmp/many" "$gallery" add "${many[@]}" 2>/dev/null || fail "61 pictures in one call"
[ "$(ls "$tmp/many/items"/*.json | wc -l)" = 60 ] || fail "the limit of one call"
pic more.png yellow
! FCC_GALLERY_MAX_BYTES=10 "$gallery" add "$tmp/pics/more.png" 2>/dev/null || fail "a full store took more"
status 'owner  4 new, 0 seen' "a picture went for one that never fits"
[ "$(wc -l < "$tmp/store/full" 2>/dev/null)" = 0 ] && [ -s "$tmp/store/full" ] || fail "no mark of the picture left out"
touch -d '2 hours ago' "$tmp/store/items/orphan.png"; rm "$tmp/store/.pruned"
echo "ok: symlinks, formats and limits"

repo=$tmp/repo; git init -q "$repo"; cd "$repo"
echo one > file; git add -A; git commit -qm first; base=$(git rev-parse HEAD)
mkdir shots
evil=$'@-write %[fx:1]\nx'
cp "$tmp/pics/home.png" "shots/elotte-x-375.png"; cp "$tmp/pics/other.png" "shots/utana-x-375.png"
pic evil.png black; cp "$tmp/pics/evil.png" "shots/$evil.png"
ln -s /etc/passwd shots/link.png
git add -A; git commit -qm shots; git update-ref refs/fcc-cloud/job1 HEAD; cd "$tmp"
mkdir -p jobs/.cloud/job1 jobs/.server
printf 'name=%s\nstore=%s\nbase=%s\n' '@/etc/passwd' "$repo/.git" "$base" > jobs/.cloud/job1/job
echo 'session=cloudowner' > jobs/.server/job1
"$gallery" cloud job1 > "$tmp/out"; grep -q '^3 new' "$tmp/out" || fail "cloud: $(cat "$tmp/out")"
status 'cloudowner  3 new, 0 seen' "the job's session"
"$gallery" cloud job1 > "$tmp/out"; [ ! -s "$tmp/out" ] || fail "the same commit again"
! grep -q '"title": "[^"]*\\n' "$tmp/store/items"/*.json || fail "a newline in a title"
cd "$repo"; mkdir -p a/shots b/shots; cp "$tmp/pics/home.png" a/shots/page.png; cp "$tmp/pics/other.png" b/shots/page.png
git add -A; git commit -qm deep; git update-ref refs/fcc-cloud/job2 HEAD; cd "$tmp"; cp -r jobs/.cloud/job1 jobs/.cloud/job2
FCC_GALLERY_DIR="$tmp/deep" "$gallery" cloud job2 > /dev/null
[ "$(ls "$tmp/deep/items" | grep 'json$' | cut -d- -f2 | sort -u | wc -l)" = 5 ] || fail "two folders with the same names became one card"
echo "ok: cloud job from git, once, hostile names"
[ ! -e "$tmp/store/items/orphan.png" ] || fail "a picture without a card stayed"

cd "$repo"; git checkout -qb many "$base"; mkdir many
head -c 100 /dev/urandom > many/000-bad.png
for i in $(seq -w 65); do convert -size 20x20 "xc:rgb(0,$((10#$i)),0)" "many/p$i.png"; done
git add -A; git commit -qm many; git update-ref refs/fcc-cloud/job2 HEAD; cd "$tmp"
mkdir -p jobs/.cloud/job2
printf 'name=many\nstore=%s\nbase=%s\n' "$repo/.git" "$base" > jobs/.cloud/job2/job
FCC_GALLERY_DIR="$tmp/batches" "$gallery" cloud job2 > "$tmp/out" 2>/dev/null; grep -q '^65 new' "$tmp/out" || fail "batches: $(cat "$tmp/out")"
grep -q '"refused": \["' "$tmp/batches/cloud/job2" || fail "the broken file is not remembered"
FCC_GALLERY_DIR="$tmp/batches" "$gallery" cloud job2 > "$tmp/out" 2>&1; [ ! -s "$tmp/out" ] || fail "tried again: $(cat "$tmp/out")"
echo "ok: more than 60, refused once"

# Words: of jobs and of pictures, in a store of its own.
export FCC_GALLERY_DIR="$tmp/words"
page() {  # renders the page as the server would
  python3 - "$gallery" <<'PY' > "$tmp/page"
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("g", sys.argv[1])
g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", loader))
loader.exec_module(g)
print(g.Page(g.store()).state()[1])
PY
}
has() { grep -qF -- "$1" "$tmp/page" || fail "$2: $(cat "$tmp/page")"; }
hasnt() { ! grep -qF -- "$1" "$tmp/page" || fail "$2: $(cat "$tmp/page")"; }
listed() { "$gallery" list > "$tmp/list"; grep -qF -- "$1" "$tmp/list" || fail "$2: $(cat "$tmp/list")"; }
all_seen() {
  python3 - "$FCC_GALLERY_DIR/items" <<'PY'
import glob, json, sys, time
for path in glob.glob(sys.argv[1] + "/*.json"):
    json.dump(dict(json.load(open(path)), seen=time.time()), open(path, "w"))
PY
}
"$gallery" note --group w --task 'early <i>task</i>' --state working
page; hasnt 'early' "words without a picture drew a section"
listed '--group "w"' "a job without pictures is not listed"
pic w1.png red; pic w2.png blue
"$gallery" add --group w --title home --label before --note 'as it <was>' "$tmp/pics/w1.png"
"$gallery" add --group w --title home --label after "$tmp/pics/w2.png"
page; has 'data-role="ask">early &lt;i&gt;task&lt;/i&gt;</h2>' "the task written before the picture"
has '<p class="note">Before: as it &lt;was&gt;</p>' "the note"; [ "$(grep -o '<figure ' "$tmp/page" | wc -l)" = 2 ] && [ "$(grep -o 'data-ids="[^"]* [^"]*"' "$tmp/page" | wc -l)" = 2 ] \
  || fail "before and after of one title are not the new picture and one slider: $(cat "$tmp/page")"
has 'class="shot phone ba seen"' "the slider figure"; has '<img class="before"' "the before layer"; has '<img class="after"' "the after layer"
has '<span class="label l">Before</span>' "the label"; has 'role="slider"' "the slider"
has 'class="state working">working' "the state"
"$gallery" note --group w --result "$(printf 'r%.0s' $(seq 500))" --state done
page; has "<p class=\"got\">$(printf 'r%.0s' $(seq 400))</p>" "the result is not cut at 400"
has 'early' "the task went when only the result was given"
[ "$(ls "$tmp/words/jobs" | wc -l)" = 1 ] || fail "the early words did not move to the source"
"$gallery" note --group w --task '' --state ''; page; hasnt 'early' "an empty string removes"; has 'data-role="ask">w</h2>' "the name without a task"
has 'class="got"' "the result stays"; hasnt 'class="state ' "a chip without a state"
all_seen; "$gallery" note --group w --result quiet; status 'owner  0 new, 2 seen' "new again without --again"
"$gallery" note --group w --result quiet --again; status 'owner  0 new, 2 seen' "an unchanged result made it new"
"$gallery" note --group w --result loud --again; status 'owner  2 new, 0 seen' "--again"
all_seen
"$gallery" note --group w --picture home --note x 2> "$tmp/err" && fail "an unclear title was taken" || [ $? = 2 ] || fail "the exit of an unclear title"
[ "$(grep -c ' w · home' "$tmp/err")" = 2 ] || fail "no candidates: $(cat "$tmp/err")"
"$gallery" list > "$tmp/list"; id=$(awk '/\[after\]/ {print $1}' "$tmp/list")
"$gallery" note --picture "$id" --note 'now & then' --again
status 'owner  1 new, 1 seen' "only the noted picture is new"
listed "$id  home  [after]  now & then" "list"
"$gallery" note --picture "$id" --note '' --label ''; page; hasnt 'now &amp; then' "a removed note"
"$gallery" add --group v --title solo --task 'by add' --result 'done by add' "$tmp/pics/w1.png"
"$gallery" add --group v --title solo --note 'on a known one' "$tmp/pics/w1.png"
page; has 'by add' "add --task"; has 'done by add' "add --result"; has 'on a known one' "a note on the same bytes"
"$gallery" note --picture sol --note 'by part of the title'; listed 'by part of the title' "a part of a title"
"$gallery" note --picture sol --label before; "$gallery" add --group v --title solo "$tmp/pics/w2.png"
"$gallery" list > "$tmp/out"; [ "$(grep -c 'solo  \[before\]' "$tmp/out")" = 1 ] || fail "a new take lost its label: $(cat "$tmp/out")"
FCC_LANG=hu "$gallery" note --group v --state failed; FCC_LANG=hu page; has '>nem sikerült<' "Hungarian state"
python3 - "$tmp/words/items" <<'PY'  # an item of before has none of the new fields
import glob, json, sys
path = glob.glob(sys.argv[1] + "/*.json")[0]
item = json.load(open(path)); item.pop("note", None); item.pop("label", None); json.dump(item, open(path, "w"))
PY
page; has '<figure' "an old item"
# Before and after by the files' names, a lone one, two sessions, and no empty paragraph without a result.
export FCC_GALLERY_DIR="$tmp/pairs"
pic home-before.png red 1280x800; pic home-after.png blue 1280x500; pic cart-before.png gray 390x844
"$gallery" add --group p "$tmp/pics/home-before.png" "$tmp/pics/home-after.png" "$tmp/pics/cart-before.png"
page; has 'class="shot desk ba seen"' "names alone did not pair"; has '<h3>The new version</h3>' "the new version comes first"; has '<span class="cap">Home</span>' "the pair's name"
has '<span class="tag before">before</span>' "a lone before"; hasnt 'class="got"' "an empty result"; hasnt 'class="sess"' "one session"
hasnt ' style=' "an inline style the policy would refuse"
"$gallery" add --session another --group q "$tmp/pics/home-after.png"; page; has 'class="sess"' "which session"
export FCC_GALLERY_DIR="$tmp/words"
echo "ok: words of jobs and pictures"

# The server's memory notices new words; words go with the job's last picture, not in their first day.
python3 - "$gallery" <<'PY' || fail "cache and prune of words"
import importlib.machinery, importlib.util, sys, time, os
loader = importlib.machinery.SourceFileLoader("g", sys.argv[1])
g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", loader))
loader.exec_module(g)
root = g.store()
page = g.Page(root)
first = page.state()[0]
with g.locked(root):
    g.write_words(root, "owner", "local", "w", {"result": "seen by the cache"})
version, body = page.state()
assert version != first and "seen by the cache" in body, "the cache"
with g.locked(root):
    g.write_words(root, "owner", "", "nothing yet", {"task": "young"})
    g.prune(root)
assert len(g.all_words(root)) == 3, "young words or words with pictures went"
for item in g.items(root):
    g.remove(root, item)
for name in g.names(root, "jobs"):
    words = g.load_words(root, name)
    words["changed"] -= 2 * 86400
    g.write_file(os.path.join(root, "jobs", name), g.json.dumps(words).encode())
g.prune(root)
assert [w["source"] for w in g.all_words(root)] == [""], "only words that still wait for a first picture stay"
name = g.names(root, "jobs")[0]
words = g.load_words(root, name)
words["changed"] -= 40 * 86400
g.write_file(os.path.join(root, "jobs", name), g.json.dumps(words).encode())
g.prune(root)
assert not g.all_words(root), "words stayed without pictures"
PY
echo "ok: words cached and pruned"

# Words of a cloud job: from the task file first, then from its report; the pictures may come earlier.
export FCC_GALLERY_DIR="$tmp/cloudwords"
mkdir -p jobs/.cloud/job3
printf 'name=talk\nstore=%s\nbase=%s\n' "$repo/.git" "$base" > jobs/.cloud/job3/job
printf '\n# Heading\n\nMake the <page>\nwider. Then rest.\n' > jobs/.cloud/job3/task
echo 'session=cloudowner' > jobs/.server/job3
"$gallery" cloud job3; listed '  task: Heading' "the task before anything came back"
printf '[swarm rules]\nWork alone. Commit.\n\nMake the <page>\nwider. Then rest.\n' > jobs/.cloud/job3/task
"$gallery" cloud job3; listed '  task: Make the <page> wider.' "the first sentence"; listed '[working]' "a running job"
cd "$repo"; git checkout -qb talk "$base"; mkdir before; cp "$tmp/pics/w1.png" before/home.png; cp "$tmp/pics/w2.png" "before/a b.png"
git add -A; git commit -qm pictures; git update-ref refs/fcc-cloud/job3 HEAD; cd "$tmp"
"$gallery" cloud job3 > /dev/null
cd "$repo"; git commit -q --allow-empty -m 'FCC-CLOUD job3 done' -m 'RESULT: wider <now>
PICTURE before/a b.png: the <note>
PICTURE nowhere.png: lost'; git update-ref refs/fcc-cloud/job3 HEAD; cd "$tmp"
echo done > jobs/.cloud/job3/state
"$gallery" cloud job3 > "$tmp/out"; [ ! -s "$tmp/out" ] || fail "words are no new pictures: $(cat "$tmp/out")"
page; has 'wider &lt;now&gt;' "RESULT"; has '<p class="note">the &lt;note&gt;</p>' "PICTURE"; hasnt 'lost' "a note without a picture"
has 'class="state done">done' "the state from the state file"
FCC_SESSION_ID=someone-else "$gallery" note --job job3 --result 'by hand'; "$gallery" cloud job3; listed '  result: by hand' "a later cloud call undid a note"
cd "$repo"; git commit -q --allow-empty -m 'TASK: said in the report'; git update-ref refs/fcc-cloud/job3 HEAD; cd "$tmp"
"$gallery" cloud job3; listed '  task: said in the report' "TASK"; listed '  result: by hand' "no RESULT takes nothing"
echo "ok: words of a cloud job"
export FCC_GALLERY_DIR="$tmp/store"

python3 - "$tmp/store/items" <<'PY'
import glob, json, sys, time
for path in glob.glob(sys.argv[1] + "/*.json"):
    item = json.load(open(path))
    if item["session"] == "owner":
        json.dump(dict(item, seen=time.time()), open(path, "w"))
PY
status 'owner  0 new, 4 seen' "marked as seen"
pic home.png white
"$gallery" add --group g "$tmp/pics/home.png"
status 'owner  1 new, 4 seen' "a seen picture was replaced"
age() {  # seen|added DAYS: move that time back on every picture that has it
  python3 - "$tmp/store/items" "$1" "$2" <<'PY'
import glob, json, sys, time
for path in glob.glob(sys.argv[1] + "/*.json"):
    item = json.load(open(path))
    if item[sys.argv[2]]:
        item[sys.argv[2]] = time.time() - int(sys.argv[3]) * 86400
        json.dump(item, open(path, "w"))
PY
}
age added 6; age seen 6; rm "$tmp/store/.pruned"
pic last.png cyan; "$gallery" add "$tmp/pics/last.png"
status 'owner  2 new, 4 seen' "a picture went before its week was over"
age added 8; rm "$tmp/store/.pruned"
pic newest.png purple; "$gallery" add "$tmp/pics/newest.png"
status 'owner  1 new, 0 seen' "after a week a picture goes, seen or not"
(
  export FCC_GALLERY_DIR="$tmp/short"
  for n in 1 2 3; do convert -size 60x60 plasma:fractal "$tmp/pics/room$n.png"; done
  "$gallery" add "$tmp/pics/room1.png"; "$gallery" add "$tmp/pics/room2.png"
  room=$(($(stat -c %s "$tmp/pics/room2.png") + $(stat -c %s "$tmp/pics/room3.png")))
  FCC_GALLERY_MAX_BYTES=$room "$gallery" add "$tmp/pics/room3.png" || fail "a full store refused a new picture"
  "$gallery" list > "$tmp/list"; ! grep -q room1 "$tmp/list" && grep -q room2 "$tmp/list" && grep -q room3 "$tmp/list" || fail "not the oldest went: $(cat "$tmp/list")"
  ! FCC_GALLERY_MAX_BYTES=10 "$gallery" add "$tmp/pics/last.png" 2>/dev/null || fail "larger than the store"
  "$gallery" list | grep -q room2 || fail "pictures went for one that never fits"
)
echo "ok: a week, then the oldest first"

"$gallery" add --title '<script>alert(1)</script>' --group '"><b>' --url 'javascript:alert(2)' "$tmp/pics/other.png" 2>/dev/null
! "$gallery" add --url 'file:///etc/passwd' 2>/dev/null || fail "a file address was taken"
"$gallery" add --group 'only links' --before-url https://haszno.com/ --after-url http://gallery-test-stopped.localhost:1/
# A listener that writes down what it is sent, and portless files that name it.
python3 - "$tmp" <<'PY' & listener=$!
import os, socket, sys
server = socket.create_server(("127.0.0.1", 0))
with open(sys.argv[1] + "/listener", "w") as f:
    f.write(str(server.getsockname()[1]))
while True:
    conn = server.accept()[0]
    conn.settimeout(5)
    with open(sys.argv[1] + "/sent", "ab") as f:
        f.write(conn.recv(1000))
    conn.close()
PY
for _ in $(seq 50); do [ -s "$tmp/listener" ] && break; sleep .1; done
listen=$(cat "$tmp/listener")
mkdir "$tmp/.portless"; echo 9 > "$tmp/.portless/proxy.port"
printf '[{"hostname":"up.localhost","port":%s,"pid":0}]' "$listen" > "$tmp/.portless/routes.json"
"$gallery" add --group routes --url http://up.localhost:9/once --before-url http://gone.localhost:9/ --after-url "http://127.0.0.1:$listen/logout"
"$gallery" add --group 'two takes' --title t "$tmp/pics/home.png"; "$gallery" add --group 'two takes' --title t "$tmp/pics/other.png"
for i in $(seq 61); do "$gallery" add --group "job$i" --url https://haszno.com/; done
FCC_GALLERY_IDLE=60 "$gallery" serve > "$tmp/serve.log" & server=$!
for _ in $(seq 50); do [ -e "$tmp/store/server.json" ] && break; sleep .1; done
python3 - "$tmp/store" <<'PY' || fail "server"
import http.client, json, re, sys
port = json.load(open(sys.argv[1] + "/server.json"))["port"]

def ask(method, path, host=f"127.0.0.1:{port}", headers={}, body=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    conn.request(method, path, body=body, headers={"Host": host, **headers})
    reply = conn.getresponse()
    return reply.status, reply.headers, reply.read()

status, headers, body = ask("GET", "/")
first = body.decode()
assert 'class="more"' in first and first.count("<article") == 60, "only the newest 60 jobs at first"
status, headers, body = ask("GET", "/?n=1000")
page = body.decode()
assert 'class="more"' not in page, "show more"
assert "+1 earlier" in page, "two takes, one card"
assert "A tár" not in page and "left out" not in page, "no full store line without a full store"
assert 'href="http://up.localhost:9/once"' in page and 'href="http://gone.localhost:9/"' not in page, "portless routes"
assert status == 200 and "default-src 'none'" in headers["Content-Security-Policy"], status
assert ask("GET", "/", host="evil.example")[0] == 403, "a foreign Host"
assert "<script>alert" not in page and "&lt;script&gt;" in page and '"><b>' not in page, "escaping"
assert "javascript:" not in page and not re.search(r'(src)="(https?:)?//', page), "addresses"
assert 'href="https://haszno.com/"' in page and 'rel="noopener noreferrer"' in page, "a public link stays active"
assert 'href="http://gallery-test-stopped' not in page and "no longer running" in page, "a stopped preview"
for path in ("/items/../server.json", "/items/%2e%2e%2fserver.json", "/server.json", "/../../etc/passwd"):
    assert ask("GET", path)[0] == 404, path
status, headers, _ = ask("GET", re.search(r"/items/[0-9a-f-]+\.\w+", page)[0])
assert status == 200 and headers["Content-Type"].startswith("image/") and headers["X-Content-Type-Options"] == "nosniff"
ids = re.findall(r'<figure class="[^"]*new" data-id="([^"]+)"', page)
open(sys.argv[1] + "/full", "w").write("abc\ndef")
assert "2 pictures were left out" in ask("GET", "/?n=1000")[2].decode(), "the full store line"
token = re.search(r'fcc-token" content="([^"]+)', page)[1]
seen = json.dumps({"ids": ids[:1]})
assert ask("POST", "/seen", body=seen)[0] == 403, "no token"
assert ask("POST", "/seen", headers={"X-Token": "x"}, body=seen)[0] == 403, "wrong token"
assert ask("POST", "/seen", headers={"X-Token": token}, body=seen)[0] == 204, "seen"
after = ask("GET", "/?n=1000")[2].decode()
assert "left out" not in after, "marking as seen makes room"
assert len(re.findall(r'<figure class="[^"]*new" data-id=', after)) == len(ids) - 1, "only the named one is seen"
PY
[ ! -s "$tmp/sent" ] || fail "the photographed address was asked for: $(cat "$tmp/sent")"
kill "$listener"; listener=
echo "ok: page, host, token, paths, links, cards, show more, seen"

# Haszno Artifacts, with a fake `haszno`: a new page, then a new version of it with the revision it has.
cat > "$tmp/fake/haszno" <<'SH'
#!/bin/sh
echo "$* key=$HASZNO_API_KEY" >> "$FAKE/haszno.log"
[ ! -e "$FAKE/haszno.fail" ] || { echo 'no <b>login</b>' >&2; exit 1; }
if [ "$2" = get ]; then [ -e "$FAKE/sent.json" ] && echo '{"revision":"r1"}' || { echo missing >&2; exit 1; }
else for last in "$@"; do case $last in @*)
  [ ! -e "$FAKE/sent.json" ] || grep -q '"revision"' "${last#@}" || { echo '{"error":"changed","status":409}' >&2; exit 1; }
  cp "${last#@}" "$FAKE/sent.json";; esac; done; echo '{"url":"https://haszno.com/app/sajat-oldalak?ownPage=x"}'; fi
SH
chmod +x "$tmp/fake/haszno"
pic letter-before.png red; pic letter-after.png green; pic third.png blue
export FCC_GALLERY_DIR="$tmp/letters"
"$gallery" add --group letters --task 'Nicer <script> letters' --result 'Done' "$tmp/pics/"{letter-before,letter-after,third}.png
[ "$(HASZNO_API_KEY=other "$gallery" publish letters)" = 'https://haszno.com/app/sajat-oldalak?ownPage=x' ] || fail "no link of the page"
python3 - "$tmp/sent.json" <<'PY' || fail "the page that was sent"
import json, sys
sent = json.load(open(sys.argv[1]))
page = sent["html"]
assert sent["title"] == sent["task"] == "Nicer <script> letters" and "revision" not in sent, sent
assert page.count('src="data:image/') == 4 == page.count("<img") and "<script" not in page and "http" not in page
assert "Before" in page and "After" in page and page.count("<section>") == 2
assert page.index("The new version") < page.index("Before and after") and page.index("<b>Letter</b>") < page.index("Before and after"), "the new one first"
PY
! grep -q " get " "$tmp/haszno.log" || fail "asked for a page that is new"
rm "$tmp/letters/published.json"; "$gallery" publish letters > /dev/null
grep -q '"revision": "r1"' "$tmp/sent.json" || fail "a page this computer forgot is not saved as its next version"
puts=$(grep -c " put " "$tmp/haszno.log")
"$gallery" publish letters > /dev/null
grep -q '"revision": "r1"' "$tmp/sent.json" || fail "the second time is not a new version"
[ "$(grep -c " put " "$tmp/haszno.log")" -eq "$((puts + 1))" ] || fail "a known page was not asked for its revision first"
one=$("$gallery" list | grep -oE '^  [0-9a-f-]{40,}' | head -1 | tr -d ' ')
"$gallery" publish "$one" > /dev/null
[ "$(grep -o 'data:image/' "$tmp/sent.json" | wc -l)" = 1 ] || fail "one picture alone"
! "$gallery" publish nosuch 2> /dev/null || fail "published what is not there"
! grep -q "key=other" "$tmp/haszno.log" || fail "a key from the environment chose the account"
touch "$tmp/haszno.fail"
! "$gallery" publish letters 2> "$tmp/out" || fail "a refused page"
grep -q 'did not take it: no <b>login' "$tmp/out" || fail "why it was refused: $(cat "$tmp/out")"
grep -q -- '--yes --data @' "$tmp/haszno.log" && [ "$(stat -c %a "$tmp/letters/published.json")" = 600 ] || fail "the call, or the kept links"
export FCC_GALLERY_DIR="$tmp/store"
echo "ok: a job, or one picture, as a page in Haszno Artifacts"

kill "$server"; wait "$server" || true; server=
[ ! -e "$tmp/store/server.json" ] || fail "a stopped server left its address"
# Nothing starts or opens a page by itself, also where portless and ego-browser are there.
printf '#!/bin/sh\necho "$*" >> "$FAKE/portless.log"\n' > "$tmp/fake/portless"; chmod +x "$tmp/fake/portless"
unset FCC_GALLERY PORTLESS
pic one.png pink; "$gallery" add "$tmp/pics/one.png"; "$gallery" add --group opened --url https://haszno.com/
FCC_GALLERY_DIR="$tmp/quiet" "$gallery" cloud job1 > "$tmp/out"; grep -q '^3 new' "$tmp/out" || fail "cloud: $(cat "$tmp/out")"
[ ! -e "$tmp/ego.log" ] && [ ! -e "$tmp/portless.log" ] && [ ! -e "$tmp/store/server.json" ] && [ ! -e "$tmp/quiet/server.json" ] || fail "a page was started or opened"
for gone in show page; do ! "$gallery" "$gone" > /dev/null 2>&1 || fail "$gone still works"; done
FCC_GALLERY_IDLE=2 timeout 20 "$gallery" serve > /dev/null || fail "the idle server still runs"
echo "ok: nothing starts or opens by itself, ends when idle"
