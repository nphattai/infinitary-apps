import { existsSync } from "node:fs";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { join } from "node:path";
import { type ConnectionGuardHandle, startConnectionGuard } from "@core/browser/connectionGuard";
import type { HostBrowserOpen, HostBrowserPage } from "@core/host";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { scratchDir } from "../../../tests/helpers/scratchDirs";
import { NO_CLIPBOARD } from "./headlessClipboard";
import { createHeadlessProbes } from "./headlessProbes";
import { createHeadlessTaskBrowser, findHeadlessChromium } from "./taskBrowserSidecar";

vi.setConfig({ testTimeout: 30_000 });

const executable = findHeadlessChromium();
let site: Server | undefined;
let sitePort = 0;

beforeAll(async () => {
  const server = createServer((req: IncomingMessage, res: ServerResponse) => {
    const path = (req.url ?? "/").replace(/^https?:\/\/[^/]+/, "");
    if (path === "/refused") {
      res.writeHead(200, { "content-type": "text/html" }).end("refused");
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
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  site = server;
  sitePort = (server.address() as { port: number }).port;
});

afterAll(async () => {
  if (site) await new Promise<void>((resolve) => site?.close(() => resolve()));
});

let activeGuard: ConnectionGuardHandle | undefined;
let activeSidecar: ReturnType<typeof createHeadlessTaskBrowser> | undefined;
let activeProbes: ReturnType<typeof createHeadlessProbes> | undefined;

afterEach(async () => {
  await activeSidecar?.stop();
  activeSidecar = undefined;
  await activeProbes?.stop();
  activeProbes = undefined;
  await activeGuard?.close();
  activeGuard = undefined;
});

describe("on-demand real headless Chromium task browser sidecar", () => {
  it.skipIf(!executable)(
    "launches lazily on open(), drives DOM/capture/allow, hides webdriver, and exits on close()",
    async () => {
      const root = scratchDir("infinitary-headless-chrome-");
      const userDataDir = join(root, "user-data");
      const tempDir = join(root, "tmp");

      const guard = await startConnectionGuard({
        onRefused: () => undefined,
        local: (_host, port) => port === sitePort,
      });
      activeGuard = guard;

      const sidecar = createHeadlessTaskBrowser({
        userDataDir,
        tempDir,
        clipboard: NO_CLIPBOARD,
        executable: () => executable,
      });
      activeSidecar = sidecar;

      // Zero browser artifacts created before open().
      expect(existsSync(join(userDataDir, "task-browser-headless"))).toBe(false);

      const open: HostBrowserOpen = {
        viewport: { width: 1280, height: 800 },
        allow: ({ url }) => !url.endsWith("/refused"),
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
      };

      const page: HostBrowserPage = await sidecar.browser.open(open);
      expect(page.engine).toEqual({ kind: "built-in" });
      expect(page.showWindow).toBeUndefined();

      const okLoad = await page.load(`http://127.0.0.1:${sitePort}/`);
      expect(okLoad).toEqual({ ok: true, status: 200 });

      const nodes = await page.nodes();
      const wdNode = nodes.find((node) => node.name === "false");
      expect(wdNode).toBeDefined();

      const inputNode = nodes.find((node) => node.role === "textbox");
      const buttonNode = nodes.find((node) => node.role === "button" && node.name === "Go");
      expect(inputNode?.target).toBeDefined();
      expect(buttonNode?.target).toBeDefined();
      if (inputNode?.target === undefined || buttonNode?.target === undefined) return;

      await page.focus(inputNode.target);
      await page.insertText("Captain");
      const buttonBox = await page.box(buttonNode.target);
      expect(buttonBox).not.toBeNull();
      if (buttonBox) {
        await page.click({
          x: buttonBox.x + buttonBox.width / 2,
          y: buttonBox.y + buttonBox.height / 2,
        });
      }

      const updatedNodes = await page.nodes();
      expect(updatedNodes.some((node) => node.name === "hello Captain")).toBe(true);

      const shot = await page.capture({ fullPage: false });
      expect(shot).not.toBeNull();
      expect(shot?.width).toBe(1280);
      expect(shot?.height).toBe(800);
      expect(Array.from(shot?.png.subarray(0, 4) ?? [])).toEqual([0x89, 0x50, 0x4e, 0x47]);

      const blockedLoad = await page.load(`http://127.0.0.1:${sitePort}/refused`);
      expect(blockedLoad).toEqual({ ok: false, code: "ERR_BLOCKED_BY_CLIENT" });

      page.close();
      await sidecar.stop();
      expect(existsSync(join(tempDir, "infinitary-task-downloads-empty"))).toBe(false);
    },
  );

  it.skipIf(!executable)(
    "runs headless typefaceProbe and mediaProbe lazily and closes cleanly on stop()",
    async () => {
      const probes = createHeadlessProbes({ executable: () => executable });
      activeProbes = probes;
      const fontResults = await probes.typefaceProbe([
        { bytes: Buffer.from("not-a-font"), contentType: "font/woff2" },
      ]);
      expect(fontResults).toHaveLength(1);
      expect(fontResults[0]?.ok).toBe(false);

      const mediaResult = await probes.mediaProbe({
        bytes: Buffer.from("not-a-video"),
        contentType: "video/mp4",
      });
      expect(mediaResult.ok).toBe(false);

      const soundResult = await probes.mediaProbe({
        bytes: Buffer.from("not-audio"),
        contentType: "audio/mpeg",
      });
      expect(soundResult.ok).toBe(false);

      await probes.stop();
    },
  );
});
