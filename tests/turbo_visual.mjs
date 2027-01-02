import assert from 'node:assert/strict'
import { access, mkdir, mkdtemp, readFile, readdir, rm, symlink, writeFile } from 'node:fs/promises'
import http from 'node:http'
import net from 'node:net'
import { tmpdir } from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { capture, main, parseCli, parseOrigin, startGate } from '../bin/fcc_turbo_visual.mjs'

const ORIGIN = 'http://127.0.0.1:3000'
const GEOMETRY = { height: 9000, overflowPx: 4, brokenImages: 1, smallControls: 2, clippedControls: 0 }

function fakeChromium({ status = 200, finalUrl, closeFails } = {}) {
  const log = { contexts: [], clips: [], closed: 0 }
  return {
    log,
    launch: async options => {
      log.launch = options
      return {
        close: async () => { log.closed++; if (closeFails) throw new Error('browser close broke') },
        newContext: async settings => {
          log.contexts.push(settings)
          let current
          return {
            close: async () => {},
            newPage: async () => ({
              setDefaultTimeout() {},
              goto: async url => { current = finalUrl ?? url; return { ok: () => status < 400, status: () => status } },
              url: () => current,
              evaluate: async () => ({ ...GEOMETRY }),
              screenshot: async ({ clip }) => { log.clips.push(clip); return Buffer.from('png') },
            }),
          }
        },
      }
    },
  }
}

async function folder(t) {
  const out = await mkdtemp(path.join(tmpdir(), 'turbo-visual-'))
  t.after(() => rm(out, { recursive: true, force: true }))
  return out
}

test('only loopback origins are accepted', () => {
  for (const url of [ORIGIN, 'http://localhost', 'https://web.localhost:3010/', 'http://[::1]:80'])
    assert.ok(parseOrigin(url))
  for (const url of [undefined, '', 'http://example.com', 'http://localhost.example.com', 'http://user:pw@localhost',
    'http://localhost/path', 'http://localhost?t=1', 'file:///etc/passwd', 'http://127.0.0.1:0', 'http://127.0.0.1:70000',
    'http://0.0.0.0', 'http://10.0.0.1'])
    assert.throws(() => parseOrigin(url), /loopback/, String(url))
})

test('defaults, full matrix and argument errors', () => {
  const base = ['--origin', ORIGIN]
  const plain = parseCli(base)
  assert.deepEqual([plain.widths, plain.themes, plain.phase, plain.out], [[390, 1440], ['light', 'dark'], 'after', 'fcc-shots'])
  assert.deepEqual(plain.states, [{ name: 'page', url: `${ORIGIN}/` }])
  assert.deepEqual(parseCli([...base, '--full']).widths, [320, 360, 390, 430, 768, 1280, 1440, 1920])
  assert.equal(parseCli([...base, '--state', 'menu-open=/c#open']).states[0].url, `${ORIGIN}/c#open`)
  for (const bad of [['--state', '../x=/'], ['--state', 'a=//example.com/'], ['--state', 'a=/?token=1'],
    ['--state', 'a=http://example.com'], ['--state', 'a=/', '--state', 'a=/b'], ['--phase', 'during'],
    ['--theme', 'blue'], ['--out', ''], ['--unknown'],
    Array.from({ length: 13 }, (_, i) => ['--state', `s${i}=/`]).flat()])
    assert.throws(() => parseCli([...base, ...bad]), undefined, bad.join(' '))
})

