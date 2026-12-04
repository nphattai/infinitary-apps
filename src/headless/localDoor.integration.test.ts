import { join, resolve } from "node:path";
import { dialLocalDoor, localDoorRunOf, readLocalDoor } from "@core/connection/localDoor";
import { homeSocketUrl, pinnedSocket } from "@core/devices/dial";
import { CONNECTION_PATH, LOCAL_DOOR_KEY_HEADER } from "@shared/connection";
import type { DeviceGrant } from "@shared/devices";
import { PROTOCOL_VERSION } from "@shared/ipc";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { WebSocket } from "ws";
import { buildHeadless, headlessBuildReady } from "../../scripts/build-headless";
import { connectClient } from "../../tests/helpers/connectionClient";
import { scratchDir } from "../../tests/helpers/scratchDirs";
import { type RunningDaemon, startHeadlessDaemon } from "./daemonMain";

vi.setConfig({ testTimeout: 30_000 });

const REPO_ROOT = resolve(import.meta.dirname, "../..");
const OUT_DIR = join(REPO_ROOT, "out/headless");
const LOCAL_GRANT = {} as DeviceGrant;

let daemon: RunningDaemon | undefined;
let savedEnv:
  | {
      piOffline: string | undefined;
      claudeCli: string | undefined;
      codexCli: string | undefined;
    }
  | undefined;

function restoreEnv(
  key: "PI_OFFLINE" | "INFINITARY_CLAUDE_CLI" | "INFINITARY_CODEX_CLI",
  value: string | undefined,
): void {
  if (value === undefined) {
    delete process.env[key];
  } else {
    process.env[key] = value;
  }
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
    savedEnv = undefined;
  }
});

async function doorSocket(
  dir: string,
  tamper: { key?: string | null; origin?: string; path?: string } = {},
): Promise<WebSocket> {
  const door = readLocalDoor(dir);
  if (!door) throw new Error("no local door");
  const socket = await pinnedSocket({ address: door.address }, door.pin, null, { relay: null });
  const key = tamper.key === undefined ? door.key : tamper.key;
  return new WebSocket(homeSocketUrl(door.address, tamper.path ?? CONNECTION_PATH), {
    createConnection: () => socket,
    ...(tamper.origin ? { origin: tamper.origin } : {}),
    ...(key === null ? {} : { headers: { [LOCAL_DOOR_KEY_HEADER]: key } }),
  });
}

describe("headless daemon Local Door", () => {
  it("authenticates via TLS 1.3 pin + key, rejects invalid upgrades, and serves views + home channels", async () => {
    const root = scratchDir("infinitary-headless-door-");
    const userDataDir = join(root, "user-data");
    savedEnv = {
      piOffline: process.env.PI_OFFLINE,
      claudeCli: process.env.INFINITARY_CLAUDE_CLI,
      codexCli: process.env.INFINITARY_CODEX_CLI,
    };
    process.env.PI_OFFLINE = "1";
    process.env.INFINITARY_CLAUDE_CLI = "/nonexistent/claude";
    process.env.INFINITARY_CODEX_CLI = "/nonexistent/codex";

    daemon = await startHeadlessDaemon({
      userDataDir,
      appDir: REPO_ROOT,
      headlessDir: OUT_DIR,
      isolated: true,
      disableOpenExternal: true,
      disableBrowser: true,
      temporaryDir: join(root, "tmp"),
    });

    const doorDir = daemon.core.paths.localDoorDir;
    expect(daemon.localDoor.address).toMatch(/^127\.0\.0\.1:\d+$/);

    const refused = (tamper: Parameters<typeof doorSocket>[1]) =>
      connectClient(LOCAL_GRANT, { open: () => doorSocket(doorDir, tamper) }).then(
        () => "accepted",
        (error: Error) => error.message,
      );

    expect(await refused({ key: null })).toBe("refused: 401");
    expect(await refused({ key: "0".repeat(64) })).toBe("refused: 401");
    expect(await refused({ origin: "https://example.com" })).toBe("refused: 403");
    expect(await refused({ path: "/elsewhere" })).toBe("refused: 404");

    const socket = await dialLocalDoor(doorDir);
    expect(localDoorRunOf(socket)?.pid).toBe(process.pid);

    const client = await connectClient(LOCAL_GRANT, {
      open: async () => socket,
      as: "view",
      protocolVersion: PROTOCOL_VERSION,
      system: { system: "macos", chip: "arm64" },
    });

    try {
      expect(client.welcome.access).toBe("full");
      expect(client.welcome.protocolVersion).toBe(PROTOCOL_VERSION);

      const health = await client.invoke("inf:app:healthcheck", []);
      expect(health.ok).toBe(true);
      expect(health.protocolVersion).toBe(PROTOCOL_VERSION);

      const firstRun = await client.invoke("inf:app:first-run", []);
      expect(typeof firstRun.gateOpen).toBe("boolean");

      const board = await client.invoke("inf:tasks:board", [{ closed: false }]);
      expect(Array.isArray(board.tasks)).toBe(true);

      const currentAppearance = await client.invoke("inf:settings:appearance:get", []);
      const nextTheme = currentAppearance.theme === "dark" ? "light" : "dark";
      const updatedAppearance = await client.invoke("inf:settings:appearance:set", [
        { ...currentAppearance, theme: nextTheme },
      ]);
      expect(updatedAppearance.theme).toBe(nextTheme);

      const readBack = await client.invoke("inf:settings:appearance:get", []);
      expect(readBack.theme).toBe(nextTheme);
    } finally {
      await client.close();
    }
  });
});
