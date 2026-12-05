import { APP_FRAME_SCHEME } from "@shared/csp";

/**
 * Shared Electron-free page definitions and in-page scripts for MediaProbe and
 * TypefaceProbe, consumed by both the Electron BrowserWindow probes (`mediaProbe.ts`)
 * and the headless Playwright probes (`src/headless/browser/headlessProbes.ts`).
 */

export const PROBE_HOST = "probe";

export type ProbePage = { html: string; csp: string };
export type ProbeFile = { bytes: Buffer; contentType: string };

export const RECORDING_PAGE: ProbePage = {
  html: "<!doctype html><meta charset=utf-8><video muted playsinline></video>",
  csp: `default-src 'none'; media-src ${APP_FRAME_SCHEME}://${PROBE_HOST}`,
};

export const SOUND_PAGE: ProbePage = {
  html: "<!doctype html><meta charset=utf-8><audio muted></audio>",
  csp: `default-src 'none'; media-src ${APP_FRAME_SCHEME}://${PROBE_HOST}`,
};

export const TYPEFACE_PAGE: ProbePage = {
  html: "<!doctype html><meta charset=utf-8><p>Aa</p>",
  csp: `default-src 'none'; font-src ${APP_FRAME_SCHEME}://${PROBE_HOST}`,
};

/**
 * Runs in the probe's page: loads the recording, then seeks to its start,
 * middle and end and draws each picture, so a picture that does not decode
 * is a refusal rather than a blank frame the captain would meet.
 */
// i18n-exempt: in-page probe script strings are classified by cardImages, not shown verbatim.
export const PROBE_SCRIPT = `(async () => {
  const video = document.querySelector("video");
  const fail = (reason) => ({ ok: false, reason });
  const settle = (ok, start) => new Promise((resolve) => {
    const done = (value) => {
      video.removeEventListener(ok, yes);
      video.removeEventListener("error", no);
      resolve(value);
    };
    const yes = () => done(true);
    const no = () => done(false);
    video.addEventListener(ok, yes);
    video.addEventListener("error", no);
    start();
  });
  const why = () => {
    const error = video.error;
    if (!error) return "the player stopped";
    return ["", "loading was stopped", "the file could not be read", "a picture could not be decoded", "this player cannot play its format"][error.code] || "the player failed";
  };
  if (!(await settle("loadeddata", () => { video.src = "RECORDING"; }))) return fail(why());
  const duration = video.duration;
  if (!Number.isFinite(duration) || duration <= 0) return fail("the player read no length from it");
  const canvas = document.createElement("canvas");
  canvas.width = 8;
  canvas.height = 8;
  const context = canvas.getContext("2d", { willReadFrequently: true });
  for (const at of [0, duration / 2, Math.max(0, duration - 0.05)]) {
    const seeked = await settle("seeked", () => { video.currentTime = at; });
    const where = at.toFixed(1) + " seconds";
    if (!seeked || video.readyState < 2) return fail("no picture decoded at " + where);
    for (;;) {
      context.clearRect(0, 0, 8, 8);
      try {
        context.drawImage(video, 0, 0, 8, 8);
      } catch {
        return fail("no picture could be drawn at " + where);
      }
      if (context.getImageData(4, 4, 1, 1).data[3] !== 0) break;
      if (video.error || video.readyState < 2) return fail("no picture decoded at " + where);
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
  }
  if (typeof video.webkitDecodedFrameCount === "number" && video.webkitDecodedFrameCount < 1) {
    return fail("no picture decoded");
  }
  return { ok: true, width: video.videoWidth, height: video.videoHeight, durationMs: Math.round(duration * 1000) };
})()`;

/**
 * Runs in the probe's page for a sound clip: loads it, then seeks to its
 * start, middle and end, where the player must hold sound ready to play.
 */
// i18n-exempt: in-page probe script strings are classified by cardImages, not shown verbatim.
export const SOUND_PROBE_SCRIPT = `(async () => {
  const audio = document.querySelector("audio");
  const fail = (reason) => ({ ok: false, reason });
  const settle = (ok, start) => new Promise((resolve) => {
    const done = (value) => {
      audio.removeEventListener(ok, yes);
      audio.removeEventListener("error", no);
      resolve(value);
    };
    const yes = () => done(true);
    const no = () => done(false);
    audio.addEventListener(ok, yes);
    audio.addEventListener("error", no);
    start();
  });
  const why = () => {
    const error = audio.error;
    if (!error) return "the player stopped";
    return ["", "loading was stopped", "the file could not be read", "its sound could not be decoded", "this player cannot play its format"][error.code] || "the player failed";
  };
  if (!(await settle("loadeddata", () => { audio.src = "RECORDING"; }))) return fail(why());
  const duration = audio.duration;
  if (!Number.isFinite(duration) || duration <= 0) return fail("the player read no length from it");
  for (const at of [0, duration / 2, Math.max(0, duration - 0.05)]) {
    const seeked = await settle("seeked", () => { audio.currentTime = at; });
    if (!seeked || audio.readyState < 2) return fail("no sound decoded at " + at.toFixed(1) + " seconds");
  }
  return { ok: true, width: 0, height: 0, durationMs: Math.round(duration * 1000) };
})()`;
