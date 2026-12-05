import { spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, statSync, symlinkSync } from "node:fs";
import { join, resolve } from "node:path";
import { readLocalDoor } from "@core/connection/localDoor";
import { DiskVolumeReader } from "@core/placed/diskVolumes";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import {
  buildHeadless,
  headlessBuildReady,
  headlessEntryPaths,
} from "../../scripts/build-headless";
import { scratchDir } from "../../tests/helpers/scratchDirs";
import { type RunningDaemon, runCli, startHeadlessDaemon } from "./daemonMain";
import { createHeadlessDiskDiscovery } from "./headlessHost";

vi.setConfig({ testTimeout: 30_000 });

const REPO_ROOT = resolve(import.meta.dirname, "../..");
const OUT_DIR = join(REPO_ROOT, "out/headless");

let daemonMainPath = "";
let diskVolumeProcessPath = "";
let child: ReturnType<typeof spawn> | undefined;
let runningDaemon: RunningDaemon | undefined;
let savedPiOffline: string | undefined;
let hasSavedPiOffline = false;

beforeAll(async () => {
  if (!headlessBuildReady(OUT_DIR)) {
    const entries = await buildHeadless({ root: REPO_ROOT, outDir: OUT_DIR, silent: true });
    daemonMainPath = entries.daemonMain;
    diskVolumeProcessPath = entries.diskVolumeProcess;
  } else {
    const entries = headlessEntryPaths(OUT_DIR);
    daemonMainPath = entries.daemonMain;
    diskVolumeProcessPath = entries.diskVolumeProcess;
  }
});

afterEach(async () => {
  if (runningDaemon) {
    await runningDaemon.stop().catch(() => undefined);
    runningDaemon = undefined;
  }
  if (hasSavedPiOffline) {
    if (savedPiOffline === undefined) {
      delete process.env.PI_OFFLINE;
    } else {
      process.env.PI_OFFLINE = savedPiOffline;
    }
    hasSavedPiOffline = false;
    savedPiOffline = undefined;
  }
  if (child && child.exitCode === null && child.signalCode === null) {
    child.kill("SIGKILL");
    await new Promise<void>((resolveExit) => child?.once("exit", () => resolveExit()));
  }
  child = undefined;
});

afterAll(() => {
  child = undefined;
});

