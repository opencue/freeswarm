# Set it up with Claude Code

Paste this into Claude Code (any directory):

> Install FreeSwarm from https://github.com/opencue/freeswarm in a permanent directory.
> Read install.sh first. Use `./install.sh --codex` for both clients, or
> `./install.sh --link-only --codex` for an existing FCC installation.
> Let me supply any provider keys in my local terminal, never in chat.
> Then run `fcc-worker diag` and summarize the result without secrets.

What Claude will do, step by step (the same as running `./install.sh` yourself):

1. Check `python3`, `uv`, the `claude` CLI.
2. `uv tool install free-claude-code` (the proxy, from PyPI).
3. Install `fcc-worker`, `codex-free-swarm` and their helpers in `~/.local/bin`.
4. Write your keys to `~/.fcc/.env` (mode 600).
5. Install and start the `fcc-server` systemd user service (always on, auto-restart).
6. Probe every free model and route to the healthy ones (`fcc-diag --auto`).
7. Add the `free-swarm` skill, a CLAUDE.md block and the status-line HUD.
8. Add the tmux badge and the `prefix + F` live popup.
9. Run one free worker as a smoke test.

Non-interactive (CI, dotfiles):

```bash
NVIDIA_NIM_API_KEY=... OPENROUTER_API_KEY=... CEREBRAS_API_KEY=... ./install.sh --yes
```
