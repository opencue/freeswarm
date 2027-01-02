// node --test tests/turbo_video.mjs  (fake browser: no Playwright or Chromium needed)
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { capture, checkFlow, checkUrl, main } from '../bin/fcc_turbo_video.mjs'

const URL_ = 'http://127.0.0.1:4173/app'
const flow = { steps: [
  { action: 'click', selector: '#menu' },
  { action: 'fill', selector: '#name', value: 'Test Person' },
  { action: 'scroll', y: 400 },
  { action: 'scroll', selector: '#list' },
  { action: 'drag', selector: '#card', to: '#done' },
  { action: 'expect', selector: '#saved' },
] }

// A stand-in DOM element: a field, or (with label) an element inside a label for that field.
function element(type, label) {
  const field = { type, matches: () => true }
  return label ? { matches: () => false, closest: () => ({ control: field }) } : field
}

function fake({ fail, hang, type = 'text', label, leave, videos = 1, bytes = 'webm' } = {}) {
  const seen = { calls: [], closed: [] }
  const act = async (...call) => {
    seen.calls.push(call)
    if (call[0] === hang) await new Promise(() => {})
    if (call[0] === fail) throw new Error(`${fail} broke\nstack`)
  }
  let at
  const page = {
    goto: async url => { at = url },
    url: () => at,
    mouse: { wheel: (x, y) => act('wheel', x, y) },
    locator: selector => ({ selector,
      click: () => act('click', selector).then(() => { if (leave) at = leave }),
      fill: () => assert.fail('filled through the locator, which may follow a label elsewhere'),
      elementHandle: async () => ({ evaluateHandle: async resolve => {
        const field = resolve(element(type, label))
        return { asElement: () => field && {
          evaluate: async check => check(field),
          waitForElementState: async () => {},
          fill: value => act('fill', selector, value) } }
      } }),
      scrollIntoViewIfNeeded: () => act('scroll', selector),
      dragTo: to => act('drag', selector, to.selector),
      waitFor: () => act('expect', selector) }),
  }
  seen.chromium = { launch: async options => {
    seen.launch = options
    return {
      close: async () => { seen.closed.push('browser') },
      newContext: async context => {
        seen.context = context
        return {
          route: async (_, handler) => { seen.route = handler },
          routeWebSocket: async (_, handler) => { seen.socket = handler },
          newPage: async () => page,
          close: async () => {
            seen.closed.push('context')
            for (let i = 0; i < videos; i++)
              await writeFile(path.join(context.recordVideo.dir, `v${i}.webm`), bytes)
          },
        }
      },
    }
  } }
  return seen
}

async function run(t, browser = {}, options = {}) {
  const root = await mkdtemp(path.join(tmpdir(), 'turbo-video-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const out = path.join(root, 'out')
  const seen = fake(browser)
  const result = await capture({ url: URL_, flow, out, ...options }, seen.chromium)
  return { out, seen, result, left: (await readdir(out)).filter(f => f !== '.gitignore') }
}

test('a passing flow runs every action and keeps nothing', async t => {
  const { out, seen, result, left } = await run(t)
  assert.deepEqual(result, { ok: true, failure: null, files: [], dropped: [] })
  assert.deepEqual(left, [])
  assert.deepEqual(seen.calls.map(c => c[0]), ['click', 'fill', 'wheel', 'scroll', 'drag', 'expect'])
  assert.deepEqual(seen.closed, ['context', 'browser'])
  assert.equal(await readFile(path.join(out, '.gitignore'), 'utf8'), '*\n')
})

test('a failing step keeps a private, safely named recording', async t => {
  const { result, left } = await run(t, { fail: 'drag' }, { name: 'board' })
  assert.deepEqual(result.failure, { step: 5, action: 'drag', error: 'drag broke' })
  assert.equal(left.length, 1)
  assert.match(left[0], /^board-\d{14}-[0-9a-f]{8}-1\.webm$/)
  assert.equal((await stat(result.files[0])).mode & 0o777, 0o600)
})

test('--keep retains a passing recording', async t => {
  assert.equal((await run(t, {}, { keep: true })).left.length, 1)
})

test('size, count and time limits', async t => {
  const big = await run(t, { fail: 'click', bytes: '12345' }, { maxBytes: 4 })
  assert.deepEqual([big.left, big.result.dropped], [[], ['over --max-bytes']])
  const many = await run(t, { fail: 'click', videos: 3 }, { maxFiles: 2 })
  assert.deepEqual([many.left.length, many.result.dropped], [2, ['over --max-files']])
  const slow = await run(t, { hang: 'click' }, { timeout: 20 })
  assert.equal(slow.result.failure.error, 'time limit reached')
  assert.equal(slow.left.length, 1)
})

test('runs sharing a folder cannot exceed --max-files together', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'turbo-video-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const out = path.join(root, 'out')
  const one = () => capture({ url: URL_, flow, out, maxFiles: 2 }, fake({ fail: 'click' }).chromium)
  const results = await Promise.all(Array.from({ length: 6 }, one))
  assert.equal(results.flatMap(r => r.files).length, 2)
  assert.equal((await readdir(out)).filter(f => f.endsWith('.webm')).length, 2)
  assert.ok(!(await readdir(out)).includes('.lock'))
})

test('a leftover lock keeps nothing and is not removed', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'turbo-video-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  await mkdir(path.join(root, '.lock'))
  const result = await capture({ url: URL_, flow, out: root, lockWait: 30 }, fake({ fail: 'click' }).chromium)
  assert.deepEqual(result.files, [])
  assert.match(result.dropped[0], /^output locked/)
  assert.deepEqual(await readdir(root), ['.lock'])
})

