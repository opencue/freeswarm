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

Four parallel submissions are not a reservation of four cores per test: how many
tests share a machine is decided by `fcc-cloud` from the memory they really take.
A quota refusal (75) or missing result (96) is
not a pass. Use `pool` inside a remote test for verified public dependency
blobs only. Don't cache secrets or restored executable trees.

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

## When cloud jobs fall silent

`fcc-worker today` and `fcc-worker cloud-trouble [HOURS]` count jobs that ended
in the period. A worker that reported a failure finished. A refused start
counts as lost. Each job started again counts once, even after several tries.
The summary includes the two most common reasons. Test machines and tests
stay out of these totals.

When a job would be lost but has a saved answer or patch, look for
`has work, take it` and run `fcc-worker result ID`. It counts as failed so a
job waiting for it cannot use unfinished work as a successful result.

Five eligible sessions on one account that fall silent together or are lost
within 15 minutes wait for 15 quiet minutes. Once the plan has room, the
queue checks up to two per pass. It checks for a late answer and a fresh
sign of life, and must reach the old session with the stop message before
starting another. These starts leave the ordinary restart available.
