import { execFileSync, spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import {
  createServer as createHttpServer,
  type IncomingMessage,
  type Server,
  type ServerResponse,
} from "node:http";
import { connect as netConnect, type Socket } from "node:net";
import { join } from "node:path";
import {
  type ConnectionGuardHandle,
  type GuardRefusal,
  hostsLookup,
  startConnectionGuard,
} from "@core/browser/connectionGuard";
import { decidePageRequest, decideRequest } from "@core/browser/destinations";
import { TaskBrowsers } from "@core/browser/taskBrowsers";
import { FORM_RESEND, type HostBrowserOpen, type HostBrowserPage } from "@core/host";
import { readSoundClip } from "@core/soundFormat";
import { openDatabase } from "@core/storage/db";
import { CONNECTION_CLOSE } from "@shared/connection";
import {
  CORE_INVOKE_CHANNELS,
  CORE_PUSH_CHANNELS,
  invokeContract,
  PROTOCOL_VERSION,
} from "@shared/ipc";
import type { OwnWindowAsk, OwnWindowAsked } from "@shared/ownWindow";
import { TAKE_BACK_WINDOW_MS } from "@shared/takeBack";
import { VOICE_CLIP_MAX_SAMPLES } from "@shared/voice";
import {
  createRecognizerHandler,
  RecognizerClient,
  recognizerPlaceFor,
  speechDevice,
  type Transcriber,
  WHISPER_SAMPLE_RATE,
} from "@shared/voiceRecognizer";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import {
  biomeStep,
  checkScripts,
  LANE_MEMORY_BYTES,
  quickCheckLanes,
} from "../../scripts/check-changed";
import {
  lineCount,
  OVER_CEILING,
  SIZE_CEILING,
  SIZE_WARNING_LINE,
  sizeHeadroom,
  sizeProblems,
} from "../../scripts/file-sizes";
import { classify, oldNamesIn } from "../../scripts/old-names";
import {
  isPhoneCheckedFile,
  PHONE_RAW_WORDS_LEDGER,
  phoneRawWordsIn,
} from "../../scripts/phone-raw-words";
import { ledgerProblems, run as runReleaseNotes } from "../../scripts/release-notes";
import {
  REPEATS,
  repetitionArgs,
  runRepetitions,
  selectLocalUnits,
  unreported,
} from "../../scripts/unit-repeats";
import { NO_CLIPBOARD } from "../../src/headless/browser/headlessClipboard";
import { createHeadlessProbes } from "../../src/headless/browser/headlessProbes";
import {
  createHeadlessTaskBrowser,
  findHeadlessChromium,
} from "../../src/headless/browser/taskBrowserSidecar";
import { claimedPort } from "../helpers/claimedPort";
import { damagedFontBytes, projectFontBytes } from "../helpers/fontFixture";
import { movingBoxBytes } from "../helpers/mp4Fixture";
import { scratchDir } from "../helpers/scratchDirs";
import { LOCAL_DOOR_SWIFT_REL, parseSwiftEnumCases } from "./helpers/contractSandbox";
import {
  createIsolatedDaemonPaths,
  ensureHeadlessBuilt,
  HEADLESS_OUT_DIR,
  hermeticDaemonEnv,
  REPO_ROOT,
  reapAllDaemons,
  spawnHeadlessDaemon,
  waitUntil,
} from "./helpers/daemonHarness";
import {
  connectLocalDoorClient,
  type LocalDoorClient,
  openLocalDoorWebSocket,
  UpgradeRefusedError,
  type WireDoorClient,
} from "./helpers/localDoorClient";
import {
  HYBRID_MOCK_MODEL_ID,
  type MockProviderHandle,
  startHybridMockProvider,
} from "./helpers/mockProvider";
import {
  connectPairedViewClient,
  type PairedViewClient,
  pairRemoteMacView,
} from "./helpers/pairedViewClient";
import {
  buildWavPreset,
  isClipSilent,
  parseWavToMono16k,
  VOICE_MIN_HOLD_SAMPLES,
  validateVoiceClip,
  WAV_PRESET_IDS,
  WAV_PRESET_SPECS,
  writeWavFixturePreset,
} from "./helpers/wavFixtures";

vi.setConfig({ testTimeout: 30_000 });

const executable = findHeadlessChromium();
const activeClients = new Set<LocalDoorClient | PairedViewClient | WireDoorClient>();
const activeProviders = new Set<MockProviderHandle>();
const activeGuards = new Set<ConnectionGuardHandle>();
const activeBrowsers = new Set<TaskBrowsers>();
const activeSidecars = new Set<ReturnType<typeof createHeadlessTaskBrowser>>();
const activeProbes = new Set<ReturnType<typeof createHeadlessProbes>>();

const track = <T>(set: Set<T>, value: T): T => {
  set.add(value);
  return value;
};
const trackClient = <T extends LocalDoorClient | PairedViewClient | WireDoorClient>(c: T): T => {
  activeClients.add(c);
  return c;
};
const trackProvider = (p: MockProviderHandle) => track(activeProviders, p);
const trackGuard = (g: ConnectionGuardHandle) => track(activeGuards, g);
const trackBrowsers = (b: TaskBrowsers) => track(activeBrowsers, b);
const trackSidecar = (s: ReturnType<typeof createHeadlessTaskBrowser>) => track(activeSidecars, s);
const trackProbes = (p: ReturnType<typeof createHeadlessProbes>) => track(activeProbes, p);

function resolveElectronExecutable(): string | undefined {
  const pathFile = join(REPO_ROOT, "node_modules/electron/path.txt");
  if (!existsSync(pathFile)) return undefined;
  const rel = readFileSync(pathFile, "utf8").trim();
  const full = join(REPO_ROOT, "node_modules/electron/dist", rel);
  return existsSync(full) ? full : undefined;
}

const electronExecutable = resolveElectronExecutable();

type SharedServer = {
  server: Server;
  port: number;
  hits: Map<string, number>;
  resetHits: () => void;
  close: () => Promise<void>;
};

let sharedServer: SharedServer | undefined;

async function ensureSharedServer(): Promise<SharedServer> {
  if (sharedServer) return sharedServer;
  const hits = new Map<string, number>();
  const sockets = new Set<Socket>();

  const server = createHttpServer((req: IncomingMessage, res: ServerResponse) => {
    const pathname = new URL(req.url ?? "/", "http://127.0.0.1").pathname;
    hits.set(
      `${req.method ?? "GET"} ${pathname}`,
      (hits.get(`${req.method ?? "GET"} ${pathname}`) ?? 0) + 1,
    );
    const html =
      pathname === "/form"
        ? '<!doctype html><title>Form</title><form method="POST" action="/sent"><input name="note" value="harbor"><button type="submit">Send</button></form>'
        : pathname === "/sent"
          ? "<!doctype html><title>Sent</title><p>dispatched</p>"
          : "<!doctype html><title>Home</title><p>ready</p>";
    res.writeHead(200, { "content-type": "text/html" }).end(html);
  });

  server.on("connection", (socket) => {
    sockets.add(socket);
    socket.once("close", () => sockets.delete(socket));
  });

  await new Promise<void>((resolveListen) => server.listen(0, "127.0.0.1", resolveListen));
  const port = (server.address() as { port: number }).port;
  sharedServer = {
    server,
    port,
    hits,
    resetHits: () => hits.clear(),
    close: async () => {
      for (const socket of sockets) socket.destroy();
      sockets.clear();
      await new Promise<void>((resolveClose) => server.close(() => resolveClose()));
    },
  };
  return sharedServer;
}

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

function pidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

async function waitForNoChromium(profileDir: string, timeoutMs = 10_000): Promise<void> {
  await waitUntil(
    () => chromiumPidsForProfile(profileDir).length === 0,
    timeoutMs,
    `Chromium exit for ${profileDir}`,
    50,
  );
}

async function waitForMockModelReady(client: LocalDoorClient): Promise<void> {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const models = await client.invoke("inf:models:available", []);
    if (models.some((model) => model.id === HYBRID_MOCK_MODEL_ID)) {
      return;
    }
    await new Promise((resolveWait) => setTimeout(resolveWait, 40));
  }
  throw new Error(`Timed out waiting for ${HYBRID_MOCK_MODEL_ID} in inf:models:available`);
}

