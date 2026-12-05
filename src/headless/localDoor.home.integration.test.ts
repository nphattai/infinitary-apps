import { join, resolve } from "node:path";
import { CONTRACT_CHANGES } from "@core/connection/contractChanges";
import { dialLocalDoor } from "@core/connection/localDoor";
import { claimLink, probeHome } from "@core/devices/dial";
import { HOME } from "@shared/deviceNames";
import { type DeviceGrant, parsePairingLink } from "@shared/devices";
import { PROTOCOL_VERSION } from "@shared/ipc";
import { presetKeymap } from "@shared/keymap";
import type { OwnWindowAsk, OwnWindowAsked } from "@shared/ownWindow";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { buildHeadless, headlessBuildReady } from "../../scripts/build-headless";
import { claimedPort } from "../../tests/helpers/claimedPort";
import { connectClient } from "../../tests/helpers/connectionClient";
import { scratchDir } from "../../tests/helpers/scratchDirs";
import { type RunningDaemon, startHeadlessDaemon } from "./daemonMain";

vi.setConfig({ testTimeout: 30_000 });

const REPO_ROOT = resolve(import.meta.dirname, "../..");
const OUT_DIR = join(REPO_ROOT, "out/headless");
const LOCAL_GRANT = {} as DeviceGrant;

type SavedEnv = {
  piOffline: string | undefined;
  claudeCli: string | undefined;
  codexCli: string | undefined;
  loopbackPort: string | undefined;
};

let daemon: RunningDaemon | undefined;
let savedEnv: SavedEnv | undefined;

function restoreEnv(
  key:
    | "PI_OFFLINE"
    | "INFINITARY_CLAUDE_CLI"
    | "INFINITARY_CODEX_CLI"
    | "INFINITARY_CONNECTION_LOOPBACK_PORT",
  value: string | undefined,
): void {
  if (value === undefined) {
    delete process.env[key];
  } else {
    process.env[key] = value;
  }
}

async function waitFor(predicate: () => boolean, label: string): Promise<void> {
  const deadline = Date.now() + 5_000;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolveWait) => setTimeout(resolveWait, 15));
  }
  throw new Error(`Timed out waiting for ${label}`);
}

async function startLocalHomeDaemon(
  options: { startedByCommand?: boolean; loopbackPort?: number } = {},
): Promise<RunningDaemon> {
  const root = scratchDir("infinitary-headless-home-door-");
  const userDataDir = join(root, "user-data");
  savedEnv = {
    piOffline: process.env.PI_OFFLINE,
    claudeCli: process.env.INFINITARY_CLAUDE_CLI,
    codexCli: process.env.INFINITARY_CODEX_CLI,
    loopbackPort: process.env.INFINITARY_CONNECTION_LOOPBACK_PORT,
  };
  process.env.PI_OFFLINE = "1";
  process.env.INFINITARY_CLAUDE_CLI = "/nonexistent/claude";
  process.env.INFINITARY_CODEX_CLI = "/nonexistent/codex";
  const loopbackPort = options.loopbackPort ?? (await claimedPort());
  process.env.INFINITARY_CONNECTION_LOOPBACK_PORT = String(loopbackPort);

  daemon = await startHeadlessDaemon({
    userDataDir,
    appDir: REPO_ROOT,
    headlessDir: OUT_DIR,
    isolated: true,
    disableOpenExternal: true,
    disableBrowser: true,
    startedByCommand: options.startedByCommand ?? false,
    temporaryDir: join(root, "tmp"),
  });
  return daemon;
}

beforeAll(async () => {
  if (!headlessBuildReady(OUT_DIR)) {
    await buildHeadless({ root: REPO_ROOT, outDir: OUT_DIR, silent: true });
  }
});

afterEach(async () => {
  await daemon?.stop();
  daemon = undefined;
  if (savedEnv) {
    restoreEnv("PI_OFFLINE", savedEnv.piOffline);
    restoreEnv("INFINITARY_CLAUDE_CLI", savedEnv.claudeCli);
    restoreEnv("INFINITARY_CODEX_CLI", savedEnv.codexCli);
    restoreEnv("INFINITARY_CONNECTION_LOOPBACK_PORT", savedEnv.loopbackPort);
    savedEnv = undefined;
  }
});

