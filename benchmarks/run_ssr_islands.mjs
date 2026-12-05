#!/usr/bin/env node
/**
 * Therapy.jl SSR + Multi-Island Scaling Benchmark (n = 15 runs, 2 warmups)
 *
 * Compares 40-section static SSR pages with 1, 3, 5, and 10 distinct interactive
 * counter islands (plus 10 shared instances of a single Therapy @island) across:
 *   - Therapy.jl v0.5.0 (WasmGC)
 *   - Astro 5 + SolidJS / Preact / Svelte 5 (client:load)
 *   - Qwik 1.12 (resumable SSG)
 *
 * Usage:
 *   node benchmarks/run_ssr_islands.mjs [--runs 15] [--out benchmarks/results/ssr_islands.json]
 */

import http from 'http';
import fs from 'fs';
import path from 'path';
import zlib from 'zlib';
import { fileURLToPath } from 'url';
import { createRequire } from 'module';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);

let chromium;
try {
  ({ chromium } = await import('playwright'));
} catch {
  const pwPath = process.env.PLAYWRIGHT_PATH || path.resolve(__dirname, '../../js-framework-benchmark/webdriver-ts/node_modules/playwright/index.mjs');
  ({ chromium } = await import(pwPath));
}

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.mjs': 'application/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.wasm': 'application/wasm',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
};

function parseArgs() {
  const args = process.argv.slice(2);
  let runs = 15;
  let out = path.join(__dirname, 'results/ssr_islands.json');
  let chromeBin = fs.existsSync('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
    : undefined;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--runs' && args[i + 1]) runs = parseInt(args[++i], 10);
    else if (args[i] === '--out' && args[i + 1]) out = path.resolve(args[++i]);
    else if (args[i] === '--chrome' && args[i + 1]) chromeBin = args[++i];
  }
  return { runs, out, chromeBin };
}

function startServer(routes) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const urlPath = (req.url || '/').split('?')[0];
      for (const [prefix, dir] of Object.entries(routes)) {
        if (urlPath.startsWith(prefix)) {
          let rel = urlPath.slice(prefix.length);
          if (!rel || rel.endsWith('/')) rel += 'index.html';
          const fp = path.join(dir, rel);
          if (fs.existsSync(fp) && fs.statSync(fp).isFile()) {
            const ext = path.extname(fp);
            res.writeHead(200, {
              'Content-Type': MIME[ext] || 'application/octet-stream',
              'Cache-Control': 'no-store',
            });
            fs.createReadStream(fp).pipe(res);
            return;
          }
        }
      }
      res.writeHead(404);
      res.end('Not found: ' + urlPath);
    });
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
  });
}

function quantile(arr, q) {
  const s = [...arr].sort((a, b) => a - b);
  const pos = (s.length - 1) * q;
  const base = Math.floor(pos);
  const rest = pos - base;
  return s[base + 1] !== undefined ? s[base] + rest * (s[base + 1] - s[base]) : s[base];
}
const median = (a) => quantile(a, 0.5);
const iqr = (a) => quantile(a, 0.75) - quantile(a, 0.25);

function summarizeResources(list) {
  // Deduplicate by URL path (keep first)
  const seen = new Set();
  const uniq = [];
  for (const x of list) {
    if (!seen.has(x.path)) {
      seen.add(x.path);
      uniq.push(x);
    }
  }
  const sumKind = (k) => ({
    raw: uniq.filter((x) => x.kind === k).reduce((a, x) => a + x.raw, 0),
    gzip: uniq.filter((x) => x.kind === k).reduce((a, x) => a + x.gzip, 0),
    count: uniq.filter((x) => x.kind === k).length,
  });
  const html = sumKind('html');
  const js = sumKind('js');
  const wasm = sumKind('wasm');
  return {
    html,
    js,
    wasm,
    client_total: { raw: js.raw + wasm.raw, gzip: js.gzip + wasm.gzip },
    page_total: { raw: html.raw + js.raw + wasm.raw, gzip: html.gzip + js.gzip + wasm.gzip },
  };
}

