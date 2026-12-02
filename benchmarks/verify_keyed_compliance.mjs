// benchmarks/verify_keyed_compliance.mjs
//
// Strict krausest/js-framework-benchmark keyed DOM identity compliance verifier.
// Serves a built benchmark directory locally over HTTP (with application/wasm MIME)
// and verifies all 9 benchmark operations plus strict <tr> DOM node identity in Chromium.
//
// Usage:
//   node benchmarks/verify_keyed_compliance.mjs [dist_dir]

import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { chromium } from "playwright";

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".wasm": "application/wasm",
  ".css": "text/css; charset=utf-8",
};

const distDir = path.resolve(process.argv[2] || "benchmarks/dist/krausest");
if (!fs.existsSync(path.join(distDir, "index.html"))) {
  console.error(`Missing ${path.join(distDir, "index.html")}. Run: julia --project=. benchmarks/krausest_island.jl`);
  process.exit(1);
}

const server = http.createServer((req, res) => {
  const urlPath = (req.url || "/").split("?")[0];
  const rel = urlPath === "/" ? "index.html" : urlPath.replace(/^\/+/, "");
  const filePath = path.join(distDir, rel);
  if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
    const ext = path.extname(filePath);
    res.writeHead(200, { "Content-Type": MIME[ext] || "application/octet-stream" });
    fs.createReadStream(filePath).pipe(res);
  } else if (urlPath.endsWith(".css")) {
    res.writeHead(200, { "Content-Type": "text/css" });
    res.end(".glyphicon{display:inline-block;width:14px;height:14px;}");
  } else if (urlPath === "/favicon.ico") {
    res.writeHead(204);
    res.end();
  } else {
    res.writeHead(404);
    res.end("Not found");
  }
});

await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const { port } = server.address();
const url = `http://127.0.0.1:${port}/`;

import os from "node:os";

function findInstalledChromium() {
  const cacheDir = path.join(os.homedir(), "Library", "Caches", "ms-playwright");
  if (!fs.existsSync(cacheDir)) return undefined;
  const dirs = fs.readdirSync(cacheDir).filter((d) => d.startsWith("chromium-")).sort().reverse();
  for (const d of dirs) {
    const candidates = [
      path.join(cacheDir, d, "chrome-mac-arm64", "Google Chrome for Testing.app", "Contents", "MacOS", "Google Chrome for Testing"),
      path.join(cacheDir, d, "chrome-mac", "Chromium.app", "Contents", "MacOS", "Chromium"),
    ];
    for (const c of candidates) {
      if (fs.existsSync(c)) return c;
    }
  }
  return undefined;
}

let browser;
try {
  browser = await chromium.launch();
} catch {
  const execPath = findInstalledChromium();
  if (!execPath) throw new Error("Playwright Chromium not found. Run: npx playwright install chromium");
  browser = await chromium.launch({ executablePath: execPath });
}
const page = await browser.newPage();
const errors = [];
page.on("console", (msg) => {
  if (msg.type() === "error") {
    console.error("[browser console.error]", msg.text());
    errors.push(msg.text());
  }
});
page.on("pageerror", (err) => {
  console.error("[browser pageerror]", String(err));
  errors.push(String(err));
});

function assert(cond, msg) {
  if (!cond) throw new Error(`Compliance failure: ${msg}`);
}

try {
  await page.goto(url, { waitUntil: "networkidle" });
  await page.waitForFunction(() => {
    const el = document.querySelector("therapy-island");
    return el && el.dataset.hydrated === "true";
  }, { timeout: 10000 });

  // 1. Create 1,000 rows
  await page.click("#run");
  await page.waitForFunction(() => document.querySelectorAll("tbody tr").length === 1000);
  const ids1k = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    window.__tr0 = trs[0];
    window.__tr1 = trs[1];
    window.__tr3 = trs[3];
    window.__tr5 = trs[5];
    window.__tr998 = trs[998];
    window.__tr999 = trs[999];
    return [trs[0].children[0].textContent, trs[999].children[0].textContent];
  });
  assert(ids1k[0] === "1" && ids1k[1] === "1000", `create 1k IDs: ${ids1k}`);

  // 2. Partial update every 10th row (zero <tr> recreated)
  await page.click("#update");
  const updOk = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    return (
      trs[0] === window.__tr0 &&
      trs[999] === window.__tr999 &&
      trs[0].querySelector("a").textContent.endsWith(" !!!") &&
      !trs[1].querySelector("a").textContent.endsWith(" !!!") &&
      trs[10].querySelector("a").textContent.endsWith(" !!!")
    );
  });
  assert(updOk, "partial update recreated nodes or missed every 10th row");

  // 3. Select row (O(1) single tr.danger)
  await page.click("tbody tr:nth-child(2) td:nth-child(2) a");
  await page.click("tbody tr:nth-child(5) td:nth-child(2) a");
  const selOk = await page.evaluate(() => {
    const dangers = document.querySelectorAll("tbody tr.danger");
    const trs = document.querySelectorAll("tbody tr");
    return dangers.length === 1 && dangers[0] === trs[4];
  });
  assert(selOk, "select row did not maintain single tr.danger");

  // 4. Swap rows (strict keyed identity: physical DOM node move)
  await page.click("#swaprows");
  const swapOk = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    return trs[1] === window.__tr998 && trs[998] === window.__tr1;
  });
  assert(swapOk, "swap rows recycled text instead of moving keyed <tr> nodes");

  // 5. Remove row index 4 (999 rows, neighbors intact)
  await page.click("tbody tr:nth-child(5) td:nth-child(3) a");
  const remOk = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    return trs.length === 999 && trs[3] === window.__tr3 && trs[4] === window.__tr5;
  });
  assert(remOk, "remove row did not preserve surviving <tr> identity");

  // 6. Append 1,000 rows (1,999 rows, prefix untouched)
  await page.click("#add");
  const appOk = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    return trs.length === 1999 && trs[0] === window.__tr0 && trs[1998].children[0].textContent === "2000";
  });
  assert(appOk, "append 1k mutated existing prefix nodes");

  // 7. Replace 1,000 rows (disjoint keys -> brand-new <tr> nodes)
  await page.click("#run");
  const repOk = await page.evaluate(() => {
    const trs = document.querySelectorAll("tbody tr");
    return trs.length === 1000 && trs[0] !== window.__tr0 && trs[0].children[0].textContent === "2001";
  });
  assert(repOk, "replace 1k illegally recycled previous <tr> node for disjoint key");

  // 8. Clear -> 0 rows
  await page.click("#clear");
  const clrLen = await page.evaluate(() => document.querySelectorAll("tbody tr").length);
  assert(clrLen === 0, `clear left ${clrLen} rows`);

  // 9. Create 10,000 rows
  await page.click("#runlots");
  await page.waitForFunction(() => document.querySelectorAll("tbody tr").length === 10000);
  const len10k = await page.evaluate(() => document.querySelectorAll("tbody tr").length);
  assert(len10k === 10000, `create 10k produced ${len10k} rows`);

  assert(errors.length === 0, `Console/page errors: ${errors.join("; ")}`);
  console.log("PASS: All 9 krausest keyed operations + strict DOM node identity checks passed (0 errors).");
} finally {
  await browser.close();
  server.close();
}
