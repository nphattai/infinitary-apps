import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import {
  createServer as createHttpServer,
  type IncomingMessage,
  type Server,
  type ServerResponse,
} from "node:http";
import { createServer as createHttpsServer } from "node:https";
import type { AddressInfo, Socket } from "node:net";
import { join } from "node:path";
import { type ConnectionGuardHandle, startConnectionGuard } from "@core/browser/connectionGuard";
import { TaskBrowsers } from "@core/browser/taskBrowsers";
import {
  FORM_RESEND,
  type HostBrowserOpen,
  type HostBrowserPage,
  type HostBrowserRefusal,
  type HostCookie,
  type HostDownloadOutcome,
  type HostFileChooser,
  type HostPopup,
} from "@core/host";
import { FIRSTMATE_PERSONA, KIND_CLASSIFIER_OPENING } from "@core/pi/piResources";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { NO_CLIPBOARD } from "../../src/headless/browser/headlessClipboard";
import {
  createHeadlessTaskBrowser,
  findHeadlessChromium,
} from "../../src/headless/browser/taskBrowserSidecar";
import { createChromeEngine } from "../../src/main/host/chrome/chromeEngine";
import { customApiCaFixture } from "../helpers/customApiCaFixture";
import { scratchDir } from "../helpers/scratchDirs";
import {
  createIsolatedDaemonPaths,
  ensureHeadlessBuilt,
  reapAllDaemons,
  spawnHeadlessDaemon,
  waitUntil,
} from "./helpers/daemonHarness";
import { connectLocalDoorClient, type LocalDoorClient } from "./helpers/localDoorClient";
import { buildMockModelsJson, HYBRID_MOCK_MODEL_ID } from "./helpers/mockProvider";

vi.setConfig({ testTimeout: 30_000 });

const executable = findHeadlessChromium();

type TestServers = {
  httpServer: Server;
  httpPort: number;
  httpsPort: number;
  httpsServer: ReturnType<typeof createHttpsServer>;
  unregisteredServer: Server;
  unregisteredPort: number;
  hits: Map<string, number>;
  unregisteredHits: number;
  resetCounters: () => void;
  closeAll: () => Promise<void>;
};

let servers: TestServers | undefined;

function chromiumPidsForProfile(profileDir: string): number[] {
  if (process.platform === "win32") return [];
  const raw = execFileSync("ps", ["-ax", "-o", "pid=,command="], { encoding: "utf8" });
  const needle = `--user-data-dir=${profileDir}`;
  const pids: number[] = [];
  for (const line of raw.split("\n")) {
    if (!line.includes(needle)) continue;
    const match = /^\s*(\d+)\s/.exec(line);
    if (match?.[1]) pids.push(Number(match[1]));
  }
  return pids;
}

async function waitForNoChromium(profileDir: string, timeoutMs = 10_000): Promise<void> {
  await waitUntil(
    () => chromiumPidsForProfile(profileDir).length === 0,
    timeoutMs,
    `Chromium exit for ${profileDir}`,
    50,
  );
}

async function waitForNode(
  page: HostBrowserPage,
  predicate: (name: string | undefined) => boolean,
  description: string,
  timeoutMs = 5_000,
): Promise<boolean> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() <= deadline) {
    const nodes = await page.nodes();
    if (nodes.some((n) => predicate(n.name))) return true;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error(`Timed out after ${timeoutMs}ms waiting for node: ${description}`);
}