async function measureTarget(browser, spec, runs) {
  const { url, label, mode, expectedIslands, incSelector, valSelector } = spec;
  let initialPayload = null;
  let postClickPayload = null;
  const fcpArr = [], dclArr = [], readyArr = [], clickArr = [];
  let domNodes = 0;

  for (let r = -2; r < runs; r++) {
    const context = await browser.newContext();
    const page = await context.newPage();
    const resources = [];

    page.on('response', async (resp) => {
      try {
        if (resp.status() >= 400) return;
        const buf = await resp.body();
        const gz = zlib.gzipSync(buf, { level: 9 }).length;
        const ct = resp.headers()['content-type'] || '';
        const p = new URL(resp.url()).pathname;
        let kind = 'other';
        if (p.endsWith('.html') || p.endsWith('/') || ct.includes('text/html')) kind = 'html';
        else if (p.endsWith('.wasm') || ct.includes('wasm')) kind = 'wasm';
        else if (p.endsWith('.js') || p.endsWith('.mjs') || ct.includes('javascript')) kind = 'js';
        resources.push({ path: p, kind, raw: buf.length, gzip: gz });
      } catch {}
    });

    const tNav = performance.now();
    await page.goto(url, { waitUntil: 'domcontentloaded' });

    if (mode === 'therapy') {
      await page.waitForFunction(
        (n) => document.querySelectorAll('[data-component][data-hydrated="true"]').length >= n,
        expectedIslands,
        { timeout: 15000 }
      );
    } else if (mode === 'astro') {
      await page.waitForFunction(
        (n) => {
          const all = Array.from(document.querySelectorAll('astro-island'));
          return all.length >= n && all.every((el) => !el.hasAttribute('ssr'));
        },
        expectedIslands,
        { timeout: 15000 }
      );
    } else if (mode === 'qwik') {
      await page.waitForSelector(incSelector, { timeout: 15000 });
    }

    const tReady = performance.now() - tNav;
    await page.waitForTimeout(30);
    const initSnapshot = [...resources];

    const tClick0 = performance.now();
    await page.locator(incSelector).first().click();
    await page.waitForFunction(
      (sel) => {
        const el = document.querySelector(sel);
        return el && el.textContent.trim() === '1';
      },
      valSelector,
      { timeout: 15000 }
    );
    const clickLatency = performance.now() - tClick0;
    await page.waitForTimeout(30);
    const postSnapshot = [...resources];

    const navMetrics = await page.evaluate(() => {
      const nav = performance.getEntriesByType('navigation')[0];
      const fcp = performance.getEntriesByName('first-contentful-paint')[0];
      return {
        fcp: fcp ? fcp.startTime : null,
        dcl: nav ? nav.domContentLoadedEventEnd : null,
        domNodes: document.querySelectorAll('*').length,
      };
    });

    if (r >= 0) {
      if (navMetrics.fcp != null) fcpArr.push(navMetrics.fcp);
      if (navMetrics.dcl != null) dclArr.push(navMetrics.dcl);
      readyArr.push(tReady);
      clickArr.push(clickLatency);
      domNodes = navMetrics.domNodes;
      if (!initialPayload) {
        initialPayload = summarizeResources(initSnapshot);
        postClickPayload = summarizeResources(postSnapshot);
      }
    }
    await context.close();
  }

  return {
    id: spec.id,
    label,
    framework: spec.framework,
    islands: expectedIslands,
    distinct: spec.distinct,
    runs,
    dom_nodes: domNodes,
    initial_payload: initialPayload,
    post_click_payload: postClickPayload,
    timings: {
      fcp_ms: fcpArr.length ? +median(fcpArr).toFixed(2) : null,
      dcl_ms: dclArr.length ? +median(dclArr).toFixed(2) : null,
      ready_ms: +median(readyArr).toFixed(2),
      ready_iqr_ms: +iqr(readyArr).toFixed(2),
      first_click_ms: +median(clickArr).toFixed(2),
      first_click_iqr_ms: +iqr(clickArr).toFixed(2),
    },
  };
}

