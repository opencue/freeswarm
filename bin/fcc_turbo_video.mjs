#!/usr/bin/env node
// Record a synthetic UI flow against a loopback preview; keep the WebM only when it fails.
// Recordings stay on local disk. Nothing here uploads or publishes them.
import { randomBytes } from 'node:crypto'
import { constants, rmSync } from 'node:fs'
import { chmod, copyFile, lstat, mkdir, mkdtemp, readdir, readFile, realpath, rm, rmdir, stat, writeFile } from 'node:fs/promises'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { parseArgs } from 'node:util'

const HELP = `usage: fcc_turbo_video.mjs --url URL --flow FLOW.json --out DIR [options]

Runs a UI flow in a fresh browser context (no saved auth) and keeps a WebM only if it
fails. The network is limited to the URL's loopback origin. Use synthetic data only:
recordings can show everything on the page. They are never uploaded.

  --name NAME       file name prefix: letters, digits, - and _ (default: flow)
  --width N         viewport width, 200-1920 (default: 1440)
  --height N        viewport height, 200-1920 (default: 900)
  --keep            keep the recording of a passing flow too
  --timeout MS      time limit for the whole flow, 1-120000 (default: 30000)
  --max-bytes N     largest recording to keep (default: 26214400)
  --max-files N     most .webm files DIR may hold; nothing old is deleted (default: 10)

FLOW.json: {"steps":[...]}, 1-100 steps, each one of
  {"action":"click","selector":S}              buttons, menus and menu entries
  {"action":"fill","selector":S,"value":TEXT}  synthetic text; password fields are refused
  {"action":"scroll","selector":S}  or  {"action":"scroll","x":N,"y":N}
  {"action":"drag","selector":S,"to":S}        drag and drop
  {"action":"expect","selector":S}             fail unless S becomes visible

Exit code: 0 passed, 1 flow failed, 2 usage or setup error. Prints one JSON line.
Needs the already installed "playwright" package and its Chromium.`

const FIELDS = { click: ['selector'], fill: ['selector', 'value'], scroll: ['selector', 'x', 'y'],
  drag: ['selector', 'to'], expect: ['selector'] }

export function checkUrl(url) {
  const parsed = URL.canParse(url) ? new URL(url) : null
  if (!parsed || !['http:', 'https:'].includes(parsed.protocol)
      || !/^(([a-z0-9-]+\.)*localhost|127\.0\.0\.1|\[::1\])$/.test(parsed.hostname)
      || parsed.username || parsed.password || parsed.search || parsed.hash || parsed.port === '0')
    throw new Error('use a loopback URL without credentials, query or fragment')
  return parsed
}

export function checkFlow(flow) {
  const steps = flow?.steps
  if (!Array.isArray(steps) || !steps.length || steps.length > 100)
    throw new Error('flow needs 1-100 steps')
  const text = (v, max) => typeof v === 'string' && v.length <= max
  steps.forEach((step, i) => {
    const bad = why => { throw new Error(`step ${i + 1}: ${why}`) }
    if (!step || typeof step.action !== 'string' || !Object.hasOwn(FIELDS, step.action)) bad('unknown action')
    if (Object.keys(step).some(k => k !== 'action' && !FIELDS[step.action].includes(k))) bad('unknown field')
    const wheel = step.action === 'scroll' && step.selector === undefined
    if (wheel) {
      const offsets = [step.x ?? 0, step.y ?? 0]
      if (!offsets.every(n => Number.isFinite(n) && Math.abs(n) <= 100000) || offsets.every(n => !n))
        bad('scroll needs a selector or a non-zero x/y')
      return
    }
    if (!text(step.selector, 500) || !step.selector) bad('selector required')
    if (step.action === 'fill' && !text(step.value, 1000)) bad('value must be a string up to 1000 characters')
    if (step.action === 'drag' && (!text(step.to, 500) || !step.to)) bad('to required')
  })
  return steps
}

