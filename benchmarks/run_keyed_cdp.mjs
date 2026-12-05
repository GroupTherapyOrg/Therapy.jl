#!/usr/bin/env node
/**
 * Therapy.jl Extended Keyed CDP Benchmark Runner
 *
 * Complements the official krausest/js-framework-benchmark runner by also
 * measuring:
 *   1. Unthrottled Script-CPU (CDP Performance.getMetrics ScriptDuration)
 *      alongside Total-Frame time (in-page click -> rAF + setTimeout(0)).
 *   2. Both V8 JSHeapUsedSize AND cross-origin-isolated total browser memory
 *      via performance.measureUserAgentSpecificMemory() at ready, 1k, AND 10k rows
 *      (capturing V8 JS heap + Blink DOM heap + WasmGC heap + Wasm linear memory).
 *   3. Batched vs per-row DOM append ablation (Therapy default vs --no-batch).
 *
 * Usage:
 *   node benchmarks/run_keyed_cdp.mjs \
 *     --krausest-dir /path/to/js-framework-benchmark \
 *     --runs 15 \
 *     --out benchmarks/results/keyed_cdp.json
 */

import http from 'http';
import fs from 'fs';
import path from 'path';
import zlib from 'zlib';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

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
};

function parseArgs() {
  const args = process.argv.slice(2);
  let runs = 15;
  let krausestDir = path.resolve(__dirname, '../../js-framework-benchmark');
  let out = path.join(__dirname, 'results/keyed_cdp.json');
  let chromeBin = fs.existsSync('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
    : undefined;
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--runs' && args[i + 1]) runs = parseInt(args[++i], 10);
    else if (args[i] === '--krausest-dir' && args[i + 1]) krausestDir = path.resolve(args[++i]);
    else if (args[i] === '--out' && args[i + 1]) out = path.resolve(args[++i]);
    else if (args[i] === '--chrome' && args[i + 1]) chromeBin = args[++i];
  }
  return { runs, krausestDir, out, chromeBin };
}

