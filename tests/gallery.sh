#!/usr/bin/env bash
# fcc-gallery: pictures come in once, stay until seen, and a hostile name stays text.
# kitten and ego-browser are fakes, the cloud job a local repository, the server on a free local port: no model.
set -euo pipefail
gallery=$(realpath "$(dirname "$0")/../bin/fcc-gallery")
tmp=$(mktemp -d)
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf -- "$tmp"' EXIT
export PATH="$tmp/fake:$(getconf PATH)" HOME=$tmp FCC_GALLERY_DIR="$tmp/store" FCC_WORKER_DIR="$tmp/jobs" FCC_LANG=en
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" FCC_SESSION_ID=owner FAKE=$tmp
unset TMUX TMUX_PANE FCC_HOME FCC_GALLERY_MAX_BYTES FCC_GALLERY_GRAPHICS PORT PORTLESS_URL
export FCC_GALLERY=off PORTLESS=0
printf '[user]\n name = t\n email = t@t\n[init]\n defaultBranch = main\n' > "$tmp/gitconfig"
fail() { echo "FAIL: $*"; exit 1; }
status() { "$gallery" status > "$tmp/status"; grep -qF -- "$1" "$tmp/status" || fail "$2: $(cat "$tmp/status")"; }

mkdir "$tmp/fake" "$tmp/pics"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$FAKE/kitten.log"\n' > "$tmp/fake/kitten"
printf '#!/bin/sh\necho "$*" >> "$FAKE/ego.log"\ncat > "$FAKE/ego.js"\n[ ! -e "$FAKE/ego.fail" ]\n' > "$tmp/fake/ego-browser"
chmod +x "$tmp/fake/kitten" "$tmp/fake/ego-browser"
pic() { convert -size "${3:-40x30}" "xc:$2" "$tmp/pics/$1"; }

pic home.png red; pic other.png blue
"$gallery" add --group g "$tmp/pics/home.png"
"$gallery" add --group g "$tmp/pics/home.png"
status 'owner  1 new, 0 seen' "the same picture twice"
pic home.png green
"$gallery" add --group g "$tmp/pics/home.png" "$tmp/pics/other.png"
status 'owner  2 new, 0 seen' "a newer picture replaces the unseen one"
echo "ok: add and replace"

ln -s "$tmp/pics/home.png" "$tmp/pics/link.png"
echo '<svg xmlns="http://www.w3.org/2000/svg"/>' > "$tmp/pics/vector.png"
head -c 100 /dev/urandom > "$tmp/pics/noise.png"
{ head -c 8 "$tmp/pics/home.png"; head -c 100 /dev/urandom; } > "$tmp/pics/broken.png"
cp "$tmp/pics/home.png" "$tmp/pics/big.png"; truncate -s 21M "$tmp/pics/big.png"
mkfifo "$tmp/pics/pipe.png"
for bad in link vector noise broken big pipe; do
  ! timeout 20 "$gallery" add "$tmp/pics/$bad.png" 2>/dev/null || fail "$bad was taken"
done
status 'owner  2 new, 0 seen' "a refused file was stored"
many=(); for i in $(seq 61); do cp "$tmp/pics/home.png" "$tmp/pics/n$i.png"; many+=("$tmp/pics/n$i.png"); done
! FCC_GALLERY_DIR="$tmp/many" "$gallery" add "${many[@]}" 2>/dev/null || fail "61 pictures in one call"
[ "$(ls "$tmp/many/items"/*.json | wc -l)" = 60 ] || fail "the limit of one call"
pic more.png yellow
! FCC_GALLERY_MAX_BYTES=10 "$gallery" add "$tmp/pics/more.png" 2>/dev/null || fail "a full store took more"
status 'owner  2 new, 0 seen' "an unseen picture went for space"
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
FCC_GALLERY_GRAPHICS=1 "$gallery" watch --session cloudowner < <(sleep 8; printf q) > "$tmp/panel.out"
grep -q -- '--unicode-placeholder' "$tmp/kitten.log" || fail "no sheet was drawn: $(cat "$tmp/panel.out")"
status 'cloudowner  3 new, 0 seen' "q marked pictures as seen"
echo "ok: cloud job from git, once, hostile names, sheet"

FCC_GALLERY_GRAPHICS=0 "$gallery" watch --session owner < <(sleep 2; printf s) > /dev/null
status 'owner  0 new, 3 seen' "s marks what was shown"
pic home.png white
"$gallery" add --group g "$tmp/pics/home.png"
status 'owner  1 new, 3 seen' "a seen picture was replaced"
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
age added 29; age seen 8
pic last.png cyan; "$gallery" add "$tmp/pics/last.png"
status 'owner  2 new, 0 seen' "seen for a week goes, unseen stays"
echo "ok: seen and kept"

"$gallery" add --title '<script>alert(1)</script>' --group '"><b>' --url 'javascript:alert(2)' "$tmp/pics/other.png" 2>/dev/null
! "$gallery" add --url 'file:///etc/passwd' 2>/dev/null || fail "a file address was taken"
"$gallery" add --group 'only links' --before-url https://haszno.com/ --after-url http://gallery-test-stopped.localhost:1/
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
page = body.decode()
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
ids = re.findall(r'class="[^"]*new" data-id="([^"]+)"', page)
token = re.search(r'fcc-token" content="([^"]+)', page)[1]
seen = json.dumps({"ids": ids[:1]})
assert ask("POST", "/seen", body=seen)[0] == 403, "no token"
assert ask("POST", "/seen", headers={"X-Token": "x"}, body=seen)[0] == 403, "wrong token"
assert ask("POST", "/seen", headers={"X-Token": token}, body=seen)[0] == 204, "seen"
after = ask("GET", "/")[2].decode()
assert len(re.findall(r'class="[^"]*new" data-id=', after)) == len(ids) - 1, "only the named one is seen"
PY
echo "ok: page, host, token, paths, links, seen"

"$gallery" show
[ ! -e "$tmp/ego.log" ] || fail "a page that is being looked at was opened again"
kill "$server"; wait "$server" || true; server=
export FCC_GALLERY_IDLE=5
unset FCC_GALLERY
pic one.png pink; pic two.png gray
"$gallery" add "$tmp/pics/one.png"; "$gallery" add "$tmp/pics/two.png"
[ "$(wc -l < "$tmp/ego.log")" = 1 ] || fail "ego-browser calls: $(cat "$tmp/ego.log")"
grep -q 'createTaskSpace' "$tmp/ego.js" && grep -q 'handOff' "$tmp/ego.js" || fail "the script: $(cat "$tmp/ego.js")"
touch "$tmp/ego.fail"; rm "$tmp/store/.opened"
"$gallery" show > "$tmp/out"; grep -q 'http://127.0.0.1:' "$tmp/out" || fail "no address when ego-browser fails"
sleep 8; [ ! -e "$tmp/store/server.json" ] || fail "the idle server still runs"
echo "ok: opened once, address on failure, ends when idle"
