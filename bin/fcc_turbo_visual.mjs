#!/usr/bin/env node
// Screenshot synthetic loopback fixtures and measure layout geometry for a critic.
import { mkdir, open, realpath, rename, rm, rmdir } from 'node:fs/promises'
import { realpathSync } from 'node:fs'
import http from 'node:http'
import net from 'node:net'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'

export const USAGE = `usage: fcc_turbo_visual.mjs --origin URL [--state NAME=/PATH]... [options]

Screenshot synthetic fixture previews served on loopback. Never point it at real data.

  --origin URL     loopback origin, e.g. http://127.0.0.1:3000 (localhost, *.localhost, [::1])
  --state NAME=/P  named component state, repeatable, at most 12 (default: page=/)
                   NAME is a-z, 0-9 and -; the path may have a #fragment but no query
  --phase LABEL    before or after (default: after)
  --full           widths 320,360,390,430,768,1280,1440,1920 (default: 390,1440)
  --theme THEME    light or dark (default: both)
  --out DIR        output folder (default: fcc-shots)
  -h, --help       show this help

Writes DIR/NAME-THEME-PHASE-WIDTH.png and DIR/geometry-PHASE.json.
One run per DIR and phase: an overlapping run fails and writes nothing. A killed run leaves
DIR/.geometry-PHASE.lock behind; remove that folder once no run is active.
Exit 0: captured (findings are in the JSON), 1: capture failed, 2: bad arguments.
Needs an already installed Playwright with Chromium; nothing is downloaded.`

const WIDTHS = [390, 1440]
const FULL_WIDTHS = [320, 360, 390, 430, 768, 1280, 1440, 1920]
const THEMES = ['light', 'dark']
const MAX_STATES = 12
const MAX_HEIGHT = 4000
const TIMEOUT = 15000

export function parseOrigin(value) {
  const match = /^(https?):\/\/((?:[a-z0-9-]+\.)*localhost|127\.0\.0\.1|\[::1\])(?::([0-9]{1,5}))?\/?$/i.exec(value ?? '')
  if (!match || (match[3] !== undefined && (Number(match[3]) < 1 || Number(match[3]) > 65535)))
    throw new Error('--origin must be a loopback http(s) origin without credentials, path or query')
  return new URL(value)
}

export function parseState(value, origin) {
  const match = /^([a-z0-9](?:[a-z0-9-]{0,46}[a-z0-9])?)=(\/.*)$/.exec(value)
  if (!match || !/^[\x21-\x7e]+$/.test(match[2]) || /[?\\]/.test(match[2]))
    throw new Error('--state must be NAME=/path without spaces or query')
  const url = new URL(match[2], origin)
  if (url.origin !== origin.origin) throw new Error('--state path leaves the origin')
  return { name: match[1], url: url.href }
}

export function parseCli(argv) {
  const { values } = parseArgs({
    args: argv,
    options: {
      origin: { type: 'string' }, state: { type: 'string', multiple: true },
      phase: { type: 'string', default: 'after' }, full: { type: 'boolean', default: false },
      theme: { type: 'string' }, out: { type: 'string', default: 'fcc-shots' },
      help: { type: 'boolean', short: 'h', default: false },
    },
  })
  if (values.help) return { help: true }
  const origin = parseOrigin(values.origin)
  const states = (values.state ?? ['page=/']).map(value => parseState(value, origin))
  if (states.length > MAX_STATES) throw new Error(`at most ${MAX_STATES} states`)
  if (new Set(states.map(s => s.name)).size !== states.length) throw new Error('state names must be unique')
  if (!['before', 'after'].includes(values.phase)) throw new Error('--phase must be before or after')
  if (values.theme !== undefined && !THEMES.includes(values.theme)) throw new Error('--theme must be light or dark')
  if (!values.out) throw new Error('--out must not be empty')
  return {
    origin, states, phase: values.phase, out: values.out,
    widths: values.full ? FULL_WIDTHS : WIDTHS,
    themes: values.theme ? [values.theme] : THEMES,
  }
}

