#!/usr/bin/env bash
# FreeSwarm installer — Free Claude Code (FCC) workers for Claude Code and Codex.
#
#   ./install.sh                 # interactive: asks for the provider keys it does not find
#   NVIDIA_NIM_API_KEY=… OPENROUTER_API_KEY=… CEREBRAS_API_KEY=… ./install.sh --yes
#
# Options:
#   --yes            never prompt (keys only from the environment / existing ~/.fcc/.env)
#   --no-systemd     do not install the always-on user service (run `fcc-server` yourself)
#   --no-claude      do not touch ~/.claude (skill, CLAUDE.md block, status line)
#   --codex          link the Codex skill under ~/.agents/skills (keep this checkout)
#   --link-only      link commands for an existing FCC; no services, keys or Claude config
#   --no-tmux        do not touch ~/.tmux.conf
#   --no-test        skip the live smoke test
#   --no-route       do not probe models / change the server's model routing
#
# Safe to re-run: every step is idempotent. Keys are written only to ~/.fcc/.env (mode 600)
# and never printed. Nothing here uses --dangerously-skip-permissions.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
BIN=${FCC_BIN_DIR:-${FREESWARM_BIN:-$HOME/.local/bin}}
COMMANDS=(fcc-worker fcc-bughunter fcc-diag claude-fcc-hud fcc-serverstate fcc-statusline codex-free-swarm)
CODEX_SKILL=$HOME/.agents/skills/free-swarm
FCC_HOME=${FCC_HOME:-$HOME/.fcc}
CLAUDE_DIR=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
YES=0 SYSTEMD=1 CLAUDE=1 TMUX_CONF=1 TEST=1 ROUTE=1 CODEX=0 LINK_ONLY=0
for a in "$@"; do
  case "$a" in
    --yes|-y) YES=1 ;; --no-systemd) SYSTEMD=0 ;; --no-claude) CLAUDE=0 ;;
    --codex) CODEX=1 ;; --link-only) LINK_ONLY=1 ;;
    --no-tmux) TMUX_CONF=0 ;; --no-test) TEST=0 ;; --no-route) ROUTE=0 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;35m▸ %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '  \033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

if (( CODEX )) && [[ -e $CODEX_SKILL || -L $CODEX_SKILL ]] && [[ ! $CODEX_SKILL -ef $HERE/skills/free-swarm ]]; then
  die "Not replacing an existing skill: $CODEX_SKILL"
fi

install_commands() (
  local f dest stamp stage receipt
  local changed=()
  local -A previous=()
  # One backup per checkout. A copy belongs to us only while both its inode
  # and contents match the receipt. A link belongs to us by target.
  stamp=freeswarm-$(realpath "$HERE" | sha256sum | cut -c1-16)
  mkdir -p "$BIN"
  exec 8< "$BIN"
  flock -w 120 8 || die "Another installer is using $BIN"
  stage=$(mktemp -d "$BIN/.freeswarm.XXXXXXXX")
  rollback() {
    for f in "${changed[@]}"; do
      dest=$BIN/$f
      receipt=$BIN/.$stamp-$f.sha256
      if [[ -n ${previous[$f]:-} ]]; then
        mv -T -- "${previous[$f]}" "$dest" || return 1
      else
        rm -f -- "$dest"
      fi
      if [[ -e $stage/old-$f.sha256 ]]; then
        mv -T -- "$stage/old-$f.sha256" "$receipt"
      elif [[ ! -e $stage/$f.sha256 && $LINK_ONLY == 0 ]]; then
        rm -f -- "$receipt"
      fi
    done
    rm -rf -- "$stage"
  }
  trap rollback EXIT
  for f in "${COMMANDS[@]}"; do
    dest=$BIN/$f
    receipt=$BIN/.$stamp-$f.sha256
    [[ -x $HERE/bin/$f ]] || die "Missing command: $f"
    [[ ! -d $dest && ! -L $receipt && ( ! -e $receipt || -f $receipt ) ]] || die "Unsafe destination: $dest"
    if [[ $dest -ef $HERE/bin/$f ]]; then
      [[ -L $dest && $LINK_ONLY == 0 ]] || continue
      previous[$f]=$stage/old-$f
    elif [[ -f $dest && ! -L $dest && -f $receipt &&
            $(cat "$receipt") == "$(stat -c '%d:%i' -- "$dest"; sha256sum < "$dest")" ]]; then
      previous[$f]=$stage/old-$f
    elif [[ -e $dest || -L $dest ]]; then
      [[ ! -e $dest.bak-$stamp && ! -L $dest.bak-$stamp ]] || die "Backup already exists for $f"
      previous[$f]=$dest.bak-$stamp
    fi
    if (( LINK_ONLY )); then
      ln -sT -- "$HERE/bin/$f" "$stage/$f"
    else
      install -m 755 "$HERE/bin/$f" "$stage/$f"
      { stat -c '%d:%i' -- "$stage/$f"; sha256sum < "$stage/$f"; } > "$stage/$f.sha256"
    fi
  done
  for f in "${COMMANDS[@]}"; do
    [[ -e $stage/$f ]] || continue
    dest=$BIN/$f
    receipt=$BIN/.$stamp-$f.sha256
    if [[ -n ${previous[$f]:-} ]]; then
      mv -T -- "$dest" "${previous[$f]}"
    fi
    changed+=("$f")
    if [[ -f $receipt ]]; then mv -T -- "$receipt" "$stage/old-$f.sha256"; fi
    mv -T -- "$stage/$f" "$dest"
    if (( ! LINK_ONLY )); then mv -T -- "$stage/$f.sha256" "$receipt"; fi
    if [[ ${previous[$f]:-} == "$dest.bak-$stamp" ]]; then ok "backed up $dest.bak-$stamp"; fi
  done
  ok "${COMMANDS[*]}"
  if (( CODEX )); then
    mkdir -p "$(dirname "$CODEX_SKILL")"
    [[ $CODEX_SKILL -ef $HERE/skills/free-swarm ]] || ln -sT -- "$HERE/skills/free-swarm" "$CODEX_SKILL"
    ok "Codex: start a new thread and use \$free-swarm"
  fi
  trap - EXIT
  rm -rf -- "$stage"
)