test('captures the matrix in fresh contexts and writes the manifest', async t => {
  const out = await folder(t)
  const chromium = fakeChromium()
  const options = parseCli(['--origin', ORIGIN, '--state', 'card=/card', '--phase', 'before', '--out', out])
  await capture(options, chromium)
  assert.deepEqual((await readdir(out)).sort(), ['card-dark-before-1440.png', 'card-dark-before-390.png',
    'card-light-before-1440.png', 'card-light-before-390.png', 'geometry-before.json'])
  const { pages } = JSON.parse(await readFile(path.join(out, 'geometry-before.json'), 'utf8'))
  assert.deepEqual(pages[0], { name: 'card', width: 390, theme: 'light', phase: 'before',
    overflowPx: 4, brokenImages: 1, smallControls: 2, clippedControls: 0 })
  assert.equal(pages.length, 4)
  assert.equal(chromium.log.contexts.length, 4)
  assert.ok(chromium.log.contexts.every(c => c.serviceWorkers === 'block' && !c.storageState && !c.httpCredentials))
  assert.ok(chromium.log.clips.every(clip => clip.height === 4000))
  assert.match(chromium.log.launch.proxy.server, /^http:\/\/127\.0\.0\.1:\d+$/)
  assert.equal(chromium.log.closed, 1)
})

test('error pages and foreign redirects fail and leave no stale manifest', async t => {
  const out = await folder(t)
  const options = parseCli(['--origin', ORIGIN, '--out', out])
  for (const [settings, message] of [[{ status: 500 }, /HTTP 500/], [{ finalUrl: 'http://example.com/' }, /left the requested origin/]]) {
    await writeFile(path.join(out, 'geometry-after.json'), '{}')
    const chromium = fakeChromium(settings)
    await assert.rejects(capture(options, chromium), message)
    await assert.rejects(access(path.join(out, 'geometry-after.json')))
    assert.equal(chromium.log.closed, 1)
  }
})

test('command exit codes', async t => {
  const out = await folder(t)
  t.mock.method(console, 'log', () => {})
  t.mock.method(console, 'error', () => {})
  const missing = () => { throw new Error('Playwright is not installed here') }
  assert.equal(await main(['--help'], missing), 0)
  assert.equal(await main(['--origin', 'http://example.com'], missing), 2)
  assert.equal(await main(['--origin', ORIGIN, '--out', out], missing), 1)
  assert.equal(await main(['--origin', ORIGIN, '--out', out], () => fakeChromium()), 0)
})

test('the gate forwards only the allowed origin', async t => {
  const server = http.createServer((request, response) => response.end(`ok ${request.url}`))
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
  const { port } = server.address()
  const gate = await startGate(new URL(`http://127.0.0.1:${port}`))
  t.after(async () => { await gate.close(); server.close() })
  const proxy = new URL(gate.url)
  const get = url => new Promise((resolve, reject) => http.get(
    { host: proxy.hostname, port: proxy.port, path: url, agent: false }, response => {
      let body = ''
      response.on('data', chunk => { body += chunk }).on('end', () => resolve([response.statusCode, body]))
    }).on('error', reject))
  assert.deepEqual(await get(`http://127.0.0.1:${port}/a?b=1`), [200, 'ok /a?b=1'])
  for (const url of ['http://example.com/', `http://localhost:${port}/`, 'http://127.0.0.1:1/', '/relative'])
    assert.equal((await get(url))[0], 403, url)
  const connect = target => new Promise((resolve, reject) => {
    const socket = net.connect(Number(proxy.port), proxy.hostname, () => socket.write(`CONNECT ${target} HTTP/1.1\r\nHost: ${target}\r\n\r\n`))
    socket.once('data', data => { resolve(String(data).split(' ')[1]); socket.destroy() }).on('error', reject)
  })
  assert.equal(await connect(`127.0.0.1:${port}`), '403')
  assert.equal(await connect('example.com:443'), '403')

  const secure = await startGate(new URL(`https://127.0.0.1:${port}`))
  t.after(() => secure.close())
  const tunnel = target => new Promise((resolve, reject) => {
    const socket = net.connect(Number(new URL(secure.url).port), '127.0.0.1',
      () => socket.write(`CONNECT ${target} HTTP/1.1\r\nHost: ${target}\r\n\r\n`))
    socket.once('data', data => { resolve(String(data).split(' ')[1]); socket.destroy() }).on('error', reject)
  })
  assert.equal(await tunnel(`127.0.0.1:${port}`), '200')
  assert.equal(await tunnel('127.0.0.1:1'), '403')
})

