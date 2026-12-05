import { test, expect } from '@playwright/test';
import { spawn, ChildProcess } from 'child_process';
import * as fs from 'fs';
import * as net from 'net';
import * as os from 'os';
import * as path from 'path';

/**
 * HE-001: Real Live-Server HMR Integration Tests
 *
 * Spawns an actual `Therapy.dev` server over an isolated temp app fixture,
 * waits for `/_therapy/health` + `/_therapy/wait?wait_islands=true`, and verifies:
 * - Real WebSocket connection (`window.TherapyWS.isConnected() === true`)
 * - Real component `.jl` edit -> FileWatching -> WasmGC recompile -> WS `island_update`
 *   -> updated handler executes without a full page reload
 * - Real `input.css` edit -> Tailwind CSS HMR `css_update` swaps `<link href="/styles.css?v=...">`
 *   without a full page reload
 * - Real route `.jl` edit -> WS `page_reload` reloads updated SSR HTML
 */

const REPO_ROOT = path.resolve(__dirname, '..', '..', '..');

async function findFreePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = net.createServer();
    srv.unref();
    srv.on('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const addr = srv.address();
      if (!addr || typeof addr === 'string') {
        srv.close(() => reject(new Error('Failed to get free port')));
        return;
      }
      const p = addr.port;
      srv.close((err) => (err ? reject(err) : resolve(p)));
    });
  });
}

async function waitForDevReady(
  baseUrl: string,
  procExited: () => boolean,
  getLogs: () => string,
): Promise<void> {
  const deadline = Date.now() + 180_000;
  while (Date.now() < deadline) {
    if (procExited()) {
      throw new Error(`Therapy dev server exited prematurely during startup:\n${getLogs()}`);
    }
    try {
      const res = await fetch(`${baseUrl}/_therapy/health`);
      if (res.ok) {
        const data = (await res.json()) as { ready?: boolean };
        if (data.ready) {
          await fetch(`${baseUrl}/_therapy/wait?since=0&timeout=90.0&wait_islands=true`);
          return;
        }
      }
    } catch {
      // Server still booting
    }
    await new Promise((r) => setTimeout(r, 250));
  }
  throw new Error(`Timed out waiting for Therapy dev server at ${baseUrl}:\n${getLogs()}`);
}

test.describe.configure({ mode: 'serial' });

