import { test } from 'node:test';
import { strict as assert } from 'node:assert/strict';
import { analyze, summarizeRuns } from '../public/insights.js';

const MIN = 60_000;
const NOW = 1700000000000;

function iso(ms) {
  return new Date(ms).toISOString();
}

function task(overrides) {
  return {
    id: 't',
    agent: 'a',
    status: 'queued',
    updatedAt: iso(NOW),
    ...overrides,
  };
}

test('empty input returns empty aggregates', () => {
  const result = analyze([], NOW);
  assert.deepStrictEqual(result, {
    stalled: [],
    conflicts: [],
    agents: [],
    inputTokens: null,
    outputTokens: null,
    costUsd: null,
    savingsUsd: null,
  });
});

test('stalled lists running tasks idle at least 10 minutes only', () => {
  const runningIdle = task({ id: 'r1', status: 'running', updatedAt: iso(NOW - 11 * MIN) });
  const runningFresh = task({ id: 'r2', status: 'running', updatedAt: iso(NOW - 9 * MIN) });
  const boundary = task({ id: 'r3', status: 'running', updatedAt: iso(NOW - 10 * MIN) });
  const oldDone = task({ id: 'd1', status: 'done', updatedAt: iso(NOW - 30 * MIN) });
  const oldQueued = task({ id: 'q1', status: 'queued', updatedAt: iso(NOW - 30 * MIN) });
  const oldBlocked = task({ id: 'b1', status: 'blocked', updatedAt: iso(NOW - 30 * MIN) });
  const oldReview = task({ id: 'v1', status: 'review', updatedAt: iso(NOW - 30 * MIN) });

  const result = analyze([runningIdle, runningFresh, boundary, oldDone, oldQueued, oldBlocked, oldReview], NOW);
  assert.deepStrictEqual(result.stalled.sort(), ['r1', 'r3']);
});

test('conflicts detect overlapping files among running tasks only', () => {
  const tasks = [
    task({ id: 'r1', agent: 'alice', status: 'running', files: ['a.ts', 'b.ts'], updatedAt: iso(NOW - 5 * MIN) }),
    task({ id: 'r2', agent: 'bob', status: 'running', files: ['b.ts', 'c.ts'], updatedAt: iso(NOW - 5 * MIN) }),
    task({ id: 'r3', agent: 'alice', status: 'running', files: ['a.ts'], updatedAt: iso(NOW - 5 * MIN) }),
    task({ id: 'd1', agent: 'carol', status: 'done', files: ['a.ts'], updatedAt: iso(NOW - 5 * MIN) }),
    task({ id: 'q1', agent: 'carol', status: 'queued', files: ['b.ts'], updatedAt: iso(NOW - 5 * MIN) }),
  ];

  const result = analyze(tasks, NOW);
  assert.deepStrictEqual(result.conflicts, [
    { file: 'a.ts', ids: ['r1', 'r3'] },
    { file: 'b.ts', ids: ['r1', 'r2'] },
  ]);
});

test('duplicate file within one row is counted once and never self-conflicts', () => {
  const tasks = [
    task({ id: 'r1', status: 'running', files: ['m.ts', 'm.ts'], updatedAt: iso(NOW - 5 * MIN) }),
    task({ id: 'r2', status: 'running', files: ['m.ts'], updatedAt: iso(NOW - 5 * MIN) }),
  ];

  const result = analyze(tasks, NOW);
  assert.deepStrictEqual(result.conflicts, [{ file: 'm.ts', ids: ['r1', 'r2'] }]);
  assert.deepStrictEqual(result.stalled.sort(), []);
});

test('agents roll up total, done, blocked and average lifetime ms', () => {
  const tasks = [
    task({ id: 'a1', agent: 'alice', status: 'running', updatedAt: iso(NOW - 9 * MIN), startedAt: iso(NOW - 50 * MIN) }),
    task({ id: 'a2', agent: 'alice', status: 'running', updatedAt: iso(NOW - 30 * MIN) }),
    task({ id: 'a3', agent: 'alice', status: 'done', updatedAt: iso(NOW - 4 * MIN), startedAt: iso(NOW - 20 * MIN) }),
    task({ id: 'b1', agent: 'bob', status: 'blocked', updatedAt: iso(NOW - 2 * MIN), startedAt: iso(NOW - 72 * MIN) }),
    task({ id: 'c1', agent: 'carol', status: 'queued', updatedAt: iso(NOW - 1 * MIN) }),
  ];

  const result = analyze(tasks, NOW);
  assert.deepStrictEqual(result.agents, [
    { agent: 'alice', total: 3, done: 1, blocked: 0, avgMs: 960000 },
    { agent: 'bob', total: 1, done: 0, blocked: 1, avgMs: 4200000 },
    { agent: 'carol', total: 1, done: 0, blocked: 0, avgMs: null },
  ]);
});