describe("headless Local Door home channels and hello negotiation", () => {
  it("authenticates Local Door with system: macos + CONTRACT_CHANGES, while refusing home channels on paired remote macOS views", async () => {
    const port = await claimedPort();
    const running = await startLocalHomeDaemon({ loopbackPort: port });
    const doorDir = running.core.paths.localDoorDir;

    const local = await connectClient(LOCAL_GRANT, {
      open: () => dialLocalDoor(doorDir),
      as: "view",
      protocolVersion: PROTOCOL_VERSION,
      system: { system: "macos", chip: "arm64" },
      changes: CONTRACT_CHANGES.names,
    });

    try {
      expect(local.welcome.access).toBe("full");
      expect(local.welcome.protocolVersion).toBe(PROTOCOL_VERSION);
      expect(local.welcome.startedByCommand).toBeUndefined();
      expect(local.welcome.changes).toEqual([...CONTRACT_CHANGES.names].sort());

      expect(await local.invoke("inf:settings:keys:get", [])).toMatchObject({ unreadable: false });
      expect(await local.invoke("inf:settings:dictation:get", [])).toHaveProperty("enabled");
      expect(await local.invoke("inf:presence:get", [])).toHaveProperty("showInDock");
      expect(await local.invoke("inf:voice:status", [])).toHaveProperty("firstUse");
      expect(await local.invoke("inf:own-window:here", [])).toEqual({ ok: true });
      expect(await local.invoke("inf:own-window:focused", [])).toEqual({ ok: true });
      expect(await local.invoke("inf:window:front", [true])).toEqual({ ok: true });
      expect(await local.invoke("inf:window:someone-here", [true])).toEqual({ ok: true });

      await expect(local.invoke("inf:secrets:paired-copy", [{}])).rejects.toThrow(
        `answered only on ${HOME.the}`,
      );
      await expect(local.invoke("inf:work:progress", [{}])).rejects.toThrow(
        "asked only by a computer that runs work",
      );

      const invite = await local.invoke("inf:devices:invite", [{ kind: "mac" }]);
      const parsedLink = parsePairingLink(invite.link);
      const listenDeadline = Date.now() + 5_000;
      while (true) {
        try {
          await probeHome(parsedLink, parsedLink.key, { timeoutMs: 500 });
          break;
        } catch (error) {
          if (Date.now() >= listenDeadline) throw error;
          await new Promise((resolveWait) => setTimeout(resolveWait, 20));
        }
      }
      const remoteGrant = await claimLink(invite.link, {
        kind: "mac",
        name: "Remote Mac",
        window: true,
        system: "macos",
        user: { name: "remote", uid: (process.getuid?.() ?? 0) + 1 },
      });
      const remote = await connectClient(remoteGrant, {
        as: "view",
        protocolVersion: PROTOCOL_VERSION,
        system: { system: "macos", chip: "arm64" },
        changes: CONTRACT_CHANGES.names,
      });

      try {
        for (const channel of [
          "inf:own-window:here",
          "inf:settings:keys:get",
          "inf:presence:get",
          "inf:settings:dictation:get",
          "inf:voice:primed",
        ] as const) {
          await expect(remote.invoke(channel, [])).rejects.toThrow(`answered only on ${HOME.the}`);
        }
      } finally {
        await remote.close();
      }
    } finally {
      await local.close();
    }
  });

  it("delivers modern capability-gated payloads and live pushes when hello lists CONTRACT_CHANGES", async () => {
    const running = await startLocalHomeDaemon();
    const doorDir = running.core.paths.localDoorDir;

    const modern = await connectClient(LOCAL_GRANT, {
      open: () => dialLocalDoor(doorDir),
      as: "view",
      protocolVersion: PROTOCOL_VERSION,
      system: { system: "macos", chip: "arm64" },
      changes: CONTRACT_CHANGES.names,
    });
    const bare = await connectClient(LOCAL_GRANT, {
      open: () => dialLocalDoor(doorDir),
      as: "view",
      protocolVersion: PROTOCOL_VERSION,
      system: { system: "macos", chip: "arm64" },
      changes: [],
    });

    try {
      await modern.invoke("inf:settings:crew-grouping:set", [{ grouping: "project" }]);

      const modernAppearance = await modern.invoke("inf:settings:appearance:get", []);
      const bareAppearance = await bare.invoke("inf:settings:appearance:get", []);
      expect(modernAppearance.crewGrouping).toBe("project");
      expect(bareAppearance.crewGrouping).toBeUndefined();

      const draft = {
        cardId: "card-draft-1",
        revision: 1,
        answers: [],
        words: "draft",
        notes: [],
      };
      running.core.events.emit("inf:cards:draft", draft);
      await waitFor(
        () => modern.lives.some((live) => live.channel === "inf:cards:draft"),
        "modern client inf:cards:draft live frame",
      );
      expect(modern.lives).toContainEqual({ channel: "inf:cards:draft", payload: draft });
      expect(bare.lives.some((live) => live.channel === "inf:cards:draft")).toBe(false);

      const streamed = { type: "assistant_delta", taskId: "t1", text: "hello" } as const;
      running.core.events.emit("inf:event", streamed);
      await waitFor(
        () => modern.lives.some((live) => live.channel === "inf:event"),
        "modern client inf:event live frame",
      );
      expect(modern.lives).toContainEqual({ channel: "inf:event", payload: streamed });
    } finally {
      await bare.close();
      await modern.close();
    }
  });

  it("handles home channel round-trips and pushes including own-window ask/answer and dock updates", async () => {
    const running = await startLocalHomeDaemon({ startedByCommand: true });
    const doorDir = running.core.paths.localDoorDir;

    const client = await connectClient(LOCAL_GRANT, {
      open: () => dialLocalDoor(doorDir),
      as: "view",
      protocolVersion: PROTOCOL_VERSION,
      system: { system: "macos", chip: "arm64" },
      changes: CONTRACT_CHANGES.names,
    });

    const recordedAsks: OwnWindowAsk[] = [];
    let currentStartAtLogin = false;
    let pushCursor = 0;
    let pumpStopped = false;
    let pumpTimer: ReturnType<typeof setTimeout> | undefined;
    let wakePump: (() => void) | undefined;
    let pumpError: unknown;

    const drainAskPushes = async (): Promise<void> => {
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
    };

    const askPump = (async () => {
      try {
        while (!pumpStopped) {
          await drainAskPushes();
          if (pumpStopped) break;
          await new Promise<void>((resolve) => {
            wakePump = resolve;
            pumpTimer = setTimeout(() => {
              pumpTimer = undefined;
              wakePump = undefined;
              resolve();
            }, 10);
          });
        }
      } catch (error) {
        pumpError = error;
      }
    })();

    const stopAskPump = async (): Promise<void> => {
      pumpStopped = true;
      if (pumpTimer !== undefined) {
        clearTimeout(pumpTimer);
        pumpTimer = undefined;
      }
      wakePump?.();
      wakePump = undefined;
      await askPump;
    };

    try {
      expect(await client.invoke("inf:own-window:here", [])).toEqual({ ok: true });
      expect(await client.invoke("inf:own-window:focused", [])).toEqual({ ok: true });
      expect(await client.invoke("inf:window:front", [true])).toEqual({ ok: true });
      expect(await client.invoke("inf:window:someone-here", [true])).toEqual({ ok: true });

      const firstRun = await client.invoke("inf:app:first-run", []);
      expect(typeof firstRun.gateOpen).toBe("boolean");

      const initialKeys = await client.invoke("inf:settings:keys:get", []);
      expect(initialKeys.unreadable).toBe(false);
      const nextKeys = {
        ...presetKeymap("emacs"),
        keys: { "composer.send": [{ key: "Enter", meta: true }] },
      };
      expect(await client.invoke("inf:settings:keys:set", [nextKeys])).toEqual({ ok: true });
      expect(await client.invoke("inf:settings:keys:get", [])).toEqual({
        saved: nextKeys,
        unreadable: false,
      });

      const initialDictation = await client.invoke("inf:settings:dictation:get", []);
      expect(typeof initialDictation.enabled).toBe("boolean");
      const dictationPush = client.push((push) => push.channel === "inf:settings:dictation");
      const nextDictation = { enabled: true, key: "MetaRight" as const };
      expect(await client.invoke("inf:settings:dictation:set", [nextDictation])).toEqual(
        nextDictation,
      );
      expect((await dictationPush).payload).toEqual(nextDictation);

      expect(await client.invoke("inf:voice:primed", [])).toEqual({ ok: true });
      expect(await client.invoke("inf:voice:status", [])).toMatchObject({ firstUse: false });

      const dockPromise = client.push((push) => push.channel === "inf:presence:dock");
      const presenceSet = client.invoke("inf:presence:set", [
        { startAtLogin: true, showInDock: false },
      ]);

      expect(await presenceSet).toEqual({ startAtLogin: true, showInDock: false });
      expect(recordedAsks).toContainEqual({ kind: "start-at-login", set: true });
      expect((await dockPromise).payload).toEqual({ showInDock: false });
      expect(await client.invoke("inf:presence:get", [])).toEqual({
        startAtLogin: true,
        showInDock: false,
      });
      await stopAskPump();
      expect(pumpError).toBeUndefined();
    } finally {
      await stopAskPump();
      await client.close();
    }
  });
});