function baseOpenOptions(
  guard: ConnectionGuardHandle,
  overrides: Partial<HostBrowserOpen> = {},
): HostBrowserOpen {
  const noop = () => undefined;
  return {
    viewport: { width: 1280, height: 800 },
    allow: ({ url, topLevel, page }) =>
      decidePageRequest({ url, topLevel, page }, new Set(), new Set()).allowed,
    proxy: {
      host: guard.host,
      port: guard.port,
      username: guard.username,
      password: guard.password,
    },
    onRefused: noop,
    onDownload: noop,
    onNavigated: noop,
    onLoadFailed: noop,
    onDialog: noop,
    onFileChooser: noop,
    onPicker: noop,
    onPopup: noop,
    onPageError: noop,
    onConsole: noop,
    onNetwork: noop,
    onGone: noop,
    onClosed: noop,
    onAsk: async () => false,
    ...overrides,
  };
}

function sendProxyConnect(
  guard: ConnectionGuardHandle,
  target: string,
): Promise<{ statusCode: number; raw: string }> {
  const auth = Buffer.from(`${guard.username}:${guard.password}`).toString("base64");
  return new Promise((resolveConnect, rejectConnect) => {
    const socket = netConnect({ host: guard.host, port: guard.port });
    let raw = "";
    socket.setEncoding("utf8");
    socket.on("data", (chunk: string) => {
      raw += chunk;
      if (raw.includes("\r\n\r\n")) {
        const firstLine = raw.split("\r\n")[0] ?? "";
        const match = /^HTTP\/\S+\s+(\d+)/.exec(firstLine);
        socket.destroy();
        resolveConnect({ statusCode: Number(match?.[1] ?? 0), raw });
      }
    });
    socket.once("error", rejectConnect);
    socket.once("connect", () => {
      socket.write(
        `CONNECT ${target} HTTP/1.1\r\nHost: ${target}\r\nProxy-Authorization: Basic ${auth}\r\n\r\n`,
      );
    });
  });
}

function createOwnWindowAskPump(client: WireDoorClient) {
  const recordedAsks: OwnWindowAsk[] = [];
  let currentStartAtLogin = false;
  let pushCursor = 0;
  let stopped = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let wake: (() => void) | undefined;

  const loop = (async () => {
    while (!stopped) {
      while (pushCursor < client.pushes.length) {
        const entry = client.pushes[pushCursor++];
        if (entry?.channel !== "inf:own-window:ask") continue;
        const { id, ask } = entry.payload as OwnWindowAsked;
        recordedAsks.push(ask);
        if (ask.kind !== "start-at-login") continue;
        if (ask.set !== undefined) currentStartAtLogin = ask.set;
        await client.invoke("inf:own-window:answer", [
          id,
          { kind: "start-at-login", enabled: currentStartAtLogin },
        ]);
      }
      if (stopped) break;
      await new Promise<void>((resolveWait) => {
        wake = resolveWait;
        timer = setTimeout(() => {
          timer = undefined;
          wake = undefined;
          resolveWait();
        }, 15);
      });
    }
  })().catch(() => undefined);

  return {
    recordedAsks,
    stop: async () => {
      stopped = true;
      if (timer !== undefined) clearTimeout(timer);
      timer = undefined;
      wake?.();
      wake = undefined;
      await loop;
    },
  };
}

function createStubTranscriber(text: string, options: { shouldThrow?: string } = {}) {
  const calls = { warmUpPrompts: 0, transcribes: 0 };
  const transcriber = (async (audio: Float32Array) => {
    calls.transcribes += 1;
    expect(audio.length).toBeGreaterThan(0);
    if (options.shouldThrow) throw new Error(options.shouldThrow);
    return { text };
  }) as unknown as Transcriber;

  transcriber.processor = async () => ({ input_features: { ok: true } });
  transcriber.model = {
    generation_config: {
      decoder_start_token_id: 50258,
      lang_to_id: { en: 50259 },
      task_to_id: { transcribe: 50360 },
    },
    generate: async () => {
      calls.warmUpPrompts += 1;
      return { tolist: () => [[50258, 50259]] };
    },
  };

  return { load: async () => transcriber, calls };
}

beforeAll(async () => {
  await ensureHeadlessBuilt();
});

afterEach(async () => {
  for (const browsers of activeBrowsers) browsers.closeAll();
  activeBrowsers.clear();
  await Promise.all([...activeSidecars].map((s) => s.stop().catch(() => undefined)));
  activeSidecars.clear();
  await Promise.all([...activeProbes].map((p) => p.stop().catch(() => undefined)));
  activeProbes.clear();
  for (const guard of activeGuards) guard.close();
  activeGuards.clear();
  await Promise.all([...activeClients].map((c) => c.close().catch(() => undefined)));
  activeClients.clear();
  await reapAllDaemons();
  await Promise.all([...activeProviders].map((p) => p.close().catch(() => undefined)));
  activeProviders.clear();
});

afterAll(async () => {
  if (sharedServer) {
    await sharedServer.close();
    sharedServer = undefined;
  }
});

