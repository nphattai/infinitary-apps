import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  type BuiltHeadlessEntries,
  buildHeadless,
  headlessBuildReady,
  headlessEntryPaths,
} from "../../../scripts/build-headless";
import { scratchDir } from "../../helpers/scratchDirs";
import { type LocalDoorInfo, readLocalDoorOpaque } from "./localDoorClient";

const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = resolve(HERE, "../../..");
export const HEADLESS_OUT_DIR = join(REPO_ROOT, "out/headless");
export const DAEMON_SOURCE_ENTRY = join(REPO_ROOT, "src/headless/daemon.ts");

export type IsolatedDaemonPaths = {
  root: string;
  userDataDir: string;
  homeDir: string;
  tmpDir: string;
  quotaDir: string;
  readyFile: string;
  localDoorDir: string;
  lockFile: string;
  dbFile: string;
};

export type DaemonExit = {
  code: number | null;
  signal: NodeJS.Signals | null;
  stdout: string;
  stderr: string;
};

export type SpawnedDaemon = {
  readonly pid: number;
  readonly paths: IsolatedDaemonPaths;
  readonly readyAddress?: string;
  readonly localDoor?: LocalDoorInfo;
  readonly stdout: () => string;
  readonly stderr: () => string;
  readonly exited: () => boolean;
  waitForExit: (timeoutMs?: number) => Promise<DaemonExit>;
  stop: (signal?: NodeJS.Signals, timeoutMs?: number) => Promise<DaemonExit>;
};

export type SpawnDaemonOptions = {
  entrypoint?: "source" | "built";
  paths?: IsolatedDaemonPaths;
  args?: readonly string[];
  omitDefaultUserDataFlag?: boolean;
  isolatedFlag?: boolean;
  readyFileFlag?: boolean;
  /** Override `INFINITARY_TASK_BROWSER_HOSTS` (`null` unsets it so real DNS/loopback applies). */
  taskBrowserHosts?: Record<string, string[]> | null;
  env?: Record<string, string | undefined>;
  waitFor?: "stdout" | "key" | "ready-file" | "lock" | "none";
  timeoutMs?: number;
};

const activeDaemons = new Set<SpawnedDaemon>();
let headlessBuildPromise: Promise<BuiltHeadlessEntries> | undefined;

export async function ensureHeadlessBuilt(force = false): Promise<BuiltHeadlessEntries> {
  if (!force && headlessBuildReady(HEADLESS_OUT_DIR)) {
    return headlessEntryPaths(HEADLESS_OUT_DIR);
  }
  if (!force && headlessBuildPromise) {
    return headlessBuildPromise;
  }
  const run = buildHeadless({ root: REPO_ROOT, outDir: HEADLESS_OUT_DIR, silent: true });
  if (!force) {
    headlessBuildPromise = run;
  }
  try {
    return await run;
  } catch (error) {
    if (!force) headlessBuildPromise = undefined;
    throw error;
  }
}

export function createIsolatedDaemonPaths(prefix = "infinitary-hybrid-e2e-"): IsolatedDaemonPaths {
  const root = scratchDir(prefix);
  const userDataDir = join(root, "user-data");
  const homeDir = join(root, "home");
  const tmpDir = join(root, "tmp");
  const quotaDir = join(root, "quota");
  mkdirSync(userDataDir, { recursive: true, mode: 0o700 });
  mkdirSync(homeDir, { recursive: true, mode: 0o700 });
  mkdirSync(tmpDir, { recursive: true, mode: 0o700 });
  mkdirSync(quotaDir, { recursive: true, mode: 0o700 });
  writeFileSync(join(quotaDir, "snapshot.json"), "{}\n", { mode: 0o600 });
  return {
    root,
    userDataDir,
    homeDir,
    tmpDir,
    quotaDir,
    readyFile: join(root, "ready.json"),
    localDoorDir: join(userDataDir, "local-door"),
    lockFile: join(userDataDir, "running.lock"),
    dbFile: join(userDataDir, "firstmate.db"),
  };
}

