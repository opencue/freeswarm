# `fcc-worker back`: after a restart, open yesterday's windows again

    fcc-worker back --timer        # prints a systemd user timer that runs `back note` every 5 minutes; installs nothing
    fcc-worker back                # after a restart: what was open and is not now
    fcc-worker back --open [ID…]   # open all of them, or those named by their ID (8 characters are enough)

Without the timer there is no note, and nothing to bring back.

- A note is a private file in `~/.fcc/back/`: session id, folder, title, tmux place, program, account, profile.
  The last 10 are kept, plus the last one from before the restart. Nothing is written while no window is open.
- "Unfinished": your message has no answer, a tool call or answer was cut off, an error stopped it, or the last
  paragraph announces a next step. This is a guess from the end of the transcript. Only titles are shown.
- A session that lies in several Claude config folders is read and resumed where its newest copy is.
- `--open` needs tmux (without it the commands are printed, account names included), makes new windows of at
  most 4 panes, waits 8 s between two (`FCC_BACK_PAUSE`), stops when memory is short (`FCC_MIN_FREE_MB`, as for
  workers), skips what is open already and types nothing into the windows.
- `FCC_BACK_LAUNCHER='program --x {account} {profile} {id}'` replaces the start command.