if (( LINK_ONLY )); then
  install_commands
  command -v fcc-server >/dev/null || warn "Requires an existing Free Claude Code installation."
  exit 0
fi

# Replace (or append) a marked block in a text file.
put_block() {  # file marker content
  local file=$1 mark=$2 body=$3
  mkdir -p "$(dirname "$file")"; touch "$file"
  python3 - "$file" "$mark" "$body" <<'PY'
import re, sys
path, mark, body = sys.argv[1:4]
start, end = f"# >>> {mark} >>>", f"# <<< {mark} <<<"
if path.endswith(".md"):
    start, end = f"<!-- {mark}:start -->", f"<!-- {mark}:end -->"
text = open(path).read()
block = f"{start}\n{body.rstrip()}\n{end}\n"
pat = re.compile(re.escape(start) + r".*?" + re.escape(end) + r"\n?", re.S)
text = pat.sub(lambda _: block, text) if pat.search(text) else text.rstrip("\n") + ("\n\n" if text.strip() else "") + block
open(path, "w").write(text)
PY
}

# ---------------------------------------------------------------- 1. prerequisites
step "Prerequisites"
command -v python3 >/dev/null || die "python3 is required"
python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' || die "python3 >= 3.10 is required"
ok "python3 $(python3 -c 'import platform; print(platform.python_version())')"
if ! command -v uv >/dev/null; then
  [ -x "$HOME/.local/bin/uv" ] && export PATH="$HOME/.local/bin:$PATH"
fi
if ! command -v uv >/dev/null; then
  if [ $YES = 1 ] || { read -rp "  uv is missing. Install it from astral.sh? [Y/n] " r; [ "${r:-y}" != n ]; }; then
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
  else die "uv is required (https://docs.astral.sh/uv/)"; fi
fi
ok "uv $(uv --version | awk '{print $2}')"
CLAUDE_BIN=${FCC_CLAUDE_BIN:-}
for c in "$CLAUDE_BIN" "$HOME/.local/bin/claude" "$(command -v claude 2>/dev/null || true)"; do
  [ -n "$c" ] && [ -x "$c" ] && { CLAUDE_BIN=$c; break; }
done
[ -n "$CLAUDE_BIN" ] && [ -x "$CLAUDE_BIN" ] || die "Claude Code CLI not found (https://docs.claude.com/en/docs/claude-code)"
ok "claude $("$CLAUDE_BIN" --version 2>/dev/null | head -1) ($CLAUDE_BIN)"
[ "$CLAUDE_BIN" = "$HOME/.local/bin/claude" ] || warn "workers will use FCC_CLAUDE_BIN=$CLAUDE_BIN — export it in your shell profile"

# ---------------------------------------------------------------- 2. Free Claude Code
step "Free Claude Code (PyPI: free-claude-code)"
if uv tool list 2>/dev/null | grep -q '^free-claude-code '; then
  uv tool upgrade --python 3.14 free-claude-code >/dev/null 2>&1 || true