describe("F14: Deterministic WAV & Voice Boundary Suite", () => {
  it("F14-T1-01: generates and parses all 7 RIFF/WAVE presets with exact resampling, RMS silence threshold, and duration bounds", () => {
    const dir = scratchDir("infinitary-wav-presets-");
    expect(WAV_PRESET_IDS).toHaveLength(7);

    for (const presetId of WAV_PRESET_IDS) {
      const spec = WAV_PRESET_SPECS[presetId];
      const filePath = writeWavFixturePreset(dir, presetId);
      expect(existsSync(filePath)).toBe(true);
      const parsed = parseWavToMono16k(readFileSync(filePath));
      expect(parsed.sampleRate).toBe(spec.sampleRate);
      expect(parsed.channels).toBe(spec.channels);
      expect(parsed.format).toBe(spec.format);
      expect(parsed.mono16k.length).toBe(spec.expectedMono16kFrames);
      expect(Math.abs(parsed.rms - spec.expectedRms)).toBeLessThan(0.002);
      expect(isClipSilent(parsed.mono16k)).toBe(spec.expectedSilent);
    }

    const sub = parseWavToMono16k(buildWavPreset("silence_sub_threshold"));
    const above = parseWavToMono16k(buildWavPreset("silence_above_threshold"));
    expect(sub.rms).toBeLessThan(0.006);
    expect(above.rms).toBeGreaterThanOrEqual(0.006);

    const shortClip = parseWavToMono16k(buildWavPreset("short_hold_250ms"));
    expect(shortClip.mono16k.length).toBeLessThan(VOICE_MIN_HOLD_SAMPLES);

    const valid120s = parseWavToMono16k(buildWavPreset("long_clip_120s_boundary"));
    expect(valid120s.mono16k.length).toBe(120 * WHISPER_SAMPLE_RATE);
    expect(validateVoiceClip(valid120s.mono16k).success).toBe(true);

    const overCap = parseWavToMono16k(buildWavPreset("long_clip_120s_boundary", { overCap: true }));
    expect(overCap.mono16k.length).toBeGreaterThan(VOICE_CLIP_MAX_SAMPLES);
    const rejected = validateVoiceClip(overCap.mono16k);
    expect(rejected.success).toBe(false);
    if (!rejected.success) {
      expect(rejected.error.issues[0]?.message).toBe("The recording is too long.");
    }
  });

  it("F14-T1-02: verifies Int16 asymmetric_stereo_48k passes readSoundClip (600ms) and 0.5*(L+R) downmix while Float32 is rejected by soundFormat", () => {
    const int16Wav = buildWavPreset("asymmetric_stereo_48k");
    const soundRead = readSoundClip(int16Wav);
    expect(soundRead).toEqual({
      ok: true,
      clip: { kind: "wav", durationMs: 600 },
    });

    const parsed = parseWavToMono16k(int16Wav);
    expect(parsed.channels).toBe(2);
    expect(parsed.bitsPerSample).toBe(16);
    expect(parsed.mono16k.length).toBe(9_600);
    expect(Math.abs(parsed.rms - 0.15 / Math.SQRT2)).toBeLessThan(0.002);

    const float32Wav = buildWavPreset("speech_tone_48k_stereo");
    const float32Read = readSoundClip(float32Wav);
    expect(float32Read.ok).toBe(false);
    if (!float32Read.ok) {
      expect(float32Read.reason).toContain("is not PCM sound");
    }
  });

  it("F14-T1-03: exercises createRecognizerHandler and RecognizerClient end-to-end with 48kHz stereo resampled PCM and silence skipping", async () => {
    const speech = parseWavToMono16k(buildWavPreset("speech_tone_48k_stereo"));
    const silent = parseWavToMono16k(buildWavPreset("silence_sub_threshold"));
    expect(validateVoiceClip(speech.mono16k).success).toBe(true);
    expect(isClipSilent(speech.mono16k)).toBe(false);
    expect(isClipSilent(silent.mono16k)).toBe(true);

    const stub = createStubTranscriber("Check harbor status");
    const handler = createRecognizerHandler(stub.load);
    const client = new RecognizerClient(({ message }) => {
      let stopped = false;
      return {
        post(request) {
          if (stopped) return;
          void handler(request).then((response) => {
            if (!stopped) message(response);
          });
        },
        stop() {
          stopped = true;
        },
      };
    });

    await client.warmUp();
    await client.warmUp();
    expect(stub.calls.transcribes).toBe(1);

    const transcript = isClipSilent(speech.mono16k) ? "" : await client.transcribe(speech.mono16k);
    expect(transcript).toBe("Check harbor status");
    expect(stub.calls.transcribes).toBe(2);

    const skipped = isClipSilent(silent.mono16k) ? "" : await client.transcribe(silent.mono16k);
    expect(skipped).toBe("");
    expect(stub.calls.transcribes).toBe(2);

    client.release();

    let loadAttempts = 0;
    const missingHandler = createRecognizerHandler(async () => {
      loadAttempts += 1;
      return null;
    });
    expect(await missingHandler({ id: 1, type: "init" })).toEqual({ id: 1, type: "ready" });
    expect(await missingHandler({ id: 2, type: "transcribe", audio: speech.mono16k })).toEqual({
      id: 2,
      type: "result",
      text: "",
    });
    expect(loadAttempts).toBe(2);
  });

  it("F14-T2-01: handles RecognizerClient error responses, failed connections, idle release, and recognizerPlaceFor routing", async () => {
    expect(speechDevice(["cpu"])).toBeNull();
    expect(speechDevice(["webgpu"])).toBe("webgpu");
    expect(recognizerPlaceFor({ graphicsCard: false, providers: ["webgpu"] })).toBe("none");
    expect(recognizerPlaceFor({ graphicsCard: true, providers: [] })).toBe("window");
    expect(recognizerPlaceFor({ graphicsCard: true, providers: ["webgpu"] })).toBe("helper");

    const failingStub = createStubTranscriber("unused", { shouldThrow: "CoreML decode fault" });
    const failingHandler = createRecognizerHandler(failingStub.load);
    const speech = parseWavToMono16k(buildWavPreset("speech_tone_16k_mono"));

    let stopCount = 0;
    let triggerFailure: ((err: Error) => void) | undefined;

    const client = new RecognizerClient(({ message, failed }) => {
      triggerFailure = failed;
      return {
        post(request) {
          void failingHandler(request).then(message);
        },
        stop() {
          stopCount += 1;
        },
      };
    }, 25);

    await expect(client.transcribe(speech.mono16k)).rejects.toThrow("CoreML decode fault");
    await waitUntil(() => stopCount >= 1, 2_000, "recognizer idle release");
    expect(stopCount).toBeGreaterThanOrEqual(1);

    const pending = client.transcribe(speech.mono16k);
    triggerFailure?.(new Error("helper crashed"));
    await expect(pending).rejects.toThrow("helper crashed");
    client.release();
  });
});