async function main() {
  const { runs, out, chromeBin } = parseArgs();
  const ssrDir = path.join(__dirname, 'ssr');
  const therapyDist = path.join(ssrDir, 'dist/therapy');
  const astroDist = path.join(ssrDir, 'astro/dist');
  const qwikDist = path.join(ssrDir, 'qwik/dist');

  const { server, port } = await startServer({
    '/_astro/': path.join(astroDist, '_astro'),
    '/build/': path.join(qwikDist, 'build'),
    '/assets/': path.join(qwikDist, 'assets'),
    '/therapy/n1/': path.join(therapyDist, 'n1'),
    '/therapy/n3/': path.join(therapyDist, 'n3'),
    '/therapy/n5/': path.join(therapyDist, 'n5'),
    '/therapy/n10/': path.join(therapyDist, 'n10'),
    '/therapy/n10-shared/': path.join(therapyDist, 'n10-shared'),
    '/astro/': astroDist,
    '/qwik/': qwikDist,
  });

  const base = `http://127.0.0.1:${port}`;
  const targets = [
    // Therapy v0.5.0
    { id: 'therapy-n1', framework: 'therapy', label: 'Therapy.jl v0.5.0 (1 island)', mode: 'therapy', expectedIslands: 1, distinct: true, url: `${base}/therapy/n1/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'therapy-n3', framework: 'therapy', label: 'Therapy.jl v0.5.0 (3 distinct)', mode: 'therapy', expectedIslands: 3, distinct: true, url: `${base}/therapy/n3/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'therapy-n5', framework: 'therapy', label: 'Therapy.jl v0.5.0 (5 distinct)', mode: 'therapy', expectedIslands: 5, distinct: true, url: `${base}/therapy/n5/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'therapy-n10', framework: 'therapy', label: 'Therapy.jl v0.5.0 (10 distinct)', mode: 'therapy', expectedIslands: 10, distinct: true, url: `${base}/therapy/n10/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'therapy-n10-shared', framework: 'therapy', label: 'Therapy.jl v0.5.0 (10 shared)', mode: 'therapy', expectedIslands: 10, distinct: false, url: `${base}/therapy/n10-shared/`, incSelector: '#inc', valSelector: '#count-val' },
    // Qwik 1.12
    { id: 'qwik-n1', framework: 'qwik', label: 'Qwik 1.12 (1 island)', mode: 'qwik', expectedIslands: 1, distinct: true, url: `${base}/qwik/index.html`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'qwik-n3', framework: 'qwik', label: 'Qwik 1.12 (3 distinct)', mode: 'qwik', expectedIslands: 3, distinct: true, url: `${base}/qwik/n3.html`, incSelector: '#inc-1', valSelector: '#count-val-1' },
    { id: 'qwik-n5', framework: 'qwik', label: 'Qwik 1.12 (5 distinct)', mode: 'qwik', expectedIslands: 5, distinct: true, url: `${base}/qwik/n5.html`, incSelector: '#inc-1', valSelector: '#count-val-1' },
    { id: 'qwik-n10', framework: 'qwik', label: 'Qwik 1.12 (10 distinct)', mode: 'qwik', expectedIslands: 10, distinct: true, url: `${base}/qwik/n10.html`, incSelector: '#inc-1', valSelector: '#count-val-1' },
    // Astro 5 + Solid
    { id: 'astro-solid-n1', framework: 'astro-solid', label: 'Astro 5 + SolidJS (1 island)', mode: 'astro', expectedIslands: 1, distinct: true, url: `${base}/astro/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-solid-n3', framework: 'astro-solid', label: 'Astro 5 + SolidJS (3 distinct)', mode: 'astro', expectedIslands: 3, distinct: true, url: `${base}/astro/solid-n3/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-solid-n5', framework: 'astro-solid', label: 'Astro 5 + SolidJS (5 distinct)', mode: 'astro', expectedIslands: 5, distinct: true, url: `${base}/astro/solid-n5/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-solid-n10', framework: 'astro-solid', label: 'Astro 5 + SolidJS (10 distinct)', mode: 'astro', expectedIslands: 10, distinct: true, url: `${base}/astro/solid-n10/`, incSelector: '#inc', valSelector: '#count-val' },
    // Astro 5 + Preact
    { id: 'astro-preact-n1', framework: 'astro-preact', label: 'Astro 5 + Preact (1 island)', mode: 'astro', expectedIslands: 1, distinct: true, url: `${base}/astro/preact/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-preact-n3', framework: 'astro-preact', label: 'Astro 5 + Preact (3 distinct)', mode: 'astro', expectedIslands: 3, distinct: true, url: `${base}/astro/preact-n3/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-preact-n5', framework: 'astro-preact', label: 'Astro 5 + Preact (5 distinct)', mode: 'astro', expectedIslands: 5, distinct: true, url: `${base}/astro/preact-n5/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-preact-n10', framework: 'astro-preact', label: 'Astro 5 + Preact (10 distinct)', mode: 'astro', expectedIslands: 10, distinct: true, url: `${base}/astro/preact-n10/`, incSelector: '#inc', valSelector: '#count-val' },
    // Astro 5 + Svelte 5
    { id: 'astro-svelte-n1', framework: 'astro-svelte', label: 'Astro 5 + Svelte 5 (1 island)', mode: 'astro', expectedIslands: 1, distinct: true, url: `${base}/astro/svelte/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-svelte-n3', framework: 'astro-svelte', label: 'Astro 5 + Svelte 5 (3 distinct)', mode: 'astro', expectedIslands: 3, distinct: true, url: `${base}/astro/svelte-n3/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-svelte-n5', framework: 'astro-svelte', label: 'Astro 5 + Svelte 5 (5 distinct)', mode: 'astro', expectedIslands: 5, distinct: true, url: `${base}/astro/svelte-n5/`, incSelector: '#inc', valSelector: '#count-val' },
    { id: 'astro-svelte-n10', framework: 'astro-svelte', label: 'Astro 5 + Svelte 5 (10 distinct)', mode: 'astro', expectedIslands: 10, distinct: true, url: `${base}/astro/svelte-n10/`, incSelector: '#inc', valSelector: '#count-val' },
  ];

  const launchOpts = {
    headless: true,
    args: ['--headless=new', '--no-sandbox', '--disable-dev-shm-usage'],
  };
  if (chromeBin) launchOpts.executablePath = chromeBin;

  const browser = await chromium.launch(launchOpts);
  const browserVersion = browser.version();
  const results = {};
  try {
    for (const t of targets) {
      results[t.id] = await measureTarget(browser, t, runs);
      const r = results[t.id];
      const ip = r.initial_payload, pp = r.post_click_payload, tm = r.timings;
      console.log(
        `${r.label.padEnd(34)} | HTML=${(ip.html.gzip / 1024).toFixed(2)}KB | InitClient=${(ip.client_total.gzip / 1024).toFixed(2)}KB | PostClickClient=${(pp.client_total.gzip / 1024).toFixed(2)}KB | TotalPostClick=${(pp.page_total.gzip / 1024).toFixed(2)}KB | Ready=${tm.ready_ms}ms | 1stClick=${tm.first_click_ms}ms`
      );
    }
  } finally {
    await browser.close();
    server.close();
  }

  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(
    out,
    JSON.stringify(
      {
        meta: {
          timestamp: new Date().toISOString(),
          browser: `Chrome ${browserVersion}`,
          runs,
          warmups: 2,
          platform: `${process.platform}/${process.arch}`,
        },
        results,
      },
      null,
      2
    )
  );
  console.log(`\nSaved SSR + multi-island results to ${out}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
