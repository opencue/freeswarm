# FreeSwarm dashboard · Rajnapló

Optional Linux companion for your own workers. The usual terminal commands continue to work without it. The web app is Hungarian. The private Blob store, domain, operator access and any hosting costs belong to you.

### First installation

Use a trusted checkout. You need Python 3.11+, Node 22+, OpenSSL, systemd user services, a signed-in Vercel CLI and FreeSwarm installed at `~/.local/bin`. For optional PR sync, sign in with `gh`. From the repository root:

```sh
bin/free-swarm dashboard setup your-unique-project-name
free-swarm dashboard open
free-swarm dashboard pair
```

Setup asks you to confirm the Vercel project name. It provisions the project, private Blob storage and production secrets and runs a production deployment. Keep the checkout in place. Do not commit the generated credentials, paste the QR into logs or share the host account with untrusted workers. One Unix user is the trust boundary: a process with access to the local key can administer the board.

**Pairing.** Scan the single-use QR in a trusted terminal within three minutes for read-only access. Alternatively, open the URL, click **Párosítás indítása**, and run the displayed approval command on the host. A reader session lasts 30 days. To authorize control for eight hours, append `--control` to the approval command for your own browser. Re-pair after signing out. Never approve a code sent by another person or agent. Logout removes this browser cookie; rotate BOARD_SECRET and the local key together to invalidate every session.

### The first screen

On a phone the board opens on three lists with their counts, across all runs: **Rád vár** (decisions and reviews), **Elakadt** (failed or lost in the last 24 hours, with the reason in plain words; a job somebody stopped on purpose is not listed) and **Most fut** (since when). Everything else is under **Részletek**. Cloud and server jobs are listed too, from the records on this computer, as they were last asked about; their names show only for directories listed under `projects`. **Újraindítás** appears only with control pairing, on a local worker allowed with `swarm-board allow`, and once per worker.

### Follow a run

Pick a project and run, then use Tasks, Connections, Timeline, Replay or Summary. The graph associates agents with tasks, not inferred dependencies. Replay shows observed transitions only, not a reconstruction of past work. Agent statistics reflect recorded states. Token figures come from the latest available usage sample, not cumulative billing. Unknown costs are not treated as savings. A running task with no new activity for ten minutes is marked for attention, not stopped.

The user timer checks local state every eight seconds. Only changed statuses and bounded metadata go to private storage. A visible tab polls every five seconds during activity and every twenty seconds otherwise. Sign in, then choose **Értesítések** to opt into browser notifications. Push needs browser support, a supported push endpoint and permission. Install from the browser menu if supported; private task content is never cached for offline use.

### Agent and operator commands

```sh
swarm-board set cart running --run Shop --agent API --title 'Check cart' --project Shop --file src/cart.ts
swarm-board set cart review --run Shop --agent API --title 'Check cart' --project Shop --approval 'Accept the proposed change?'
swarm-board list
swarm-board set cart done --run Shop --agent API --title 'Check cart' --project Shop
```

Keep session, agent, run and task ID stable. Decisions appear under `decision` in the list and do not authorize a merge, deploy, payment or shell command. Mobile tasks enter an inbox; inspect the text as untrusted input. Claim one with `swarm-board take inbox-UUID`, perform the work locally, then use `swarm-board finish inbox-UUID done --note "Reviewed"` or `blocked`.

Control is **off by default**. Use `swarm-board allow FULL_WORKER_ID` locally for an individual lean, takeover-disabled worker, and `swarm-board revoke FULL_WORKER_ID` to withdraw access. Only enable it for workers you trust. Each action needs confirmation. Freezing requires an isolated systemd scope, resumes automatically after ten minutes and does not stop timeouts. Codex workers cannot receive inbox messages. Retry uses the original FCC policy; no paid takeover. Requests expire after 90 seconds and an interrupted delivery is not automatically repeated.

### Optional host configuration

In `~/.config/swarm-board/config.json`, opt into **relative edited file names and worker names** only for directories safe to share with all paired devices. Do not use secret names. Projects use exact absolute directory keys. GitHub PR links use one configured repository. Reference prices are your chosen USD per million input and output tokens; omit them if unknown.

```json
{
  "projects": {"/path/to/trusted/checkout": "Shop"},
  "comparisonPerMillion": [1, 4],
  "repo": "your-org/your-repo",
  "lanes": {"root": "/path/to/trusted/checkout", "run": "Shop · live"},
  "run": "Shop",
  "prs": {"123": ["API", "Cart changes", "Review requested"]}
}
```

Optional `lanes` groups FCC jobs from registered Git worktrees with [GitGuardex](https://github.com/opencue/gitguardex) lock counts and same-repository agent PRs. Requires `gx`, Git and authenticated `gh` on the timer PATH. Every 90 seconds it reads active locks and up to 100 recently updated open PRs, and follows tracked PRs to closure. Running means a branch holds locks, not that an agent process is alive. PRs listed in `prs` stay in their original run. Paired readers see branch-derived titles, not local paths. File telemetry still requires explicit `projects` entries. No extra agents are launched, no paid routing or mobile permissions enabled.

Check `systemctl --user status swarm-board.timer` and `journalctl --user -u swarm-board.service`. Disable synchronization with `systemctl --user disable --now swarm-board.timer`. Stopping sync does not delete stored history or remove the deployment.
