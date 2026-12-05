import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import type { HostBrowserOpen } from "@core/host";
import { startCore } from "@core/index";
import { afterEach, describe, expect, it, vi } from "vitest";
import { scratchDir } from "../../../tests/helpers/scratchDirs";
import {
  createIsolatedMacClipboardForTest,
  createPageClipboardFromBinding,
  decodeNativeBytes,
  NO_CLIPBOARD,
} from "./headlessClipboard";
import { createHeadlessTaskBrowser } from "./taskBrowserSidecar";

const REPO_ROOT = resolve(import.meta.dirname, "../../..");

vi.setConfig({ testTimeout: 20_000 });

async function until(check: () => boolean, timeoutMs = 5_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (!check()) {
    if (Date.now() > deadline) throw new Error("Timed out waiting for condition");
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
}

function writeStandInChrome(
  dir: string,
  options: { versionDelayMs?: number } = {},
): {
  executable: string;
  spawnLog: string;
  exitLog: string;
} {
  const executable = join(dir, "standin-chrome");
  const spawnLog = join(dir, "spawn.log");
  const exitLog = join(dir, "exit.log");
  const versionDelayMs = options.versionDelayMs ?? 0;
  writeFileSync(
    executable,
    `#!${process.execPath}
const fs = require("node:fs");
fs.appendFileSync(${JSON.stringify(spawnLog)}, process.pid + "\\n");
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
      const reply = () => {
        if (!out.destroyed) {
          out.write(JSON.stringify({ id, result: { product: "Chrome/147.0.0.0" } }) + "\\0");
        }
      };
      if (${versionDelayMs} > 0) setTimeout(reply, ${versionDelayMs});
      else reply();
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
      out.write(JSON.stringify({ id, result: {} }) + "\\0");
      fs.appendFileSync(${JSON.stringify(exitLog)}, process.pid + "\\n");
      process.exit(0);
    } else {
      out.write(JSON.stringify({ id, result: {} }) + "\\0");
    }
  }
});
`,
    { mode: 0o755 },
  );
  return { executable, spawnLog, exitLog };
}

function openOptions(port = 12345): HostBrowserOpen {
  return {
    viewport: { width: 1280, height: 800 },
    allow: () => true,
    proxy: { host: "127.0.0.1", port, username: "u", password: "p" },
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
}

function pidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

let stopSidecar: (() => Promise<void>) | undefined;
let disposeCore: (() => Promise<void>) | undefined;
let hasSavedPiOffline = false;
let savedPiOffline: string | undefined;

afterEach(async () => {
  await disposeCore?.();
  disposeCore = undefined;
  await stopSidecar?.();
  stopSidecar = undefined;
  if (hasSavedPiOffline) {
    if (savedPiOffline === undefined) {
      delete process.env.PI_OFFLINE;
    } else {
      process.env.PI_OFFLINE = savedPiOffline;
    }
    hasSavedPiOffline = false;
    savedPiOffline = undefined;
  }
});

describe("on-demand headless task browser sidecar lifecycle", () => {
  it("spawns zero processes at startup, spawns lazily on open(), and exits cleanly on close() and stop()", async () => {
    const dir = scratchDir("infinitary-sidecar-lifecycle-");
    const userDataDir = join(dir, "user-data");
    const tempDir = join(dir, "tmp");
    const { executable, spawnLog, exitLog } = writeStandInChrome(dir);

    const sidecar = createHeadlessTaskBrowser({
      userDataDir,
      tempDir,
      clipboard: NO_CLIPBOARD,
      executable: () => executable,
    });
    stopSidecar = sidecar.stop;

    hasSavedPiOffline = true;
    savedPiOffline = process.env.PI_OFFLINE;
    process.env.PI_OFFLINE = "1";
    const core = await startCore({
      app: {
        version: "0.0.0",
        platform: process.platform,
        packaged: false,
        userDataDir,
        appDir: REPO_ROOT,
        resourcesDir: join(REPO_ROOT, "resources"),
      },
      openExternal: async () => undefined,
      notifications: { supported: () => false, focused: () => false, show: () => undefined },
      presence: {
        getStartAtLogin: () => false,
        setStartAtLogin: () => undefined,
        setShowInDock: () => undefined,
      },
      keychain: {
        findGenericPassword: async () => ({ kind: "absent" }),
        readGenericPassword: async () => ({ kind: "absent" }),
      },
      browser: sidecar.browser,
    });
    disposeCore = core.dispose;

    // Zero browser processes spawned during daemon/core startup.
    expect(existsSync(spawnLog)).toBe(false);

    const page1 = await sidecar.browser.open(openOptions());
    expect(existsSync(spawnLog)).toBe(true);
    expect(readFileSync(spawnLog, "utf8").trim().split("\n")).toHaveLength(1);
    expect(page1.engine).toEqual({ kind: "built-in" });
    expect(page1.showWindow).toBeUndefined();

    // Closing the last non-kept page terminates the browser process.
    page1.close();
    await until(() => existsSync(exitLog));
    expect(readFileSync(exitLog, "utf8").trim().split("\n")).toHaveLength(1);

    // A kept page with a non-NOWHERE_PROXY port stays alive across page.close() until forgetAll().
    const page2 = await sidecar.browser.open({ ...openOptions(12345), kept: true });
    const spawnsAfterKept = readFileSync(spawnLog, "utf8").trim().split("\n");
    expect(spawnsAfterKept).toHaveLength(2);
    const keptPid = Number(spawnsAfterKept[1]);
    expect(pidAlive(keptPid)).toBe(true);

    page2.close();
    await new Promise((resolve) => setTimeout(resolve, 100));
    expect(pidAlive(keptPid)).toBe(true);
    expect(readFileSync(exitLog, "utf8").trim().split("\n")).toHaveLength(1);

    expect(sidecar.browser.kept).toBeDefined();
    await sidecar.browser.kept?.forgetAll();
    await until(() => readFileSync(exitLog, "utf8").trim().split("\n").length === 2);
    expect(pidAlive(keptPid)).toBe(false);
    expect(existsSync(join(userDataDir, "task-browser-headless-kept"))).toBe(false);

    // Opening another kept page and calling sidecar.stop() shuts it down cleanly.
    const page3 = await sidecar.browser.open({ ...openOptions(12345), kept: true });
    expect(readFileSync(spawnLog, "utf8").trim().split("\n")).toHaveLength(3);
    await core.dispose();
    disposeCore = undefined;
    await sidecar.stop();
    stopSidecar = undefined;
    await until(() => readFileSync(exitLog, "utf8").trim().split("\n").length === 3);
    expect(page3.engine).toEqual({ kind: "built-in" });
  });

  it("aborts an in-flight slow open() and kills its child process when stop() is called mid-launch", async () => {
    const dir = scratchDir("infinitary-sidecar-stop-race-");
    const userDataDir = join(dir, "user-data");
    const tempDir = join(dir, "tmp");
    const { executable, spawnLog } = writeStandInChrome(dir, { versionDelayMs: 400 });

    const sidecar = createHeadlessTaskBrowser({
      userDataDir,
      tempDir,
      clipboard: NO_CLIPBOARD,
      executable: () => executable,
    });
    stopSidecar = sidecar.stop;

    const openOutcome = sidecar.browser.open(openOptions()).then(
      () => undefined,
      (error: unknown) => error,
    );
    await until(() => existsSync(spawnLog));
    const spawnedPid = Number(readFileSync(spawnLog, "utf8").trim());
    expect(spawnedPid).toBeGreaterThan(0);
    expect(pidAlive(spawnedPid)).toBe(true);

    await sidecar.stop();
    stopSidecar = undefined;

    const openError = await openOutcome;
    expect(openError).toBeInstanceOf(Error);
    expect((openError as Error).message).toMatch(/stopped/i);
    expect(pidAlive(spawnedPid)).toBe(false);
  });
});

describe("headless page clipboard", () => {
  it("keeps and restores text/binary entries via binding, skips secrets, and decodes native bytes as Buffer", () => {
    let entries = new Map<string, Buffer>();
    const clipboard = createPageClipboardFromBinding({
      readText: () => entries.get("public.utf8-plain-text")?.toString("utf8") ?? "",
      types: () => [...entries.keys()],
      readData: (typeName) => entries.get(typeName) ?? null,
      writeEntries: (next) => {
        entries = new Map(next);
      },
      clear: () => {
        entries.clear();
      },
    });

    expect(clipboard.empty()).toBe(true);
    expect(clipboard.keep()).toBeUndefined();

    const pngHeader = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    entries.set("public.utf8-plain-text", Buffer.from("harbor-note", "utf8"));
    entries.set("public.png", pngHeader);
    expect(clipboard.empty()).toBe(false);
    expect(clipboard.readText()).toBe("harbor-note");

    const restore = clipboard.keep();
    expect(restore).toBeTypeOf("function");
    clipboard.clear();
    expect(clipboard.empty()).toBe(true);
    expect(clipboard.readText()).toBe("");
    restore?.();
    expect(clipboard.readText()).toBe("harbor-note");
    expect(entries.get("public.png")?.equals(pngHeader)).toBe(true);

    // Concealed/Transient pasteboard markers and non-kept custom UTIs must never be captured.
    entries.set("org.nspasteboard.ConcealedType", Buffer.from("secret", "utf8"));
    expect(clipboard.keep()).toBeUndefined();
    entries.delete("org.nspasteboard.ConcealedType");
    entries.set("com.example.custom-type", Buffer.from("custom", "utf8"));
    expect(clipboard.keep()).toBeUndefined();

    // decodeNativeBytes handles zero/negative length without invoking koffi.decode.
    expect(decodeNativeBytes(null, 0)).toEqual(Buffer.alloc(0));
    expect(decodeNativeBytes(null, -5)).toEqual(Buffer.alloc(0));
  });

  it.runIf(process.platform === "darwin")(
    "round-trips text, binary, empty, and large buffers on an isolated NSPasteboard.pasteboardWithUniqueName()",
    () => {
      const isolated = createIsolatedMacClipboardForTest();
      // In restricted sandboxes without pasteboard XPC access, pasteboardWithUniqueName returns null.
      expect(isolated).not.toBeUndefined();
      if (!isolated) return;
      try {
        const { clipboard, binding } = isolated;
        clipboard.clear();
        expect(clipboard.empty()).toBe(true);
        expect(clipboard.readText()).toBe("");
        expect(binding.types()).toEqual([]);
        expect(clipboard.keep()).toBeUndefined();

        const largePng = Buffer.alloc(1024 * 1024, 0x5a);
        largePng[0] = 0x89;
        largePng[1] = 0x50;
        largePng[2] = 0x4e;
        largePng[3] = 0x47;
        binding.writeEntries([
          ["public.utf8-plain-text", Buffer.from("isolated-mac-clipboard", "utf8")],
          ["public.png", largePng],
        ]);

        expect(clipboard.empty()).toBe(false);
        expect(clipboard.readText()).toBe("isolated-mac-clipboard");
        expect(binding.types()).toContain("public.utf8-plain-text");
        expect(binding.types()).toContain("public.png");

        const readLarge = binding.readData("public.png");
        expect(Buffer.isBuffer(readLarge)).toBe(true);
        expect(readLarge?.length).toBe(largePng.length);
        expect(readLarge?.equals(largePng)).toBe(true);

        const restore = clipboard.keep();
        expect(restore).toBeTypeOf("function");
        clipboard.clear();
        expect(clipboard.empty()).toBe(true);
        restore?.();
        expect(clipboard.readText()).toBe("isolated-mac-clipboard");
        expect(binding.readData("public.png")?.equals(largePng)).toBe(true);

        // Concealed pasteboard marker prevents keep() capture on real NSPasteboard.
        binding.writeEntries([
          ["public.utf8-plain-text", Buffer.from("secret-text", "utf8")],
          ["org.nspasteboard.ConcealedType", Buffer.alloc(0)],
        ]);
        expect(clipboard.keep()).toBeUndefined();
      } finally {
        isolated.dispose();
      }
    },
  );
});
