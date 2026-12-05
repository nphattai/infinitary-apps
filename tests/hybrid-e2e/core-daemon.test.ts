import { execFileSync, spawnSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { hostname } from "node:os";
import { join } from "node:path";
import { assertSavedDataCompatible, openDatabase } from "@core/storage/db";
import { UnsupportedSavedDataError } from "@core/storage/savedDataCompatibility";
import { CONNECTION_CLOSE } from "@shared/connection";
import { PROTOCOL_VERSION } from "@shared/ipc";
import Database from "better-sqlite3";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import { buildHeadless, HEADLESS_ENTRIES, headlessEntryPaths } from "../../scripts/build-headless";
import { createHeadlessProbes } from "../../src/headless/browser/headlessProbes";
import { findHeadlessChromium } from "../../src/headless/browser/taskBrowserSidecar";
import { scratchDir } from "../helpers/scratchDirs";
import {
  createIsolatedDaemonPaths,
  DAEMON_SOURCE_ENTRY,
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
  connectPinnedTls,
  type LocalDoorClient,
  openLocalDoorWebSocket,
  publishedContractProtocolVersion,
  rawPinnedHttpsGet,
  readLocalDoorOpaque,
  UpgradeRefusedError,
} from "./helpers/localDoorClient";

vi.setConfig({ testTimeout: 30_000 });

const activeClients = new Set<LocalDoorClient>();
const activeProbes = new Set<ReturnType<typeof createHeadlessProbes>>();
const chromiumExecutable = findHeadlessChromium();

function trackClient(client: LocalDoorClient): LocalDoorClient {
  activeClients.add(client);
  return client;
}

function resolveElectronExecutable(): string | undefined {
  const pathFile = join(REPO_ROOT, "node_modules/electron/path.txt");
  if (!existsSync(pathFile)) return undefined;
  const rel = readFileSync(pathFile, "utf8").trim();
  const full = join(REPO_ROOT, "node_modules/electron/dist", rel);
  return existsSync(full) ? full : undefined;
}

const electronExecutable = resolveElectronExecutable();

beforeAll(async () => {
  await ensureHeadlessBuilt();
});

afterEach(async () => {
  await Promise.all([...activeProbes].map((probes) => probes.stop().catch(() => undefined)));
  activeProbes.clear();
  await Promise.all([...activeClients].map((client) => client.close().catch(() => undefined)));
  activeClients.clear();
  await reapAllDaemons();
});

describe("F1: Headless Node 24+ Core Daemon", () => {
  describe("Tier 1 (Happy Path)", () => {
    it("boots src/headless/daemon.ts without Electron, creates isolated db/lock, and cleans up on SIGTERM", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "source",
        waitFor: "stdout",
      });

      expect(daemon.readyAddress).toMatch(/^127\.0\.0\.1:\d+$/);
      expect(existsSync(daemon.paths.dbFile)).toBe(true);
      expect(existsSync(daemon.paths.lockFile)).toBe(true);
      if (process.platform !== "win32") {
        expect(statSync(daemon.paths.lockFile).mode & 0o777).toBe(0o600);
      }
      expect(Number(readFileSync(daemon.paths.lockFile, "utf8").trim())).toBe(daemon.pid);

      const exit = await daemon.stop("SIGTERM");
      expect(exit.code).toBe(0);
      expect(exit.signal).toBeNull();
      expect(existsSync(daemon.paths.lockFile)).toBe(false);
      expect(existsSync(daemon.paths.localDoorDir)).toBe(false);
    });

    it("invokes out/headless/daemonMain.mjs directly with --resources-dir, --app-dir, --ready-file, and exits 0 on SIGINT", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-direct-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        readyFileFlag: true,
        args: ["--app-dir", REPO_ROOT, "--resources-dir", join(REPO_ROOT, "resources")],
        waitFor: "ready-file",
      });

      expect(existsSync(paths.readyFile)).toBe(true);
      if (process.platform !== "win32") {
        expect(statSync(paths.readyFile).mode & 0o777).toBe(0o600);
      }
      const ready = JSON.parse(readFileSync(paths.readyFile, "utf8")) as {
        address: string;
        pid: number;
        startedAt: string;
        localDoorDir: string;
      };
      expect(ready.address).toMatch(/^127\.0\.0\.1:\d+$/);
      expect(ready.pid).toBe(daemon.pid);
      expect(Number.isNaN(Date.parse(ready.startedAt))).toBe(false);
      expect(ready.localDoorDir).toBe(paths.localDoorDir);

      const exit = await daemon.stop("SIGINT");
      expect(exit.code).toBe(0);
      expect(exit.signal).toBeNull();
    });

    it("honors INFINITARY_USER_DATA_DIR when --user-data-dir is omitted, and lets --user-data-dir override it", async () => {
      const pathsA = createIsolatedDaemonPaths("infinitary-f1-env-");
      const daemonA = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths: pathsA,
        omitDefaultUserDataFlag: true,
        env: { INFINITARY_USER_DATA_DIR: pathsA.userDataDir },
        waitFor: "key",
      });
      expect(existsSync(pathsA.dbFile)).toBe(true);
      expect(existsSync(pathsA.localDoorDir)).toBe(true);
      await daemonA.stop("SIGTERM");

      const pathsB = createIsolatedDaemonPaths("infinitary-f1-override-");
      const ignoredEnvDir = join(pathsB.root, "ignored-env-data");
      const daemonB = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths: pathsB,
        env: { INFINITARY_USER_DATA_DIR: ignoredEnvDir },
        waitFor: "key",
      });
      expect(existsSync(pathsB.dbFile)).toBe(true);
      expect(existsSync(ignoredEnvDir)).toBe(false);
      await daemonB.stop("SIGTERM");
    });

    it("keeps isolated HOME and CFFIXED_USER_HOME untouched while writing state only in userDataDir", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-home-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        waitFor: "key",
      });

      expect(existsSync(join(paths.homeDir, ".pi"))).toBe(false);
      expect(existsSync(join(paths.homeDir, "Library", "Application Support"))).toBe(false);
      expect(existsSync(paths.dbFile)).toBe(true);
      await daemon.stop("SIGTERM");
    });

    it("runs two concurrent daemons in disjoint userDataDirs without SQLite WAL or lock collisions", async () => {
      const pathsA = createIsolatedDaemonPaths("infinitary-f1-pair-a-");
      const pathsB = createIsolatedDaemonPaths("infinitary-f1-pair-b-");
      const [daemonA, daemonB] = await Promise.all([
        spawnHeadlessDaemon({ entrypoint: "built", paths: pathsA, waitFor: "key" }),
        spawnHeadlessDaemon({ entrypoint: "built", paths: pathsB, waitFor: "key" }),
      ]);

      expect(daemonA.localDoor?.address).toMatch(/^127\.0\.0\.1:\d+$/);
      expect(daemonB.localDoor?.address).toMatch(/^127\.0\.0\.1:\d+$/);
      expect(daemonA.localDoor?.address).not.toBe(daemonB.localDoor?.address);

      const clientA = trackClient(await connectLocalDoorClient(pathsA.localDoorDir));
      const clientB = trackClient(await connectLocalDoorClient(pathsB.localDoorDir));
      const [healthA, healthB] = await Promise.all([
        clientA.invoke("inf:app:healthcheck", []),
        clientB.invoke("inf:app:healthcheck", []),
      ]);
      expect(healthA.ok).toBe(true);
      expect(healthB.ok).toBe(true);

      await Promise.all([clientA.close(), clientB.close()]);
      const [exitA, exitB] = await Promise.all([daemonA.stop("SIGTERM"), daemonB.stop("SIGTERM")]);
      expect(exitA.code).toBe(0);
      expect(exitB.code).toBe(0);
    });
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("exits 1 with concise stderr (no stack trace) for missing CLI flag values", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-badargs-");
      const env = hermeticDaemonEnv(paths);
      const flags = ["--user-data-dir", "--resources-dir", "--app-dir", "--ready-file"];

      for (const flag of flags) {
        const missing = spawnSync(process.execPath, [DAEMON_SOURCE_ENTRY, flag], {
          cwd: REPO_ROOT,
          env,
          encoding: "utf8",
        });
        expect(missing.status).toBe(1);
        expect(missing.stderr.trim()).toBe(`${flag} requires a value`);

        const followedByFlag = spawnSync(
          process.execPath,
          [DAEMON_SOURCE_ENTRY, flag, "--isolated"],
          {
            cwd: REPO_ROOT,
            env,
            encoding: "utf8",
          },
        );
        expect(followedByFlag.status).toBe(1);
        expect(followedByFlag.stderr.trim()).toBe(`${flag} requires a value`);
      }
    });

    it("refuses lock contention with exit 1 while leaving the live daemon lock and local-door intact", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-lock-");
      const primary = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        waitFor: "key",
      });
      const initialDoor = readLocalDoorOpaque(paths.localDoorDir);
      expect(initialDoor).not.toBeNull();

      const contender = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        waitFor: "none",
      });
      const contenderExit = await contender.waitForExit();
      expect(contenderExit.code).toBe(1);
      expect(contenderExit.stderr).toContain("already works from this folder");
      expect(existsSync(paths.lockFile)).toBe(true);
      expect(Number(readFileSync(paths.lockFile, "utf8").trim())).toBe(primary.pid);
      expect(readLocalDoorOpaque(paths.localDoorDir)?.key).toBe(initialDoor?.key);

      await primary.stop("SIGTERM");
    });

    it("takes over a stale running.lock holding a dead PID", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-stale-");
      const deadChild = spawnSync(process.execPath, ["-e", "process.exit(0)"], {
        encoding: "utf8",
      });
      expect(deadChild.status).toBe(0);
      expect(deadChild.pid).toBeGreaterThan(0);
      const deadPid = deadChild.pid ?? 0;
      expect(() => process.kill(deadPid, 0)).toThrow();
      writeFileSync(paths.lockFile, `${deadPid}\n`, { mode: 0o600 });

      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        waitFor: "key",
      });
      expect(Number(readFileSync(paths.lockFile, "utf8").trim())).toBe(daemon.pid);
      await daemon.stop("SIGTERM");
    });

    it("cleans up running.lock and local-door when SIGTERM arrives mid-boot before ready", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-midboot-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        waitFor: "lock",
      });
      const exit = await daemon.stop("SIGTERM");
      expect(exit.code).toBe(0);
      expect(existsSync(paths.lockFile)).toBe(false);
      expect(existsSync(paths.localDoorDir)).toBe(false);
    });

    it("cleans up running.lock and local-door when SIGTERM arrives after local-door/address appears before ready-file", async () => {
      const paths = createIsolatedDaemonPaths("infinitary-f1-midboot-door-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        readyFileFlag: true,
        waitFor: "none",
      });
      await waitUntil(
        () => existsSync(join(paths.localDoorDir, "address")),
        15_000,
        "local-door/address created mid-boot",
        5,
      );
      expect(existsSync(paths.localDoorDir)).toBe(true);
      const exit = await daemon.stop("SIGTERM");
      expect(exit.code).toBe(0);
      expect(existsSync(paths.lockFile)).toBe(false);
      expect(existsSync(paths.localDoorDir)).toBe(false);
    });

    it.skipIf(!chromiumExecutable)(
      "cancels active headless probe deadlines and rejects queued probes immediately on stop() (S4)",
      async () => {
        const shimDir = scratchDir("infinitary-f1-probe-stop-");
        const probeLog = join(shimDir, "probe-pids.log");
        const shimPath = join(shimDir, "chrome-probe-shim.sh");
        writeFileSync(
          shimPath,
          `#!/bin/sh\necho $$ >> "${probeLog}"\nexec "${chromiumExecutable}" "$@"\n`,
          { mode: 0o700 },
        );
        chmodSync(shimPath, 0o700);

        const probes = createHeadlessProbes({ executable: () => shimPath });
        activeProbes.add(probes);

        const activeFontProbe = probes.typefaceProbe([
          { bytes: Buffer.from("incomplete-font-stream"), contentType: "font/woff2" },
        ]);
        const queuedMediaProbe = probes.mediaProbe({
          bytes: Buffer.from("queued-video"),
          contentType: "video/mp4",
        });

        await waitUntil(() => existsSync(probeLog), 10_000, "probe browser spawn", 10);
        const pid = Number(readFileSync(probeLog, "utf8").trim().split("\n")[0] ?? "0");
        expect(pid).toBeGreaterThan(0);

        const startedStopAt = Date.now();
        await probes.stop();
        const stopElapsedMs = Date.now() - startedStopAt;
        // Must cancel deadline timers immediately rather than waiting TYPEFACE_WINDOW_MS (7s) + MEDIA_PROBE_DEADLINE_MS (5s).
        expect(stopElapsedMs).toBeLessThan(4_000);

        const [fontResults, queuedResult] = await Promise.all([activeFontProbe, queuedMediaProbe]);
        expect(fontResults).toHaveLength(1);
        expect(fontResults[0]?.ok).toBe(false);
        expect(queuedResult).toEqual({ ok: false, reason: "Headless probes stopped" });

        await waitUntil(
          () => {
            try {
              process.kill(pid, 0);
              return false;
            } catch {
              return true;
            }
          },
          5_000,
          `probe pid ${pid} exit`,
          25,
        );

        const afterStop = await probes.mediaProbe({
          bytes: Buffer.from("post-stop"),
          contentType: "video/mp4",
        });
        expect(afterStop).toEqual({ ok: false, reason: "Headless probes stopped" });
      },
    );

    it.runIf(process.platform !== "win32")(
      "refuses startup with exit 1 when an active Electron SingletonLock symlink points to a live PID",
      async () => {
        const paths = createIsolatedDaemonPaths("infinitary-f1-singleton-");
        const singletonPath = join(paths.userDataDir, "SingletonLock");
        symlinkSync(`${hostname()}-${process.pid}`, singletonPath);

        const daemon = await spawnHeadlessDaemon({
          entrypoint: "built",
          paths,
          waitFor: "none",
        });
        const exit = await daemon.waitForExit();
        expect(exit.code).toBe(1);
        expect(exit.stderr).toContain("already works from this folder");
        expect(readlinkSync(singletonPath)).toBe(`${hostname()}-${process.pid}`);
      },
    );
  });
});