export function hermeticDaemonEnv(
  paths: IsolatedDaemonPaths,
  overrides: Record<string, string | undefined> = {},
): NodeJS.ProcessEnv {
  const base: NodeJS.ProcessEnv = { ...process.env };
  // Never leak runner-level userData overrides from an outer shell unless explicitly overridden.
  for (const key of Object.keys(base)) {
    if (key.endsWith("_USER_DATA_DIR")) {
      delete base[key];
    }
  }
  delete base.ELECTRON_RUN_AS_NODE;

  const env: NodeJS.ProcessEnv = {
    ...base,
    HOME: paths.homeDir,
    CFFIXED_USER_HOME: paths.homeDir,
    TMPDIR: paths.tmpDir,
    XDG_CONFIG_HOME: join(paths.homeDir, ".config"),
    XDG_CACHE_HOME: join(paths.homeDir, ".cache"),
    XDG_DATA_HOME: join(paths.homeDir, ".local", "share"),
    PI_OFFLINE: "1",
    INFINITARY_CLAUDE_CLI: join(paths.root, "no-claude"),
    INFINITARY_CODEX_CLI: join(paths.root, "no-codex"),
    INFINITARY_QUOTA_FIXTURE_DIR: paths.quotaDir,
    INFINITARY_STARTERS_URL: "http://127.0.0.1:9/infinitary-starters.json",
    INFINITARY_GROK_KEY_URL: "http://127.0.0.1:9/v1/api-key",
    INFINITARY_CLAUDE_USAGE_URL: "http://127.0.0.1:9/api/oauth/usage",
    INFINITARY_OPENCODE_GO_USAGE_URL: "http://127.0.0.1:9/inference/go/v1/usage",
    INFINITARY_OPENCODE_GO_DECISIONS_BASE_URL: "http://127.0.0.1:9/inference/go/systemone/v1",
    INFINITARY_TASK_BROWSER_HOSTS: "{}",
    INFINITARY_WEB_READ_HOSTS: "{}",
    INFINITARY_DNS_SD: join(paths.root, "no-dns-sd"),
    INFINITARY_PRIVACY_LOG: "/usr/bin/true",
    INFINITARY_MEMORY_PRESSURE: "normal",
    INFINITARY_GITHUB_CLI: "none",
    INFINITARY_LANGUAGE: "en",
    INFINITARY_RUN_START_ENTRY: join(paths.userDataDir, "no-start-entry"),
  };

  for (const [key, value] of Object.entries(overrides)) {
    if (value === undefined) {
      delete env[key];
    } else {
      env[key] = value;
    }
  }
  return env;
}

export async function waitUntil(
  predicate: () => boolean,
  timeoutMs: number,
  description: string,
  intervalMs = 20,
): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() <= deadline) {
    if (predicate()) return;
    await new Promise((resolveWait) => setTimeout(resolveWait, intervalMs));
  }
  throw new Error(`Timed out after ${timeoutMs}ms waiting for ${description}`);
}

export async function waitForLocalDoorKey(
  doorDir: string,
  timeoutMs = 20_000,
): Promise<LocalDoorInfo> {
  let door: LocalDoorInfo | null = null;
  await waitUntil(
    () => {
      door = readLocalDoorOpaque(doorDir);
      return door !== null;
    },
    timeoutMs,
    `local-door/key at ${doorDir}`,
  );
  if (!door) {
    throw new Error(`local-door/key not available at ${doorDir}`);
  }
  return door;
}