// The browser's only way out: redirects and sockets are checked here too, unlike page routing.
export async function startGate(origin) {
  const port = Number(origin.port || (origin.protocol === 'https:' ? 443 : 80))
  const host = origin.hostname === '[::1]' ? '::1' : origin.hostname === '127.0.0.1' ? '127.0.0.1' : 'localhost'
  const sockets = new Set()
  const server = http.createServer((request, response) => {
    let url
    try { url = new URL(request.url) } catch {}
    if (url?.origin !== origin.origin || url.protocol !== 'http:') return response.writeHead(403).end()
    const headers = { ...request.headers, host: url.host }
    delete headers['proxy-connection']
    const upstream = http.request({ host, port, method: request.method, path: url.pathname + url.search, headers }, reply => {
      response.writeHead(reply.statusCode, reply.headers)
      reply.on('error', () => response.destroy()).pipe(response)
    })
    upstream.on('error', () => response.headersSent ? response.destroy() : response.writeHead(502).end())
    response.on('close', () => upstream.destroy())
    request.pipe(upstream)
  })
  server.on('connection', socket => {
    sockets.add(socket)
    socket.on('close', () => sockets.delete(socket))
  })
  server.on('connect', (request, client, head) => {
    client.on('error', () => client.destroy())
    // Only https needs a tunnel; on an http preview it would bypass the request checks above.
    if (origin.protocol !== 'https:' || request.url.toLowerCase() !== `${origin.hostname}:${port}`) return client.end('HTTP/1.1 403 Forbidden\r\n\r\n')
    const upstream = net.connect({ host, port }, () => {
      client.write('HTTP/1.1 200 Connection Established\r\n\r\n')
      upstream.write(head)
      client.pipe(upstream).pipe(client)
    })
    upstream.on('error', () => client.destroy())
    upstream.on('close', () => client.destroy())
    client.on('close', () => upstream.destroy())
  })
  await new Promise((resolve, reject) => server.once('error', reject).listen(0, '127.0.0.1', resolve))
  return {
    url: `http://127.0.0.1:${server.address().port}`,
    close: () => new Promise(resolve => {
      server.close(resolve)
      for (const socket of sockets) socket.destroy()
    }),
  }
}

// Runs inside the page, so it must stay self-contained.
export async function measure() {
  const pause = ms => new Promise(resolve => setTimeout(resolve, ms))
  const images = [...document.images]
  for (const image of images) image.loading = 'eager'
  await Promise.race([Promise.allSettled([document.fonts.ready, ...images.map(i => i.decode())]), pause(3000)])
  await pause(300)
  const root = document.documentElement
  const controls = [...document.querySelectorAll(
    'button,a[href],input:not([type=hidden]),select,textarea,summary,[role=button]')]
    .map(element => ({ element, box: element.getBoundingClientRect() }))
    // Boxes left of or above the page are the usual way to hide skip links.
    .filter(({ element, box }) => box.width && box.height && box.right + scrollX > 0 && box.bottom + scrollY > 0
      && element.checkVisibility({ visibilityProperty: true, opacityProperty: false }))
  const clipped = ({ element, box }) => {
    let scrollsX = false
    for (let parent = element.parentElement; parent && parent !== document.body && parent !== root; parent = parent.parentElement) {
      const style = getComputedStyle(parent)
      const edge = parent.getBoundingClientRect()
      if (/auto|scroll/.test(style.overflowX)) scrollsX = true
      if (!scrollsX && /hidden|clip/.test(style.overflowX) && (box.left < edge.left - 1 || box.right > edge.right + 1)) return true
      if (/hidden|clip/.test(style.overflowY) && (box.top < edge.top - 1 || box.bottom > edge.bottom + 1)) return true
    }
    return !scrollsX && (box.left + scrollX < -1 || box.right + scrollX > root.clientWidth + 1)
  }
  return {
    height: root.scrollHeight,
    overflowPx: Math.max(0, Math.round(root.scrollWidth - root.clientWidth)),
    brokenImages: images.filter(i => !i.complete || !i.naturalWidth).length,
    smallControls: controls.filter(({ box }) => box.width < 24 || box.height < 24).length,
    clippedControls: controls.filter(clipped).length,
  }
}

async function writeAtomic(file, data) {
  const temporary = `${file}.${process.pid}.tmp`
  const handle = await open(temporary, 'wx') // fails on a file we do not own, which stays
  try {
    try { await handle.writeFile(data) } finally { await handle.close() }
    await rename(temporary, file)
  } catch (error) {
    await rm(temporary, { force: true })
    throw error
  }
}

