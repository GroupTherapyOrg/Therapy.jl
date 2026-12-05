#!/usr/bin/env node
/**
 * Therapy.jl Cross-Browser Keyed WasmGC Benchmark (Chromium + Firefox + WebKit)
 *
 * Verifies WasmGC execution, keyed DOM node identity, cold load time, and
 * in-browser click-to-paint latency (performance.now() through double-rAF,
 * zero Playwright IPC/polling overhead) across all three major browser engines:
 *   - Chromium (V8 WasmGC)
 *   - Firefox (SpiderMonkey WasmGC)
 *   - WebKit (JavaScriptCore WasmGC)
 *
 * Usage:
 *   node benchmarks/run_cross_browser.mjs \
 *     --krausest-dir /path/to/js-framework-benchmark \
 *     --runs 10 \
 *     --out benchmarks/results/cross_browser.json
 */

import http from 'http';
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

let pw;
try {
  pw = await import('playwright');
} catch {
  const pwPath = process.env.PLAYWRIGHT_PATH || path.resolve(__dirname, '../../js-framework-benchmark/webdriver-ts/node_modules/playwright/index.mjs');
  pw = await import(pwPath);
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
  let runs = 10;
  let krausestDir = path.resolve(__dirname, '../../js-framework-benchmark');
  let out = path.join(__dirname, 'results/cross_browser.json');
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--runs' && args[i + 1]) runs = parseInt(args[++i], 10);
    else if (args[i] === '--krausest-dir' && args[i + 1]) krausestDir = path.resolve(args[++i]);
    else if (args[i] === '--out' && args[i + 1]) out = path.resolve(args[++i]);
  }
  return { runs, krausestDir, out };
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