describe("F2: Headless Local Door Server", () => {
  describe("Tier 1 (Happy Path)", () => {
    it.runIf(process.platform !== "win32")(
      "enforces 0700 on local-door/ and 0600 on address, pin, run, and key",
      async () => {
        const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
        expect(statSync(daemon.paths.localDoorDir).mode & 0o777).toBe(0o700);
        for (const file of ["address", "pin", "run", "key"]) {
          expect(statSync(join(daemon.paths.localDoorDir, file)).mode & 0o777).toBe(0o600);
        }
        await daemon.stop("SIGTERM");
      },
    );

    it("treats local-door/key as the readiness sentinel once address, pin, and run are complete", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const door = daemon.localDoor;
      expect(door).toBeDefined();
      expect(door?.address).toMatch(/^127\.0\.0\.1:\d+$/);
      expect(door?.pin).toMatch(/^[A-Za-z0-9_-]{43}$/);
      expect(door?.key).toMatch(/^[a-f0-9]{64}$/);
      expect(door?.run?.pid).toBe(daemon.pid);
      expect(Number.isNaN(Date.parse(door?.run?.startedAt ?? ""))).toBe(false);
      await daemon.stop("SIGTERM");
    });

    it("enforces TLS 1.3 with matching SPKI SHA-256 pin and no session ticket resumption", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const door = daemon.localDoor;
      expect(door).toBeDefined();
      if (door) {
        const firstTls = await connectPinnedTls(door.address, door.pin);
        expect(firstTls.protocol).toBe("TLSv1.3");
        expect(firstTls.pin).toBe(door.pin);
        expect(firstTls.sessionReused).toBe(false);
        const capturedSession = firstTls.socket.getSession();
        firstTls.socket.destroy();

        const secondTls = await connectPinnedTls(door.address, door.pin, {
          ...(capturedSession ? { session: capturedSession } : {}),
        });
        expect(secondTls.protocol).toBe("TLSv1.3");
        expect(secondTls.sessionReused).toBe(false);
        secondTls.socket.destroy();
      }
      await daemon.stop("SIGTERM");
    });

    it("upgrades wss://<address>/connection with x-infinitary-local-key and receives full-access welcome", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: {
            system: "macos",
            as: "view",
            protocolVersion: publishedContractProtocolVersion(),
          },
        }),
      );

      expect(client.welcome.access).toBe("full");
      expect(client.welcome.catchUp).toBe("reload");
      expect(client.welcome.protocolVersion).toBe(PROTOCOL_VERSION);
      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("serves concurrent Local Door clients and closes active sockets cleanly (1001) on daemon exit", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const clientA = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const clientB = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const [healthA, firstRunB] = await Promise.all([
        clientA.invoke("inf:app:healthcheck", []),
        clientB.invoke("inf:app:first-run", []),
      ]);
      expect(healthA.ok).toBe(true);
      expect(typeof firstRunB.gateOpen).toBe("boolean");

      const current = await clientA.invoke("inf:settings:appearance:get", []);
      const toggledTheme = current.theme === "dark" ? "light" : "dark";
      const updated = await clientA.invoke("inf:settings:appearance:set", [
        { ...current, theme: toggledTheme },
      ]);
      expect(updated.theme).toBe(toggledTheme);
      const readFromB = await clientB.invoke("inf:settings:appearance:get", []);
      expect(readFromB.theme).toBe(toggledTheme);

      const closePromiseA = clientA.closed;
      const closePromiseB = clientB.closed;
      const exit = await daemon.stop("SIGTERM");
      expect(exit.code).toBe(0);
      expect((await closePromiseA).code).toBe(CONNECTION_CLOSE.closing);
      expect((await closePromiseB).code).toBe(CONNECTION_CLOSE.closing);
      expect(existsSync(daemon.paths.localDoorDir)).toBe(false);
    });
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("refuses upgrades missing x-infinitary-local-key with HTTP 401", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const attempt = openLocalDoorWebSocket(daemon.paths.localDoorDir, { key: null }).then(
        () => 200,
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(await attempt).toBe(401);
      await daemon.stop("SIGTERM");
    });

    it("refuses wrong keys, stale keys from a prior run with 401, and mismatched SPKI pins before HTTP upgrade", async () => {
      const daemon1 = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const wrongKeyAttempt = openLocalDoorWebSocket(daemon1.paths.localDoorDir, {
        key: "0".repeat(64),
      }).then(
        () => 200,
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(await wrongKeyAttempt).toBe(401);

      const staleKey = daemon1.localDoor?.key ?? "";
      const wrongPin = Buffer.alloc(32, 0xaa).toString("base64url");
      const pinMismatch = openLocalDoorWebSocket(daemon1.paths.localDoorDir, {
        expectedPin: wrongPin,
      }).then(
        () => "connected",
        (error: Error) => error.message,
      );
      expect(await pinMismatch).toContain("SPKI pin mismatch");
      await daemon1.stop("SIGTERM");

      const daemon2 = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const staleKeyAttempt = openLocalDoorWebSocket(daemon2.paths.localDoorDir, {
        key: staleKey,
      }).then(
        () => 200,
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(await staleKeyAttempt).toBe(401);
      await daemon2.stop("SIGTERM");
    });

    it("refuses browser-style Origin headers with HTTP 403 even with a valid local key", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const attempt = openLocalDoorWebSocket(daemon.paths.localDoorDir, {
        origin: "https://evil.example",
      }).then(
        () => 200,
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(await attempt).toBe(403);
      await daemon.stop("SIGTERM");
    });

    it("returns 404 on wrong WebSocket path and 426 on plain HTTPS GET /connection", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const wrongPathAttempt = openLocalDoorWebSocket(daemon.paths.localDoorDir, {
        path: "/elsewhere",
      }).then(
        () => 200,
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(await wrongPathAttempt).toBe(404);

      const door = daemon.localDoor;
      expect(door).toBeDefined();
      if (door) {
        const plainGet = await rawPinnedHttpsGet(door, "/connection");
        expect(plainGet.statusCode).toBe(426);
      }
      await daemon.stop("SIGTERM");
    });

    it("closes protocol violations with 4400 and rejects work-only invoke channels", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const doorDir = daemon.paths.localDoorDir;

      const expectCloseCode = async (run: (ws: WebSocket) => void): Promise<number> => {
        const { ws } = await openLocalDoorWebSocket(doorDir);
        const closedCode = new Promise<number>((resolveClose) => {
          ws.once("close", (code) => resolveClose(code));
        });
        run(ws);
        return await closedCode;
      };

      expect(
        await expectCloseCode((ws) => {
          ws.send(JSON.stringify({ t: "invoke", id: 1, channel: "inf:app:healthcheck", args: [] }));
        }),
      ).toBe(CONNECTION_CLOSE.protocol);

      expect(
        await expectCloseCode((ws) => {
          ws.send(Buffer.from([0x01, 0x02, 0x03]));
        }),
      ).toBe(CONNECTION_CLOSE.protocol);

      expect(
        await expectCloseCode((ws) => {
          ws.send("{not-valid-json");
        }),
      ).toBe(CONNECTION_CLOSE.protocol);

      const client = trackClient(await connectLocalDoorClient(doorDir));
      const workRejected = await client.invokeRaw("inf:work:private-sites", [{ task: "task-1" }]);
      expect(workRejected.ok).toBe(false);
      if (!workRejected.ok) {
        expect(workRejected.error).toContain("asked only by a computer that runs work");
      }

      const dupHelloClosed = client.closed;
      client.sendRaw(JSON.stringify({ t: "hello", protocolVersion: PROTOCOL_VERSION }));
      expect((await dupHelloClosed).code).toBe(CONNECTION_CLOSE.protocol);

      const leaveClient = trackClient(await connectLocalDoorClient(doorDir));
      const leaveClosed = leaveClient.closed;
      leaveClient.sendRaw(JSON.stringify({ t: "leave" }));
      expect((await leaveClosed).code).toBe(CONNECTION_CLOSE.protocol);

      await daemon.stop("SIGTERM");
    });
  });
});

