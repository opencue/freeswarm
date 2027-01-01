# ship: put a swarm together by itself

```
fcc-worker ship WORD-or-ID… --when-over [--onto BRANCH] [-c "TEST"]… [--merge]
```

- `--when-over` returns at once. One process in the background looks at the job records every few seconds until all jobs are over,
  then does what `ship` does. It goes on when the window is closed and ends after 12 hours at the latest. A second start for the
  same jobs says that one is waiting already.
- A job that failed or was lost does not stop the others. The message and the pull request name it, and `--merge` then merges nothing.
  Without `--merge` nothing is ever merged.
- `--onto BRANCH` puts the commits on a copy of that pushed branch. The branch itself is never pushed to. The pull request still
  goes into the default branch, so it has the commits of that branch too, and tests and review cover them. Starting `ship` again
  for the same jobs keeps the branch, also without `--onto`.
- At the end the window that started it gets one message (`fcc-cue`): link, tests, what is missing. The same text is in
  `~/.fcc/workers/.cloud/.ship/KEY/when-over.message`, the log beside it in `when-over.log`. Hungarian with `FCC_LANG=hu`.