else
  uv tool install --python 3.14 "free-claude-code${FCC_VERSION:+==$FCC_VERSION}"   # uv downloads Python 3.14 if needed
fi
ok "$(uv tool list | grep '^free-claude-code ')"
# Claude Code sends thinking.display="updates"; FCC <= 6.2.x rejects it with 422 (twice per
# worker start, then Claude Code retries). FCC ignores the field, so accept the value.
MODELS=$(find "$(uv tool dir)/free-claude-code" -path '*free_claude_code/core/anthropic/models.py' 2>/dev/null | head -1)
if [ -n "$MODELS" ] && grep -q 'display: Literal\["summarized", "omitted"\] | None' "$MODELS"; then
  sed -i.bak 's/display: Literal\["summarized", "omitted"\] | None/display: Literal["summarized", "omitted", "updates"] | None/' "$MODELS"
  ok "patched thinking.display (no more 422 on worker start)"
fi

# ---------------------------------------------------------------- 3. scripts
step "Worker scripts → $BIN"
install_commands
if "$BIN/fcc-bughunter" which >/dev/null 2>&1; then
  ok "fcc-worker review: GitGuardex BugHunter role (gitguardex found)"
else
  warn "gitguardex not found: fcc-worker review uses the classic prompt. For the BugHunter role: npm i -g @imdeadpool/guardex"
fi
case ":$PATH:" in *":$BIN:"*) ;; *) warn "$BIN is not on PATH — add it to your shell profile" ;; esac