describe("F15: Repo Compliance & Build Gates", () => {
  it("F15-T1-04: verifies checkScripts inventory, quickCheckLanes budget, and contract --check scripts", () => {
    const pkg = JSON.parse(readFileSync(join(REPO_ROOT, "package.json"), "utf8")) as {
      scripts: { check: string };
    };
    const scripts = checkScripts(pkg.scripts.check);
    const names = scripts.map((args) => args[0]);
    expect(names).toContain("scripts/generate-contract.ts");
    expect(names).toContain("scripts/generate-local-door-contract.ts");
    expect(names).toContain("scripts/file-sizes.ts");
    expect(names).toContain("scripts/old-names.ts");
    expect(names).toContain("scripts/node-imports.ts");
    expect(names).not.toContain("scripts/checks-mode.ts");
    expect(
      scripts.some(([s, f]) => s === "scripts/generate-messages.ts" && f === "--compiled"),
    ).toBe(false);

    expect(biomeStep([])).toBeUndefined();
    expect(biomeStep(["tests/hybrid-e2e/cross-feature.test.ts"])?.args).toContain(
      "tests/hybrid-e2e/cross-feature.test.ts",
    );
    expect(quickCheckLanes({ cores: 11, memoryBytes: 9 * 1024 ** 3 })).toBe(
      Math.floor((9 * 1024 ** 3) / LANE_MEMORY_BYTES),
    );

    for (const script of [
      "scripts/generate-contract.ts",
      "scripts/generate-local-door-contract.ts",
    ]) {
      const res = spawnSync(process.execPath, [join(REPO_ROOT, script), "--check"], {
        cwd: REPO_ROOT,
        encoding: "utf8",
      });
      expect(res.status, `${script} --check stderr: ${res.stderr}`).toBe(0);
    }
  });

  it("F15-T1-05: verifies out/headless entries and hybrid-e2e file-size headroom <= 1,800 lines", () => {
    for (const file of ["daemonMain.mjs", "sqlProcess.mjs", "keychainProcessMain.mjs"]) {
      expect(existsSync(join(HEADLESS_OUT_DIR, file))).toBe(true);
    }

    const targets = [
      "tests/hybrid-e2e/helpers/wavFixtures.ts",
      "tests/hybrid-e2e/core-daemon.test.ts",
      "tests/hybrid-e2e/task-browser.test.ts",
      "tests/hybrid-e2e/local-door-home.test.ts",
      "tests/hybrid-e2e/cross-feature.test.ts",
    ];
    const sizes: Record<string, number> = {};
    for (const rel of targets) {
      const count = lineCount(readFileSync(join(REPO_ROOT, rel), "utf8"));
      expect(count).toBeGreaterThan(0);
      expect(count).toBeLessThanOrEqual(SIZE_WARNING_LINE);
      sizes[rel] = count;
    }

    expect(sizeProblems(sizes, [])).toEqual([]);
    expect(sizeHeadroom({}, sizes)).toEqual([]);
  });

  it("F15-T1-06: verifies release-notes ledgerProblems, e2e-hybrid-mvp exclusion, and 3-repeat unit-repeats selection", () => {
    expect(ledgerProblems(REPO_ROOT)).toEqual([]);
    const exclusionPath = join(REPO_ROOT, "release-notes/changes/e2e-hybrid-mvp.json");
    expect(existsSync(exclusionPath)).toBe(true);
    const parsed = JSON.parse(readFileSync(exclusionPath, "utf8")) as {
      exclusions: Array<{ id: string; reason: string }>;
    };
    expect(parsed.exclusions.length).toBeGreaterThan(0);

    expect(REPEATS).toBe(3);
    const selection = selectLocalUnits(["tests/hybrid-e2e/cross-feature.test.ts"], REPO_ROOT);
    expect(selection.repeat).toEqual(["tests/hybrid-e2e/cross-feature.test.ts"]);
    const args = repetitionArgs(selection.repeat);
    expect(args).toBeDefined();
    expect(args).toContain("--retry");
    expect(args).toContain("0");
  });

  it("F15-T2-01: refuses file growth past 1,800-line warning headroom and unlisted files > 2,000-line ceiling", () => {
    const grown = sizeHeadroom(
      { "tests/hybrid-e2e/cross-feature.test.ts": 1790 },
      { "tests/hybrid-e2e/cross-feature.test.ts": SIZE_WARNING_LINE + 1 },
    );
    expect(grown).toHaveLength(1);
    expect(grown[0]).toContain("1800-line warning line");

    const shrunk = sizeHeadroom(
      { "tests/hybrid-e2e/large.test.ts": 1850 },
      { "tests/hybrid-e2e/large.test.ts": 1840 },
    );
    expect(shrunk).toEqual([]);

    const ceilingProblems = sizeProblems(
      { "macos/Infinitary/Foo.swift": SIZE_CEILING + 1, "tests/helpers/phoneHome.ts": 1990 },
      OVER_CEILING,
    );
    expect(ceilingProblems.some((p) => p.includes("macos/Infinitary/Foo.swift"))).toBe(true);
    expect(ceilingProblems.some((p) => p.includes("tests/helpers/phoneHome.ts"))).toBe(true);
  });

  it("F15-T2-02: flags unwaived Swift user-facing literals via phoneRawWordsIn while honoring i18n-exempt and accessibilityIdentifier", () => {
    expect(PHONE_RAW_WORDS_LEDGER).toEqual({});
    expect(
      isPhoneCheckedFile("ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit/Home.swift"),
    ).toBe(true);
    expect(
      isPhoneCheckedFile(
        "ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit/LocalDoorContract.generated.swift",
      ),
    ).toBe(false);
    expect(isPhoneCheckedFile("ios/Infinitary/InfinitaryKit/Tests/HomeTests.swift")).toBe(false);

    const syntheticSwift = [
      "import SwiftUI",
      "struct SampleView: View {",
      "  var body: some View {",
      "    VStack {",
      '      Text("Hello captain")',
      '      Text("Infinitary") // i18n-exempt: brand',
      '      Text(verbatim: "status").accessibilityIdentifier("card-body")',
      "    }",
      "  }",
      "}",
    ].join("\n");

    const findings = phoneRawWordsIn(syntheticSwift);
    expect(findings).toEqual([{ line: 5, text: "Hello captain" }]);
  });

  it("F15-T2-03: refuses missing release-notes change file in isolated temp git repo and catches malformed JSON", () => {
    const repoDir = scratchDir("infinitary-rn-repo-");
    const git = (args: string[]) =>
      execFileSync("git", args, { cwd: repoDir, encoding: "utf8" }).trim();

    git(["init"]);
    git(["config", "user.name", "Infinitary Test"]);
    git(["config", "user.email", "test@infinitary.local"]);

    mkdirSync(join(repoDir, "release-notes/changes"), { recursive: true });
    writeFileSync(join(repoDir, "README.md"), "# base\n");
    writeFileSync(join(repoDir, "release-notes/changes/.gitkeep"), "");
    git(["add", "."]);
    git(["commit", "-m", "chore: base"]);
    const baseSha = git(["rev-parse", "HEAD"]);

    writeFileSync(join(repoDir, "README.md"), "# changed without note\n");
    git(["add", "README.md"]);
    git(["commit", "-m", "fix: missing note"]);

    let caught: unknown;
    try {
      runReleaseNotes(["change", "--repo", repoDir, "--base", baseSha]);
    } catch (error) {
      caught = error;
    }
    expect(caught).toBeInstanceOf(Error);
    expect((caught as Error).message).toContain("adds no file under release-notes/changes/");

    writeFileSync(join(repoDir, "release-notes/changes/bad.json"), "{ invalid json");
    const problems = ledgerProblems(repoDir);
    expect(problems.length).toBeGreaterThan(0);
  });

  it("F15-T2-04: aborts runRepetitions at round 2 without round 3 or retries and detects unreported test files", () => {
    const invocations: string[][] = [];
    const logs: string[] = [];
    let round = 0;

    const status = runRepetitions(
      ["tests/hybrid-e2e/cross-feature.test.ts"],
      undefined,
      (args) => {
        invocations.push(args);
        round += 1;
        return round === 2 ? 1 : 0;
      },
      (lines) => logs.push(...lines),
    );

    expect(status).toBe(1);
    expect(invocations).toHaveLength(2);
    expect(invocations[0]).toContain("--retry");
    expect(invocations[0]).toContain("0");
    expect(logs).toContain("Round 2 of 3 failed; later rounds did not run.");

    const missing = unreported(
      ["tests/hybrid-e2e/cross-feature.test.ts", "tests/hybrid-e2e/core-daemon.test.ts"],
      {
        testResults: [{ name: join(REPO_ROOT, "tests/hybrid-e2e/cross-feature.test.ts") }],
      },
      REPO_ROOT,
    );
    expect(missing).toEqual(["tests/hybrid-e2e/core-daemon.test.ts"]);
  });

  it("F15-T2-05: verifies zero legacy prefix hits in hybrid-e2e and 100% cohort exclusion in biome.json", () => {
    const files = [
      "tests/hybrid-e2e/helpers/wavFixtures.ts",
      "tests/hybrid-e2e/core-daemon.test.ts",
      "tests/hybrid-e2e/task-browser.test.ts",
      "tests/hybrid-e2e/local-door-home.test.ts",
      "tests/hybrid-e2e/cross-feature.test.ts",
    ];
    for (const rel of files) {
      const content = readFileSync(join(REPO_ROOT, rel), "utf8");
      for (const [index, line] of content.split("\n").entries()) {
        expect(oldNamesIn(line), `${rel}:${index + 1}`).toEqual([]);
      }
    }

    const legacyChannel = ["fm", ":legacy:ping"].join("");
    const legacyProduct = ["fm", "3000"].join("");
    expect(oldNamesIn(`const x = "${legacyChannel}";`)).toContainEqual({
      family: "channel",
      name: legacyChannel,
    });
    expect(oldNamesIn(`const y = "${legacyProduct}";`)).toContainEqual({
      family: "3000",
      name: legacyProduct,
    });
    expect(
      classify("unlisted/module.ts", legacyChannel, { family: "channel", name: legacyChannel }),
    ).toBeNull();

    const biome = JSON.parse(readFileSync(join(REPO_ROOT, "biome.json"), "utf8")) as {
      overrides?: Array<{ includes?: string[]; plugins?: string[] }>;
    };
    const fence = biome.overrides?.find((o) =>
      o.plugins?.includes("./tests/lint/unit-cohort.grit"),
    );
    expect(fence?.includes).toBeDefined();
    for (const testRel of [
      "tests/hybrid-e2e/core-daemon.test.ts",
      "tests/hybrid-e2e/task-browser.test.ts",
      "tests/hybrid-e2e/local-door-home.test.ts",
      "tests/hybrid-e2e/cross-feature.test.ts",
    ]) {
      expect(fence?.includes).toContain(`!${testRel}`);
    }
  });
});