describe("F4: Electron & Toolchain Compatibility", () => {
  describe("Tier 1 (Happy Path)", () => {
    it("runs on Node >=24 and loads better-sqlite3 N-API prebuild with WAL CRUD", () => {
      const major = Number(process.versions.node.split(".")[0]);
      expect(major).toBeGreaterThanOrEqual(24);
      expect(
        existsSync(
          join(REPO_ROOT, "node_modules/better-sqlite3/build/Release/better_sqlite3.node"),
        ),
      ).toBe(false);

      const dir = scratchDir("infinitary-f4-sqlite-");
      const dbPath = join(dir, "wal-check.db");
      const db = new Database(dbPath);
      try {
        db.pragma("journal_mode = WAL");
        db.exec("CREATE TABLE probe (id INTEGER PRIMARY KEY, label TEXT NOT NULL)");
        db.prepare("INSERT INTO probe (label) VALUES (?)").run("headless-ok");
        const row = db.prepare("SELECT label FROM probe WHERE id = 1").get() as
          | { label: string }
          | undefined;
        expect(row?.label).toBe("headless-ok");
      } finally {
        db.close();
      }
    });

    it("produces all headless entries and executes SQLite board reads via forked sqlProcess.mjs", async () => {
      const entries = headlessEntryPaths(HEADLESS_OUT_DIR);
      expect(Object.keys(entries).sort()).toEqual(Object.keys(HEADLESS_ENTRIES).sort());
      for (const file of Object.values(entries)) {
        expect(existsSync(file)).toBe(true);
      }

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const board = await client.invoke("inf:tasks:board", [{ closed: false }]);
      expect(Array.isArray(board.tasks)).toBe(true);
      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("keeps Electron out/{main,preload,renderer} compatible alongside out/headless/", async () => {
      const scratchOut = scratchDir("infinitary-f4-headless-out-");
      const built = await buildHeadless({ root: REPO_ROOT, outDir: scratchOut, silent: true });
      for (const file of Object.values(built)) {
        expect(existsSync(file)).toBe(true);
      }

      const electronOutFiles = [
        "out/main/index.js",
        "out/main/app.js",
        "out/preload/index.cjs",
        "out/renderer/index.html",
      ];
      const anyBuilt = existsSync(join(REPO_ROOT, "out/main/index.js"));
      if (anyBuilt) {
        for (const rel of electronOutFiles) {
          expect(existsSync(join(REPO_ROOT, rel))).toBe(true);
        }
      }
      expect(existsSync(join(REPO_ROOT, "electron.vite.config.ts"))).toBe(true);
    });

    it.runIf(process.platform === "darwin")(
      "loads koffi N-API in Node 24 and verifies N-API exports in better-sqlite3 darwin-arm64 prebuild",
      async () => {
        const koffi = await import("koffi");
        expect(typeof koffi.default.load).toBe("function");

        const prebuild = join(REPO_ROOT, "node_modules/better-sqlite3/prebuilds/darwin-arm64.node");
        expect(existsSync(prebuild)).toBe(true);
        const symbols = execFileSync("nm", ["-gU", prebuild], { encoding: "utf8" });
        expect(symbols).toContain("_napi_register_module_v1");
        expect(symbols).toContain("_node_api_module_get_api_version_v1");
      },
    );

    it.runIf(
      Boolean(electronExecutable) &&
        (process.platform === "darwin" || Boolean(process.env.DISPLAY)),
    )(
      "loads better-sqlite3 and koffi inside Electron binary via script file without mutating node_modules",
      async () => {
        const dir = scratchDir("infinitary-f4-electron-");
        const scriptPath = join(dir, "probe-electron.mjs");
        const dbPath = join(dir, "electron-probe.db");
        const resultPath = join(dir, "result.json");
        writeFileSync(
          scriptPath,
          `import { writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { app } from "electron";

const require = createRequire(${JSON.stringify(join(REPO_ROOT, "package.json"))});

app
  .whenReady()
  .then(() => {
    const Database = require("better-sqlite3");
    ${process.platform === "darwin" ? 'const koffi = require("koffi");' : ""}
    const db = new Database(${JSON.stringify(dbPath)});
    const row = db.prepare("SELECT sqlite_version() AS version").get();
    db.close();
    writeFileSync(
      ${JSON.stringify(resultPath)},
      JSON.stringify({
        ok: true,
        electron: process.versions.electron,
        sqlite: row.version,
        ${process.platform === "darwin" ? 'koffiLoaded: typeof koffi.load === "function",' : ""}
      }),
    );
    app.quit();
  })
  .catch((err) => {
    console.error(err);
    app.exit(1);
  });
`,
          { mode: 0o600 },
        );

        const paths = createIsolatedDaemonPaths("infinitary-f4-electron-env-");
        const run = spawnSync(
          electronExecutable ?? "",
          [`--user-data-dir=${paths.userDataDir}`, scriptPath],
          {
            cwd: REPO_ROOT,
            env: hermeticDaemonEnv(paths),
            encoding: "utf8",
            timeout: 20_000,
          },
        );
        expect(run.status).toBe(0);
        const parsed = JSON.parse(readFileSync(resultPath, "utf8")) as {
          ok: boolean;
          electron: string;
          sqlite: string;
          koffiLoaded?: boolean;
        };
        expect(parsed.ok).toBe(true);
        expect(parsed.electron.length).toBeGreaterThan(0);
        expect(parsed.sqlite.length).toBeGreaterThan(0);
        if (process.platform === "darwin") {
          expect(parsed.koffiLoaded).toBe(true);
        }
      },
    );
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("refuses corrupt firstmate.db headers cleanly via UnsupportedSavedDataError", () => {
      const dir = scratchDir("infinitary-f4-corrupt-");
      const dbFile = join(dir, "firstmate.db");
      writeFileSync(dbFile, randomBytes(256), { mode: 0o600 });

      expect(() => assertSavedDataCompatible(dir)).toThrow(UnsupportedSavedDataError);
      expect(() => openDatabase(dir)).toThrow(UnsupportedSavedDataError);
      expect(existsSync(`${dbFile}-wal`)).toBe(false);
    });

    it("ignores --rebuild safely in daemonMain.mjs while src/headless/daemon.ts strips --rebuild", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--rebuild"],
        waitFor: "key",
      });
      expect(daemon.localDoor?.address).toMatch(/^127\.0\.0\.1:\d+$/);
      await daemon.stop("SIGTERM");

      const paths = createIsolatedDaemonPaths("infinitary-f4-strip-");
      const rebuildRoot = scratchDir("infinitary-f4-rebuild-");
      symlinkSync(join(REPO_ROOT, "node_modules"), join(rebuildRoot, "node_modules"), "dir");
      const rebuildOut = join(rebuildRoot, "headless");
      const cli = spawnSync(
        process.execPath,
        [DAEMON_SOURCE_ENTRY, "--rebuild", "--headless-dir", rebuildOut, "--user-data-dir"],
        {
          cwd: REPO_ROOT,
          env: hermeticDaemonEnv(paths),
          encoding: "utf8",
        },
      );
      expect(cli.status).toBe(1);
      expect(cli.stderr.trim()).toBe("--user-data-dir requires a value");
      expect(existsSync(join(rebuildOut, "daemonMain.mjs"))).toBe(true);
    });

    it("externalizes native/runtime packages in out/headless/ without bundling .node binaries", () => {
      const chunksDir = join(HEADLESS_OUT_DIR, "chunks");
      const chunkFiles = existsSync(chunksDir) ? readdirSync(chunksDir) : [];
      expect(chunkFiles.some((name) => name.endsWith(".node"))).toBe(false);

      const bundleText = [
        readFileSync(join(HEADLESS_OUT_DIR, "daemonMain.mjs"), "utf8"),
        readFileSync(join(HEADLESS_OUT_DIR, "sqlProcess.mjs"), "utf8"),
        ...chunkFiles
          .filter((name) => name.endsWith(".mjs"))
          .map((name) => readFileSync(join(chunksDir, name), "utf8")),
      ].join("\n");

      expect(bundleText).toMatch(/from\s*["']better-sqlite3["']/);
      expect(bundleText).toMatch(/from\s*["']ws["']/);
      expect(bundleText).toMatch(/from\s*["']playwright-core["']/);
    });

    it("passes node-imports, old-names, and limits repository checks cleanly", () => {
      for (const script of [
        "scripts/node-imports.ts",
        "scripts/old-names.ts",
        "scripts/limits.ts",
      ]) {
        const res = spawnSync(process.execPath, [join(REPO_ROOT, script)], {
          cwd: REPO_ROOT,
          encoding: "utf8",
        });
        expect(res.status, `${script} failed: ${res.stderr}`).toBe(0);
      }
    });

    it("keeps side-by-side better-sqlite3 access isolated across disjoint userDataDirs without Release node-gyp artifacts", async () => {
      expect(
        existsSync(
          join(REPO_ROOT, "node_modules/better-sqlite3/build/Release/better_sqlite3.node"),
        ),
      ).toBe(false);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const secondDir = scratchDir("infinitary-f4-side-by-side-");
      mkdirSync(secondDir, { recursive: true, mode: 0o700 });
      const secondDb = openDatabase(secondDir);
      try {
        secondDb.prepare("INSERT INTO settings (key, value) VALUES (?, ?)").run("probe_key", "1");
        const row = secondDb.prepare("SELECT value FROM settings WHERE key = ?").get("probe_key") as
          | { value: string }
          | undefined;
        expect(row?.value).toBe("1");

        const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
        const board = await client.invoke("inf:tasks:board", [{ closed: false }]);
        expect(Array.isArray(board.tasks)).toBe(true);
        await client.close();
      } finally {
        secondDb.close();
      }
      await daemon.stop("SIGTERM");
    });
  });
});
