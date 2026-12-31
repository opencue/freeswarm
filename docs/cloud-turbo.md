# FCC cloud tools

Run `codex-free-swarm turbo TOOL --help` for the input format. The tools live
beside the launcher. No daemon, new account, or permanent quota change is needed.

## Plan, then check the exact pushed commit

Use `storage` for worktree inventory, `governor` for disk/swap advice and
`registry` for activity. `drafts` checks PR bindings; `context` builds bounded
summaries. `autopilot` makes plans, not approvals. `recovery`
does not retry a write. Reconcile ambiguous results with the existing job first.

Keep manifests private and outside Git. Review every command yourself: the
cloud sees commands and output via GitHub. Never include credentials, user
records or untrusted PR commands. From the project checkout:

```sh
codex-free-swarm turbo matrix --example > ~/my-fcc-matrix.json
# Adapt the example to your project before submitting it.
codex-free-swarm turbo matrix ~/my-fcc-matrix.json --changed src/cart.ts
codex-free-swarm turbo matrix ~/my-fcc-matrix.json --final --run -d "$PWD" -j 4
```

For agent jobs, use `coordinator MANIFEST` to preview a private mode-600
manifest. Add `--save-plan 4` to save a redacted four-slot schedule in
`$FCC_WORKER_DIR/.plans` without submitting it. The manifest selects the
cloud provider and permitted model for each job. Slot counts are for planning,
not resource reservations. `--submit` spends Claude quota; use `coordinator --monitor ID`
to reconcile a submission rather than starting it again. The checkpoint
does not authorize a merge. Remote jobs do not replace the local monitor.

Four parallel submissions are not a reservation of four cores per test.
The host limits concurrent tests to the lowest visible CPU count, whole
CPU quota (minimum one) and configured cap. It can admit fewer under
pressure. The scheduler samples available memory and cgroup usage instead
of assuming 16 GB; unknown commands retain a 4500 MiB reserve when sharing.
If a running job disappears from a process sample, admission waits. A smaller
reservation requires a kernel aggregate peak, not just individual child peaks.
A quota refusal (75) or missing result (96) is
not a pass. Use `pool` inside a remote test for verified public dependency
blobs only. Don't cache secrets or restored executable trees.

## Claude says “Too many tasks at once”

A confirmed task limit pauses new starts for that account for three minutes.
Existing test machines stay usable. With no session receipt the job waits in
the normal queue. With a receipt FCC never launches a replacement: follow
the link in `fcc-cloud status` and use **Try again** in the original session.
Check for an existing replacement before retrying manually.

Some refusals appear only in the web UI. For an active job, run
`fcc-cloud capacity ID --reported` if you see that banner yourself, or
`fcc-cloud capacity ID` to look for it read-only via signed-in Ego Browser.
No confirmed banner (including login required) returns 96 and changes nothing.
Set `FCC_CLOUD_WATCH_LIMIT=1` on the launcher to check each new session once
after 45 seconds. Browser checks never click buttons or change accounts.

## Compare a synthetic fixture

On a cloud test machine with Playwright and Chromium already installed,
serve synthetic loopback fixtures, then run these commands from the FCC tree.
Use a fresh private output directory per comparison. Both phases need the
same state names, themes and widths. The example uses separate fixture routes.

```sh
bin/codex-free-swarm turbo visual --origin http://127.0.0.1:4173 --state menu=/old --phase before
bin/codex-free-swarm turbo visual --origin http://127.0.0.1:4173 --state menu=/new --phase after
bin/codex-free-swarm turbo critic fcc-shots/geometry-after.json --before fcc-shots/geometry-before.json --diff
```

Defaults: 390 and 1440 pixels, light and dark. Add `--full` on both captures
for 320, 360, 390, 430, 768, 1280, 1440 and 1920. Pixel counts are not design
approval. The critic reports incomplete evidence and never starts a repair
worker. `video` retains failed synthetic flows by default; do not publish
recordings automatically. Use `gallery` to inspect collected pictures.

## Observe

`control --json` reads local job metadata. `control --out DIR --watch 10`
updates private files, not a network service. `dashboard` renders supplied
JSON reports. `cost` and `efficiency` summarize observed usage; missing
measurements are not savings. Keep the final checks and independent GX
review on the same PR head.
