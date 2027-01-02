#!/usr/bin/env bash
set -euo pipefail
# fcc-cloud, sourced below from another directory, looks for its own path in $0.
[[ $0 == /* ]] || exec bash "$(realpath "$0")"
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
ln -s "$root/bin/codex-free-swarm" "$tmp/swarm"
cd "$tmp"
export HOME="$tmp"
# A full install copies only COMMANDS, while a symlink points at the checkout.
source "$root/scripts/commands.sh"
mkdir installed
for file in "${COMMANDS[@]}"; do
  [[ -x $root/bin/$file ]] || { echo "Missing executable: $file" >&2; exit 1; }
  install -m 755 "$root/bin/$file" installed/
done
"$tmp/swarm" turbo --help > help
for tool in storage governor registry drafts context recovery cost dashboard autopilot \
            matrix pool control coordinator efficiency visual video critic gallery; do
  grep -qw "$tool" help
  "$tmp/swarm" turbo "$tool" --help > usage 2>&1 || { cat usage; exit 1; }
  test -s usage
  installed/codex-free-swarm turbo "$tool" --help > usage 2>&1 || { cat usage; exit 1; }
  test -s usage
done
for bad in '../matrix' '--cloud' 'unknown'; do
  rc=0
  "$tmp/swarm" turbo "$bad" >/dev/null 2>&1 || rc=$?
  [[ $rc == 2 ]]
done

export FCC_WORKER_DIR="$tmp/workers"
source <(sed '/^case ${1:-} in/,$d' installed/fcc-cloud)
# Dispatch resolves HEAD again after planning. Only the approved object can be published.
(
  git() { case "$1" in remote) echo origin ;; rev-parse) printf '%040d\n' 1 ;; status) : ;; *) exit 99 ;; esac; }
  cloud_origin() { :; }
  on_github() { :; }
  FCC_CLOUD_APPROVED_SHA=$(printf '%040d' 1)
  cmd_check
  rc=0; ( FCC_CLOUD_APPROVED_SHA=$(printf '%040d' 2); cmd_check ) || rc=$?
  [[ $rc == 2 ]]
)