test.describe('HMR Live Dev Server Integration', () => {
  test.setTimeout(120_000);

  let tmpDir = '';
  let cacheDir = '';
  let devBaseUrl = '';
  let devProc: ChildProcess | null = null;
  let exited = false;
  let devLogs = '';

  test.beforeAll(async ({}, testInfo) => {
    testInfo.setTimeout(210_000);
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'therapy-hmr-e2e-'));
    cacheDir = path.join(tmpDir, 'wasm-cache');
    fs.mkdirSync(cacheDir, { recursive: true });
    const compDir = path.join(tmpDir, 'src', 'components');
    const routeDir = path.join(tmpDir, 'src', 'routes');
    fs.mkdirSync(compDir, { recursive: true });
    fs.mkdirSync(routeDir, { recursive: true });

    fs.writeFileSync(
      path.join(tmpDir, 'input.css'),
      `@import "tailwindcss";\n@source "./src/routes/**/*.jl";\n@source "./src/components/**/*.jl";\n.hmr-box { color: rgb(20, 30, 40); }\n`,
    );

    fs.writeFileSync(
      path.join(compDir, 'HmrProbe.jl'),
      `@island hydrate = :eager function HmrProbe(; initial::Int = 0)
    count, set_count = create_signal(initial)
    return Div(:id => "hmr-island-box", :class => "hmr-box p-4",
        Span(:id => "hmr-val", count),
        Button(:id => "hmr-inc", :on_click => () -> set_count(count() + 1), "+")
    )
end
`,
    );

    fs.writeFileSync(
      path.join(routeDir, 'index.jl'),
      `function HmrIndexPage()
    return Div(:id => "page-content",
        H1(:id => "hmr-heading", "HMR Probe v1"),
        HmrProbe(initial = 0)
    )
end
`,
    );

    const port = await findFreePort();
    devBaseUrl = `http://127.0.0.1:${port}`;
    const runnerPath = path.join(tmpDir, 'run_dev.jl');
    fs.writeFileSync(
      runnerPath,
      `using Therapy
app = App(
    routes_dir = ${JSON.stringify(routeDir)},
    components_dir = ${JSON.stringify(compDir)},
    title = "HMR Live E2E",
    tailwind = true,
    google_fonts = false,
)
handle = dev(app; port = ${port}, host = "127.0.0.1", eager = true, async = true, watch_app_file = false)
try
    wait(handle.server)
catch
finally
    close(handle)
end
`,
    );

    devProc = spawn('julia', ['--startup-file=no', `--project=${REPO_ROOT}`, runnerPath], {
      cwd: tmpDir,
      env: { ...process.env, THERAPY_CACHE_DIR: cacheDir },
      stdio: 'pipe',
    });
    devProc.stdout?.on('data', (d) => {
      devLogs = (devLogs + d.toString()).slice(-8000);
    });
    devProc.stderr?.on('data', (d) => {
      devLogs = (devLogs + d.toString()).slice(-8000);
    });
    devProc.on('exit', () => {
      exited = true;
    });

    await waitForDevReady(devBaseUrl, () => exited, () => devLogs);
  });

  test.afterAll(async () => {
    if (devProc && !exited) {
      devProc.kill('SIGTERM');
      await new Promise((r) => setTimeout(r, 400));
      if (!exited) {
        devProc.kill('SIGKILL');
      }
    }
    if (tmpDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  test('dev server exposes live TherapyWS and hydrates initial island', async ({ page }) => {
    await page.goto(devBaseUrl);

    const island = page.locator('[data-component="hmrprobe"][data-hydrated="true"]');
    await island.waitFor({ state: 'attached', timeout: 20_000 });
    await page.waitForFunction(() => Boolean((window as any).TherapyWS?.isConnected?.()), undefined, {
      timeout: 15_000,
    });

    const val = page.locator('#hmr-val');
    await expect(val).toHaveText('0');
    await page.locator('#hmr-inc').click();
    await expect(val).toHaveText('1');
  });

  test('editing island .jl pushes surgical island_update without full page reload', async ({ page }) => {
    await page.goto(devBaseUrl);
    await page.locator('[data-component="hmrprobe"][data-hydrated="true"]').waitFor({
      state: 'attached',
      timeout: 20_000,
    });
    await page.waitForFunction(() => Boolean((window as any).TherapyWS?.isConnected?.()), undefined, {
      timeout: 15_000,
    });

    await page.evaluate(() => {
      (window as any).__hmrNoReloadToken = 4242;
      (window as any).__hmrIslandUpdated = false;
      window.addEventListener(
        'therapy:hmr:island_update',
        () => {
          (window as any).__hmrIslandUpdated = true;
        },
        { once: true },
      );
    });
    const navBefore = await page.evaluate(() => performance.getEntriesByType('navigation').length);

    const compPath = path.join(tmpDir, 'src', 'components', 'HmrProbe.jl');
    fs.writeFileSync(
      compPath,
      `@island hydrate = :eager function HmrProbe(; initial::Int = 0)
    count, set_count = create_signal(initial)
    return Div(:id => "hmr-island-box", :class => "hmr-box p-4",
        Span(:id => "hmr-val", count),
        Button(:id => "hmr-inc", :on_click => () -> set_count(count() + 10), "+10")
    )
end
`,
    );

    await page.waitForFunction(() => (window as any).__hmrIslandUpdated === true, undefined, {
      timeout: 45_000,
    });
    await page.waitForTimeout(200);

    // Must not have reloaded the browser document
    const check = await page.evaluate(() => ({
      token: (window as any).__hmrNoReloadToken,
      navCount: performance.getEntriesByType('navigation').length,
    }));
    expect(check.token).toBe(4242);
    expect(check.navCount).toBe(navBefore);

    // Click button with newly compiled +10 handler
    await page.locator('#hmr-inc').click();
    await expect(page.locator('#hmr-val')).toHaveText('10');
  });

  test('editing input.css pushes css_update stylesheet swap without full page reload', async ({ page }) => {
    await page.goto(devBaseUrl);
    await page.waitForFunction(() => Boolean((window as any).TherapyWS?.isConnected?.()), undefined, {
      timeout: 15_000,
    });

    await page.evaluate(() => {
      (window as any).__hmrCssToken = 9876;
      (window as any).__hmrCssUpdated = false;
      window.addEventListener(
        'therapy:hmr:css_update',
        () => {
          (window as any).__hmrCssUpdated = true;
        },
        { once: true },
      );
    });

    fs.writeFileSync(
      path.join(tmpDir, 'input.css'),
      `@import "tailwindcss";\n@source "./src/routes/**/*.jl";\n@source "./src/components/**/*.jl";\n.hmr-box { color: rgb(220, 40, 60); }\n`,
    );

    await page.waitForFunction(() => (window as any).__hmrCssUpdated === true, undefined, {
      timeout: 30_000,
    });

    const res = await page.evaluate(() => {
      const box = document.getElementById('hmr-island-box');
      const link = document.querySelector('link[rel="stylesheet"][href*="styles.css"]');
      return {
        token: (window as any).__hmrCssToken,
        href: link ? link.getAttribute('href') : '',
        color: box ? getComputedStyle(box).color : '',
      };
    });
    expect(res.token).toBe(9876);
    expect(res.href).toMatch(/styles\.css\?v=\d+/);
    expect(res.color).toBe('rgb(220, 40, 60)');
  });

  test('editing route .jl triggers live page_reload with new SSR content', async ({ page }) => {
    await page.goto(devBaseUrl);
    await expect(page.locator('#hmr-heading')).toHaveText('HMR Probe v1');
    await page.waitForFunction(() => Boolean((window as any).TherapyWS?.isConnected?.()), undefined, {
      timeout: 15_000,
    });

    const routePath = path.join(tmpDir, 'src', 'routes', 'index.jl');
    await Promise.all([
      page.waitForNavigation({ waitUntil: 'load', timeout: 30_000 }),
      new Promise<void>((resolve) => {
        setTimeout(() => {
          fs.writeFileSync(
            routePath,
            `function HmrIndexPage()
    return Div(:id => "page-content",
        H1(:id => "hmr-heading", "HMR Probe v2"),
        HmrProbe(initial = 0)
    )
end
`,
          );
          resolve();
        }, 150);
      }),
    ]);

    await expect(page.locator('#hmr-heading')).toHaveText('HMR Probe v2', { timeout: 15_000 });
  });
});
