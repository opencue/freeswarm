#!/usr/bin/env python3
"""Take two isolated viewport captures of an explicit local preview."""
import json
import os
import re
import subprocess
import sys
from urllib.parse import urlsplit


def visual(url, *, measure=False):
    parsed = urlsplit(url)
    if (parsed.scheme not in ("http", "https") or not url.isascii()
            or re.search(r"[\s\\?#\x00-\x1f\x7f]", url)
            or not re.fullmatch(r"(?:(?:[a-zA-Z0-9-]+\.)*localhost|127\.0\.0\.1)(?::[0-9]+)?", parsed.netloc)
            or parsed.port == 0):
        raise ValueError("use a local preview URL without credentials, query or fragment")
    script = """
await taskSpaces.run('FCC visual preview', async () => {
  let failed = false
  try {
    for (const [width,height] of [[375,812],[1440,900]]) {
      await cdp('Emulation.setDeviceMetricsOverride',{width,height,mobile:false,deviceScaleFactor:1})
      const target = PREVIEW
      await page.goto(target,{waitUntil:'load'})
      const checkOrigin = async () => {
        if (await page.evaluate(() => location.origin) !== new URL(target).origin)
          throw new Error('Preview left the requested origin')
      }
      await checkOrigin()
      await page.evaluate(async () => {
        await new Promise(resolve => setTimeout(resolve, 500))
        const images = [...document.images]
        for (const image of images) image.loading = 'eager'
        await Promise.race([Promise.allSettled(images.map(i => i.decode())),
                            new Promise(resolve => setTimeout(resolve, 3000))])
      })
      const metrics = await page.evaluate(() => ({
        viewport: innerWidth,
        small: [...document.querySelectorAll('button,a[href],input,select')].filter(el => {
          const r = el.getBoundingClientRect()
          return r.width && r.height && (r.width < 24 || r.height < 24)
        }).length,
        overflow: Math.max(0,document.documentElement.scrollWidth-innerWidth),
        broken: [...document.images].filter(i => !i.complete || !i.naturalWidth).length
      }))
      await checkOrigin()
      console.log('FCC_VIEW '+JSON.stringify({width,...metrics,path:await page.screenshot()}))
      if (metrics.viewport !== width || metrics.overflow || metrics.broken) failed = true
    }
  } finally { await cdp('Emulation.clearDeviceMetricsOverride',{}) }
  if (failed && STRICT_CHECK) throw new Error('Review viewport or broken images')
})
"""
    script = script.replace("STRICT_CHECK", json.dumps(not measure))
    output = subprocess.run(["ego-browser", "nodejs"], check=True, text=True,
                            stdout=subprocess.PIPE if measure else None,
                            input=script.replace("PREVIEW", json.dumps(url)),
                            env=dict(os.environ, EGO_LINUX_TASK_SPACE_STORAGE="isolated"))
    if measure:
        views = []
        for line in output.stdout.splitlines():
            if line.startswith("FCC_VIEW "):
                data = json.loads(line[9:])
                print(json.dumps(data), file=sys.stderr)
                views.append({k: data[k] for k in ("width", "viewport", "overflow", "broken", "small")})
        if ([v["width"] for v in views] != [375, 1440]
                or any(v["width"] != v["viewport"] or any(type(n) != int or n < 0 for n in v.values())
                       for v in views)):
            raise ValueError("invalid or missing viewport captures")
        return views


def design(before, after):
    baseline, current = visual(before, measure=True), visual(after, measure=True)
    if not any(v["overflow"] or v["broken"] or v["small"] for v in current):
        raise ValueError("no measured layout issue; inspect screenshots before requesting changes")
    return ("Investigate and fix confirmed viewport overflow (px), broken images and small touch targets "
            "(under 24px, check exceptions). Preserve improvements. Before and after metrics: "
            + json.dumps([baseline, current]))
