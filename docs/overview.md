# Day summary and overview page

    fcc-worker day [--date YYYY-MM-DD] [--json]
    fcc-worker overview [--open | --refresh | -o FILE]

`day` counts the jobs that ended on the day (done, failed, lost, stopped), and for today also what runs or waits in the line;
work per project, five failures with a reason, the longest waits. Tokens are only what the records hold: for a local job
those of its last attempt, for a cloud job its USAGE lines. The text says for how many jobs they are known. The records hold
no quota. Server jobs show their last known state.

`overview` puts one private page in Haszno Artifacts, always at the same address: open questions, running jobs, what is ready
today, the day in short. After it was run once by hand, `--refresh` renews it, at most every 2 minutes; it waits for its turn
itself, so call it in the background. `FCC_OVERVIEW=0` switches that off.

The page cannot be answered. A note written on a Haszno page carries free text and a quote of what was pointed at, but no
field that says which question it means, and a page has no known way to send one from a button. Answer in a Claude window:
`fcc-worker answer ID "…"`. For buttons it needs: (1) Haszno lets a page send an ask with a value the page set (the job and
question IDs); (2) `fcc-asks` hands such an ask of this page to `fcc-worker answer`, only while that same question is open.
