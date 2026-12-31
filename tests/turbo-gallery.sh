#!/usr/bin/env bash
# fcc-gallery: filters by job/PR, viewport, theme and compare; failures only from a trusted geometry report.
set -euo pipefail
gallery=$(realpath "$(dirname "$0")/../bin/fcc-gallery")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export HOME=$tmp TMPDIR=$tmp FCC_GALLERY_DIR="$tmp/store" FCC_WORKER_DIR="$tmp/jobs" FCC_LANG=en FCC_GALLERY=off FCC_SESSION_ID=owner
unset TMUX TMUX_PANE FCC_HOME FCC_GALLERY_MAX_BYTES
fail() { echo "FAIL: $*"; exit 1; }

"$gallery" --help > "$tmp/help"; grep -q -- '--manifest' "$tmp/help" || fail "--help says nothing of the report"
"$gallery" add --help | grep -q -- '--manifest' || fail "add --help"

pic() { convert -size "$3" "xc:$2" "$tmp/$1"; }
pic home-light-before-390.png red 390x844; pic home-light-after-390.png blue 390x844
pic home-dark-before-390.png black 390x844; pic home-dark-after-390.png black 390x844
pic cart-light-after-1440.png gray 1440x900
page() { printf '{"name":"%s","width":%s,"theme":"%s","phase":"%s","overflowPx":%s,"brokenImages":%s,"smallControls":0,"clippedControls":0}' "$@"; }
printf '{"pages":[%s,%s,%s,%s]}' "$(page home 390 light before 7 0)" "$(page home 390 light after 0 2)" \
  "$(page home 390 dark after 0 0)" "$(page '<img src=x onerror=alert(1)>' 390 light after 9 9)" > "$tmp/good.json"

# A report that is not exactly right is refused whole, before anything is stored.
printf '{"pages":[%s]}' "$(page home 390 light after -1 0)" > "$tmp/negative.json"
printf '{"pages":[%s]}' "$(page home 390 light after '"<b>"' 0)" > "$tmp/text.json"
printf '{"pages":[%s]}' "$(page home 390 light after true 0)" > "$tmp/bool.json"
printf '[1]' > "$tmp/list.json"; printf 'nope' > "$tmp/broken.json"; ln -s "$tmp/good.json" "$tmp/link.json"
{ cat "$tmp/good.json"; head -c 300000 /dev/zero | tr '\0' ' '; } > "$tmp/big.json"
python3 -I -c 'print("[" * 100000)' > "$tmp/deep.json"
printf '{"pages":[%s,%s]}' "$(page home 390 light after 3 0)" "$(page home 390 light after 0 0)" > "$tmp/twice.json"
printf '{"pages":[%s]}' "$(page home 390 light after '3,"overflowPx":0' 0)" > "$tmp/twokeys.json"
for bad in negative text bool list broken link big deep missing twice twokeys; do
  code=0; "$gallery" add --manifest "$tmp/$bad.json" "$tmp/home-light-after-390.png" 2> "$tmp/err" || code=$?
  [ "$code" = 2 ] && ! grep -q Traceback "$tmp/err" || fail "$bad report: exit $code $(cat "$tmp/err")"
done
[ -z "$(ls "$tmp/store/items" 2>/dev/null)" ] || fail "stored something with a refused report"

hostile='"><script>alert(1)</script>'
"$gallery" add --group "$hostile" --task "$hostile" --note "$hostile" --url 'https://github.com/acme/site/pull/12' \
  --manifest "$tmp/good.json" "$tmp"/home-{light,dark}-{before,after}-390.png
"$gallery" add --group other --title "$hostile" "$tmp/cart-light-after-1440.png"

render() {
  python3 -I - "$gallery" <<'PY' > "$tmp/page"
import importlib.machinery, importlib.util, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("g", sys.argv[1])
g = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", loader)); loader.exec_module(g)
print(g.shell("t", "v", g.Page(g.store()).state()[1]))
PY
}
render
python3 -I - "$tmp/page" <<'PY' || fail "the page"
import html.parser, sys
class Page(html.parser.HTMLParser):
    def __init__(self):
        super().__init__(); self.tags = []
    def handle_starttag(self, tag, attrs):
        self.tags.append((tag, dict(attrs)))
text = open(sys.argv[1]).read()
page = Page(); page.feed(text)
assert [a.get("src") for t, a in page.tags if t == "script"] == ["/app.js"], "a script from a text"
assert not any(k.startswith("on") or k == "style" for _, a in page.tags for k in a), "an injected attribute"
assert all(a["src"].startswith("/items/") for t, a in page.tags if t == "img"), "a remote or injected picture"
assert "onerror" not in text, "an unmatched page of the report got on the page"
assert {a["data-pick"] for t, a in page.tags if t == "select"} == {"job", "view", "theme", "show"}
jobs = sorted(a["data-job"] for t, a in page.tags if t == "article")
assert jobs == ["", "PR #12 · acme/site"], jobs
shots = [a for t, a in page.tags if t == "figure"]
mobile = [a for a in shots if "ba" in a["class"].split()]
assert len(mobile) == 2 and all(a["data-view"] == "phone" for a in mobile), "two mobile pairs"
marks = {a["data-theme"]: (a["data-diff"], a["data-fail"]) for a in mobile}
assert marks == {"light": ("changed", "1"), "dark": ("same", "")}, marks
assert [(a["data-view"], a["data-theme"], a["data-diff"], a["data-fail"]) for a in shots if a["data-view"] == "desk"] == [("desk", "light", "", "")]
assert text.count('class="handle" role="slider"') == 2, "the slider"
ids = {a["id"] for _, a in page.tags if "id" in a}
links = [a["href"][1:] for t, a in page.tags if t == "a" and a.get("href", "").startswith("#")]
assert sorted(h[0] for h in links) == ["c", "s"] and set(links) <= ids, ("failure links", links)
for words in ("Before: overflow px: 7", "After: broken images: 2", ">differs<", ">identical<"):
    assert words in text, words
