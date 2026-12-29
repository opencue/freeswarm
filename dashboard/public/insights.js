export function analyze(tasks, now = Date.now()) {
  const TEN_MIN = 10 * 60 * 1000;
  const ms = (t) => new Date(t).getTime();

  // Stalled: running tasks with no update in the last 10 minutes.
  const running = tasks.filter((t) => t.status === 'running');
  const stalled = running
    .filter((t) => now - ms(t.activityAt || t.updatedAt) >= TEN_MIN)
    .map((t) => t.id);

  // Conflicts: files shared by more than one active running task.
  const fileIds = new Map();
  for (const t of running) {
    if (!t.files) continue;
    for (const f of new Set(t.files)) {
      const key = JSON.stringify([t.project || '', f]);
      if (!fileIds.has(key)) fileIds.set(key, []);
      fileIds.get(key).push(t.id);
    }
  }
  const conflicts = [];
  for (const [key, ids] of fileIds) {
    const [,file] = JSON.parse(key);
    if (ids.length > 1) conflicts.push({ file, ids });
  }
  conflicts.sort((a, b) => (a.file < b.file ? -1 : a.file > b.file ? 1 : 0));

  // Per-agent rollup.
  const agentsMap = new Map();
  for (const t of tasks) {
    if (!agentsMap.has(t.agent)) {
      agentsMap.set(t.agent, { total: 0, done: 0, blocked: 0, durations: [] });
    }
    const a = agentsMap.get(t.agent);
    a.total += 1;
    if (t.status === 'done') a.done += 1;
    if (t.status === 'blocked') a.blocked += 1;
    if (t.startedAt && ms(t.updatedAt)>ms(t.startedAt) && ['done','blocked'].includes(t.status)) {
      a.durations.push(ms(t.updatedAt) - ms(t.startedAt));
    }
  }
  const agents = [];
  for (const [agent, a] of agentsMap) {
    agents.push({
      agent,
      total: a.total,
      done: a.done,
      blocked: a.blocked,
      avgMs: a.durations.length
        ? a.durations.reduce((x, y) => x + y, 0) / a.durations.length
        : null,
    });
  }
  agents.sort((a, b) => (a.agent < b.agent ? -1 : a.agent > b.agent ? 1 : 0));

  // Totals: unknown (all missing) => null, never 0.
  const sumKnown = (key) => {
    let sum = 0;
    let count = 0;
    for (const t of tasks) {
      const v = t[key];
      if (v !== undefined && v !== null) {
        sum += v;
        count += 1;
      }
    }
    return count ? sum : null;
  };
  const inputTokens = sumKnown('inputTokens');
  const outputTokens = sumKnown('outputTokens');
  const costUsd = tasks.every(t=>Number.isFinite(t.costUsd)) ? sumKnown('costUsd') : null;

  // Savings only where both baselineUsd and costUsd are measured.
  let savingsUsd = null;
  let savingsCount = 0;
  for (const t of tasks) {
    if (
      t.baselineUsd !== undefined && t.baselineUsd !== null &&
      t.costUsd !== undefined && t.costUsd !== null
    ) {
      savingsUsd = savingsUsd === null ? 0 : savingsUsd;
      savingsUsd += t.baselineUsd - t.costUsd;
      savingsCount += 1;
    }
  }
  if (!savingsCount) savingsUsd = null;

  return { stalled, conflicts, agents, inputTokens, outputTokens, costUsd, savingsUsd };
}

// One row per run for the picker: the one touched last comes first.
export function summarizeRuns(tasks) {
  const runs = new Map();
  for (const t of tasks) {
    const r = runs.get(t.run) || { run: t.run, at: 0, done: 0, total: 0, active: false };
    r.at = Math.max(r.at, Date.parse(t.updatedAt));
    r.total += 1;
    if (t.status === 'done') r.done += 1;
    if (['queued', 'running', 'review', 'paused'].includes(t.status)) r.active = true;
    runs.set(t.run, r);
  }
  return [...runs.values()].sort((a, b) => b.at - a.at);
}
