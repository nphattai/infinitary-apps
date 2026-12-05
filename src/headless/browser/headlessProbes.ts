import { randomUUID } from "node:crypto";
import {
  MEDIA_PROBE_DEADLINE_MS,
  type MediaProbe,
  type MediaProbeResult,
  type TypefaceProbe,
  type TypefaceProbeResult,
} from "@core/pi/cardImages";
import { APP_FRAME_SCHEME } from "@shared/csp";
import { type Browser, chromium } from "playwright-core";
import { mediaResponse } from "../../main/frames/mediaResponse";
import {
  PROBE_HOST,
  PROBE_SCRIPT,
  type ProbeFile,
  type ProbePage,
  RECORDING_PAGE,
  SOUND_PAGE,
  SOUND_PROBE_SCRIPT,
  TYPEFACE_PAGE,
} from "../../main/mediaProbeScripts";
import {
  sanitizerReasons,
  TYPEFACE_WINDOW_MS,
  TYPEFACES_UNANSWERED,
  typefaceScript,
} from "../../main/typefaceProbePage";
import { findHeadlessChromium } from "./taskBrowserSidecar";

const PROBE_ORIGIN = "http://probe.infinitary.local";
const DEFAULT_IDLE_MS = 30_000;

type Failed = { ok: false; reason: string };
type Probed<T> = { answer: T | Failed; said: string[]; urls: string[] };

export type HeadlessProbesOptions = {
  executable?: () => string | undefined;
  idleMs?: number;
};

/**
 * Lazy, queue-serialized, idle-closing headless Playwright `MediaProbe` and `TypefaceProbe`.
 * Zero Chromium processes spawn until the first probe call, and `stop()` closes the
 * browser immediately.
 */