PY
echo "ok: marks, failure links, hostile text, mobile pairs"

# Without a report nothing is called failed; the same bytes again with one mark it then.
export FCC_GALLERY_DIR="$tmp/later"
"$gallery" add --group g "$tmp/home-light-after-390.png"; render
! grep -qE 'class="(fails|broken)"|data-fail="1"' "$tmp/page" || fail "a failure without a report"
"$gallery" add --group g --manifest "$tmp/good.json" "$tmp/home-light-after-390.png"; render
grep -q 'class="broken"' "$tmp/page" || fail "a report for a known picture"
[ "$(ls "$tmp/later/items"/*.json | wc -l)" = 1 ] || fail "stored twice"
echo "ok: trusted report only"

if command -v node >/dev/null; then
  python3 -I -c 'import importlib.machinery as m, importlib.util as u, sys
sys.dont_write_bytecode = True
l = m.SourceFileLoader("g", sys.argv[1]); g = u.module_from_spec(u.spec_from_loader("g", l)); l.exec_module(g); print(g.SCRIPT)' "$gallery" > "$tmp/app.js"
  node --check "$tmp/app.js" || fail "the script of the page"
  echo "ok: script syntax"
  cat > "$tmp/sift.js" <<'JS'
// sift() against a small stand-in for the page: one new job (light) and one seen job (dark).
const src = require('fs').readFileSync(process.argv[2], 'utf8');
const assert = require('assert');
const sift = src.slice(src.indexOf('function sift()'), src.indexOf('/* After every new list'));
function el(cls, data = {}, kids = [], attrs = {}) {
  const e = {cls: new Set(cls.split(' ')), dataset: data, kids, ...attrs, getAttribute: n => attrs[n],
    classList: {contains: c => e.cls.has(c), toggle: (c, on) => on ? e.cls.add(c) : e.cls.delete(c)}};
  for (const k of kids) k.parentElement = e;
  return e;
}
const all = e => e.kids.flatMap(k => [k, ...all(k)]);
const match = (e, s) => ({'.task': () => e.cls.has('task'), '.task.new': () => e.cls.has('task') && e.cls.has('new'),
  '.shot': () => e.cls.has('shot'), '.shot:not(.off)': () => e.cls.has('shot') && !e.cls.has('off'),
  '.hero,.rest,.pairs': () => e.cls.has('hero'), 'h3.then': () => false, '.broken': () => e.cls.has('broken'),
  'a': () => e.cls.has('a'), 'li:not(.off)': () => e.cls.has('li') && !e.cls.has('off')}[s]());
const shot = (id, theme, fail) => el('shot', {theme, view: 'phone', fail, diff: ''}, [], {id});
const link = id => el('li', {}, [el('a', {}, [], {href: '#' + id})]);
const links = [link('s-1'), link('s-2')], broken = el('broken', {}, links);
const fresh = el('task new', {job: 'A'}, [broken, el('hero', {}, [shot('s-1', 'light', '1'), shot('s-2', 'dark', '')])]);
const seen = el('task seen', {job: 'B'}, [el('hero', {}, [shot('s-3', 'dark', '1')])]);
const list = el('list', {}, [fresh, seen]);
const option = {value: ''}, select = name => ({dataset: {pick: name}, options: [option], parentElement: {},
  replaceChildren(...o) { this.offered = o.map(x => x.value); }});
const picks = ['job', 'view', 'theme', 'show'].map(select);
const $$ = (s, root) => s === '[data-pick]' ? picks : all(root).filter(e => match(e, s));
const $ = (s, root) => s === '[data-pick="job"]' ? picks[0] : $$(s, root)[0];
const document = {getElementById: id => all(list).find(e => e.id === id)};
const Option = function (t, v) { this.value = v; };
const picked = {job: '', view: '', theme: '', show: ''};
const run = new Function('$', '$$', 'list', 'picked', 'document', 'Option', 'filter', sift + 'sift();');
const go = filter => run($, $$, list, picked, document, Option, filter);
go('new');
assert.deepStrictEqual(picks[0].offered, ['', 'A'], 'a seen job is offered under New');
picked.theme = 'light'; go('new');
assert.deepStrictEqual(links.map(l => l.cls.has('off')), [false, true], 'a link to a hidden picture');
assert(!broken.cls.has('off'));
picked.theme = 'dark'; picked.show = 'fails'; go('new');
assert(broken.cls.has('off') && fresh.cls.has('off'), 'only a hidden job matched');
picked.theme = picked.show = ''; go('new');
assert(!broken.cls.has('off') && links.every(l => !l.cls.has('off')), 'links come back');
go('all');
assert.deepStrictEqual(picks[0].offered, ['', 'A', 'B']);
JS
  node "$tmp/sift.js" "$tmp/app.js" || fail "the filters of the page"
  echo "ok: filters and failure links"
fi
