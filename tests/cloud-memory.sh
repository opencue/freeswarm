#!/usr/bin/env bash
# What a test is planned with: the memory it took before, else that of its like, else a guess. Functions only: no network, no model.
set -euo pipefail
bin=$(realpath "$(dirname "$0")/../bin") tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
export FCC_WORKER_DIR=$tmp/jobs; unset FCC_CLOUD_WHOLE; mkdir -p "$tmp/jobs/.cloud"
sed '/^case \${1:-} in$/,$d' "$bin/fcc-cloud" > "$tmp/lib.sh"
fail() { echo "FAIL: $*"; exit 1; }
plans() { [[ $(lib "${4:-u}" need_mb "$1") == "$2" ]] || fail "$3: $(lib "${4:-u}" need_mb "$1"), not $2"; }   # COMMAND MB WHAT [URL]
took() { lib "${3:-u}" took_it "$1" "$2"; }
lib() { bash -c 'set -u; . "$1"; url=$2; took_it() { mem_keys "$url" "$1"; learn_mb "$2" "${KEYS[@]}"; }; shift 2; "$@"' "$bin/fcc-cloud" "$tmp/lib.sh" "$@"; }
v="pnpm --filter api exec vitest run test"
plans "$v/a.test.ts" 4500 "unknown"
for c in "pnpm typecheck" "pnpm --filter web build" "pnpm gate" "pnpm test"; do plans "$c" 6500 "heavy"; done
took "$v/a.test.ts" 1200; plans "$v/a.test.ts" 1620 "known"; plans "$v/b.test.ts" 4500 "one of its like"
took "$v/b.test.ts" 1000; took "$v/c.test.ts" 900
plans "$v/new.test.ts" 2100 "three of its like"; plans "$v/new.test.ts test/two.test.ts" 4500 "two files"; plans "$v/a.test.ts" 4500 "another repository" other
for n in 1 2 3; do took "bash scripts/s$n.sh" 20; took "bash scripts/build.sh" 20 other; done
plans "bash scripts/new.sh" 4500 "another script is another kind"
for n in 1 2 3; do took "pnpm build --out$n" 20; took "pnpm build $n.test.js" 20; done; plans "pnpm build 9.test.js" 6500 "a heavy one by its like"
for n in 1 2 3 4 5 6 7 8 9 10; do took "$v/a.test.ts" 500; done; plans "$v/a.test.ts" 850 "the last ten"
took "$v/a.test.ts" 14900; plans "$v/a.test.ts" 15000 "no more than a machine has"
for f in "$tmp"/jobs/.cloud/.mem/*; do echo "x; 1" >> "$f"; done; plans "$v/b.test.ts" 1400 "a broken line"
FCC_CLOUD_WHOLE=1 plans "$v/b.test.ts" 15000 "alone"
for n in $(seq 600); do echo 700; done > "$tmp/many"; for f in "$tmp"/jobs/.cloud/.mem/*; do cp "$tmp/many" "$f"; done
took "$v/b.test.ts" 700; plans "$v/b.test.ts" 1070 "a long record is cut"; [[ $(cat "$tmp"/jobs/.cloud/.mem/* | grep -vc '^700$') == 0 ]] || fail "cut"
echo "ok: tests are planned with the memory they take"