describe("Tier 3 Part A: Pairwise Cross-Feature Combinations", () => {
  it("T3-01 (F1 x F2): rotates Local Door key and SPKI pin on daemon restart, rejects stale key/pin, and admits fresh client", async () => {
    const paths = createIsolatedDaemonPaths("infinitary-t3-01-");
    const daemonA = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
    const doorA = daemonA.localDoor;
    expect(doorA).toBeDefined();

    const clientA = trackClient(await connectLocalDoorClient(paths.localDoorDir));
    expect((await clientA.invoke("inf:app:healthcheck", [])).ok).toBe(true);
    await clientA.close();
    await daemonA.stop("SIGTERM");

    const daemonB = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
    const doorB = daemonB.localDoor;
    expect(doorB).toBeDefined();
    expect(doorB?.key).not.toBe(doorA?.key);
    expect(doorB?.pin).not.toBe(doorA?.pin);
    expect(doorB?.pin).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(doorB?.run?.pid).toBe(daemonB.pid);

    const staleAttempt = await openLocalDoorWebSocket(paths.localDoorDir, {
      key: doorA?.key ?? "",
    }).then(
      ({ ws }) => {
        ws.close();
        return 200;
      },
      (err: unknown) => (err instanceof UpgradeRefusedError ? err.statusCode : -1),
    );
    expect(staleAttempt).toBe(401);

    const wrongPin = Buffer.alloc(32, 0xaa).toString("base64url");
    const pinErrFor = (expectedPin: string) =>
      openLocalDoorWebSocket(paths.localDoorDir, { expectedPin }).then(
        () => "ok",
        (err: Error) => err.message,
      );
    expect(await pinErrFor(doorA?.pin ?? "")).toContain("SPKI pin mismatch");
    expect(await pinErrFor(wrongPin)).toContain("SPKI pin mismatch");

    const clientB = trackClient(await connectLocalDoorClient(paths.localDoorDir));
    expect((await clientB.invoke("inf:app:healthcheck", [])).ok).toBe(true);
    await clientB.close();
    await daemonB.stop("SIGTERM");
  });

  it.skipIf(!executable)(
    "T3-02 (F1 x F3): closes live headless Task Browser Chromium and shuts down daemon cleanly via SIGTERM",
    async () => {
      const server = await ensureSharedServer();
      const daemonPaths = createIsolatedDaemonPaths("infinitary-t3-02-daemon-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths: daemonPaths,
        waitFor: "key",
      });
      const client = trackClient(await connectLocalDoorClient(daemonPaths.localDoorDir));
      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);
      expect(existsSync(join(daemonPaths.userDataDir, "task-browser-headless"))).toBe(false);

      // Local Door exposes no HostTaskBrowser.open RPC; run sidecar concurrently with daemon and tear down both cleanly.
      const browserRoot = scratchDir("infinitary-t3-02-browser-");
      const userDataDir = join(browserRoot, "user-data");
      const tempDir = join(browserRoot, "tmp");
      const evidenceRoot = join(browserRoot, "evidence");
      for (const dir of [userDataDir, tempDir, evidenceRoot]) {
        mkdirSync(dir, { recursive: true, mode: 0o700 });
      }
      const guard = trackGuard(
        await startConnectionGuard({
          onRefused: () => undefined,
          local: (_host, port) => port === server.port,
        }),
      );
      const sidecar = trackSidecar(
        createHeadlessTaskBrowser({
          userDataDir,
          tempDir,
          clipboard: NO_CLIPBOARD,
          executable: () => executable,
        }),
      );
      const browsers = trackBrowsers(
        new TaskBrowsers({
          host: sidecar.browser,
          evidenceDir: (taskId) => {
            const dir = join(evidenceRoot, taskId);
            mkdirSync(dir, { recursive: true, mode: 0o700 });
            return dir;
          },
        }),
      );

      const opened = await browsers.forTask("t3-02").navigate({
        url: `http://127.0.0.1:${server.port}/`,
      });
      expect(opened.refused).toBeUndefined();
      const profileDir = join(userDataDir, "task-browser-headless");
      if (process.platform !== "win32") {
        expect(chromiumPidsForProfile(profileDir).length).toBeGreaterThan(0);
      }

      const liveSidecarPage = await sidecar.browser.open(baseOpenOptions(guard));
      expect(await liveSidecarPage.load(`http://127.0.0.1:${server.port}/`)).toMatchObject({
        ok: true,
        status: 200,
      });
      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);
      const board = await client.invoke("inf:tasks:board", [{ closed: false }]);
      expect(Array.isArray(board.tasks)).toBe(true);

      browsers.closeAll();
      await sidecar.stop();
      await waitForNoChromium(profileDir);
      await client.close();
      expect((await daemon.stop("SIGTERM")).code).toBe(0);
      expect(pidAlive(daemon.pid)).toBe(false);
      expect(existsSync(daemonPaths.lockFile)).toBe(false);
      expect(existsSync(daemonPaths.localDoorDir)).toBe(false);
      await waitForNoChromium(join(daemonPaths.userDataDir, "task-browser-headless"));
    },
  );

  it("T3-03 (F2 x F5): serves live assistant_delta to 16.0.0 macOS client and push inf:event to legacy 15.0.0 client concurrently", async () => {
    const provider = trackProvider(
      await startHybridMockProvider({ replyText: "Dual protocol watch active." }),
    );
    const paths = createIsolatedDaemonPaths("infinitary-t3-03-");
    provider.writeModelsJson(paths.userDataDir);

    const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
    const modernClient = trackClient(
      await connectLocalDoorClient(paths.localDoorDir, {
        hello: { protocolVersion: PROTOCOL_VERSION, system: "macos", chip: "arm64" },
      }),
    );
    const legacyClient = trackClient(
      await connectLocalDoorClient(paths.localDoorDir, {
        hello: {
          protocolVersion: "15.0.0",
          system: "ios",
          changes: null,
          laterChanges: null,
        },
      }),
    );
    await waitForMockModelReady(modernClient);

    const modernLive = modernClient.waitForLive(
      (f) =>
        f.channel === "inf:event" && (f.payload as { type?: string }).type === "assistant_delta",
    );
    const isReply = (f: { channel: string; payload: unknown }) =>
      f.channel === "inf:event" && (f.payload as { type?: string }).type === "firstmate_reply";
    const modernReply = modernClient.waitForPush(isReply);
    const legacyReply = legacyClient.waitForPush(isReply);

    expect(await modernClient.invoke("inf:converse", ["Report harbor lines."])).toEqual({
      ok: true,
    });

    const liveFrame = await modernLive;
    expect(liveFrame.payload).toMatchObject({
      type: "assistant_delta",
      text: "Dual protocol watch active.",
    });
    const expectedReply = { type: "firstmate_reply", text: "Dual protocol watch active." };
    expect((await modernReply).payload).toMatchObject(expectedReply);
    expect((await legacyReply).payload).toMatchObject(expectedReply);
    expect(legacyClient.lives).toEqual([]);

    await modernClient.close();
    await legacyClient.close();
    await daemon.stop("SIGTERM");
  });

  it.skipIf(!executable)(
    "T3-04 (F3 x F5 x F7): enforces ConnectionGuard SSRF private-IP and DNS-rebinding refusal while Local Door RPCs stay responsive",
    async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const refused: GuardRefusal[] = [];
      const dialed: string[] = [];
      const guard = trackGuard(
        await startConnectionGuard({
          onRefused: (r) => refused.push(r),
          lookup: hostsLookup({ "rebind.example": ["10.0.0.7", "127.0.0.1"] }),
          local: () => false,
          connect: (addr, port) => {
            dialed.push(`${addr}:${port}`);
            return netConnect({ host: addr, port });
          },
        }),
      );

      const root = scratchDir("infinitary-t3-04-ssrf-");
      const userDataDir = join(root, "user-data");
      const tempDir = join(root, "tmp");
      mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
      mkdirSync(tempDir, { recursive: true, mode: 0o700 });

      const sidecar = trackSidecar(
        createHeadlessTaskBrowser({
          userDataDir,
          tempDir,
          clipboard: NO_CLIPBOARD,
          executable: () => executable,
        }),
      );
      const page: HostBrowserPage = await sidecar.browser.open(baseOpenOptions(guard));

      for (const [url, hostPort] of [
        ["http://10.0.0.1/", "10.0.0.1:80"],
        ["http://192.168.1.1/", "192.168.1.1:80"],
        ["http://169.254.169.254/", "169.254.169.254:80"],
      ] as const) {
        const allowDecision = decideRequest(url, new Set());
        expect(allowDecision).toMatchObject({ allowed: false, kind: "private" });
        const pageRes = await page.load(url);
        expect(pageRes).toEqual({ ok: false, code: "ERR_BLOCKED_BY_CLIENT" });
        const directRes = await sendProxyConnect(guard, hostPort);
        expect(directRes.statusCode).toBe(403);
      }

      expect(decideRequest("https://rebind.example/", new Set())).toEqual({ allowed: true });
      const rebindLoad = await page.load("https://rebind.example:443/");
      expect(rebindLoad.ok).toBe(false);

      expect(
        refused.some(
          (r) =>
            r.host === "rebind.example" &&
            r.kind === "private" &&
            r.answers.some((a) => a.address === "10.0.0.7" && a.kind === "private") &&
            r.answers.some((a) => a.address === "127.0.0.1" && a.kind === "this-computer"),
        ),
      ).toBe(true);
      expect(dialed).toEqual([]);
      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);

      page.close();
      await sidecar.stop();
      await waitForNoChromium(join(userDataDir, "task-browser-headless"));
      await client.close();
      await daemon.stop("SIGTERM");
    },
  );

  it.skipIf(!executable)(
    "T3-05 (F1 x F3 Probes): verifies lazy createHeadlessProbes startup, serialized font/video/audio checks, and clean stop() reap",
    async () => {
      const shimDir = scratchDir("infinitary-t3-05-probe-shim-");
      const probeLog = join(shimDir, "probe-pids.log");
      const shimPath = join(shimDir, "chrome-probe-shim.sh");
      writeFileSync(shimPath, `#!/bin/sh\necho $$ >> "${probeLog}"\nexec "${executable}" "$@"\n`, {
        mode: 0o700,
      });
      chmodSync(shimPath, 0o700);

      const probes = trackProbes(createHeadlessProbes({ executable: () => shimPath }));
      expect(existsSync(probeLog)).toBe(false);

      const [fontResults, videoResult] = await Promise.all([
        probes.typefaceProbe([
          { bytes: projectFontBytes(), contentType: "font/woff2" },
          { bytes: damagedFontBytes(), contentType: "font/woff2" },
        ]),
        probes.mediaProbe({ bytes: movingBoxBytes(), contentType: "video/mp4" }),
      ]);

      expect(existsSync(probeLog)).toBe(true);
      const pids = readFileSync(probeLog, "utf8")
        .trim()
        .split("\n")
        .map(Number)
        .filter((n) => n > 0);
      expect(pids.length).toBe(1);

      expect(fontResults).toHaveLength(2);
      expect(fontResults[0]).toEqual({ ok: true });
      expect(fontResults[1]?.ok).toBe(false);
      expect(videoResult).toMatchObject({ ok: true, width: 480, height: 270 });

      const badVideo = await probes.mediaProbe({
        bytes: Buffer.from("not-a-video"),
        contentType: "video/mp4",
      });
      expect(badVideo.ok).toBe(false);

      const goodAudio = await probes.mediaProbe({
        bytes: readFileSync(join(REPO_ROOT, "tests/fixtures/sound/tone.mp3")),
        contentType: "audio/mpeg",
      });
      expect(goodAudio.ok).toBe(true);
      if (goodAudio.ok) {
        expect(goodAudio.width).toBe(0);
        expect(goodAudio.height).toBe(0);
        expect(goodAudio.durationMs).toBeGreaterThan(1000);
      }

      const badAudio = await probes.mediaProbe({
        bytes: Buffer.from("not-audio"),
        contentType: "audio/mpeg",
      });
      expect(badAudio.ok).toBe(false);

      await probes.stop();
      const firstPid = pids[0] ?? 0;
      await waitUntil(() => !pidAlive(firstPid), 10_000, `probe pid ${firstPid} exit`);

      const afterStop = await probes.mediaProbe({
        bytes: movingBoxBytes(),
        contentType: "video/mp4",
      });
      expect(afterStop).toEqual({ ok: false, reason: "Headless probes stopped" });
    },
  );

  it("T3-06 (F1 x F4): isolates concurrent multi-userDataDir daemons and independent SQLite WAL without SQLITE_BUSY", async () => {
    const pathsA = createIsolatedDaemonPaths("infinitary-t3-06-a-");
    const pathsB = createIsolatedDaemonPaths("infinitary-t3-06-b-");
    const dirC = scratchDir("infinitary-t3-06-c-");
    mkdirSync(dirC, { recursive: true, mode: 0o700 });

    const [daemonA, daemonB] = await Promise.all([
      spawnHeadlessDaemon({ entrypoint: "built", paths: pathsA, waitFor: "key" }),
      spawnHeadlessDaemon({ entrypoint: "built", paths: pathsB, waitFor: "key" }),
    ]);
    const clientA = trackClient(await connectLocalDoorClient(pathsA.localDoorDir));
    const clientB = trackClient(await connectLocalDoorClient(pathsB.localDoorDir));
    const dbC = openDatabase(dirC);

    const [boardA, boardB, curA, curB] = await Promise.all([
      clientA.invoke("inf:tasks:board", [{ closed: false }]),
      clientB.invoke("inf:tasks:board", [{ closed: false }]),
      clientA.invoke("inf:settings:appearance:get", []),
      clientB.invoke("inf:settings:appearance:get", []),
    ]);
    try {
      const [appA, appB] = await Promise.all([
        clientA.invoke("inf:settings:appearance:set", [
          { ...curA, theme: "light", washStrength: 20 },
        ]),
        clientB.invoke("inf:settings:appearance:set", [
          { ...curB, theme: "dark", washStrength: 60 },
        ]),
      ]);
      dbC.prepare("INSERT INTO settings (key, value) VALUES (?, ?)").run("coexist", "ok");
      const row = dbC.prepare("SELECT value FROM settings WHERE key = ?").get("coexist") as {
        value: string;
      };
      expect(Array.isArray(boardA.tasks)).toBe(true);
      expect(Array.isArray(boardB.tasks)).toBe(true);
      expect(appA.theme).toBe("light");
      expect(appB.theme).toBe("dark");
      expect(row.value).toBe("ok");
      expect(pathsA.localDoorDir).not.toBe(pathsB.localDoorDir);
    } finally {
      dbC.close();
    }

    await clientA.close();
    await clientB.close();
    await daemonA.stop("SIGTERM");
    await daemonB.stop("SIGTERM");
  });

  it("T3-07 (F2 x F6 x F7): validates LocalDoorContract.generated.swift channels live over Local Door", async () => {
    const swift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");
    const homeCases = parseSwiftEnumCases(swift, "LocalDoorHomeRequest");
    const pushCases = parseSwiftEnumCases(swift, "LocalDoorPush");

    for (const item of homeCases) {
      expect(CORE_INVOKE_CHANNELS).toContain(item.rawValue);
      const decl = invokeContract[item.rawValue as keyof typeof invokeContract];
      expect("reach" in decl ? decl.reach : undefined).toBe("home");
    }
    for (const item of pushCases) {
      expect(CORE_PUSH_CHANNELS).toContain(item.rawValue);
    }

    const daemon = await spawnHeadlessDaemon({
      entrypoint: "built",
      args: ["--started-by-command"],
      waitFor: "key",
    });
    const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

    const dictation = await client.invoke("inf:settings:dictation:set", [
      { enabled: true, key: "MetaRight" },
    ]);
    expect(dictation).toEqual({ enabled: true, key: "MetaRight" });

    const keys = await client.invoke("inf:settings:keys:get", []);
    expect(keys.unreadable).toBe(false);
    expect(await client.invoke("inf:settings:keys:set", [keys.saved])).toEqual({ ok: true });
    expect(await client.invoke("inf:settings:keys:get", [])).toEqual(keys);

    const thread = await client.invoke("inf:conversation:thread", [{}]);
    expect(Array.isArray(thread.rounds)).toBe(true);

    const voiceStatus = await client.invoke("inf:voice:status", []);
    expect(typeof voiceStatus.modelReady).toBe("boolean");

    await client.invoke("inf:own-window:here", []);
    const pump = createOwnWindowAskPump(client);
    try {
      const presence = await client.invoke("inf:presence:set", [
        { startAtLogin: true, showInDock: false },
      ]);
      expect(presence).toEqual({ startAtLogin: true, showInDock: false });
    } finally {
      await pump.stop();
    }

    await client.close();
    await daemon.stop("SIGTERM");
  });

  it("T3-08 (F5 x F7 Remote): fans out appearance pushes to Local Door and paired remote Mac view while enforcing home-reach", async () => {
    const loopbackPort = await claimedPort();
    const daemon = await spawnHeadlessDaemon({
      entrypoint: "built",
      args: ["--started-by-command"],
      env: { INFINITARY_CONNECTION_LOOPBACK_PORT: String(loopbackPort) },
      waitFor: "key",
    });
    const localClient = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

    const grant = await pairRemoteMacView(localClient, loopbackPort, {
      name: "Remote Mac T3-08",
    });
    const remoteClient = trackClient(await connectPairedViewClient(grant));

    const current = await localClient.invoke("inf:settings:appearance:get", []);
    const nextTheme = current.theme === "dark" ? "light" : "dark";
    const localPush = localClient.waitForPush(
      (f) =>
        f.channel === "inf:shell:preferences" &&
        (f.payload as { appearance?: { theme?: string } }).appearance?.theme === nextTheme,
    );
    const remotePush = remoteClient.waitForPush(
      (f) =>
        f.channel === "inf:shell:preferences" &&
        (f.payload as { appearance?: { theme?: string } }).appearance?.theme === nextTheme,
    );

    await localClient.invoke("inf:settings:appearance:set", [{ ...current, theme: nextTheme }]);
    expect((await localPush).channel).toBe("inf:shell:preferences");
    expect((await remotePush).channel).toBe("inf:shell:preferences");

    await localClient.invoke("inf:own-window:here", []);
    const pump = createOwnWindowAskPump(localClient);
    try {
      expect(
        await localClient.invoke("inf:presence:set", [{ startAtLogin: false, showInDock: true }]),
      ).toEqual({ startAtLogin: false, showInDock: true });
    } finally {
      await pump.stop();
    }

    const remoteHomeAttempt = await remoteClient.invokeRaw("inf:presence:set", [
      { startAtLogin: true, showInDock: false },
    ]);
    expect(remoteHomeAttempt.ok).toBe(false);

    await remoteClient.close();
    await localClient.close();
    await daemon.stop("SIGTERM");
  });

  it("T3-09 (F1 x F7 x F13): completes MockProvider inf:converse -> last-turn -> 60s take-back -> taken-back refusal", async () => {
    const provider = trackProvider(
      await startHybridMockProvider({ replyText: "Harbor standing by." }),
    );
    const paths = createIsolatedDaemonPaths("infinitary-t3-09-");
    provider.writeModelsJson(paths.userDataDir);

    const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
    const client = trackClient(await connectLocalDoorClient(paths.localDoorDir));
    await waitForMockModelReady(client);

    const replyPromise = client.waitForPush(
      (f) =>
        f.channel === "inf:event" && (f.payload as { type?: string }).type === "firstmate_reply",
    );
    expect(await client.invoke("inf:converse", ["Check harbor lines."])).toEqual({ ok: true });
    await replyPromise;

    const lastTurn = await client.invoke("inf:conversation:last-turn", []);
    expect(lastTurn?.you).toBe("Check harbor lines.");
    expect(lastTurn?.askId).toBeTruthy();
    expect(Date.now() - (lastTurn?.sentAt ?? 0)).toBeLessThan(TAKE_BACK_WINDOW_MS);

    const askId = lastTurn?.askId ?? "";
    const tb1 = await client.invoke("inf:conversation:take-back", [{ askId }]);
    expect(["withdrawn", "stopping", "undoing"]).toContain(tb1.outcome);

    const afterTakeBack = await client.invoke("inf:conversation:last-turn", []);
    expect(afterTakeBack?.takenBack).toBe(true);

    const tb2 = await client.invoke("inf:conversation:take-back", [{ askId }]);
    expect(tb2).toEqual({ outcome: "refused", reason: "taken-back" });

    const tbUnknown = await client.invoke("inf:conversation:take-back", [
      { askId: "non-existent-ask-id" },
    ]);
    expect(tbUnknown).toEqual({ outcome: "refused", reason: "unknown" });

    await client.close();
    await daemon.stop("SIGTERM");
  });
});

