#!/usr/bin/env bash
# Remove free-swarm. Keeps ~/.fcc (keys, worker logs) unless --purge.
set -euo pipefail
script=$(realpath -e -- "$0")
[[ $script == /* ]] || exit 1
HERE=${script%/*}
# Resolve this wrapper (including symlinks) before delegating. The installer's
# uninstall branch holds the same checkout lock and verifies all receipts.
exec bash "$HERE/install.sh" --uninstall "$@"