// Counting and copying must not interleave between runs that share a folder. A leftover lock is
// never broken automatically: two waiters could both break it and exceed the limit.
async function withLock(out, wait, work) {
  const lock = path.join(out, '.lock')
  const until = Date.now() + wait
  for (;;) {
    try { await mkdir(lock); break } catch (error) {
      if (error.code !== 'EEXIST') throw error
      if (Date.now() >= until) return false
      await new Promise(resolve => setTimeout(resolve, 25))
    }
  }
  try { await work() } finally { await rmdir(lock) }
  return true
}

function limit(value, fallback, min, max, label) {
  const n = value === undefined ? fallback : Number(value)
  if (!Number.isInteger(n) || n < min || n > max) throw new Error(`${label} must be ${min}-${max}`)
  return n
}

async function runStep(page, step, timeout) {
  if (step.action === 'scroll' && step.selector === undefined)
    return page.mouse.wheel(step.x ?? 0, step.y ?? 0)
  const target = page.locator(step.selector)
  if (step.action === 'click') return target.click({ timeout })
  if (step.action === 'scroll') return target.scrollIntoViewIfNeeded({ timeout })
  if (step.action === 'drag') return target.dragTo(page.locator(step.to), { timeout })
  if (step.action === 'expect') return target.waitFor({ state: 'visible', timeout })
  // fill() follows a label to its control, so resolve that control first, then check and fill the same element.
  const found = await target.elementHandle({ timeout })
  const field = (await found.evaluateHandle(node =>
    node.matches('input, textarea') || node.isContentEditable ? node : node.closest('label')?.control ?? null)).asElement()
  if (!field) throw new Error('fill needs an input, textarea or editable element')
  // All the waiting comes before the check: with force, fill() itself waits for nothing.
  await field.waitForElementState('visible', { timeout })
  await field.waitForElementState('editable', { timeout })
  if (await field.evaluate(el => el.type === 'password'))
    throw new Error('refusing to fill a password field')
  return field.fill(step.value, { timeout, force: true })
}

// Explicit even when default: URL.host omits it, and a portless bypass rule matches every port.
const portOf = url => url.port || (url.protocol === 'https:' ? '443' : '80')
const socketScheme = origin => origin.protocol === 'https:' ? 'wss:' : 'ws:'

function launchOptions(origin) {
  const address = `${origin.hostname}:${portOf(origin)}`
  return {
    headless: true,
    // Route handlers do not see redirect targets, so also send every other origin to a dead proxy.
    proxy: { server: 'http://127.0.0.1:1', bypass: `<-loopback>,${origin.protocol}//${address},${socketScheme(origin)}//${address}` },
    args: ['--force-webrtc-ip-handling-policy=disable_non_proxied_udp'],
  }
}

