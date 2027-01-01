# `fcc-worker tidy`

| Command | What it does |
|---|---|
| `fcc-worker tidy [--all]` | Says what became of this repository's cloud jobs that are over. Changes no job, branch or folder, and asks no network |
| `fcc-worker tidy --apply [--limit N]` | Removes what is surely finished, at most N jobs and start folders in one run (200) |
| `fcc-worker tidy --timer` | Prints a systemd user timer that runs `--apply` every night with low priority. It installs nothing |

**What goes.** A job with its record, its branches `fcc-cloud/ID`, `-start` and `-beat` on GitHub and its start folder, when all of this is true:
its patch is in `origin/main` or it changed nothing; it ended more than 3 days ago; its window is this one, closed, or there is none; no open
pull request, running job, waiting job, `loop`, `ship`, `fix` or `gather` uses it; its start folder is untouched; its branch is still at the
commit that was judged. Of a job whose patch is not in `origin/main` only the untouched start folder goes (`fix` makes it anew): its work stays.

**What stays.** Everything else, each with its reason. A branch or start folder without a record on this computer always stays: nobody can tell
whose it is. When GitHub does not say which pull requests are open, nothing goes. Worktrees outside `.git/fcc-cloud` are left to `gx cleanup`.

**Bringing a branch back.** Before anything goes, `~/.fcc/tidy/removed-*.log` gets a line `COMMIT:refs/heads/fcc-cloud/ID` for each branch, and
the command to restore one or all is printed. `refs/fcc-tidy/*` holds these commits for 30 days, so that git does not throw them away. The
job's record does not come back. After a run that was killed the next one finishes the rest.

**Speed.** Answers are remembered in `~/.fcc/tidy/seen-*` by commit, base and the state of the touched files in `origin/main`, so a revert
there is noticed. Deleting that file is harmless. Progress goes to stderr.
