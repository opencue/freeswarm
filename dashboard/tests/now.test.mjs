import test from 'node:test'
import assert from 'node:assert/strict'
import {actions, restartNote, split} from '../public/now.js'
import {deliver, queue, shown} from '../lib/tasks.js'

const now = Date.parse('2026-01-02T12:00:00Z')
const task = (id, status, more = {}) => ({id, status, updatedAt: '2026-01-02T11:00:00Z', ...more})

test('each job is in one part: waiting first, then stuck, then running', () => {
  const parts = split([
    task('a', 'running', {approval: 'Merge?'}),
    task('b', 'blocked'),
    task('c', 'blocked', {updatedAt: '2025-12-30T11:00:00Z'}),
    task('d', 'queued'),
    task('gx-e', 'review'),
    task('pr-1', 'review'),
    task('f', 'done'),
  ], now)
  const ids = list => list.map(t => t.id)
  assert.deepEqual(ids(parts.waiting), ['a', 'pr-1'])
  assert.deepEqual(ids(parts.stuck), ['b'])
  assert.deepEqual(ids(parts.running), ['d'])
})

test('a job somebody stopped on purpose is not stuck', () => {
  const parts = split([task('a', 'blocked', {note: 'Leállították.'}), task('b', 'blocked', {note: 'Hibával állt le.'})], now)
  assert.deepEqual(parts.stuck.map(t => t.id), ['b'])
})

test('a restart needs control and is offered only until the computer has answered', () => {
  const stuck = task('fcc-a', 'blocked', {controls: ['retry']})
  assert.deepEqual(actions(stuck, true), ['retry'])
  assert.deepEqual(actions(stuck, false), [])
  for (const more of [{pending: true}, {op: 'retry', receipt: 'done'}, {op: 'retry', receipt: 'failed'}, {controls: []}]) {
    assert.deepEqual(actions({...stuck, ...more}, true), [])
  }
})

test('only the receipt of a restart counts as restarted', () => {
  const worker = {id: 'fcc-a', owner: 'bridge', status: 'running', controls: ['message'], startedAt: '2026-01-02T10:00:00Z', updatedAt: '2026-01-02T11:00:00Z'}
  const answer = (op, more) => {
    assert.equal(queue([worker], {op, id: worker.id, updatedAt: worker.updatedAt, ...more}).result, 200)
    const {nonce} = worker.command
    assert.equal(deliver([worker], {action: 'consume', id: worker.id, nonce}).result.status, 200)
    assert.equal(deliver([worker], {action: 'receipt', id: worker.id, nonce, ok: true}).result.status, 200)
  }
  answer('message', {message: 'How far are you?'})
  Object.assign(worker, {status: 'blocked', controls: ['retry']})
  assert.deepEqual(actions(shown(worker), true), ['retry'])
  assert.equal(restartNote(shown(worker)), '')
  answer('retry')
  assert.deepEqual(actions(shown(worker), true), [])
  assert.equal(restartNote(shown(worker)), 'Újraindítva.')
})