beforeAll(async () => {
  await ensureHeadlessBuilt();

  const hits = new Map<string, number>();
  const bump = (key: string) => {
    hits.set(key, (hits.get(key) ?? 0) + 1);
  };

  const openSockets = new Set<Socket>();
  const trackSocket = (socket: Socket) => {
    openSockets.add(socket);
    socket.once("close", () => openSockets.delete(socket));
  };

  const httpServer = createHttpServer((req: IncomingMessage, res: ServerResponse) => {
    const rawUrl = req.url ?? "/";
    const parsed = new URL(rawUrl, "http://127.0.0.1");
    const path = parsed.pathname;
    bump(`${req.method ?? "GET"} ${path}`);

    if (path === "/refused" || path === "/refused-page" || path === "/refused.png") {
      res.writeHead(200, { "content-type": "text/plain" }).end("refused");
      return;
    }

    if (path === "/subresource-page") {
      res
        .writeHead(200, { "content-type": "text/html" })
        .end(
          '<!doctype html><title>Subresource Test</title><img src="/refused.png" alt="blocked">',
        );
      return;
    }

    if (path === "/download-page") {
      res
        .writeHead(200, { "content-type": "text/html" })
        .end(
          '<!doctype html><title>Download</title><a id="dl" download="report.txt" href="/report.txt">Download</a>',
        );
      return;
    }

    if (path === "/report.txt") {
      res
        .writeHead(200, {
          "content-type": "text/plain",
          "content-disposition": 'attachment; filename="report.txt"',
        })
        .end("infinitary-report-payload\n");
      return;
    }

    if (path === "/slow-download-page") {
      res
        .writeHead(200, { "content-type": "text/html" })
        .end(
          '<!doctype html><title>Slow Download</title><a id="slow" download="slow.bin" href="/slow-download">Slow</a>',
        );
      return;
    }

    if (path === "/slow-download") {
      res.writeHead(200, {
        "content-type": "application/octet-stream",
        "content-disposition": 'attachment; filename="slow.bin"',
        "content-length": String(10 * 1024 * 1024),
      });
      res.write(Buffer.alloc(1024, 0x41));
      req.once("close", () => {
        if (!res.destroyed) res.destroy();
      });
      return;
    }

    if (path === "/upload") {
      res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Upload</title>
<input id="pick" type="file" aria-label="Pick file" onchange="document.getElementById('chosen').textContent = this.files[0] ? this.files[0].name : 'none'">
<p id="chosen">none</p>`);
      return;
    }

    if (path === "/popup-opener") {
      res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Opener</title>
<button id="open-ok" onclick="window.open('/popup', '_blank')">Open Popup</button>
<button id="open-blocked" onclick="window.open('/blocked-popup', '_blank')">Open Blocked</button>`);
      return;
    }

    if (path === "/popup") {
      res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Popup Page</title>
<button id="close-me" onclick="window.close()">Close Popup</button>`);
      return;
    }

    if (path === "/blocked-popup") {
      res.writeHead(200, { "content-type": "text/html" }).end("<title>Blocked Popup</title>");
      return;
    }

    if (path === "/kept") {
      const setCookie = parsed.searchParams.get("init") === "1";
      const headers: Record<string, string> = { "content-type": "text/html" };
      if (setCookie) {
        headers["set-cookie"] = "inf_kept=session-alive; Path=/";
      }
      res.writeHead(200, headers).end(`<!doctype html>
<title>Kept Profile</title>
<p id="state"></p>
<script>
if (${setCookie ? "true" : "false"}) {
  localStorage.setItem('inf_kept_ls', 'ls-alive');
}
document.getElementById('state').textContent = 'cookie=' + document.cookie + '|ls=' + (localStorage.getItem('inf_kept_ls') || 'empty');
</script>`);
      return;
    }

    if (path === "/form") {
      res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Form</title>
<form method="post" action="/sent">
  <input name="item" value="compass" aria-label="Item">
  <button id="send" type="submit">Send</button>
</form>`);
      return;
    }

    if (path === "/sent") {
      res
        .writeHead(200, { "content-type": "text/html" })
        .end("<title>Sent</title><p>Submitted</p>");
      return;
    }

    if (path === "/401") {
      res
        .writeHead(401, {
          "www-authenticate": 'Basic realm="Mock"',
          "content-type": "text/plain",
        })
        .end("Auth required");
      return;
    }

    if (path === "/asks") {
      res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Asks</title>
<button id="ask-notif" onclick="Notification.requestPermission().then(r => { document.getElementById('perm').textContent = r; })">Ask Notification</button>
<p id="perm">idle</p>`);
      return;
    }

    res.writeHead(200, { "content-type": "text/html" }).end(`<!doctype html>
<title>Headless Test</title>
<label>Name <input id="name"></label>
<button id="go" onclick="document.getElementById('out').textContent = 'hello ' + document.getElementById('name').value">Go</button>
<p id="out"></p>
<p id="wd"></p>
<script>document.getElementById('wd').textContent = String(navigator.webdriver);</script>`);
  });
  httpServer.on("connection", trackSocket);
  await new Promise<void>((resolve) => httpServer.listen(0, "127.0.0.1", resolve));

  const caDir = scratchDir("infinitary-tb-ca-");
  const fixture = customApiCaFixture(caDir);
  const httpsServer = createHttpsServer(
    { key: fixture.leafKey, cert: fixture.leaf },
    (_req, res) => {
      res.writeHead(200, { "content-type": "text/html" }).end("<title>Self Signed</title>");
    },
  );
  httpsServer.on("connection", trackSocket);
  await new Promise<void>((resolve) => httpsServer.listen(0, "127.0.0.1", resolve));

  let unregisteredHits = 0;
  const unregisteredServer = createHttpServer((_req, res) => {
    unregisteredHits += 1;
    res.writeHead(200, { "content-type": "text/plain" }).end("should-not-reach");
  });
  unregisteredServer.on("connection", trackSocket);
  await new Promise<void>((resolve) => unregisteredServer.listen(0, "127.0.0.1", resolve));

  servers = {
    httpServer,
    httpPort: (httpServer.address() as AddressInfo).port,
    httpsPort: (httpsServer.address() as AddressInfo).port,
    httpsServer,
    unregisteredServer,
    unregisteredPort: (unregisteredServer.address() as AddressInfo).port,
    hits,
    get unregisteredHits() {
      return unregisteredHits;
    },
    resetCounters: () => {
      hits.clear();
      unregisteredHits = 0;
    },
    closeAll: async () => {
      for (const socket of openSockets) socket.destroy();
      openSockets.clear();
      await Promise.all([
        new Promise<void>((resolve) => httpServer.close(() => resolve())),
        new Promise<void>((resolve) => httpsServer.close(() => resolve())),
        new Promise<void>((resolve) => unregisteredServer.close(() => resolve())),
      ]);
    },
  };
});

afterAll(async () => {
  await servers?.closeAll();
  servers = undefined;
});

const activeGuards = new Set<ConnectionGuardHandle>();
const activeSidecars = new Set<ReturnType<typeof createHeadlessTaskBrowser>>();
const activeBrowsers = new Set<TaskBrowsers>();
const activeClients = new Set<LocalDoorClient>();
const activeCleanupCallbacks = new Set<() => Promise<void> | void>();

afterEach(async () => {
  for (const browsers of activeBrowsers) {
    browsers.closeAll();
  }
  activeBrowsers.clear();
  await Promise.all([...activeClients].map((client) => client.close().catch(() => undefined)));
  activeClients.clear();
  await Promise.all([...activeSidecars].map((s) => s.stop().catch(() => undefined)));
  activeSidecars.clear();
  for (const g of activeGuards) {
    g.close();
  }
  activeGuards.clear();
  await Promise.all(
    [...activeCleanupCallbacks].map((fn) => Promise.resolve(fn()).catch(() => undefined)),
  );
  activeCleanupCallbacks.clear();
  await reapAllDaemons();
  servers?.resetCounters();
});

function baseOpenOptions(
  guard: ConnectionGuardHandle,
  overrides: Partial<HostBrowserOpen> = {},
): HostBrowserOpen {
  return {
    viewport: { width: 1280, height: 800 },
    allow: () => true,
    proxy: {
      host: "127.0.0.1",
      port: guard.port,
      username: guard.username,
      password: guard.password,
    },
    onRefused: () => undefined,
    onDownload: () => undefined,
    onNavigated: () => undefined,
    onLoadFailed: () => undefined,
    onDialog: () => undefined,
    onFileChooser: () => undefined,
    onPicker: () => undefined,
    onPopup: () => undefined,
    onPageError: () => undefined,
    onConsole: () => undefined,
    onNetwork: () => undefined,
    onGone: () => undefined,
    onClosed: () => undefined,
    onAsk: async () => false,
    ...overrides,
  };
}

async function createSidecarWithGuard(extraLocalPort?: number) {
  const root = scratchDir("infinitary-hybrid-tb-");
  const userDataDir = join(root, "user-data");
  const tempDir = join(root, "tmp");
  mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
  mkdirSync(tempDir, { recursive: true, mode: 0o700 });

  const guard = await startConnectionGuard({
    onRefused: () => undefined,
    local: (_host, port) =>
      port === servers?.httpPort ||
      port === servers?.httpsPort ||
      (extraLocalPort !== undefined && port === extraLocalPort),
  });
  activeGuards.add(guard);

  const sidecar = createHeadlessTaskBrowser({
    userDataDir,
    tempDir,
    clipboard: NO_CLIPBOARD,
    executable: () => executable,
  });
  activeSidecars.add(sidecar);

  const emptyProfileDir = join(userDataDir, "task-browser-headless");
  const keptProfileDir = join(userDataDir, "task-browser-headless-kept");

  return {
    root,
    userDataDir,
    tempDir,
    guard,
    sidecar,
    emptyProfileDir,
    keptProfileDir,
  };
}

describe("F3: On-Demand Task Browser Sidecar", () => {
  describe("Tier 1 (Happy Path)", () => {
    it.skipIf(!executable)(
      "spawns zero Chromium processes at daemon boot and launches lazily on open() with webdriver hidden",
      async () => {
        const daemonPaths = createIsolatedDaemonPaths("infinitary-f3-boot-");
        const daemon = await spawnHeadlessDaemon({
          entrypoint: "built",
          paths: daemonPaths,
          waitFor: "key",
        });
        expect(
          chromiumPidsForProfile(join(daemonPaths.userDataDir, "task-browser-headless")),
        ).toEqual([]);
        expect(
          chromiumPidsForProfile(join(daemonPaths.userDataDir, "task-browser-headless-kept")),
        ).toEqual([]);
        await daemon.stop("SIGTERM");

        const { guard, sidecar, emptyProfileDir, keptProfileDir } = await createSidecarWithGuard();
        expect(existsSync(emptyProfileDir)).toBe(false);
        expect(chromiumPidsForProfile(emptyProfileDir)).toEqual([]);
        expect(chromiumPidsForProfile(keptProfileDir)).toEqual([]);

        const page = await sidecar.browser.open(baseOpenOptions(guard));
        expect(page.engine).toEqual({ kind: "built-in" });
        expect(page.showWindow).toBeUndefined();
        if (process.platform !== "win32") {
          expect(chromiumPidsForProfile(emptyProfileDir).length).toBeGreaterThan(0);
        }

        const outcome = await page.load(`http://127.0.0.1:${servers?.httpPort}/`);
        expect(outcome).toEqual({ ok: true, status: 200 });
        const nodes = await page.nodes();
        expect(nodes.some((n) => n.name === "false")).toBe(true);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "supports DOM interaction, watch() JPEG frames, and capture() PNG screenshots",
      async () => {
        const { guard, sidecar } = await createSidecarWithGuard();
        const page = await sidecar.browser.open(baseOpenOptions(guard));

        const frames: { data: string; width: number; height: number }[] = [];
        const stopWatch = page.watch((frame) => {
          frames.push(frame);
        });

        await page.load(`http://127.0.0.1:${servers?.httpPort}/`);
        const nodes = await page.nodes();
        const textbox = nodes.find((n) => n.role === "textbox");
        const button = nodes.find((n) => n.role === "button" && n.name === "Go");
        expect(textbox?.target).toBeDefined();
        expect(button?.target).toBeDefined();

        await page.focus(textbox?.target ?? 0);
        await page.insertText("Voyager");
        const box = await page.box(button?.target ?? 0);
        expect(box).not.toBeNull();
        await page.click({
          x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
          y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
        });

        const after = await page.nodes();
        expect(after.some((n) => n.name === "hello Voyager")).toBe(true);

        await waitUntil(() => frames.length >= 1, 5_000, "watch frame");
        stopWatch();
        expect(frames[0]?.data.length ?? 0).toBeGreaterThan(0);
        expect(frames[0]?.width).toBe(1280);
        expect(frames[0]?.height).toBe(800);

        const shot = await page.capture({ fullPage: false });
        expect(shot).not.toBeNull();
        expect(shot?.width).toBe(1280);
        expect(shot?.height).toBe(800);
        expect(Array.from(shot?.png.subarray(0, 4) ?? [])).toEqual([0x89, 0x50, 0x4e, 0x47]);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "completes file downloads via onDownload and writes exact bytes to target.path",
      async () => {
        const { root, guard, sidecar } = await createSidecarWithGuard();
        const destPath = join(root, "saved-report.txt");
        let offeredName = "";
        let resolveDone!: (o: HostDownloadOutcome) => void;
        const donePromise = new Promise<HostDownloadOutcome>((resolve) => {
          resolveDone = resolve;
        });

        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onDownload: (offer) => {
              offeredName = offer.name;
              return { path: destPath, done: resolveDone };
            },
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/download-page`);
        const nodes = await page.nodes();
        const link = nodes.find(
          (n) => n.role === "link" && n.name === "Download" && n.target !== undefined,
        );
        expect(link?.target).toBeDefined();
        const box = await page.box(link?.target ?? 0);
        expect(box).not.toBeNull();
        await page.click({
          x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
          y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
        });

        const outcome = await donePromise;
        expect(offeredName).toBe("report.txt");
        expect(outcome.state).toBe("completed");
        expect(outcome.bytes).toBeGreaterThan(0);
        expect(readFileSync(destPath, "utf8")).toBe("infinitary-report-payload\n");
        page.close();
      },
    );

    it.skipIf(!executable)(
      "intercepts file chooser dialogs without native OS UI and attaches files via setFiles",
      async () => {
        const { root, guard, sidecar } = await createSidecarWithGuard();
        const fixtureFile = join(root, "artifact.txt");
        writeFileSync(fixtureFile, "attached-content\n", { mode: 0o600 });

        let resolveChooser!: (chooser: HostFileChooser) => void;
        const chooserPromise = new Promise<HostFileChooser>((resolve) => {
          resolveChooser = resolve;
        });

        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onFileChooser: (chooser) => resolveChooser(chooser),
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/upload`);
        const nodes = await page.nodes();
        const input = nodes.find((n) => n.name === "Pick file" && n.target !== undefined);
        expect(input?.target).toBeDefined();
        const box = await page.box(input?.target ?? 0);
        expect(box).not.toBeNull();
        await page.click({
          x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
          y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
        });

        const chooser = await chooserPromise;
        expect(chooser.multiple).toBe(false);
        await page.setFiles(chooser.target, [fixtureFile]);

        expect(
          await waitForNode(page, (name) => name === "artifact.txt", "uploaded filename"),
        ).toBe(true);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "handles allowed popups via onPopup and fires onClosed when the popup closes itself",
      async () => {
        const { guard, sidecar } = await createSidecarWithGuard();
        let popupPage: HostBrowserPage | undefined;
        let popupClosed = false;
        let popupNavigatedToTarget = false;

        const popupFactory = (): HostPopup => ({
          viewport: { width: 800, height: 600 },
          opened: (child) => {
            popupPage = child;
          },
          events: {
            onNavigated: (url) => {
              if (url.endsWith("/popup")) popupNavigatedToTarget = true;
            },
            onLoadFailed: () => undefined,
            onDialog: () => undefined,
            onFileChooser: () => undefined,
            onPicker: () => undefined,
            onPopup: () => undefined,
            onPageError: () => undefined,
            onConsole: () => undefined,
            onNetwork: () => undefined,
            onGone: () => undefined,
            onClosed: () => {
              popupClosed = true;
            },
            onAsk: async () => false,
          },
        });

        const opener = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onPopup: (url) => (url.includes("/popup") ? popupFactory() : undefined),
          }),
        );

        await opener.load(`http://127.0.0.1:${servers?.httpPort}/popup-opener`);
        const openerNodes = await opener.nodes();
        const openBtn = openerNodes.find((n) => n.role === "button" && n.name === "Open Popup");
        expect(openBtn?.target).toBeDefined();
        const openBox = await opener.box(openBtn?.target ?? 0);
        await opener.click({
          x: (openBox?.x ?? 0) + (openBox?.width ?? 0) / 2,
          y: (openBox?.y ?? 0) + (openBox?.height ?? 0) / 2,
        });

        await waitUntil(
          () => popupPage !== undefined && popupNavigatedToTarget,
          10_000,
          "popup opened and navigated",
        );
        await popupPage?.settle();
        await waitUntil(() => popupPage?.title() === "Popup Page", 10_000, "popup title settled");
        expect(popupPage?.title()).toBe("Popup Page");

        const childNodes = await popupPage?.nodes();
        const closeBtn = childNodes?.find((n) => n.role === "button" && n.name === "Close Popup");
        expect(closeBtn?.target).toBeDefined();
        const closeBox = await popupPage?.box(closeBtn?.target ?? 0);
        await popupPage?.click({
          x: (closeBox?.x ?? 0) + (closeBox?.width ?? 0) / 2,
          y: (closeBox?.y ?? 0) + (closeBox?.height ?? 0) / 2,
        });

        await waitUntil(() => popupClosed, 10_000, "popup onClosed");
        expect(opener.title()).toBe("Opener");
        opener.close();
      },
    );

    it.skipIf(!executable)(
      "persists cookies and localStorage in kept profile across page.close() and clears via forget() / forgetAll()",
      async () => {
        const { guard, sidecar, keptProfileDir } = await createSidecarWithGuard();
        const origin = `http://127.0.0.1:${servers?.httpPort}`;

        const page1 = await sidecar.browser.open({
          ...baseOpenOptions(guard),
          kept: true,
        });
        await page1.load(`${origin}/kept?init=1`);
        const nodes1 = await page1.nodes();
        expect(nodes1.some((n) => n.name?.includes("inf_kept=session-alive"))).toBe(true);
        expect(nodes1.some((n) => n.name?.includes("ls=ls-alive"))).toBe(true);
        page1.close();

        if (process.platform !== "win32") {
          expect(chromiumPidsForProfile(keptProfileDir).length).toBeGreaterThan(0);
        }

        const page2 = await sidecar.browser.open({
          ...baseOpenOptions(guard),
          kept: true,
        });
        await page2.load(`${origin}/kept`);
        const nodes2 = await page2.nodes();
        expect(nodes2.some((n) => n.name?.includes("inf_kept=session-alive"))).toBe(true);
        expect(nodes2.some((n) => n.name?.includes("ls=ls-alive"))).toBe(true);
        page2.close();

        let forgotCount = 0;
        expect(sidecar.browser.kept).toBeDefined();
        await sidecar.browser.kept?.forget(
          (cookies: readonly HostCookie[]) => {
            forgotCount = cookies.length;
            return [...cookies];
          },
          [origin],
        );
        expect(forgotCount).toBeGreaterThan(0);

        const page3 = await sidecar.browser.open({
          ...baseOpenOptions(guard),
          kept: true,
        });
        await page3.load(`${origin}/kept`);
        const nodes3 = await page3.nodes();
        expect(nodes3.some((n) => n.name === "cookie=|ls=empty")).toBe(true);
        page3.close();

        await sidecar.browser.kept?.forgetAll();
        await waitForNoChromium(keptProfileDir);
        expect(existsSync(keptProfileDir)).toBe(false);
      },
    );

    it.skipIf(!executable)(
      "reaps Chromium cleanly on non-kept page.close() and on daemon SIGTERM",
      async () => {
        const { guard, sidecar, emptyProfileDir, tempDir } = await createSidecarWithGuard();
        const page = await sidecar.browser.open(baseOpenOptions(guard));
        await page.load(`http://127.0.0.1:${servers?.httpPort}/`);
        if (process.platform !== "win32") {
          expect(chromiumPidsForProfile(emptyProfileDir).length).toBeGreaterThan(0);
        }

        page.close();
        await waitForNoChromium(emptyProfileDir);
        await sidecar.stop();
        expect(existsSync(join(tempDir, "infinitary-task-downloads-empty"))).toBe(false);

        const {
          guard: guard2,
          sidecar: sidecar2,
          emptyProfileDir: emptyProfileDir2,
          tempDir: tempDir2,
        } = await createSidecarWithGuard();
        const livePage = await sidecar2.browser.open(baseOpenOptions(guard2));
        await livePage.load(`http://127.0.0.1:${servers?.httpPort}/`);
        if (process.platform !== "win32") {
          expect(chromiumPidsForProfile(emptyProfileDir2).length).toBeGreaterThan(0);
        }

        // Reap live Chromium directly via sidecar2.stop() without closing livePage first.
        await sidecar2.stop();
        await waitForNoChromium(emptyProfileDir2);
        expect(existsSync(join(tempDir2, "infinitary-task-downloads-empty"))).toBe(false);

        const daemonPaths = createIsolatedDaemonPaths("infinitary-f3-sigterm-");
        const daemon = await spawnHeadlessDaemon({
          entrypoint: "built",
          paths: daemonPaths,
          waitFor: "key",
        });
        const exit = await daemon.stop("SIGTERM");
        expect(exit.code).toBe(0);
        await waitForNoChromium(join(daemonPaths.userDataDir, "task-browser-headless"));
      },
    );
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it.skipIf(!executable)(
      "blocks both top-level navigations and subresources rejected by allow({ url, topLevel })",
      async () => {
        const { guard, sidecar } = await createSidecarWithGuard();
        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            allow: ({ url }) => !url.endsWith("/refused.png") && !url.endsWith("/refused-page"),
          }),
        );

        const subRes = await page.load(`http://127.0.0.1:${servers?.httpPort}/subresource-page`);
        expect(subRes).toEqual({ ok: true, status: 200 });
        expect(servers?.hits.get("GET /refused.png") ?? 0).toBe(0);

        const topRes = await page.load(`http://127.0.0.1:${servers?.httpPort}/refused-page`);
        expect(topRes).toEqual({ ok: false, code: "ERR_BLOCKED_BY_CLIENT" });
        expect(servers?.hits.get("GET /refused-page") ?? 0).toBe(0);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "enforces connection guard refusals for 401 sign-in-box, untrusted certificates, and unregistered loopback ports",
      async () => {
        const refusals: HostBrowserRefusal[] = [];
        const { guard, sidecar } = await createSidecarWithGuard();
        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onRefused: (refusal) => refusals.push(refusal),
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/401`);
        expect(refusals.some((r) => r.kind === "sign-in-box" && r.url.includes("/401"))).toBe(true);

        const certLoad = await page.load(`https://127.0.0.1:${servers?.httpsPort}/`);
        expect(certLoad.ok).toBe(false);
        if (!certLoad.ok) {
          expect(certLoad.code).toMatch(/^ERR_CERT_/);
        }
        expect(
          refusals.some((r) => r.kind === "certificate" && /^net::ERR_CERT_/.test(r.code)),
        ).toBe(true);

        const blockedPortLoad = await page.load(`http://127.0.0.1:${servers?.unregisteredPort}/`);
        expect(blockedPortLoad.ok).toBe(false);
        expect(servers?.unregisteredHits ?? 0).toBe(0);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "refuses reload() after POST form submission with FORM_RESEND without resending",
      async () => {
        const { guard, sidecar } = await createSidecarWithGuard();
        let navigatedToSent = false;
        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onNavigated: (url) => {
              if (url.endsWith("/sent")) navigatedToSent = true;
            },
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/form`);
        const nodes = await page.nodes();
        const submit = nodes.find((n) => n.role === "button" && n.name === "Send");
        expect(submit?.target).toBeDefined();
        const box = await page.box(submit?.target ?? 0);
        await page.click({
          x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
          y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
        });

        await waitUntil(() => navigatedToSent, 10_000, "POST /sent navigation");
        expect(servers?.hits.get("POST /sent")).toBe(1);

        const reloadOutcome = await page.reload();
        expect(reloadOutcome).toEqual({ ok: false, code: FORM_RESEND });
        expect(servers?.hits.get("POST /sent")).toBe(1);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "cancels in-flight downloads cleanly on page.close() and notifies done with cancelled",
      async () => {
        const { root, guard, sidecar, emptyProfileDir } = await createSidecarWithGuard();
        const destPath = join(root, "cancelled.bin");
        let downloadStarted = false;
        let donePromise!: Promise<HostDownloadOutcome>;

        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onDownload: () => {
              downloadStarted = true;
              let resolveDone!: (o: HostDownloadOutcome) => void;
              donePromise = new Promise((resolve) => {
                resolveDone = resolve;
              });
              return { path: destPath, done: resolveDone };
            },
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/slow-download-page`);
        const nodes = await page.nodes();
        const link = nodes.find((n) => n.name === "Slow" && n.target !== undefined);
        expect(link?.target).toBeDefined();
        const box = await page.box(link?.target ?? 0);
        await page.click({
          x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
          y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
        });

        await waitUntil(() => downloadStarted, 10_000, "slow download start");
        page.close();

        const outcome = await donePromise;
        expect(outcome.state).toBe("cancelled");
        await waitForNoChromium(emptyProfileDir);
      },
    );

    it.skipIf(!executable)(
      "enforces onAsk temporary grants, revokeAsks() revocation, and rejects disallowed popups",
      async () => {
        const { guard, sidecar } = await createSidecarWithGuard();
        let allowAsk = true;
        const askKinds: string[] = [];
        let blockedPopupOpened = false;

        const page = await sidecar.browser.open(
          baseOpenOptions(guard, {
            onAsk: async (ask) => {
              askKinds.push(ask.kind);
              return allowAsk;
            },
            onPopup: (url) => {
              if (url.includes("/blocked-popup")) return undefined;
              return {
                viewport: { width: 800, height: 600 },
                opened: () => {
                  blockedPopupOpened = true;
                },
                events: baseOpenOptions(guard),
              };
            },
          }),
        );

        await page.load(`http://127.0.0.1:${servers?.httpPort}/asks`);
        const askNodes = await page.nodes();
        const askBtn = askNodes.find((n) => n.role === "button" && n.name === "Ask Notification");
        expect(askBtn?.target).toBeDefined();
        const askBox = await page.box(askBtn?.target ?? 0);
        await page.click({
          x: (askBox?.x ?? 0) + (askBox?.width ?? 0) / 2,
          y: (askBox?.y ?? 0) + (askBox?.height ?? 0) / 2,
        });
        expect(
          await waitForNode(page, (name) => name === "granted", "notification permission granted"),
        ).toBe(true);
        expect(askKinds).toEqual(["notifications"]);

        await page.revokeAsks();
        allowAsk = false;
        await page.click({
          x: (askBox?.x ?? 0) + (askBox?.width ?? 0) / 2,
          y: (askBox?.y ?? 0) + (askBox?.height ?? 0) / 2,
        });
        expect(
          await waitForNode(page, (name) => name === "denied", "notification permission denied"),
        ).toBe(true);
        expect(askKinds).toEqual(["notifications", "notifications"]);

        await page.load(`http://127.0.0.1:${servers?.httpPort}/popup-opener`);
        const openerNodes = await page.nodes();
        const blockedBtn = openerNodes.find(
          (n) => n.role === "button" && n.name === "Open Blocked",
        );
        expect(blockedBtn?.target).toBeDefined();
        const blockedBox = await page.box(blockedBtn?.target ?? 0);
        await page.click({
          x: (blockedBox?.x ?? 0) + (blockedBox?.width ?? 0) / 2,
          y: (blockedBox?.y ?? 0) + (blockedBox?.height ?? 0) / 2,
        });
        await page.settle();
        expect(blockedPopupOpened).toBe(false);
        page.close();
      },
    );

    it.skipIf(!executable)(
      "enforces TASK_BROWSERS_MAX=4 refusal, wakes the waiting 5th task on slot free, and reaps all browsers on closeAll()",
      async () => {
        const root = scratchDir("infinitary-f3-max4-");
        const userDataDir = join(root, "user-data");
        const tempDir = join(root, "tmp");
        const evidenceRoot = join(root, "evidence");
        mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
        mkdirSync(tempDir, { recursive: true, mode: 0o700 });
        mkdirSync(evidenceRoot, { recursive: true, mode: 0o700 });

        const sidecar = createHeadlessTaskBrowser({
          userDataDir,
          tempDir,
          clipboard: NO_CLIPBOARD,
          executable: () => executable,
        });
        activeSidecars.add(sidecar);

        const slotFreeWakes: string[] = [];
        const browsers = new TaskBrowsers({
          host: sidecar.browser,
          evidenceDir: (taskId) => {
            const dir = join(evidenceRoot, taskId);
            mkdirSync(dir, { recursive: true, mode: 0o700 });
            return dir;
          },
          onSlotFree: (taskId) => {
            slotFreeWakes.push(taskId);
          },
        });
        activeBrowsers.add(browsers);

        const targetUrl = `http://127.0.0.1:${servers?.httpPort}/`;
        for (const taskId of ["t1", "t2", "t3", "t4"]) {
          const res = await browsers.forTask(taskId).navigate({ url: targetUrl });
          expect(res.refused).toBeUndefined();
        }

        const fifthRefused = await browsers.forTask("t5").navigate({ url: targetUrl });
        expect(fifthRefused.refused).toBe("refused");
        expect(fifthRefused.text).toContain("Four task browsers are already open on this computer");

        browsers.stopByCaptain("t1");
        expect(slotFreeWakes).toEqual(["t5"]);

        const fifthAllowed = await browsers.forTask("t5").navigate({ url: targetUrl });
        expect(fifthAllowed.refused).toBeUndefined();

        browsers.closeAll();
        await sidecar.stop();
        await waitForNoChromium(join(userDataDir, "task-browser-headless"));
      },
    );

    it.runIf(process.platform !== "win32")(
      "escalates stopChrome to SIGKILL when a browser process ignores Browser.close and SIGTERM (S5)",
      async () => {
        const root = scratchDir("infinitary-f3-sigkill-");
        const profileDir = join(root, "profile");
        const downloadsDir = join(root, "downloads");
        mkdirSync(profileDir, { recursive: true, mode: 0o700 });
        mkdirSync(downloadsDir, { recursive: true, mode: 0o700 });

        const executablePath = join(root, "sigterm-ignoring-chrome");
        const pidFile = join(root, "pid.txt");
        const sigtermFile = join(root, "sigterm.txt");
        writeFileSync(
          executablePath,
          `#!${process.execPath}
const fs = require("node:fs");
fs.writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));
process.on("SIGTERM", () => {
  fs.appendFileSync(${JSON.stringify(sigtermFile)}, "sigterm\\n");
});
const out = fs.createWriteStream(null, { fd: 4 });
let targetCounter = 0;
let contextCounter = 0;
function emit(method, params, sessionId) {
  out.write(JSON.stringify({ method, params, ...(sessionId ? { sessionId } : {}) }) + "\\0");
}
fs.createReadStream(null, { fd: 3 }).on("data", (chunk) => {
  for (const raw of chunk.toString().split("\\0").filter(Boolean)) {
    const { id, method, params } = JSON.parse(raw);
    if (method === "Browser.getVersion") {
      out.write(JSON.stringify({ id, result: { product: "Chrome/147.0.0.0" } }) + "\\0");
    } else if (method === "Target.createBrowserContext") {
      contextCounter += 1;
      out.write(JSON.stringify({ id, result: { browserContextId: "ctx-" + contextCounter } }) + "\\0");
    } else if (method === "Target.createTarget") {
      targetCounter += 1;
      const targetId = "target-" + targetCounter;
      const sid = "session-" + targetCounter;
      out.write(JSON.stringify({ id, result: { targetId } }) + "\\0");
      emit("Target.attachedToTarget", {
        sessionId: sid,
        targetInfo: { targetId, type: "page", browserContextId: params.browserContextId, url: "about:blank" },
      });
    } else if (method === "Page.getFrameTree") {
      out.write(JSON.stringify({ id, result: { frameTree: { frame: { id: "frame-1" } } } }) + "\\0");
    } else if (method === "Browser.close") {
      // Deliberately ignore Browser.close to force STOP_GRACE_MS (1200ms) -> SIGTERM -> KILL_GRACE_MS (800ms) -> SIGKILL.
      out.write(JSON.stringify({ id, result: {} }) + "\\0");
    } else {
      out.write(JSON.stringify({ id, result: {} }) + "\\0");
    }
  }
});
`,
          { mode: 0o755 },
        );
        chmodSync(executablePath, 0o755);

        const engine = createChromeEngine({
          headless: true,
          engineKind: "built-in",
          executable: () => executablePath,
          platform: process.platform,
          profileDir,
          downloadsDir,
          env: () => process.env,
          clipboard: NO_CLIPBOARD,
          log: () => undefined,
        });
        activeCleanupCallbacks.add(() => engine.stop());

        const guard = await startConnectionGuard({
          onRefused: () => undefined,
          local: () => false,
        });
        activeGuards.add(guard);

        await engine.open(baseOpenOptions(guard));
        const childPid = Number(readFileSync(pidFile, "utf8").trim());
        expect(childPid).toBeGreaterThan(0);

        const stopStartedAt = Date.now();
        await engine.stop();
        const stopElapsedMs = Date.now() - stopStartedAt;
        expect(stopElapsedMs).toBeLessThan(2_900);
        expect(existsSync(sigtermFile)).toBe(true);

        let alive = true;
        try {
          process.kill(childPid, 0);
        } catch {
          alive = false;
        }
        expect(alive).toBe(false);
      },
    );

    it.skipIf(!executable)(
      "drives live headless daemon -> core HomeBrowsers -> HostTaskBrowser.open without INFINITARY_TASK_BROWSER_HOSTS and reaps Chromium on SIGTERM (Gap T2)",
      { timeout: 45_000 },
      async () => {
        const targetUrl = `http://127.0.0.1:${servers?.httpPort}/`;
        const sockets = new Set<Socket>();
        const mockServer = createHttpServer((req: IncomingMessage, res: ServerResponse) => {
          let raw = "";
          req.setEncoding("utf8");
          req.on("data", (chunk: string) => {
            raw += chunk;
          });
          req.on("end", () => {
            const url = req.url ?? "/";
            if (req.method === "GET" && url.startsWith("/v1/models")) {
              res.writeHead(200, { "content-type": "application/json" }).end(
                JSON.stringify({
                  object: "list",
                  data: [{ id: HYBRID_MOCK_MODEL_ID, object: "model", owned_by: "infinitary" }],
                }),
              );
              return;
            }
            if (req.method === "POST" && url.startsWith("/v1/chat/completions")) {
              res.writeHead(200, {
                "content-type": "text/event-stream",
                "cache-control": "no-cache",
                connection: "keep-alive",
              });
              const lastUserIndex = Math.max(
                raw.lastIndexOf('"role":"user"'),
                raw.lastIndexOf('"role": "user"'),
              );
              const latestTail = lastUserIndex >= 0 ? raw.slice(lastUserIndex) : raw;
              const hasToolResults =
                latestTail.includes('"tool_call_id"') || latestTail.includes('"role":"tool"');
              const base = {
                id: "chatcmpl-gap-t2",
                object: "chat.completion.chunk",
                created: Math.floor(Date.now() / 1000),
                model: HYBRID_MOCK_MODEL_ID,
              };
              const writeChunk = (payload: unknown) =>
                res.write(`data: ${JSON.stringify(payload)}\n\n`);
              const sendText = (text: string) => {
                writeChunk({
                  ...base,
                  choices: [
                    { index: 0, delta: { role: "assistant", content: text }, finish_reason: null },
                  ],
                });
                writeChunk({ ...base, choices: [{ index: 0, delta: {}, finish_reason: "stop" }] });
                res.end("data: [DONE]\n\n");
              };
              const sendTool = (name: string, args: Record<string, unknown>) => {
                writeChunk({
                  ...base,
                  choices: [
                    {
                      index: 0,
                      delta: {
                        role: "assistant",
                        tool_calls: [
                          {
                            index: 0,
                            id: `call_${name}`,
                            type: "function",
                            function: { name, arguments: "" },
                          },
                        ],
                      },
                      finish_reason: null,
                    },
                  ],
                });
                writeChunk({
                  ...base,
                  choices: [
                    {
                      index: 0,
                      delta: {
                        tool_calls: [{ index: 0, function: { arguments: JSON.stringify(args) } }],
                      },
                      finish_reason: null,
                    },
                  ],
                });
                writeChunk({
                  ...base,
                  choices: [{ index: 0, delta: {}, finish_reason: "tool_calls" }],
                });
                res.end("data: [DONE]\n\n");
              };

              if (raw.includes(KIND_CLASSIFIER_OPENING)) {
                sendText("answer");
                return;
              }
              if (raw.includes(FIRSTMATE_PERSONA)) {
                if (
                  !hasToolResults &&
                  latestTail.includes("Open the local page in the task browser")
                ) {
                  sendTool("spawn_crewmate", {
                    title: "Gap T2 browser task",
                    goal: "Open the local page in this task's browser and report.",
                    user_words: "Open the local page in the task browser",
                    shape: { rigor_ask: "quick" },
                  });
                  return;
                }
                sendText("Dispatched browser task.");
                return;
              }
              if (!hasToolResults) {
                sendTool("bash", {
                  command: `infinitary-browser-axi open ${targetUrl}`,
                  description: "Open local test page in task browser",
                });
                return;
              }
              sendText("Opened local page in task browser.");
              return;
            }
            res.writeHead(404).end();
          });
        });
        mockServer.on("connection", (socket) => {
          sockets.add(socket);
          socket.once("close", () => sockets.delete(socket));
        });
        await new Promise<void>((resolve) => mockServer.listen(0, "127.0.0.1", resolve));
        const mockPort = (mockServer.address() as AddressInfo).port;
        activeCleanupCallbacks.add(async () => {
          for (const socket of sockets) socket.destroy();
          sockets.clear();
          await new Promise<void>((resolve) => mockServer.close(() => resolve()));
        });

        const daemonPaths = createIsolatedDaemonPaths("infinitary-f3-gap-t2-");
        const authDir = join(daemonPaths.userDataDir, "auth");
        mkdirSync(authDir, { recursive: true, mode: 0o700 });
        writeFileSync(join(authDir, "models.json"), buildMockModelsJson(mockPort), { mode: 0o600 });

        const daemon = await spawnHeadlessDaemon({
          entrypoint: "built",
          paths: daemonPaths,
          taskBrowserHosts: null,
          waitFor: "key",
        });

        const client = await connectLocalDoorClient(daemonPaths.localDoorDir);
        activeClients.add(client);
        const modelDeadline = Date.now() + 10_000;
        let modelReady = false;
        while (Date.now() < modelDeadline) {
          const models = await client.invoke("inf:models:available", []);
          if (models.some((m) => m.id === HYBRID_MOCK_MODEL_ID)) {
            modelReady = true;
            break;
          }
          await new Promise((r) => setTimeout(r, 40));
        }
        expect(modelReady).toBe(true);

        expect(
          await client.invoke("inf:converse", ["Open the local page in the task browser"]),
        ).toEqual({
          ok: true,
        });

        const profileDir = join(daemonPaths.userDataDir, "task-browser-headless");
        await waitUntil(
          () =>
            (servers?.hits.get("GET /") ?? 0) >= 1 && chromiumPidsForProfile(profileDir).length > 0,
          20_000,
          "live core -> HostTaskBrowser.open Chromium launch",
          50,
        );
        if (process.platform !== "win32") {
          expect(chromiumPidsForProfile(profileDir).length).toBeGreaterThan(0);
        }

        await client.close();
        activeClients.delete(client);
        const exit = await daemon.stop("SIGTERM");
        expect(exit.code).toBe(0);
        await waitForNoChromium(profileDir);
      },
    );
  });
});