test('the proxy is closed even when closing the browser fails', async t => {
  const out = await folder(t)
  const chromium = fakeChromium({ closeFails: true })
  await assert.rejects(capture(parseCli(['--origin', ORIGIN, '--out', out]), chromium), /browser close broke/)
  const proxy = new URL(chromium.log.launch.proxy.server)
  await assert.rejects(new Promise((resolve, reject) => {
    const socket = net.connect(Number(proxy.port), proxy.hostname, () => { socket.destroy(); resolve() })
    socket.on('error', reject)
  }), { code: 'ECONNREFUSED' })
})

test('a temporary file that is not ours is left alone', async t => {
  const out = await folder(t)
  const foreign = `geometry-after.json.${process.pid}.tmp`
  await writeFile(path.join(out, foreign), 'keep')
  await assert.rejects(capture(parseCli(['--origin', ORIGIN, '--out', out]), fakeChromium()), { code: 'EEXIST' })
  assert.equal(await readFile(path.join(out, foreign), 'utf8'), 'keep')
})

// Holds the first launch open, so another run can be started while the first one is active.
function heldChromium() {
  const chromium = fakeChromium()
  let release, entered
  const gate = new Promise(resolve => { release = resolve })
  const started = new Promise(resolve => { entered = resolve })
  return {
    started, release,
    launch: async options => { entered(); await gate; return chromium.launch(options) },
  }
}

test('an overlapping run of the same phase fails without touching the output', async t => {
  const out = await folder(t)
  const alias = `${out}-alias`
  await symlink(out, alias)
  t.after(() => rm(alias, { force: true }))
  const options = parseCli(['--origin', ORIGIN, '--out', out])
  const held = heldChromium()
  const first = capture(options, held)
  t.after(async () => { held.release(); await first.catch(() => {}) })
  await held.started
  await writeFile(path.join(out, 'geometry-after.json'), 'first')
  for (const target of [out, alias]) {
    const second = fakeChromium()
    await assert.rejects(capture({ ...options, out: target }, second), /another after capture/)
    assert.equal(second.log.launch, undefined)
  }
  assert.equal(await readFile(path.join(out, 'geometry-after.json'), 'utf8'), 'first')
  held.release()
  assert.equal((await first).pages.length, 4)
  assert.ok((await readdir(out)).every(name => !name.endsWith('.lock')))
  await capture(options, fakeChromium())
})

test('of two runs started at once only one publishes', async t => {
  const out = await folder(t)
  const options = parseCli(['--origin', ORIGIN, '--out', out])
  const runs = [fakeChromium(), fakeChromium()]
  const results = await Promise.allSettled(runs.map(chromium => capture(options, chromium)))
  assert.deepEqual(results.map(r => r.status).sort(), ['fulfilled', 'rejected'])
  assert.match(results.find(r => r.status === 'rejected').reason.message, /another after capture/)
  assert.equal(runs.filter(chromium => chromium.log.launch).length, 1)
})

test('before and after may run at the same time', async t => {
  const out = await folder(t)
  const held = heldChromium()
  const before = capture(parseCli(['--origin', ORIGIN, '--phase', 'before', '--out', out]), held)
  t.after(async () => { held.release(); await before.catch(() => {}) })
  await held.started
  await capture(parseCli(['--origin', ORIGIN, '--out', out]), fakeChromium())
  held.release()
  await before
  assert.equal((await readdir(out)).filter(name => name.startsWith('geometry-')).length, 2)
})

test('a leftover lock fails the run and is left in place', async t => {
  const out = await folder(t)
  await mkdir(path.join(out, '.geometry-after.lock'))
  await writeFile(path.join(out, 'geometry-after.json'), 'keep')
  t.mock.method(console, 'error', () => {})
  assert.equal(await main(['--origin', ORIGIN, '--out', out], () => fakeChromium()), 1)
  assert.deepEqual((await readdir(out)).sort(), ['.geometry-after.lock', 'geometry-after.json'])
})