# ---------------------------------------------------------------- 4. provider keys
step "Provider keys (free tiers) → $FCC_HOME/.env"
mkdir -p "$FCC_HOME"; touch "$FCC_HOME/.env"; chmod 600 "$FCC_HOME/.env"
grep -q '^FCC_CONFIG_SCHEMA=' "$FCC_HOME/.env" || printf 'FCC_CONFIG_SCHEMA=1\n' >> "$FCC_HOME/.env"
have_key() { grep -qE "^$1=.+" "$FCC_HOME/.env"; }
set_env() {  # KEY VALUE — upsert without echoing the value
  python3 - "$FCC_HOME/.env" "$1" 3<<<"$2" <<'PY'
import os, sys
path, key = sys.argv[1:]
val = os.fdopen(3).read().rstrip("\n")
if "\n" in val or "\r" in val:
    sys.exit("Expected a single-line .env value")
lines = open(path).read().splitlines()
lines = [l for l in lines if not l.startswith(key + "=")] + [f"{key}={val}"]
open(path, "w").write("\n".join(lines) + "\n")
PY
}
nkeys=0
for spec in "NVIDIA_NIM_API_KEY|NVIDIA NIM (build.nvidia.com, nvapi-…)" \
            "OPENROUTER_API_KEY|OpenRouter (openrouter.ai/keys, sk-or-…)" \
            "CEREBRAS_API_KEY|Cerebras (cloud.cerebras.ai, csk-…)"; do
  k=${spec%%|*} label=${spec#*|}
  v=${!k:-}
  if [ -z "$v" ] && ! have_key "$k" && [ $YES = 0 ] && [ -t 0 ]; then
    read -rsp "  $label — paste key or Enter to skip: " v; echo
  fi
  if [ -n "$v" ]; then set_env "$k" "$v"; ok "$k saved"; nkeys=$((nkeys + 1))
  elif have_key "$k"; then ok "$k already set"; nkeys=$((nkeys + 1))
  else warn "$k skipped"; fi
done
[ $nkeys -gt 0 ] || die "at least one provider key is needed"
have_key HTTP_READ_TIMEOUT || set_env HTTP_READ_TIMEOUT 60
have_key PROVIDER_MAX_CONCURRENCY || set_env PROVIDER_MAX_CONCURRENCY 4
have_key MODEL || set_env MODEL "nvidia_nim/moonshotai/kimi-k3.1-pro"   # fcc-diag --auto re-picks below

# ---------------------------------------------------------------- 5. always-on server
if [ $SYSTEMD = 1 ] && command -v systemctl >/dev/null && systemctl --user show-environment >/dev/null 2>&1; then
  step "systemd user service fcc-server (always on)"
  mkdir -p "$HOME/.config/systemd/user"
  install -m 644 "$HERE/systemd/fcc-server.service" "$HOME/.config/systemd/user/fcc-server.service"
  systemctl --user daemon-reload
  systemctl --user enable fcc-server >/dev/null 2>&1
  systemctl --user restart fcc-server
  for _ in $(seq 1 30); do curl -fs -o /dev/null http://127.0.0.1:8082/v1/models && break; sleep 1; done
  curl -fs -o /dev/null http://127.0.0.1:8082/v1/models || die "fcc-server did not come up: journalctl --user -u fcc-server"
  ok "fcc-server active on 127.0.0.1:8082"
  command -v loginctl >/dev/null && [ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ] &&
    warn "to keep it running while logged out: sudo loginctl enable-linger $USER"
else
  warn "no systemd user session — start the server yourself: fcc-server &   (fcc-worker needs it on :8082)"
fi

# ---------------------------------------------------------------- 6. model routing
if [ $ROUTE = 1 ] && curl -fs -o /dev/null http://127.0.0.1:8082/v1/models; then
  step "Probing free models and routing to the best healthy ones"
  "$BIN/fcc-diag" --auto || warn "fcc-diag --auto failed — run it later"
fi

# ---------------------------------------------------------------- 7. Claude Code integration
if [ $CLAUDE = 1 ]; then
  step "Claude Code integration ($CLAUDE_DIR)"
  mkdir -p "$CLAUDE_DIR/skills/free-swarm"
  install -m 644 "$HERE/claude/skills/free-swarm/SKILL.md" "$CLAUDE_DIR/skills/free-swarm/SKILL.md"
  ok "skill free-swarm (triggers: \"free swarm\", \"ingyenes\", \"free workers\")"
  put_block "$CLAUDE_DIR/CLAUDE.md" free-swarm "$(cat "$HERE/claude/CLAUDE.snippet.md")"
  ok "CLAUDE.md: free worker lane rules"
  S="$CLAUDE_DIR/settings.json"
  current=$(python3 -c 'import json,sys
try: print((json.load(open(sys.argv[1])).get("statusLine") or {}).get("command",""))
except Exception: print("")' "$S")
  if [ -z "$current" ]; then
    python3 - "$S" "$BIN/fcc-statusline" <<'PY'
import json, os, sys
path, cmd = sys.argv[1:3]
d = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
d["statusLine"] = {"type": "command", "command": cmd}
json.dump(d, open(path, "w"), indent=2); open(path, "a").write("\n")
PY
    ok "status line → fcc-statusline (live worker HUD)"
  elif grep -q claude-fcc-hud "$current" 2>/dev/null || [ "$current" = "$BIN/fcc-statusline" ]; then
    ok "status line already shows the HUD"
  else
    warn "you already have a status line ($current). Add these two lines to it for the HUD:"
    printf '      fcc=$(printf %%s "$input" | "%s/claude-fcc-hud" 2>/dev/null)\n      [ -n "$fcc" ] && printf "\\n%%s" "$fcc"\n' "$BIN"
  fi
fi

# ---------------------------------------------------------------- 8. tmux
if [ $TMUX_CONF = 1 ] && command -v tmux >/dev/null; then
  step "tmux (status badge + prefix F popup)"
  put_block "$HOME/.tmux.conf" free-swarm "$(grep -v '^#' "$HERE/tmux/fcc.tmux.conf")"
  tmux source-file "$HOME/.tmux.conf" 2>/dev/null && ok "reloaded running tmux" || ok "~/.tmux.conf updated"
fi

# ---------------------------------------------------------------- 9. smoke test
if [ $TEST = 1 ] && curl -fs -o /dev/null http://127.0.0.1:8082/v1/models; then
  step "Smoke test: one free worker writes a file"
  T=$(mktemp -d)
  id=$(FCC_CLAUDE_BIN=$CLAUDE_BIN "$BIN/fcc-worker" run -n install-check -d "$T" -a write -t 300 -F off \
       "Create ok.txt containing exactly the word ok.")
  for _ in $(seq 1 100); do "$BIN/fcc-worker" status | grep -a "$id" | grep -q running || break; sleep 3; done
  if [ "$(cat "$T/ok.txt" 2>/dev/null)" = ok ]; then ok "worker $id on a free model: done"
  else warn "smoke test did not produce ok.txt — see: fcc-worker log $id ; fcc-worker diag"; fi
  rm -rf "$T"
fi

step "Done"
if (( CODEX )); then echo '  In a new Codex thread, ask $free-swarm or use codex-free-swarm tasks.txt (no paid takeover).'; fi
cat <<EOF
  fcc-worker swarm --lean -f tasks.txt    wait and report one line per free worker
  fcc-worker run -n NAME -d DIR -a read|write "task"   start a worker (free model, Claude takeover)
  fcc-worker top        live view (tmux: prefix + F)
  fcc-worker diag       server, load, errors, model health   (--auto re-routes)
  In Claude Code just say:  "free swarm: …"  /  "ingyenes swarmmal …"
EOF