test('token totals sum defined values and treat missing as zero', () => {
  const tasks = [
    task({ id: 'a1', inputTokens: 100, outputTokens: 50 }),
    task({ id: 'a2', inputTokens: 200 }),
    task({ id: 'a3', outputTokens: 25 }),
    task({ id: 'a4' }),
  ];

  const result = analyze(tasks, NOW);
  assert.strictEqual(result.inputTokens, 300);
  assert.strictEqual(result.outputTokens, 75);
});

test('costUsd is null when any cost is unknown, otherwise sums known costs', () => {
  const unknown = analyze([
    task({ id: 'a1', costUsd: 0.5 }),
    task({ id: 'a2' }),
  ], NOW);
  assert.strictEqual(unknown.costUsd, null);

  const known = analyze([
    task({ id: 'a1', costUsd: 0.5 }),
    task({ id: 'a2', costUsd: 0.125 }),
  ], NOW);
  assert.strictEqual(known.costUsd, 0.625);
});

test('savingsUsd measures baseline minus cost for tasks with both', () => {
  const tasks = [
    task({ id: 'a1', costUsd: 0.5, baselineUsd: 1.0 }),
    task({ id: 'a2', costUsd: 0.25, baselineUsd: 1.0 }),
    task({ id: 'a3', costUsd: 0.125, baselineUsd: 0.125 }),
    task({ id: 'a4', baselineUsd: 1.0 }),
    task({ id: 'a5', costUsd: 0.5 }),
  ];

  const result = analyze(tasks, NOW);
  assert.strictEqual(result.savingsUsd, 1.25);
});

test('combined scenario: stalled, conflicts, agents, tokens, cost and savings', () => {
  const tasks = [
    task({ id: 't1', agent: 'alice', status: 'running', files: ['a.ts', 'b.ts'], updatedAt: iso(NOW - 9 * MIN), startedAt: iso(NOW - 50 * MIN), inputTokens: 100, outputTokens: 50, costUsd: 0.5, baselineUsd: 1.0 }),
    task({ id: 't2', agent: 'bob', status: 'running', files: ['b.ts', 'c.ts'], updatedAt: iso(NOW - 11 * MIN), startedAt: iso(NOW - 80 * MIN), inputTokens: 200, outputTokens: 100, costUsd: 0.25, baselineUsd: 1.0 }),
    task({ id: 't3', agent: 'alice', status: 'running', files: ['a.ts'], updatedAt: iso(NOW - 30 * MIN), inputTokens: 50, outputTokens: 25 }),
    task({ id: 't4', agent: 'bob', status: 'blocked', files: ['d.ts', 'd.ts'], updatedAt: iso(NOW - 2 * MIN) }),
    task({ id: 't5', agent: 'alice', status: 'done', files: ['a.ts'], updatedAt: iso(NOW - 4 * MIN), startedAt: iso(NOW - 20 * MIN), inputTokens: 30, outputTokens: 10, costUsd: 0.125, baselineUsd: 0.125 }),
    task({ id: 't6', agent: 'carol', status: 'queued', files: ['b.ts'], updatedAt: iso(NOW - 40 * MIN) }),
  ];

  const result = analyze(tasks, NOW);
  assert.deepStrictEqual(result.stalled.sort(), ['t2', 't3']);
  assert.deepStrictEqual(result.conflicts, [
    { file: 'a.ts', ids: ['t1', 't3'] },
    { file: 'b.ts', ids: ['t1', 't2'] },
  ]);
  assert.deepStrictEqual(result.agents, [
    { agent: 'alice', total: 3, done: 1, blocked: 0, avgMs: 960000 },
    { agent: 'bob', total: 2, done: 0, blocked: 1, avgMs: null },
    { agent: 'carol', total: 1, done: 0, blocked: 0, avgMs: null },
  ]);
  assert.strictEqual(result.inputTokens, 380);
  assert.strictEqual(result.outputTokens, 185);
  assert.strictEqual(result.costUsd, null);
  assert.strictEqual(result.savingsUsd, 1.25);
});

test('runs are counted, marked active and listed with the latest first', () => {
  const runs = summarizeRuns([
    task({ run: 'old', status: 'done', updatedAt: iso(NOW - 9 * MIN) }),
    task({ run: 'new', status: 'done', updatedAt: iso(NOW - 5 * MIN) }),
    task({ run: 'new', status: 'running', updatedAt: iso(NOW - 1 * MIN) }),
  ]);
  assert.deepStrictEqual(runs, [
    { run: 'new', at: NOW - 1 * MIN, done: 1, total: 2, active: true },
    { run: 'old', at: NOW - 9 * MIN, done: 1, total: 1, active: false },
  ]);
  const active = (status) => summarizeRuns([task({ run: 'r', status })])[0].active;
  assert.deepStrictEqual(['queued', 'running', 'review', 'paused', 'blocked', 'done'].filter(active), ['queued', 'running', 'review', 'paused']);
});