async function deadline(promise, ms) {
  let timer
  try {
    return await Promise.race([promise, new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error(`timed out after ${ms} ms`)), ms)
    })])
  } finally { clearTimeout(timer) }
}

async function shoot(context, origin, url, width) {
  const page = await context.newPage()
  page.setDefaultTimeout(TIMEOUT)
  const response = await page.goto(url, { waitUntil: 'load' })
  if (response && !response.ok()) throw new Error(`HTTP ${response.status()}`)
  const stayed = () => {
    if (new URL(page.url()).origin !== origin.origin) throw new Error('preview left the requested origin')
  }
  stayed()
  const { height, ...geometry } = await page.evaluate(measure)
  const png = await page.screenshot({
    fullPage: true, animations: 'disabled',
    clip: { x: 0, y: 0, width, height: Math.min(Math.max(height, 900), MAX_HEIGHT) },
  })
  stayed()
  return { png, geometry }
}

// Screenshots and manifest share names per phase, so two runs must never write them at once.
export async function capture(options, chromium) {
  await mkdir(options.out, { recursive: true })
  const folder = await realpath(options.out)
  const lock = path.join(folder, `.geometry-${options.phase}.lock`)
  try {
    await mkdir(lock)
  } catch (error) {
    if (error.code !== 'EEXIST') throw error
    throw new Error(`another ${options.phase} capture is using this folder; if none is running, remove ${lock}`)
  }
  try {
    return await publish(options, folder, chromium)
  } finally { await rmdir(lock) }
}

async function publish({ origin, states, phase, widths, themes }, folder, chromium) {
  const manifest = path.join(folder, `geometry-${phase}.json`)
  await rm(manifest, { force: true }) // a failed run must not leave an older manifest looking current
  const gate = await startGate(origin)
  const pages = []
  let browser
  try {
    browser = await chromium.launch({
      proxy: { server: gate.url, bypass: '<-loopback>' },
      args: ['--force-webrtc-ip-handling-policy=disable_non_proxied_udp'],
    })
    for (const { name, url } of states) {
      for (const theme of themes) {
        for (const width of widths) {
          const context = await browser.newContext({
            viewport: { width, height: 900 }, deviceScaleFactor: 1, colorScheme: theme,
            reducedMotion: 'reduce', serviceWorkers: 'block', acceptDownloads: false,
          })
          const file = `${name}-${theme}-${phase}-${width}.png`
          try {
            const { png, geometry } = await deadline(shoot(context, origin, url, width), TIMEOUT * 2)
            await writeAtomic(path.join(folder, file), png)
            pages.push({ name, width, theme, phase, ...geometry })
          } catch (error) {
            throw new Error(`${file}: ${error.message.split('\n')[0]}`)
          } finally { await context.close() }
        }
      }
    }
  } finally {
    try { await browser?.close() } finally { await gate.close() }
  }
  await writeAtomic(manifest, JSON.stringify({ pages }, null, 2) + '\n')
  return { manifest, pages }
}

// Installed copies only: beside this script, NODE_PATH, then Node's global folder.
function loadChromium() {
  const require = createRequire(import.meta.url)
  const global = path.resolve(path.dirname(process.execPath), '../lib/node_modules/playwright')
  for (const name of ['playwright', global]) {
    try {
      return require(name).chromium
    } catch (error) {
      if (error.code !== 'MODULE_NOT_FOUND') throw error
    }
  }
  throw new Error('Playwright is not installed here (set NODE_PATH to its node_modules); nothing was downloaded')
}

export async function main(argv, load = loadChromium) {
  let options
  try {
    options = parseCli(argv)
  } catch (error) {
    console.error(`${error.message}\n\n${USAGE}`)
    return 2
  }
  if (options.help) {
    console.log(USAGE)
    return 0
  }
  try {
    const { manifest, pages } = await capture(options, load())
    console.log(`${pages.length} screenshots, geometry: ${manifest}`)
    return 0
  } catch (error) {
    console.error(`capture failed: ${error.message}`)
    return 1
  }
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url))
  process.exitCode = await main(process.argv.slice(2))
