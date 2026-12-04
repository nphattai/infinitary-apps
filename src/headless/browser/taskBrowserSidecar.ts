import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import type { HostTaskBrowser } from "@core/host";
import { hostEnv } from "@core/hostEnv";
import { hostPlatform } from "@core/platform";
import { chromium } from "playwright-core";
import { createChromeEngine } from "../../main/host/chrome/chromeEngine";
import { findInstalledBrowser } from "../../main/host/chrome/findChrome";
import type { PageClipboard } from "../../main/host/pageProtocol";
import { createHeadlessPageClipboard } from "./headlessClipboard";

/**
 * Resolves the headless Chromium executable for the on-demand task browser sidecar:
 * 1. Explicit `INFINITARY_TASK_BROWSER_EXECUTABLE` env override
 * 2. Playwright's downloaded Chromium (`chromium.executablePath()`)
 * 3. Installed Chrome or Edge via `findInstalledBrowser`
 */
export function findHeadlessChromium(
  options: { env?: NodeJS.ProcessEnv; platform?: NodeJS.Platform; home?: string } = {},
): string | undefined {
  const env = options.env ?? process.env;
  const platform = options.platform ?? hostPlatform();
  const home = options.home ?? homedir();
  const override = env.INFINITARY_TASK_BROWSER_EXECUTABLE?.trim();
  if (override && existsSync(override)) return override;

  try {
    const path = chromium.executablePath();
    if (path && existsSync(path)) return path;
  } catch {
    // Playwright throws when the Chromium executable is not installed.
  }

  return (
    findInstalledBrowser("chrome", platform, env, home) ??
    findInstalledBrowser("edge", platform, env, home)
  );
}

export type HeadlessTaskBrowserOptions = {
  userDataDir: string;
  tempDir: string;
  env?: () => NodeJS.ProcessEnv;
  clipboard?: PageClipboard;
  executable?: () => string | undefined;
  log?: (line: string) => void;
};

/**
 * Lazy on-demand headless Chromium/Playwright `HostTaskBrowser` sidecar.
 * Zero Chromium processes are spawned at daemon startup; the engine launches
 * only on `open()` and stops cleanly on `page.close()` (empty profile) and `stop()`.
 */
export function createHeadlessTaskBrowser(options: HeadlessTaskBrowserOptions): {
  browser: HostTaskBrowser;
  stop: () => Promise<void>;
} {
  const platform = hostPlatform();
  const env = options.env ?? (() => hostEnv());
  const clipboard = options.clipboard ?? createHeadlessPageClipboard();
  const executable = options.executable ?? (() => findHeadlessChromium({ env: env(), platform }));
  const log = options.log ?? (() => undefined);

  const emptyEngine = createChromeEngine({
    headless: true,
    engineKind: "built-in",
    executable,
    platform,
    profileDir: join(options.userDataDir, "task-browser-headless"),
    downloadsDir: join(options.tempDir, "infinitary-task-downloads-empty"),
    env,
    clipboard,
    log,
  });

  const keptEngine = createChromeEngine({
    headless: true,
    engineKind: "built-in",
    kept: true,
    executable,
    platform,
    profileDir: join(options.userDataDir, "task-browser-headless-kept"),
    downloadsDir: join(options.tempDir, "infinitary-task-downloads-kept"),
    env,
    clipboard,
    log,
  });

  const browser: HostTaskBrowser = {
    open: (input) => (input.kept ? keptEngine : emptyEngine).open(input),
    kept: {
      forget: (pick, origins) => keptEngine.forget?.(pick, origins) ?? Promise.resolve(),
      forgetAll: () => keptEngine.forgetAll?.() ?? Promise.resolve(),
    },
  };

  return {
    browser,
    stop: async () => {
      await Promise.all([emptyEngine.stop(), keptEngine.stop()]);
    },
  };
}