describe("Tier 4 Part A: Real-World End-to-End Workflows", () => {
  it("T4-01: cold daemon boot -> key sentinel -> TLS 1.3 SPKI hello -> MockProvider converse -> SIGTERM lock/door cleanup", async () => {
    const provider = trackProvider(
      await startHybridMockProvider({ replyText: "Cold boot harbor briefing ready." }),
    );
    const paths = createIsolatedDaemonPaths("infinitary-t4-01-");
    provider.writeModelsJson(paths.userDataDir);

    const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
    const client = trackClient(
      await connectLocalDoorClient(paths.localDoorDir, {
        hello: { system: "macos", chip: "arm64", protocolVersion: PROTOCOL_VERSION },
      }),
    );
    expect(client.tlsInfo.protocol).toBe("TLSv1.3");
    await waitForMockModelReady(client);

    const firstRun = await client.invoke("inf:app:first-run", []);
    expect(firstRun.gateOpen).toBe(false);

    const replyPromise = client.waitForPush(
      (f) =>
        f.channel === "inf:event" && (f.payload as { type?: string }).type === "firstmate_reply",
    );
    expect(await client.invoke("inf:converse", ["Cold start briefing."])).toEqual({ ok: true });
    await replyPromise;

    const lastTurn = await client.invoke("inf:conversation:last-turn", []);
    expect(lastTurn?.you).toBe("Cold start briefing.");
    expect(lastTurn?.reply?.text.length).toBeGreaterThan(0);

    const thread = await client.invoke("inf:conversation:thread", [{}]);
    expect(thread.rounds.length).toBeGreaterThan(0);

    const closed = client.closed;
    const exit = await daemon.stop("SIGTERM");
    expect(exit.code).toBe(0);
    expect((await closed).code).toBe(CONNECTION_CLOSE.closing);
    expect(existsSync(paths.lockFile)).toBe(false);
    expect(existsSync(paths.localDoorDir)).toBe(false);
  });

  it.skipIf(!executable)(
    "T4-02: on-demand Task Browser lifecycle (zero Chromium at boot, SSRF private-IP block, FORM_RESEND, clean reap)",
    async () => {
      const server = await ensureSharedServer();
      server.resetHits();

      const daemonPaths = createIsolatedDaemonPaths("infinitary-t4-02-daemon-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths: daemonPaths,
        waitFor: "key",
      });
      expect(existsSync(join(daemonPaths.userDataDir, "task-browser-headless"))).toBe(false);

      const root = scratchDir("infinitary-t4-02-browser-");
      const userDataDir = join(root, "user-data");
      const tempDir = join(root, "tmp");
      mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
      mkdirSync(tempDir, { recursive: true, mode: 0o700 });

      const guard = trackGuard(
        await startConnectionGuard({
          onRefused: () => undefined,
          local: (_host, port) => port === server.port,
        }),
      );
      const sidecar = trackSidecar(
        createHeadlessTaskBrowser({
          userDataDir,
          tempDir,
          clipboard: NO_CLIPBOARD,
          executable: () => executable,
        }),
      );
      expect(existsSync(join(userDataDir, "task-browser-headless"))).toBe(false);

      let navigatedToSent = false;
      const page = await sidecar.browser.open(
        baseOpenOptions(guard, {
          onNavigated: (url) => {
            if (url.endsWith("/sent")) navigatedToSent = true;
          },
        }),
      );

      expect(await page.load("http://10.0.0.1/")).toEqual({
        ok: false,
        code: "ERR_BLOCKED_BY_CLIENT",
      });

      expect(await page.load(`http://127.0.0.1:${server.port}/form`)).toEqual({
        ok: true,
        status: 200,
      });
      const nodes = await page.nodes();
      const sendBtn = nodes.find((n) => n.role === "button" && n.name === "Send");
      expect(sendBtn?.target).toBeDefined();
      const box = await page.box(sendBtn?.target ?? 0);
      await page.click({
        x: (box?.x ?? 0) + (box?.width ?? 0) / 2,
        y: (box?.y ?? 0) + (box?.height ?? 0) / 2,
      });
      await waitUntil(() => navigatedToSent, 10_000, "POST /sent navigation");
      expect(server.hits.get("POST /sent")).toBe(1);

      expect(await page.reload()).toEqual({ ok: false, code: FORM_RESEND });
      expect(server.hits.get("POST /sent")).toBe(1);

      page.close();
      await sidecar.stop();
      await waitForNoChromium(join(userDataDir, "task-browser-headless"));
      expect(existsSync(join(tempDir, "infinitary-task-downloads-empty"))).toBe(false);

      const exit = await daemon.stop("SIGTERM");
      expect(exit.code).toBe(0);
    },
  );

  it("T4-03: side-by-side multi-userDataDir daemons, SQLite profile, and optional Electron coexistence without lock collisions", async () => {
    const pathsA = createIsolatedDaemonPaths("infinitary-t4-03-a-");
    const pathsB = createIsolatedDaemonPaths("infinitary-t4-03-b-");
    const dirC = scratchDir("infinitary-t4-03-c-");
    mkdirSync(dirC, { recursive: true, mode: 0o700 });

    const [daemonA, daemonB] = await Promise.all([
      spawnHeadlessDaemon({ entrypoint: "built", paths: pathsA, waitFor: "key" }),
      spawnHeadlessDaemon({ entrypoint: "built", paths: pathsB, waitFor: "key" }),
    ]);

    const clientA = trackClient(await connectLocalDoorClient(pathsA.localDoorDir));
    const clientB = trackClient(await connectLocalDoorClient(pathsB.localDoorDir));
    const dbC = openDatabase(dirC);

    try {
      expect((await clientA.invoke("inf:app:healthcheck", [])).ok).toBe(true);
      expect((await clientB.invoke("inf:app:healthcheck", [])).ok).toBe(true);
      expect(readFileSync(pathsA.lockFile, "utf8").trim()).toBe(String(daemonA.pid));
      expect(readFileSync(pathsB.lockFile, "utf8").trim()).toBe(String(daemonB.pid));

      dbC.prepare("INSERT INTO settings (key, value) VALUES (?, ?)").run("profile", "c");
      const profileRow = dbC.prepare("SELECT value FROM settings WHERE key = ?").get("profile") as {
        value: string;
      };
      expect(profileRow.value).toBe("c");

      if (electronExecutable && (process.platform === "darwin" || Boolean(process.env.DISPLAY))) {
        const electronPaths = createIsolatedDaemonPaths("infinitary-t4-03-electron-");
        const probeScript = join(electronPaths.root, "coexist-probe.mjs");
        const resultFile = join(electronPaths.root, "coexist-result.json");
        writeFileSync(
          probeScript,
          `import { writeFileSync } from "node:fs";
import { app } from "electron";
app.whenReady().then(() => {
  writeFileSync(${JSON.stringify(resultFile)}, JSON.stringify({ ok: true }));
  app.quit();
}).catch((err) => { console.error(err); app.exit(1); });`,
          { mode: 0o600 },
        );
        const res = spawnSync(
          electronExecutable,
          [`--user-data-dir=${electronPaths.userDataDir}`, probeScript],
          {
            cwd: REPO_ROOT,
            env: hermeticDaemonEnv(electronPaths),
            encoding: "utf8",
            timeout: 20_000,
          },
        );
        expect(res.status, res.stderr).toBe(0);
        expect(existsSync(resultFile), res.stderr).toBe(true);
        expect(JSON.parse(readFileSync(resultFile, "utf8"))).toEqual({ ok: true });
      }
    } finally {
      dbC.close();
    }

    await clientA.close();
    await clientB.close();
    expect((await daemonA.stop("SIGTERM")).code).toBe(0);
    expect((await daemonB.stop("SIGTERM")).code).toBe(0);
    expect(existsSync(pathsA.lockFile)).toBe(false);
    expect(existsSync(pathsB.lockFile)).toBe(false);
  });
});