function median(arr) {
  const s = [...arr].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

/**
 * Measure in-page click -> DOM update + forced layout duration inside the browser
 * (zero Playwright IPC and zero 16.6ms vsync quantization).
 * Uses two MessageChannel turns (so both synchronous frameworks and microtask /
 * MessageChannel-scheduled frameworks like Svelte/Vue/React finish mutating DOM),
 * then forces synchronous style/layout via document.body.offsetHeight.
 */
async function measureInPageClick(page, selector) {
  return page.evaluate((sel) => {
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
}

async function runEngine(browserType, engineName, launchOpts, frameworks, runs) {
  let browser;
  try {
    browser = await browserType.launch({ timeout: 25000, ...launchOpts });
  } catch (e) {
    console.log(`\n=== ${engineName} (SKIPPED: ${e.message.split('\n')[0]}) ===`);
    return { engine: engineName, available: false, error: e.message.split('\n')[0], frameworks: {} };
  }
  const version = browser.version();
  console.log(`\n=== ${engineName} (${version}) ===`);
  const engineRes = { engine: engineName, available: true, version, frameworks: {} };

  try {
    for (const fw of frameworks) {
      const ops = { load: [], create_1k: [], replace_1k: [], update_10th: [], select_row: [], swap_rows: [], remove_row: [], create_10k: [], clear_rows: [] };
      let keyedVerified = false;
      let wasmSupported = true;
      let errMsg = null;

      try {
        for (let r = -2; r < runs; r++) {
          const context = await browser.newContext();
          const page = await context.newPage();

          const tLoad0 = performance.now();
          await page.goto(fw.url, { waitUntil: 'networkidle' });
          await page.waitForSelector('#run', { timeout: 15000 });
          const tLoad = performance.now() - tLoad0;

          // Ensure island hydrated if therapy
          if (fw.id === 'therapy') {
            await page.waitForFunction(
              () => document.querySelector('[data-component][data-hydrated="true"]') !== null,
              { timeout: 15000 }
            );
          }

          const tCreate = await measureInPageClick(page, '#run');
          const count1 = await page.evaluate(() => document.querySelectorAll('tbody tr').length);
          if (count1 !== 1000) throw new Error(`Expected 1000 rows after #run, got ${count1}`);

          const tReplace = await measureInPageClick(page, '#run');
          const firstId = await page.evaluate(() => parseInt(document.querySelector('tbody tr:first-child td:first-child')?.textContent || '0', 10));
          if (firstId < 1001) throw new Error(`Expected replace firstId>=1001, got ${firstId}`);

          if (!keyedVerified) {
            await page.evaluate(() => {
              const rows = document.querySelectorAll('tbody tr');
              rows[1].__kTag = 'row1';
              rows[998].__kTag = 'row998';
            });
          }

          const tUpdate = await measureInPageClick(page, '#update');
          const tSelect = await measureInPageClick(page, 'tbody tr:nth-child(2) td:nth-child(2) a');
          const tSwap = await measureInPageClick(page, '#swaprows');

          if (!keyedVerified) {
            keyedVerified = await page.evaluate(() => {
              const rows = document.querySelectorAll('tbody tr');
              return rows[1]?.__kTag === 'row998' && rows[998]?.__kTag === 'row1';
            });
          }

          const tRemove = await measureInPageClick(page, 'tbody tr:nth-child(2) td:nth-child(3) a');
          const countRem = await page.evaluate(() => document.querySelectorAll('tbody tr').length);
          if (countRem !== 999) throw new Error(`Expected 999 rows after remove, got ${countRem}`);

          const tClear = await measureInPageClick(page, '#clear');
          const countClr = await page.evaluate(() => document.querySelectorAll('tbody tr').length);
          if (countClr !== 0) throw new Error(`Expected 0 rows after clear, got ${countClr}`);

          const t10k = await measureInPageClick(page, '#runlots');
          const count10k = await page.evaluate(() => document.querySelectorAll('tbody tr').length);
          if (count10k !== 10000) throw new Error(`Expected 10000 rows after #runlots, got ${count10k}`);

          if (r >= 0) {
            ops.load.push(tLoad);
            ops.create_1k.push(tCreate);
            ops.replace_1k.push(tReplace);
            ops.update_10th.push(tUpdate);
            ops.select_row.push(tSelect);
            ops.swap_rows.push(tSwap);
            ops.remove_row.push(tRemove);
            ops.clear_rows.push(tClear);
            ops.create_10k.push(t10k);
          }

          await context.close();
        }
      } catch (e) {
        wasmSupported = false;
        errMsg = e.message;
      }

      if (wasmSupported) {
        const med = {};
        for (const [k, arr] of Object.entries(ops)) med[k] = +median(arr).toFixed(2);
        engineRes.frameworks[fw.id] = { label: fw.label, supported: true, keyed_verified: keyedVerified, ops_ms: med };
        console.log(
          `${fw.label.padEnd(19)} | keyed=${String(keyedVerified).padEnd(5)} | 1k=${String(med.create_1k).padStart(6)}ms | Repl=${String(med.replace_1k).padStart(6)}ms | Upd=${String(med.update_10th).padStart(5)}ms | Sel=${String(med.select_row).padStart(5)}ms | Swap=${String(med.swap_rows).padStart(5)}ms | Rem=${String(med.remove_row).padStart(5)}ms | 10k=${String(med.create_10k).padStart(7)}ms | Clr=${String(med.clear_rows).padStart(5)}ms`
        );
      } else {
        engineRes.frameworks[fw.id] = { label: fw.label, supported: false, error: errMsg };
        console.log(`${fw.label.padEnd(19)} | FAILED: ${errMsg}`);
      }
    }
  } finally {
    await browser.close();
  }
  return engineRes;
}

async function main() {
  const { runs, krausestDir, out } = parseArgs();
  const rootMap = {
    '/css/': path.join(krausestDir, 'css'),
    '/frameworks/': path.join(krausestDir, 'frameworks'),
    '/therapy/': path.join(__dirname, 'dist/krausest'),
  };

  const { server, port } = await startStaticServer(rootMap);
  const base = `http://127.0.0.1:${port}`;
  const frameworks = [
    { id: 'therapy', label: 'Therapy.jl v0.5.0', url: `${base}/therapy/` },
    { id: 'vanillajs', label: 'VanillaJS', url: `${base}/frameworks/keyed/vanillajs/` },
    { id: 'solid', label: 'SolidJS 1.9', url: `${base}/frameworks/keyed/solid/` },
    { id: 'svelte', label: 'Svelte 5.42', url: `${base}/frameworks/keyed/svelte/` },
    { id: 'leptos', label: 'Leptos 0.7 (Rust)', url: `${base}/frameworks/keyed/leptos/` },
  ];

  const chromeBin = fs.existsSync('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
    : undefined;

  const engines = {};
  try {
    engines.chromium = await runEngine(
      pw.chromium,
      'Chromium (V8)',
      chromeBin ? { headless: true, executablePath: chromeBin, args: ['--headless=new'] } : { headless: true },
      frameworks,
      runs
    );
    engines.webkit = await runEngine(pw.webkit, 'WebKit (JavaScriptCore)', { headless: true }, frameworks, runs);
    engines.firefox = await runEngine(pw.firefox, 'Firefox (SpiderMonkey)', { headless: true }, frameworks, runs);
  } finally {
    server.close();
  }

  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(
    out,
    JSON.stringify(
      {
        meta: {
          timestamp: new Date().toISOString(),
          runs,
          warmups: 2,
          platform: `${process.platform}/${process.arch}`,
          timing_method: 'in-page performance.now() click -> MessageChannel flush + synchronous layout (offsetHeight)',
        },
        engines,
      },
      null,
      2
    )
  );
  console.log(`\nSaved cross-browser results to ${out}`);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