describe("headless Node 24+ core daemon", () => {
  it("starts without Electron, writes 0700/0600 local-door files, and exits cleanly on SIGTERM", async () => {
    const root = scratchDir("infinitary-headless-daemon-");
    const userDataDir = join(root, "user-data");
    const homeDir = join(root, "home");

    const spawned = spawn(
      process.execPath,
      [daemonMainPath, "--user-data-dir", userDataDir, "--isolated"],
      {
        cwd: REPO_ROOT,
        env: {
          ...process.env,
          HOME: homeDir,
          PI_OFFLINE: "1",
          INFINITARY_CLAUDE_CLI: "/nonexistent/claude",
          INFINITARY_CODEX_CLI: "/nonexistent/codex",
          INFINITARY_USER_DATA_DIR: userDataDir,
        },
        stdio: ["ignore", "pipe", "pipe"],
      },
    );
    child = spawned;

    let stdout = "";
    let stderr = "";
    const readyLine = await new Promise<string>((resolveReady, rejectReady) => {
      const timer = setTimeout(() => {
        rejectReady(
          new Error(`Daemon did not signal ready.\nstdout: ${stdout}\nstderr: ${stderr}`),
        );
      }, 20_000);
      spawned.stdout?.setEncoding("utf8").on("data", (chunk: string) => {
        stdout += chunk;
        const match = /^INFINITARY_HEADLESS_READY (.+)$/m.exec(stdout);
        if (match?.[1]) {
          clearTimeout(timer);
          resolveReady(match[1].trim());
        }
      });
      spawned.stderr?.setEncoding("utf8").on("data", (chunk: string) => {
        stderr += chunk;
      });
      spawned.once("exit", (code, signal) => {
        clearTimeout(timer);
        rejectReady(
          new Error(
            `Daemon exited early (code=${code}, signal=${signal}).\nstdout: ${stdout}\nstderr: ${stderr}`,
          ),
        );
      });
    });

    expect(readyLine).toMatch(/^127\.0\.0\.1:\d+$/);

    const doorDir = join(userDataDir, "local-door");
    expect(statSync(doorDir).mode & 0o777).toBe(0o700);
    for (const file of ["address", "pin", "key", "run"]) {
      expect(statSync(join(doorDir, file)).mode & 0o777).toBe(0o600);
    }

    const door = readLocalDoor(doorDir);
    expect(door).not.toBeNull();
    expect(door?.address).toBe(readyLine);
    expect(door?.run?.pid).toBe(spawned.pid);

    const lockFile = join(userDataDir, "running.lock");
    expect(existsSync(lockFile)).toBe(true);
    expect(Number(readFileSync(lockFile, "utf8").trim())).toBe(spawned.pid);

    const exitPromise = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
      (resolveExit) => {
        spawned.once("exit", (code, signal) => resolveExit({ code, signal }));
      },
    );
    spawned.kill("SIGTERM");
    const exited = await exitPromise;
    expect(exited).toEqual({ code: 0, signal: null });
    expect(existsSync(doorDir)).toBe(false);
    expect(existsSync(lockFile)).toBe(false);
  });

  it("preserves null (ENOENT), undefined (transient failure), and bigint device across headless disk discovery IPC", async () => {
    const root = scratchDir("infinitary-headless-disk-");
    const missing = join(root, "does-not-exist");
    const loopA = join(root, "loop-a");
    const loopB = join(root, "loop-b");
    symlinkSync(loopB, loopA);
    symlinkSync(loopA, loopB);

    const rawDiscover = createHeadlessDiskDiscovery(diskVolumeProcessPath);
    const inFlight = new Set<Promise<unknown>>();
    const discover: typeof rawDiscover = (targetPath) => {
      const pending = rawDiscover(targetPath).finally(() => {
        inFlight.delete(pending);
      });
      inFlight.add(pending);
      return pending;
    };
    const readSettled = async (
      reader: DiskVolumeReader,
      entries: Parameters<DiskVolumeReader["read"]>[0],
      ready: (result: Awaited<ReturnType<DiskVolumeReader["read"]>>) => boolean,
    ) => {
      // Cold Node forks can exceed DiskVolumeReader's 150ms per-tick budget under parallel test load;
      // settle in-flight probes and re-read just like periodic DiskWatch ticks do in production.
      let result = await reader.read(entries);
      for (let attempt = 1; !ready(result) && attempt < 5; attempt += 1) {
        await Promise.allSettled([...inFlight]);
        result = await reader.read(entries);
      }
      return result;
    };

    try {
      const existingReading = await discover(root);
      expect(existingReading).toBeTruthy();
      expect(typeof existingReading?.device).toBe("bigint");
      expect(await discover(missing)).toBeNull();
      expect(await discover(loopA)).toBeUndefined();

      const reader = new DiskVolumeReader(discover);
      const cleanRead = await readSettled(
        reader,
        [
          { path: root, location: { kind: "app-data" } },
          { path: missing, location: { kind: "work-area" } },
        ],
        (result) => !result.incomplete,
      );
      expect(cleanRead.incomplete).toBe(false);
      expect(cleanRead.volumes).toHaveLength(1);
      expect(typeof cleanRead.volumes[0]?.device).toBe("bigint");

      const transientRead = await readSettled(
        reader,
        [
          { path: root, location: { kind: "app-data" } },
          { path: loopA, location: { kind: "work-area" } },
        ],
        (result) => result.volumes.length > 0,
      );
      expect(transientRead.incomplete).toBe(true);
      expect(transientRead.volumes).toHaveLength(1);
    } finally {
      await Promise.allSettled([...inFlight]);
    }
  });

  it("cleans up running.lock on mid-boot SIGTERM and exits cleanly without stack trace on lock contention", async () => {
    const root = scratchDir("infinitary-headless-midboot-");
    const userDataDir = join(root, "user-data");
    const homeDir = join(root, "home");
    const lockFile = join(userDataDir, "running.lock");

    const spawned = spawn(
      process.execPath,
      [daemonMainPath, "--user-data-dir", userDataDir, "--isolated"],
      {
        cwd: REPO_ROOT,
        env: {
          ...process.env,
          HOME: homeDir,
          PI_OFFLINE: "1",
          INFINITARY_CLAUDE_CLI: "/nonexistent/claude",
          INFINITARY_CODEX_CLI: "/nonexistent/codex",
          INFINITARY_USER_DATA_DIR: userDataDir,
        },
        stdio: ["ignore", "pipe", "pipe"],
      },
    );
    child = spawned;

    const exitPromise = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
      (resolveExit) => {
        spawned.once("exit", (code, signal) => resolveExit({ code, signal }));
      },
    );

    const deadline = Date.now() + 10_000;
    while (!existsSync(lockFile)) {
      if (Date.now() > deadline) throw new Error("Timed out waiting for running.lock");
      await new Promise((resolveWait) => setTimeout(resolveWait, 10));
    }
    spawned.kill("SIGTERM");

    const exited = await exitPromise;
    child = undefined;
    expect(exited).toEqual({ code: 0, signal: null });
    expect(existsSync(lockFile)).toBe(false);
    expect(existsSync(join(userDataDir, "local-door"))).toBe(false);

    // Also verify daemon.ts exits with code 1 and prints a concise error (no stack trace) on bad args.
    const cliRun = await new Promise<{ code: number | null; stderr: string }>((resolveCli) => {
      const cliChild = spawn(
        process.execPath,
        [join(REPO_ROOT, "src/headless/daemon.ts"), "--user-data-dir"],
        { cwd: REPO_ROOT, env: process.env, stdio: ["ignore", "pipe", "pipe"] },
      );
      let stderr = "";
      cliChild.stderr?.setEncoding("utf8").on("data", (chunk: string) => {
        stderr += chunk;
      });
      cliChild.once("exit", (code) => resolveCli({ code, stderr }));
    });
    expect(cliRun.code).toBe(1);
    expect(cliRun.stderr.trim()).toBe("--user-data-dir requires a value");
  });

  it("makes concurrent daemon.stop() calls single-flight so all callers await full teardown", async () => {
    const root = scratchDir("infinitary-headless-concurrent-stop-");
    const userDataDir = join(root, "user-data");
    const tempDir = join(root, "tmp");
    mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
    mkdirSync(tempDir, { recursive: true, mode: 0o700 });

    hasSavedPiOffline = true;
    savedPiOffline = process.env.PI_OFFLINE;
    process.env.PI_OFFLINE = "1";

    const daemon = await startHeadlessDaemon({
      userDataDir,
      appDir: REPO_ROOT,
      headlessDir: OUT_DIR,
      resourcesDir: join(REPO_ROOT, "resources"),
      temporaryDir: tempDir,
      isolated: true,
      disableBrowser: true,
    });
    runningDaemon = daemon;

    const lockFile = join(userDataDir, "running.lock");
    const doorDir = join(userDataDir, "local-door");
    expect(existsSync(lockFile)).toBe(true);
    expect(existsSync(doorDir)).toBe(true);

    let firstCleaned = false;
    let secondCleaned = false;
    const stopA = daemon.stop().then(() => {
      firstCleaned = !existsSync(lockFile) && !existsSync(doorDir);
    });
    const stopB = daemon.stop().then(() => {
      secondCleaned = !existsSync(lockFile) && !existsSync(doorDir);
    });
    await Promise.all([stopA, stopB]);
    runningDaemon = undefined;

    expect(firstCleaned).toBe(true);
    expect(secondCleaned).toBe(true);
  });

  it.runIf(process.platform !== "win32")(
    "removes SIGINT and SIGTERM listeners when runCli rejects across repeated in-process calls",
    async () => {
      const beforeSigint = process.listenerCount("SIGINT");
      const beforeSigterm = process.listenerCount("SIGTERM");

      await expect(runCli(["--user-data-dir"])).rejects.toThrow(/requires a value/i);

      for (let attempt = 0; attempt < 3; attempt += 1) {
        const root = scratchDir(`infinitary-runcli-cleanup-${attempt}-`);
        const userDataDir = join(root, "user-data");
        mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
        // Symlink a live SingletonLock PID so startHeadlessDaemon rejects cleanly without starting Core.
        symlinkSync(`localhost-${process.pid}`, join(userDataDir, "SingletonLock"));
        await expect(runCli(["--user-data-dir", userDataDir, "--isolated"])).rejects.toThrow(
          /already works from this folder/i,
        );
      }

      expect(process.listenerCount("SIGINT")).toBe(beforeSigint);
      expect(process.listenerCount("SIGTERM")).toBe(beforeSigterm);
    },
  );
});