export async function spawnHeadlessDaemon(
  options: SpawnDaemonOptions = {},
): Promise<SpawnedDaemon> {
  const entrypoint = options.entrypoint ?? "built";
  const entries = await ensureHeadlessBuilt();
  const entryPath = entrypoint === "source" ? DAEMON_SOURCE_ENTRY : entries.daemonMain;
  const paths = options.paths ?? createIsolatedDaemonPaths();
  const timeoutMs = options.timeoutMs ?? 20_000;
  const waitFor = options.waitFor ?? "stdout";

  const cliArgs: string[] = [];
  if (!options.omitDefaultUserDataFlag) {
    cliArgs.push("--user-data-dir", paths.userDataDir);
  }
  if (options.isolatedFlag ?? true) {
    cliArgs.push("--isolated");
  }
  if (options.readyFileFlag) {
    cliArgs.push("--ready-file", paths.readyFile);
  }
  if (options.args) {
    cliArgs.push(...options.args);
  }

  const envOverrides: Record<string, string | undefined> = { ...options.env };
  if (options.taskBrowserHosts === null) {
    envOverrides.INFINITARY_TASK_BROWSER_HOSTS = undefined;
  } else if (options.taskBrowserHosts !== undefined) {
    envOverrides.INFINITARY_TASK_BROWSER_HOSTS = JSON.stringify(options.taskBrowserHosts);
  }

  const child: ChildProcess = spawn(process.execPath, [entryPath, ...cliArgs], {
    cwd: REPO_ROOT,
    env: hermeticDaemonEnv(paths, envOverrides),
    stdio: ["ignore", "pipe", "pipe"],
  });

  if (!child.pid) {
    throw new Error("Failed to spawn headless daemon process.");
  }

  let stdout = "";
  let stderr = "";
  let exitResult: DaemonExit | undefined;

  child.stdout?.setEncoding("utf8").on("data", (chunk: string) => {
    stdout += chunk;
  });
  child.stderr?.setEncoding("utf8").on("data", (chunk: string) => {
    stderr += chunk;
  });

  const exitPromise = new Promise<DaemonExit>((resolveExit) => {
    child.once("exit", (code, signal) => {
      exitResult = { code, signal, stdout, stderr };
      activeDaemons.delete(handle);
      resolveExit(exitResult);
    });
  });

  const waitForExit = async (waitMs = 10_000): Promise<DaemonExit> => {
    if (exitResult) return exitResult;
    return await Promise.race([
      exitPromise,
      new Promise<never>((_, rejectWait) => {
        const timer = setTimeout(() => {
          rejectWait(
            new Error(
              `Timed out waiting ${waitMs}ms for daemon pid=${child.pid} to exit.\nstdout: ${stdout}\nstderr: ${stderr}`,
            ),
          );
        }, waitMs);
        timer.unref();
      }),
    ]);
  };

  const stop = async (signal: NodeJS.Signals = "SIGTERM", waitMs = 10_000): Promise<DaemonExit> => {
    if (exitResult) return exitResult;
    if (child.exitCode === null && child.signalCode === null) {
      child.kill(signal);
    }
    try {
      return await waitForExit(waitMs);
    } catch {
      if (child.exitCode === null && child.signalCode === null) {
        child.kill("SIGKILL");
      }
      return await waitForExit(5_000);
    }
  };

  const handle: SpawnedDaemon = {
    pid: child.pid,
    paths,
    stdout: () => stdout,
    stderr: () => stderr,
    exited: () => exitResult !== undefined,
    waitForExit,
    stop,
  };
  activeDaemons.add(handle);

  if (waitFor === "none") {
    return handle;
  }

  let readyAddress: string | undefined;
  let localDoor: LocalDoorInfo | undefined;

  try {
    await new Promise<void>((resolveReady, rejectReady) => {
      const timer = setTimeout(() => {
        clearInterval(poll);
        rejectReady(
          new Error(
            `Daemon pid=${child.pid} did not satisfy waitFor=${waitFor} within ${timeoutMs}ms.\nstdout: ${stdout}\nstderr: ${stderr}`,
          ),
        );
      }, timeoutMs);

      const finish = () => {
        clearTimeout(timer);
        clearInterval(poll);
        resolveReady();
      };

      const check = () => {
        if (exitResult) {
          clearTimeout(timer);
          clearInterval(poll);
          rejectReady(
            new Error(
              `Daemon exited early (code=${exitResult.code}, signal=${exitResult.signal}) while waiting for ${waitFor}.\nstdout: ${stdout}\nstderr: ${stderr}`,
            ),
          );
          return;
        }
        if (waitFor === "stdout") {
          const match = /^INFINITARY_HEADLESS_READY (.+)$/m.exec(stdout);
          if (match?.[1]) {
            readyAddress = match[1].trim();
            localDoor = readLocalDoorOpaque(paths.localDoorDir) ?? undefined;
            finish();
          }
          return;
        }
        if (waitFor === "key") {
          const door = readLocalDoorOpaque(paths.localDoorDir);
          if (door) {
            localDoor = door;
            readyAddress = door.address;
            finish();
          }
          return;
        }
        if (waitFor === "ready-file") {
          if (existsSync(paths.readyFile)) {
            try {
              const parsed = JSON.parse(readFileSync(paths.readyFile, "utf8")) as {
                address?: string;
              };
              if (typeof parsed.address === "string" && parsed.address.length > 0) {
                readyAddress = parsed.address;
                localDoor = readLocalDoorOpaque(paths.localDoorDir) ?? undefined;
                finish();
              }
            } catch {
              // Wait for atomic rename to complete.
            }
          }
          return;
        }
        if (waitFor === "lock") {
          if (existsSync(paths.lockFile)) {
            finish();
          }
        }
      };

      const poll = setInterval(check, 15);
      child.stdout?.on("data", check);
      child.once("exit", check);
      check();
    });
  } catch (error) {
    await stop("SIGKILL").catch(() => undefined);
    throw error;
  }

  return {
    ...handle,
    ...(readyAddress !== undefined ? { readyAddress } : {}),
    ...(localDoor !== undefined ? { localDoor } : {}),
  };
}

export async function reapAllDaemons(): Promise<void> {
  const list = [...activeDaemons];
  await Promise.all(list.map((daemon) => daemon.stop("SIGKILL").catch(() => undefined)));
  activeDaemons.clear();
}