function startStaticServer(rootMap) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const urlPath = (req.url || '/').split('?')[0];
      for (const [prefix, dir] of Object.entries(rootMap)) {
        if (urlPath.startsWith(prefix)) {
          let rel = urlPath.slice(prefix.length);
          if (!rel || rel.endsWith('/')) rel += 'index.html';
          const fp = path.join(dir, rel);
          if (fs.existsSync(fp) && fs.statSync(fp).isFile()) {
            const ext = path.extname(fp);
            res.writeHead(200, {
              'Content-Type': MIME[ext] || 'application/octet-stream',
              'Cache-Control': 'no-store',
              'Cross-Origin-Opener-Policy': 'same-origin',
              'Cross-Origin-Embedder-Policy': 'require-corp',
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

async function getCdpMetrics(cdp) {
  const { metrics } = await cdp.send('Performance.getMetrics');
  const map = {};
  for (const m of metrics) map[m.name] = m.value;
  return map;
}

async function measureClick(page, cdp, selector) {
  const before = await getCdpMetrics(cdp);
  const totalMs = await page.evaluate((sel) => {
    return new Promise((resolve, reject) => {
      const el = document.querySelector(sel);
      if (!el) return reject(new Error('Missing element: ' + sel));
      const ch = new MessageChannel();
      const t0 = performance.now();
      el.click();
      ch.port1.onmessage = () => {
        void document.body.offsetHeight;
        resolve(performance.now() - t0);
      };
      ch.port2.postMessage(null);
    });
  }, selector);
  const after = await getCdpMetrics(cdp);
  const scriptMs = Math.max(0, ((after.ScriptDuration || 0) - (before.ScriptDuration || 0)) * 1000);
  const layoutMs = Math.max(0, ((after.LayoutDuration || 0) - (before.LayoutDuration || 0)) * 1000);
  return { totalMs, scriptMs, layoutMs };
}

async function measureMemory(page, cdp, includeUa = false) {
  await cdp.send('HeapProfiler.collectGarbage');
  await page.waitForTimeout(80);
  const m = await getCdpMetrics(cdp);
  const v8HeapMB = (m.JSHeapUsedSize || 0) / (1024 * 1024);
  let totalMemMB = null;
  if (includeUa) {
    try {
      totalMemMB = await page.evaluate(async () => {
        if (typeof performance.measureUserAgentSpecificMemory === 'function') {
          const out = await performance.measureUserAgentSpecificMemory();
          return out.bytes / (1024 * 1024);
        }
        return null;
      });
    } catch {}
  }
  return { v8HeapMB, totalMemMB };
}

async function benchFramework(browser, fw, runs) {
  const ops = [
    'create_1k',
    'replace_1k',
    'update_10th',
    'select_row',
    'swap_rows',
    'remove_row',
    'create_10k',
    'append_1k',
    'clear_rows',
  ];
  const samples = {};
  for (const op of ops) samples[op] = { total: [], script: [], layout: [] };
  const memReady = { v8: [], total: [] };
  const mem1k = { v8: [], total: [] };
  const mem10k = { v8: [], total: [] };
  const memClear = { v8: [], total: [] };

  let wireSummary = null;

  for (let r = -2; r < runs; r++) {
    const context = await browser.newContext();
    const page = await context.newPage();
    const cdp = await context.newCDPSession(page);
    await cdp.send('Performance.enable');
    await cdp.send('HeapProfiler.enable');

    const resources = [];
    if (!wireSummary) {
      page.on('response', async (resp) => {
        try {
          if (resp.status() >= 400) return;
          const buf = await resp.body();
          const p = new URL(resp.url()).pathname;
          if (p.endsWith('.css')) return;
          const gz = zlib.gzipSync(buf, { level: 9 }).length;
          const ext = path.extname(p);
          resources.push({ path: p, ext, raw: buf.length, gzip: gz });
        } catch {}
      });
    }

    await page.goto(fw.url, { waitUntil: 'networkidle' });
    await page.waitForSelector('#run', { timeout: 15000 });
    if (fw.id.startsWith('therapy')) {
      await page.waitForFunction(() => document.querySelector('[data-component][data-hydrated="true"]') !== null, { timeout: 15000 });
    }
    await page.waitForTimeout(30);

    if (!wireSummary) {
      const code = resources.filter((x) => x.ext === '.js' || x.ext === '.mjs' || x.ext === '.wasm');
      wireSummary = {
        code_raw: code.reduce((a, x) => a + x.raw, 0),
        code_gzip: code.reduce((a, x) => a + x.gzip, 0),
        wasm_raw: code.filter((x) => x.ext === '.wasm').reduce((a, x) => a + x.raw, 0),
        wasm_gzip: code.filter((x) => x.ext === '.wasm').reduce((a, x) => a + x.gzip, 0),
        js_raw: code.filter((x) => x.ext === '.js' || x.ext === '.mjs').reduce((a, x) => a + x.raw, 0),
        js_gzip: code.filter((x) => x.ext === '.js' || x.ext === '.mjs').reduce((a, x) => a + x.gzip, 0),
      };
    }

    if (r >= 0 && r < 3) {
      const m0 = await measureMemory(page, cdp, false);
      memReady.v8.push(m0.v8HeapMB);
    }

    const mCreate = await measureClick(page, cdp, '#run');
    if (r >= 0 && r < 3) {
      const m1 = await measureMemory(page, cdp, false);
      mem1k.v8.push(m1.v8HeapMB);
    }

    const mReplace = await measureClick(page, cdp, '#run');
    const mUpdate = await measureClick(page, cdp, '#update');
    const mSelect = await measureClick(page, cdp, 'tbody tr:nth-child(2) td:nth-child(2) a');
    const mSwap = await measureClick(page, cdp, '#swaprows');
    const mRemove = await measureClick(page, cdp, 'tbody tr:nth-child(2) td:nth-child(3) a');
    const mAppend = await measureClick(page, cdp, '#add');
    const mClear = await measureClick(page, cdp, '#clear');
    if (r >= 0 && r < 3) {
      const mc = await measureMemory(page, cdp, r === 0);
      memClear.v8.push(mc.v8HeapMB);
      if (mc.totalMemMB != null) memClear.total.push(mc.totalMemMB);
    }
    const m10k = await measureClick(page, cdp, '#runlots');
    if (r >= 0 && r < 3) {
      const m10 = await measureMemory(page, cdp, r < 2);
      mem10k.v8.push(m10.v8HeapMB);
      if (m10.totalMemMB != null) mem10k.total.push(m10.totalMemMB);
    }

    if (r >= 0) {
      const pairs = [
        ['create_1k', mCreate],
        ['replace_1k', mReplace],
        ['update_10th', mUpdate],
        ['select_row', mSelect],
        ['swap_rows', mSwap],
        ['remove_row', mRemove],
        ['append_1k', mAppend],
        ['clear_rows', mClear],
        ['create_10k', m10k],
      ];
      for (const [k, v] of pairs) {
        samples[k].total.push(v.totalMs);
        samples[k].script.push(v.scriptMs);
        samples[k].layout.push(v.layoutMs);
      }
    }

    await context.close();
  }

  const summary = {};
  for (const op of ops) {
    summary[op] = {
      total_ms: +median(samples[op].total).toFixed(2),
      total_iqr_ms: +iqr(samples[op].total).toFixed(2),
      script_ms: +median(samples[op].script).toFixed(2),
      script_iqr_ms: +iqr(samples[op].script).toFixed(2),
      layout_ms: +median(samples[op].layout).toFixed(2),
    };
  }

  return {
    id: fw.id,
    label: fw.label,
    wire: wireSummary,
    memory_mb: {
      ready_v8: +median(memReady.v8).toFixed(2),
      run1k_v8: +median(mem1k.v8).toFixed(2),
      run10k_v8: +median(mem10k.v8).toFixed(2),
      clear_v8: +median(memClear.v8).toFixed(2),
      ready_total_ua: memReady.total.length ? +median(memReady.total).toFixed(2) : null,
      run1k_total_ua: mem1k.total.length ? +median(mem1k.total).toFixed(2) : null,
      run10k_total_ua: mem10k.total.length ? +median(mem10k.total).toFixed(2) : null,
      clear_total_ua: memClear.total.length ? +median(memClear.total).toFixed(2) : null,
    },
    ops: summary,
  };
}

async function main() {
  const { runs, krausestDir, out, chromeBin } = parseArgs();

  const rootMap = {
    '/css/': path.join(krausestDir, 'css'),
    '/frameworks/': path.join(krausestDir, 'frameworks'),
    '/therapy/': path.join(__dirname, 'dist/krausest'),
    '/therapy-perrow/': path.join(__dirname, 'dist/krausest-perrow'),
  };

  const { server, port } = await startStaticServer(rootMap);
  const base = `http://127.0.0.1:${port}`;

  const frameworks = [
    { id: 'therapy', label: 'Therapy.jl v0.5.0 (batched)', url: `${base}/therapy/` },
    { id: 'therapy-perrow', label: 'Therapy.jl v0.5.0 (--no-batch)', url: `${base}/therapy-perrow/` },
    { id: 'vanillajs', label: 'VanillaJS (keyed)', url: `${base}/frameworks/keyed/vanillajs/` },
    { id: 'solid', label: 'SolidJS 1.9 (keyed)', url: `${base}/frameworks/keyed/solid/` },
    { id: 'svelte', label: 'Svelte 5.42 (keyed)', url: `${base}/frameworks/keyed/svelte/` },
    { id: 'vue', label: 'Vue 3.5 (keyed)', url: `${base}/frameworks/keyed/vue/dist/` },
    { id: 'leptos', label: 'Leptos 0.7 (Rust Wasm)', url: `${base}/frameworks/keyed/leptos/` },
    { id: 'react-hooks', label: 'React 19.2 (Hooks)', url: `${base}/frameworks/keyed/react-hooks/` },
    { id: 'netwasm-ui', label: 'NetWasm UI (C# Wasm)', url: `${base}/frameworks/keyed/netwasm-ui/bundled-dist/` },
  ];

  const launchOpts = {
    headless: true,
    args: ['--headless=new', '--no-sandbox', '--disable-dev-shm-usage', '--js-flags=--expose-gc', '--enable-benchmarking'],
  };
  if (chromeBin) launchOpts.executablePath = chromeBin;

  const browser = await chromium.launch(launchOpts);
  const browserVersion = browser.version();
  const results = {};
  try {
    for (const fw of frameworks) {
      results[fw.id] = await benchFramework(browser, fw, runs);
      const r = results[fw.id];
      const o = r.ops;
      const m = r.memory_mb;
      console.log(
        `${r.label.padEnd(32)} | 1k=${o.create_1k.total_ms}ms(JS=${o.create_1k.script_ms}) | 10k=${o.create_10k.total_ms}ms(JS=${o.create_10k.script_ms}) | 10kV8=${m.run10k_v8}MB | 10kTotalUA=${m.run10k_total_ua}MB | ClrUA=${m.clear_total_ua}MB`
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
          timing_method: 'in-page performance.now() click -> MessageChannel flush + synchronous layout (offsetHeight) + CDP ScriptDuration',
        },
        results,
      },
      null,
      2
    )
  );
  console.log(`\nSaved keyed CDP results to ${out}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