test('fresh context, and only the approved origin is reachable', async t => {
  const { seen } = await run(t)
  assert.equal(seen.context.storageState, undefined)
  assert.equal(seen.context.serviceWorkers, 'block')
  assert.equal(seen.context.acceptDownloads, false)
  assert.equal(seen.launch.proxy.bypass, '<-loopback>,http://127.0.0.1:4173,ws://127.0.0.1:4173')
  const request = url => {
    let did
    seen.route({ request: () => ({ url: () => url }), continue: () => { did = 'go' }, abort: () => { did = 'no' } })
    return did
  }
  assert.equal(request('http://127.0.0.1:4173/api'), 'go')
  for (const url of ['http://127.0.0.1:9999/', 'http://localhost:4173/', 'https://example.com/'])
    assert.equal(request(url), 'no', url)
  const socket = url => {
    let did
    seen.socket({ url: () => url, connectToServer: () => { did = 'go' }, close: () => { did = 'no' } })
    return did
  }
  assert.equal(socket('ws://127.0.0.1:4173/live'), 'go')
  for (const url of ['wss://example.com/', 'wss://127.0.0.1:4173/live', 'ws://127.0.0.1/live', 'nonsense'])
    assert.equal(socket(url), 'no', url)
})

test('a default port stays pinned to that port and scheme', async t => {
  for (const [url, port, allowed, denied] of [
    ['http://localhost/', 80, 'ws://localhost/x', ['wss://localhost/x', 'ws://localhost:3000/x']],
    ['https://localhost/', 443, 'wss://localhost:443/x', ['ws://localhost/x', 'wss://localhost:8443/x']],
  ]) {
    const { seen } = await run(t, {}, { url })
    const [scheme, live] = [url.split('//')[0], allowed.split('//')[0]]
    assert.equal(seen.launch.proxy.bypass, `<-loopback>,${scheme}//localhost:${port},${live}//localhost:${port}`)
    const socket = target => {
      let did
      seen.socket({ url: () => target, connectToServer: () => { did = 'go' }, close: () => { did = 'no' } })
      return did
    }
    assert.equal(socket(allowed), 'go')
    for (const target of denied) assert.equal(socket(target), 'no', target)
  }
})

test('password fields and leaving the origin fail the flow', async t => {
  const secret = await run(t, { type: 'password' })
  assert.equal(secret.result.failure.action, 'fill')
  assert.ok(!secret.seen.calls.some(c => c[0] === 'fill'))
  const labelled = await run(t, { type: 'password', label: true })
  assert.equal(labelled.result.failure.error, 'refusing to fill a password field')
  assert.ok(!labelled.seen.calls.some(c => c[0] === 'fill'))
  assert.equal((await run(t, { label: true })).result.ok, true)
  const away = await run(t, { leave: 'https://example.com/' })
  assert.equal(away.result.failure.error, 'page left the approved origin')
})

test('bad input is refused before a browser starts', async () => {
  for (const url of ['https://example.com/', 'file:///etc/passwd', 'http://u:p@localhost/',
    'http://localhost/?token=1', 'http://localhost.example.com/', 'nonsense'])
    assert.throws(() => checkUrl(url), url)
  for (const url of ['http://localhost:3000', 'http://app.localhost/x', 'http://[::1]:8080'])
    checkUrl(url)
  for (const bad of [null, {}, { steps: [] }, { steps: [{ action: 'eval' }] },
    { steps: [{ action: ['click'], selector: 'a' }] }, { steps: [{ action: { toString: () => 'click' }, selector: 'a' }] },
    { steps: [{ action: 'click' }] }, { steps: [{ action: 'scroll' }] },
    { steps: [{ action: 'click', selector: 'a', force: true }] }])
    assert.throws(() => checkFlow(bad))
  const chromium = { launch: () => assert.fail('launched') }
  for (const name of ['../x', 'a/b', '', '.hidden'])
    await assert.rejects(capture({ url: URL_, flow, out: 'unused', name }, chromium), /unsafe/)
})

test('CLI: help and exit codes', async t => {
  const lines = []
  const io = { log: l => lines.push(l), error: l => lines.push(l) }
  assert.equal(await main(['--help'], io), 0)
  assert.match(lines[0], /^usage:/)
  assert.equal(await main([], io), 2)
  const root = await mkdtemp(path.join(tmpdir(), 'turbo-video-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const file = path.join(root, 'flow.json')
  await writeFile(file, JSON.stringify(flow))
  const argv = ['--url', URL_, '--flow', file, '--out', path.join(root, 'out')]
  assert.equal(await main(argv, { ...io, chromium: fake().chromium }), 0)
  assert.equal(await main(argv, { ...io, chromium: fake({ fail: 'expect' }).chromium }), 1)
  assert.equal(JSON.parse(lines.at(-1)).files.length, 1)
})
