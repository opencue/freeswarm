// The first screen of the phone: what waits for the owner, what is stuck, what runs. Across all runs and projects.
const DAY = 86400000
// The note of workers.py for a job somebody stopped on purpose: that one is not stuck.
const STOPPED = 'Leállították.'

export function split(tasks, now = Date.now()) {
  const newest = (a, b) => b.updatedAt.localeCompare(a.updatedAt)
  // An open pull request of a GitGuardex lane is still being worked on: it waits for nobody.
  const waiting = tasks.filter(t => t.approval && !t.decision || t.status === 'review' && !t.approval && !t.id.startsWith('gx-')).sort(newest)
  const rest = tasks.filter(t => !waiting.includes(t))
  return {
    waiting,
    stuck: rest.filter(t => t.status === 'blocked' && t.note !== STOPPED && now - Date.parse(t.updatedAt) < DAY).sort(newest),
    running: rest.filter(t => ['running', 'queued', 'paused'].includes(t.status)).sort(newest),
  }
}

// The line under a stuck card. Only a restart is spoken of: an answered message restarted nothing.
export function restartNote(t) {
  if (t.op !== 'retry') return ''
  if (t.pending) return 'Újraindítás folyamatban…'
  if (!t.receipt) return ''
  return t.receipt === 'done' ? 'Újraindítva.' : 'Az újraindítás nem igazolódott. Nézd meg a gépen.'
}

// The buttons of one card. A restart is offered once: after the computer has answered it, it is gone.
export function actions(t, control) {
  if (!control || t.pending) return []
  if (t.approval && !t.decision) return ['approve', 'reject']
  return t.status === 'blocked' && !restartNote(t) && t.controls?.includes('retry') ? ['retry'] : []
}