export function createHeadlessProbes(options: HeadlessProbesOptions = {}): {
  mediaProbe: MediaProbe;
  typefaceProbe: TypefaceProbe;
  stop: () => Promise<void>;
} {
  const executable = options.executable ?? (() => findHeadlessChromium());
  const idleMs = options.idleMs ?? DEFAULT_IDLE_MS;

  let browserPromise: Promise<Browser> | undefined;
  let idleTimer: ReturnType<typeof setTimeout> | undefined;
  let stopped = false;
  let stopPromise: Promise<void> | undefined;
  let active = 0;
  let queue: Promise<unknown> = Promise.resolve();
  const cancelActive = new Set<() => void>();

  const clearIdle = (): void => {
    if (idleTimer) {
      clearTimeout(idleTimer);
      idleTimer = undefined;
    }
  };

  const closeBrowser = async (): Promise<void> => {
    clearIdle();
    const pending = browserPromise;
    browserPromise = undefined;
    if (!pending) return;
    const browser = await pending.catch(() => undefined);
    if (browser) await browser.close().catch(() => undefined);
  };

  const scheduleIdle = (): void => {
    clearIdle();
    if (active > 0 || stopped || !browserPromise) return;
    idleTimer = setTimeout(() => {
      idleTimer = undefined;
      if (active === 0) void closeBrowser();
    }, idleMs);
    idleTimer.unref?.();
  };

  const ensureBrowser = (): Promise<Browser> => {
    clearIdle();
    if (stopped) return Promise.reject(new Error("Headless probes stopped"));
    if (!browserPromise) {
      const executablePath = executable();
      browserPromise = chromium
        .launch({
          headless: true,
          ...(executablePath ? { executablePath } : {}),
          args: ["--mute-audio"],
        })
        .catch((error) => {
          browserPromise = undefined;
          throw error;
        });
    }
    return browserPromise;
  };

  const queued = <T>(probe: () => Promise<T>): Promise<T> => {
    if (stopped) return Promise.reject(new Error("Headless probes stopped"));
    const run = queue.then(() => {
      if (stopped) return Promise.reject(new Error("Headless probes stopped"));
      return probe();
    });
    queue = run.catch(() => undefined);
    return run;
  };

  const probeOnce = async <T extends { ok: boolean }>(
    files: readonly ProbeFile[],
    pageDef: ProbePage,
    script: (urls: string[]) => string,
    late: string,
    deadlineMs: number = MEDIA_PROBE_DEADLINE_MS,
  ): Promise<Probed<T>> => {
    const token = randomUUID();
    const base = `${PROBE_ORIGIN}/${token}`;
    const urls = files.map((_, index) => `${base}/file/${index}`);
    const said: string[] = [];
    const csp = pageDef.csp.replaceAll(`${APP_FRAME_SCHEME}://${PROBE_HOST}`, PROBE_ORIGIN);
    active += 1;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let context: Awaited<ReturnType<Browser["newContext"]>> | undefined;
    let settleAbort: ((value: Failed) => void) | undefined;
    const aborted = new Promise<Failed>((resolve) => {
      settleAbort = resolve;
    });
    const cancel = (): void => {
      clearTimeout(timer);
      timer = undefined;
      settleAbort?.({ ok: false, reason: "Headless probes stopped" });
    };
    cancelActive.add(cancel);
    try {
      const browser = await ensureBrowser();
      if (stopped) {
        cancel();
        return { answer: { ok: false, reason: "Headless probes stopped" }, said: [...said], urls };
      }
      context = await browser.newContext({
        javaScriptEnabled: true,
        acceptDownloads: false,
      });
      await context.clearPermissions();
      await context.route("**/*", async (route) => {
        const request = route.request();
        const url = new URL(request.url());
        if (`${url.origin}` !== PROBE_ORIGIN) {
          await route.abort();
          return;
        }
        if (url.pathname === `/${token}/page`) {
          await route.fulfill({
            status: 200,
            headers: {
              "content-type": "text/html; charset=utf-8",
              "content-security-policy": csp,
              "x-content-type-options": "nosniff",
            },
            body: pageDef.html,
          });
          return;
        }
        const prefix = `/${token}/file/`;
        const index = url.pathname.startsWith(prefix) ? url.pathname.slice(prefix.length) : "";
        const file = /^\d{1,4}$/.test(index) ? files[Number(index)] : undefined;
        if (!file || request.method() !== "GET") {
          await route.fulfill({ status: 404 });
          return;
        }
        const res = await mediaResponse(
          request.headers().range ?? null,
          file.bytes.length,
          file.contentType,
          async ({ start, end }) => new Uint8Array(file.bytes.subarray(start, end + 1)),
        );
        const headers: Record<string, string> = {};
        res.headers.forEach((value, key) => {
          headers[key] = value;
        });
        const body = Buffer.from(await res.arrayBuffer());
        await route.fulfill({ status: res.status, headers, body });
      });

      const page = await context.newPage();
      page.on("dialog", (dialog) => {
        void dialog.dismiss().catch(() => undefined);
      });
      page.on("console", (msg) => {
        said.push(msg.text());
      });

      if (stopped) {
        cancel();
        return { answer: { ok: false, reason: "Headless probes stopped" }, said: [...said], urls };
      }

      const deadline = new Promise<Failed>((resolve) => {
        timer = setTimeout(
          () =>
            resolve({
              ok: false,
              reason: `${late} within ${deadlineMs / 1000} seconds`,
            }),
          deadlineMs,
        );
      });

      const run = (async (): Promise<T | Failed> => {
        await page.goto(`${base}/page`, { waitUntil: "domcontentloaded" });
        return (await page.evaluate(script(urls))) as T | Failed;
      })();
      run.catch(() => undefined);
      const answer = await Promise.race([run, deadline, aborted]);
      return { answer, said: [...said], urls };
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      return { answer: { ok: false, reason }, said: [...said], urls };
    } finally {
      cancelActive.delete(cancel);
      clearTimeout(timer);
      if (context) await context.close().catch(() => undefined);
      active -= 1;
      scheduleIdle();
    }
  };

  const mediaProbe: MediaProbe = ({ bytes, contentType }) =>
    queued(async () => {
      const sound = contentType.startsWith("audio/");
      return (
        await probeOnce<MediaProbeResult>(
          [{ bytes, contentType }],
          sound ? SOUND_PAGE : RECORDING_PAGE,
          ([url]) => (sound ? SOUND_PROBE_SCRIPT : PROBE_SCRIPT).replace("RECORDING", url ?? ""),
          sound ? "it played no sound" : "it showed no pictures",
        )
      ).answer;
    }).catch((error: unknown) => ({
      ok: false as const,
      reason: error instanceof Error ? error.message : String(error),
    }));

  const typefaceProbe: TypefaceProbe = (typefaces) =>
    queued(async () => {
      const { answer, said, urls } = await probeOnce<{ ok: true; loaded: TypefaceProbeResult[] }>(
        typefaces,
        TYPEFACE_PAGE,
        (files) => typefaceScript(files),
        TYPEFACES_UNANSWERED,
        TYPEFACE_WINDOW_MS,
      );
      if (!answer.ok) return typefaces.map(() => answer);
      const reasons = sanitizerReasons(said, urls);
      return answer.loaded.map((result, index) =>
        result.ok ? result : { ok: false, reason: reasons.get(index) ?? result.reason },
      );
    }).catch((error: unknown) => {
      const reason = error instanceof Error ? error.message : String(error);
      return typefaces.map(() => ({ ok: false as const, reason }));
    });

  return {
    mediaProbe,
    typefaceProbe,
    stop: () => {
      stopped = true;
      stopPromise ??= (async () => {
        for (const cancel of [...cancelActive]) cancel();
        await closeBrowser();
        await queue.catch(() => undefined);
      })();
      return stopPromise;
    },
  };
}
