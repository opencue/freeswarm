# `fcc-worker sync`: one `git fetch` for all windows

```
fcc-worker sync [-d DIR] [--max-age SECONDS] [REF…]
```

Fetches from `origin` once for every worktree, bare store or linked git dir that shares a common git dir.

- One fetch at a time. Who comes while it runs waits and takes its result, also a failed one (same REFs).
- Who comes within `--max-age` (default 60) after a good fetch of the same REF returns at once.
  A failed fetch is never remembered as good.
- Without REF only the default branch (`origin/HEAD`, else what `origin` names). If that name has changed on
  GitHub: `git remote set-head origin -a`.
- REF: a branch (`dev`, `origin/dev`), a full ref (`refs/pull/7/head`) or a full commit id.
  A branch lands in `refs/remotes/origin/…`, a tag in `refs/tags/…`, any other ref in `refs/fcc-sync/…`.
  A commit id brings only its objects. Local branches and `FETCH_HEAD` are not written; nothing is pruned.
- Exit code of the real `git fetch` (124: it ran for 10 minutes and was stopped; 2: wrong call).
- The lock belongs to the process (`kill -9` frees it). No daemon. State: `fcc-sync.lock` and `fcc-sync.json`
  in the common git dir.

## When an agent should use it

- Instead of `git fetch` to look at the newest default branch or a named branch:
  `fcc-worker sync && git log origin/main`.
- When you need exactly what is there now (a commit just pushed, a check before a merge):
  `fcc-worker sync --max-age 0 BRANCH`.

Keep `git fetch` for a URL other than `origin`, for all branches at once, for `--prune`, or when you need `FETCH_HEAD`.
