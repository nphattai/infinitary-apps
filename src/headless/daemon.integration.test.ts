import { spawn } from "node:child_process";
import { existsSync, readFileSync, statSync, symlinkSync } from "node:fs";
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
import { createHeadlessDiskDiscovery } from "./headlessHost";

vi.setConfig({ testTimeout: 30_000 });

const REPO_ROOT = resolve(import.meta.dirname, "../..");
const OUT_DIR = join(REPO_ROOT, "out/headless");

let daemonMainPath = "";
let diskVolumeProcessPath = "";
let child: ReturnType<typeof spawn> | undefined;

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

    const discover = createHeadlessDiskDiscovery(diskVolumeProcessPath);
    const existingReading = await discover(root);
    expect(existingReading).toBeTruthy();
    expect(typeof existingReading?.device).toBe("bigint");
    expect(await discover(missing)).toBeNull();
    expect(await discover(loopA)).toBeUndefined();

    const reader = new DiskVolumeReader(discover);
    const cleanRead = await reader.read([
      { path: root, location: { kind: "app-data" } },
      { path: missing, location: { kind: "work-area" } },
    ]);
    expect(cleanRead.incomplete).toBe(false);
    expect(cleanRead.volumes).toHaveLength(1);
    expect(typeof cleanRead.volumes[0]?.device).toBe("bigint");

    const transientRead = await reader.read([
      { path: root, location: { kind: "app-data" } },
      { path: loopA, location: { kind: "work-area" } },
    ]);
    expect(transientRead.incomplete).toBe(true);
    expect(transientRead.volumes).toHaveLength(1);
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
});