export async function capture(options, chromium) {
  const origin = checkUrl(options.url)
  const steps = checkFlow(options.flow)
  const name = options.name ?? 'flow'
  if (!/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(name)) throw new Error('unsafe --name')
  const viewport = { width: limit(options.width, 1440, 200, 1920, '--width'),
    height: limit(options.height, 900, 200, 1920, '--height') }
  const timeout = limit(options.timeout, 30000, 1, 120000, '--timeout')
  const maxBytes = limit(options.maxBytes, 26214400, 1, 104857600, '--max-bytes')
  const maxFiles = limit(options.maxFiles, 10, 1, 100, '--max-files')
  if (!options.out) throw new Error('--out is required')
  const out = path.resolve(options.out)

  // A directory we create ignores itself, so recordings are not committed by accident.
  if (await mkdir(out, { recursive: true, mode: 0o700 }))
    await writeFile(path.join(out, '.gitignore'), '*\n', { flag: 'wx' })
      .catch(e => { if (e.code !== 'EEXIST') throw e })  // another run made it
  const temp = await mkdtemp(path.join(out, '.recording-'))
  const discard = () => rmSync(temp, { recursive: true, force: true })
  process.once('exit', discard)
  try {
    const browser = await chromium.launch(launchOptions(origin))
    let failure = null
    try {
      const context = await browser.newContext({ viewport, acceptDownloads: false,
        serviceWorkers: 'block', recordVideo: { dir: temp, size: viewport } })
      const same = url => {
        try {
          const { protocol, hostname, port } = new URL(url)
          return protocol === socketScheme(origin) && hostname === origin.hostname
            && portOf({ protocol: origin.protocol, port }) === portOf(origin)
        } catch { return false }
      }
      await context.route('**/*', route => {
        const url = new URL(route.request().url())
        return url.origin === origin.origin ? route.continue() : route.abort('blockedbyclient')
      })
      await context.routeWebSocket('**/*', socket =>
        same(socket.url()) ? socket.connectToServer() : socket.close())

      let at = 0, expired = false, timer
      const deadline = Date.now() + timeout
      const left = () => Math.max(1, deadline - Date.now())
      const flow = async () => {
        const page = await context.newPage()
        const checkOrigin = () => {
          if (new URL(page.url()).origin !== origin.origin) throw new Error('page left the approved origin')
        }
        const response = await page.goto(origin.href, { waitUntil: 'load', timeout: left() })
        if (response && response.status() >= 400) throw new Error(`page answered ${response.status()}`)
        checkOrigin()
        for (const step of steps) {
          if (expired) return
          at++
          await runStep(page, step, left())
          checkOrigin()
        }
      }
      try {
        await Promise.race([flow(), new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error('time limit reached')), timeout)
        })])
      } catch (error) {
        failure = { step: at, action: steps[at - 1]?.action ?? 'open',
          error: String(error?.message ?? error).split('\n')[0].slice(0, 300) }
      } finally {
        expired = true
        clearTimeout(timer)
        await context.close()  // finishes the video files
      }
    } finally {
      await browser.close()
    }

    const files = [], dropped = []
    if (failure || options.keep) {
      const stamp = `${new Date().toISOString().replace(/\D/g, '').slice(0, 14)}-${randomBytes(4).toString('hex')}`
      const locked = await withLock(out, options.lockWait ?? 10000, async () => {
        let held = (await readdir(out)).filter(f => f.endsWith('.webm')).length
        let index = 0
        for (const entry of (await readdir(temp)).filter(f => f.endsWith('.webm')).sort()) {
          const source = path.join(temp, entry)
          const { size } = await stat(source)
          if (!size) dropped.push('empty recording')
          else if (size > maxBytes) dropped.push('over --max-bytes')
          else if (held >= maxFiles) dropped.push('over --max-files')
          else {
            const target = path.join(out, `${name}-${stamp}-${++index}.webm`)
            await chmod(source, 0o600)
            await copyFile(source, target, constants.COPYFILE_EXCL)  // never overwrites
            files.push(target)
            held++
          }
        }
      })
      if (!locked) dropped.push(`output locked; if no other run is active, remove ${path.join(out, '.lock')}`)
    }
    return { ok: !failure, failure, files, dropped }
  } finally {
    process.removeListener('exit', discard)
    await rm(temp, { recursive: true, force: true })
  }
}

export async function main(argv, { chromium, log = console.log, error = console.error } = {}) {
  try {
    const { values } = parseArgs({ args: argv, options: {
      help: { type: 'boolean', short: 'h' }, keep: { type: 'boolean' }, url: { type: 'string' },
      flow: { type: 'string' }, out: { type: 'string' }, name: { type: 'string' },
      width: { type: 'string' }, height: { type: 'string' }, timeout: { type: 'string' },
      'max-bytes': { type: 'string' }, 'max-files': { type: 'string' } } })
    if (values.help) { log(HELP); return 0 }
    if (!values.url || !values.flow || !values.out) throw new Error('--url, --flow and --out are required')
    const info = await lstat(values.flow)
    if (!info.isFile() || info.size > 65536) throw new Error('--flow must be a regular file up to 64 KiB')
    chromium ??= createRequire(import.meta.url)('playwright').chromium
    const result = await capture({ ...values, flow: JSON.parse(await readFile(values.flow, 'utf8')),
      maxBytes: values['max-bytes'], maxFiles: values['max-files'] }, chromium)
    log(JSON.stringify(result))
    return result.ok ? 0 : 1
  } catch (failure) {
    error(`fcc_turbo_video: ${String(failure?.message ?? failure).split('\n')[0]}`)
    return 2
  }
}

if (process.argv[1] && await realpath(process.argv[1]).catch(() => '') === fileURLToPath(import.meta.url))
  process.exitCode = await main(process.argv.slice(2))
