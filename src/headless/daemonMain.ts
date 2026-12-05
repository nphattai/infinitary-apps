import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { openCommandDoor } from "@core/axi/commandDoor";
import { startConnection } from "@core/connection/connection";
import { type LocalDoorAddress, readLocalDoor } from "@core/connection/localDoor";
import { ownComputerName } from "@core/devices/computerName";
import { FolderBusyError, lockFolder, processAlive } from "@core/helper/lock";
import { captureLoginPath } from "@core/hostEnv";
import { type Core, startCore } from "@core/index";
import { hostPlatform } from "@core/platform";
import { keepDataFolderPrivate } from "@core/storage/ownerOnly";
import { settingFrom } from "@shared/envSettings";
import { setComputerLocale } from "@shared/i18n/current";
import { readableLocale } from "@shared/i18n/languages";
import { languageOverride, startLanguage } from "@shared/i18n/start";
import type { BuildFlavor } from "@shared/userDataFolders";
import { lockHolder } from "../main/runCommand";
import { chooseUserDataDir, folderSpellingFor, readPackageJsonAt } from "../main/userDataDir";
import { NO_CLIPBOARD } from "./browser/headlessClipboard";
import { createHeadlessProbes } from "./browser/headlessProbes";
import { createHeadlessTaskBrowser } from "./browser/taskBrowserSidecar";
import { createHeadlessHost } from "./headlessHost";

export type DaemonOptions = {
  userDataDir?: string;
  resourcesDir?: string;
  appDir?: string;
  headlessDir?: string;
  isolated?: boolean;
  startedByCommand?: boolean;
  readyFile?: string;
  temporaryDir?: string;
  disableOpenExternal?: boolean;
  disableBrowser?: boolean;
  signal?: AbortSignal;
};

export type RunningDaemon = {
  readonly userDataDir: string;
  readonly core: Core;
  readonly localDoor: LocalDoorAddress;
  stop: () => Promise<void>;
};

export function parseDaemonArgs(argv: readonly string[]): DaemonOptions {
  const options: DaemonOptions = {};
  const takeValue = (flag: string, index: number): [string, number] => {
    const arg = argv[index] ?? "";
    const eq = arg.indexOf("=");
    if (eq >= 0) return [arg.slice(eq + 1), index];
    const next = argv[index + 1];
    if (!next || next.startsWith("--")) {
      throw new Error(`${flag} requires a value`);
    }
    return [next, index + 1];
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i] ?? "";
    if (arg === "--isolated") {
      options.isolated = true;
    } else if (arg === "--started-by-command") {
      options.startedByCommand = true;
    } else if (arg === "--user-data-dir" || arg.startsWith("--user-data-dir=")) {
      const [value, nextIndex] = takeValue("--user-data-dir", i);
      options.userDataDir = value;
      i = nextIndex;
    } else if (arg === "--resources-dir" || arg.startsWith("--resources-dir=")) {
      const [value, nextIndex] = takeValue("--resources-dir", i);
      options.resourcesDir = value;
      i = nextIndex;
    } else if (arg === "--app-dir" || arg.startsWith("--app-dir=")) {
      const [value, nextIndex] = takeValue("--app-dir", i);
      options.appDir = value;
      i = nextIndex;
    } else if (arg === "--headless-dir" || arg.startsWith("--headless-dir=")) {
      const [value, nextIndex] = takeValue("--headless-dir", i);
      options.headlessDir = value;
      i = nextIndex;
    } else if (arg === "--ready-file" || arg.startsWith("--ready-file=")) {
      const [value, nextIndex] = takeValue("--ready-file", i);
      options.readyFile = value;
      i = nextIndex;
    }
  }
  return options;
}

function defaultAppDataDir(platform: NodeJS.Platform = hostPlatform()): string {
  const home = homedir();
  if (platform === "darwin") return join(home, "Library", "Application Support");
  if (platform === "win32") return process.env.APPDATA || join(home, "AppData", "Roaming");
  return process.env.XDG_CONFIG_HOME || join(home, ".config");
}

function defaultHeadlessPaths(): { appDir: string; headlessDir: string } {
  const here = import.meta.dirname;
  if (existsSync(join(here, "sqlProcess.mjs"))) {
    return { appDir: resolve(here, "../.."), headlessDir: here };
  }
  if (basename(here) === "chunks" && existsSync(join(here, "..", "sqlProcess.mjs"))) {
    const headlessDir = resolve(here, "..");
    return { appDir: resolve(headlessDir, "../.."), headlessDir };
  }
  const appDir = resolve(here, "../..");
  return { appDir, headlessDir: join(appDir, "out/headless") };
}

function readAppVersion(appDir: string): string {
  try {
    const pkg = JSON.parse(readFileSync(join(appDir, "package.json"), "utf8")) as {
      version?: unknown;
    };
    return typeof pkg.version === "string" ? pkg.version : "0.0.0";
  } catch {
    return "0.0.0";
  }
}

function preferredSystemLanguages(): string[] {
  const envLang = process.env.LC_ALL || process.env.LC_MESSAGES || process.env.LANG || undefined;
  const fromEnv = envLang?.split(".")[0]?.replace("_", "-");
  const intlLocale = Intl.DateTimeFormat().resolvedOptions().locale;
  return [fromEnv, intlLocale].filter(
    (tag): tag is string => Boolean(tag) && tag !== "C" && tag !== "POSIX",
  );
}

function writeReadyFile(path: string, payload: Record<string, unknown>): void {
  mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const pending = `${path}.${process.pid}.tmp`;
  try {
    writeFileSync(pending, `${JSON.stringify(payload)}\n`, { mode: 0o600 });
    renameSync(pending, path);
  } finally {
    rmSync(pending, { force: true });
  }
}

export async function startHeadlessDaemon(options: DaemonOptions = {}): Promise<RunningDaemon> {
  const defaults = defaultHeadlessPaths();
  const appDir = resolve(options.appDir ?? defaults.appDir);
  const headlessDir = resolve(options.headlessDir ?? defaults.headlessDir);
  const resourcesDir = resolve(options.resourcesDir ?? join(appDir, "resources"));

  const envUserDataDir = settingFrom(process.env, "USER_DATA_DIR")?.trim();
  const explicitUserData = options.userDataDir?.trim() || envUserDataDir;
  let userDataDir: string;
  let isolated: boolean;
  let flavor: BuildFlavor;

  if (explicitUserData) {
    userDataDir = resolve(explicitUserData);
    isolated = options.isolated ?? true;
    flavor = isolated ? "dev" : "release";
  } else {
    const choice = chooseUserDataDir({
      packaged: false,
      env: process.env,
      hasUserDataDirSwitch: false,
      appData: defaultAppDataDir(),
      readAppPackageJson: readPackageJsonAt(appDir),
      spelling: folderSpellingFor({ packaged: false, env: process.env }),
    });
    if (choice.kind !== "flavor") {
      throw new Error("Could not resolve default headless userDataDir.");
    }
    userDataDir = choice.dir;
    isolated = options.isolated ?? false;
    flavor = choice.flavor;
  }

  const electronHolder = lockHolder(userDataDir);
  if (electronHolder && processAlive(electronHolder)) {
    throw new FolderBusyError(electronHolder);
  }

  const abortIfSignaled = (): void => {
    if (options.signal?.aborted) {
      throw new Error("Daemon startup aborted.");
    }
  };
  abortIfSignaled();

  const releaseLock = lockFolder(userDataDir);
  let browserSidecar: ReturnType<typeof createHeadlessTaskBrowser> | undefined;
  let probes: ReturnType<typeof createHeadlessProbes> | undefined;
  let core: Core | undefined;
  let commandDoor: ReturnType<typeof openCommandDoor> | undefined;
  let connection: ReturnType<typeof startConnection> | undefined;
  let unreach: (() => void) | undefined;
  let unfollow: (() => void) | undefined;
  let stopFarewells: (() => void) | undefined;
  let stopConnections: (() => Promise<void>) | undefined;
  let computerNameReady: Promise<void> | undefined;
  let cleanupPromise: Promise<void> | undefined;

  const cleanup = (): Promise<void> => {
    if (cleanupPromise) return cleanupPromise;
    cleanupPromise = (async () => {
      const errors: unknown[] = [];
      const runStep = async (step: () => unknown): Promise<void> => {
        try {
          await step();
        } catch (error) {
          errors.push(error);
        }
      };
      await runStep(() => commandDoor?.close());
      await runStep(() => connection?.close());
      await runStep(() => unreach?.());
      await runStep(() => unfollow?.());
      await runStep(() => stopFarewells?.());
      await runStep(() => stopConnections?.());
      await runStep(() => core?.dispose());
      await runStep(() => browserSidecar?.stop());
      await runStep(() => probes?.stop());
      await runStep(() => releaseLock());
      await runStep(() => computerNameReady);
      if (errors.length > 0) throw errors[0];
    })();
    return cleanupPromise;
  };

  try {
    captureLoginPath();
    const tempRoot = options.temporaryDir ?? tmpdir();
    const privacy = await keepDataFolderPrivate({
      platform: hostPlatform(),
      dataDir: userDataDir,
      env: process.env,
      tempDir: tempRoot,
    });
    if (privacy.refused) {
      throw new Error(`Refused unsafe data folder ${privacy.refused.path}: ${privacy.refused.why}`);
    }
    abortIfSignaled();

    const preferred = preferredSystemLanguages();
    const computerLanguage = startLanguage(preferred, languageOverride(process.env, false));
    setComputerLocale(readableLocale(preferred[0]));

    if (!options.disableBrowser) {
      browserSidecar = createHeadlessTaskBrowser({
        userDataDir,
        tempDir: privacy.temp ?? tempRoot,
        ...(isolated ? { clipboard: NO_CLIPBOARD } : {}),
      });
      probes = createHeadlessProbes();
    }

    const entry = (name: string): string | undefined => {
      const path = join(headlessDir, name);
      return existsSync(path) ? path : undefined;
    };

    const host = createHeadlessHost({
      version: readAppVersion(appDir),
      userDataDir,
      appDir,
      resourcesDir,
      packaged: false,
      isolated,
      flavor,
      sourceOnOwnData: !isolated,
      temporaryDir: privacy.temp ?? tempRoot,
      disableOpenExternal: options.disableOpenExternal ?? isolated,
      ...(browserSidecar ? { browser: browserSidecar.browser } : {}),
      ...(probes ? { mediaProbe: probes.mediaProbe, typefaceProbe: probes.typefaceProbe } : {}),
      keychainProcessPath: entry("keychainProcessMain.mjs"),
      sqlProcessPath: entry("sqlProcess.mjs"),
      diskVolumeProcessPath: entry("diskVolumeProcess.mjs"),
      recordProcessPath: entry("recordProcess.mjs"),
      axiProcessPath: entry("axiProcess.mjs"),
      programProcessPath: entry("programProcess.mjs"),
      panelProcessPath: entry("panelProcess.mjs"),
      setAsideProcessPath: entry("setAsideProcess.mjs"),
    });

    const startedCore = await startCore(host, {
      startedByCommand: options.startedByCommand ?? false,
      computerLanguage,
    });
    core = startedCore;
    abortIfSignaled();

    let nameNow: string | undefined;
    computerNameReady = ownComputerName({ packaged: false, env: process.env }).then(
      (name) => {
        nameNow = name;
      },
      () => undefined,
    );

    const startedAt = new Date().toISOString();
    commandDoor = openCommandDoor(startedCore);
    connection = startConnection({
      dispatch: startedCore.dispatch,
      events: startedCore.events,
      devices: startedCore.services.resetFarewells.answering(startedCore.services.devices),
      localDoor: startedCore.paths.localDoorDir,
      localDoorRun: { pid: process.pid, startedAt },
      address: () => startedCore.services.devices.listenHosts(),
      port: startedCore.services.devices.port,
      name: () => nameNow,
      app: () => startedCore.services.appBundle(),
      build: (system, chip, kind) => startedCore.services.farBuild(system, chip, kind),
      source: () => startedCore.services.homeSource(),
      ...(commandDoor ? { command: commandDoor.serve } : {}),
    });

    unreach = startedCore.services.workDevices.attach(connection);
    unfollow = startedCore.services.devices.followNetwork();
    stopConnections = startedCore.services.sshConnections.start();
    stopFarewells = startedCore.services.resetFarewells.start();

    await Promise.all([connection.settled(), computerNameReady]);
    abortIfSignaled();
    const localDoor = readLocalDoor(startedCore.paths.localDoorDir);
    if (!localDoor) {
      throw new Error("Local door did not open.");
    }

    if (options.readyFile) {
      writeReadyFile(options.readyFile, {
        address: localDoor.address,
        pid: process.pid,
        startedAt,
        localDoorDir: startedCore.paths.localDoorDir,
      });
    }

    return {
      userDataDir,
      core: startedCore,
      localDoor,
      stop: cleanup,
    };
  } catch (error) {
    await cleanup().catch(() => undefined);
    throw error;
  }
}

export async function runCli(argv: readonly string[] = process.argv.slice(2)): Promise<void> {
  const options = parseDaemonArgs(argv);
  const controller = new AbortController();
  let shuttingDown: Promise<void> | undefined;
  let signalReceived = false;
  let keepSignalListeners = false;

  const removeSignalListeners = (): void => {
    process.off("SIGINT", onSignal);
    process.off("SIGTERM", onSignal);
  };

  const shutdown = (): Promise<void> => {
    signalReceived = true;
    removeSignalListeners();
    controller.abort();
    shuttingDown ??= startPromise
      .then(
        (started) => started.stop(),
        () => undefined,
      )
      .then(
        () => {
          process.exit(0);
        },
        (error) => {
          console.error(error instanceof Error ? error.message : String(error));
          process.exit(1);
        },
      );
    return shuttingDown;
  };

  const onSignal = (): void => {
    void shutdown();
  };
  process.on("SIGINT", onSignal);
  process.on("SIGTERM", onSignal);

  const startPromise = startHeadlessDaemon({ ...options, signal: controller.signal });

  try {
    let daemon: RunningDaemon;
    try {
      daemon = await startPromise;
    } catch (error) {
      if (signalReceived && shuttingDown) {
        await shuttingDown;
        return;
      }
      throw error;
    }

    if (signalReceived) {
      await (shuttingDown ?? daemon.stop());
      return;
    }

    process.stdout.write(`INFINITARY_HEADLESS_READY ${daemon.localDoor.address}\n`);
    keepSignalListeners = true;
  } finally {
    if (!keepSignalListeners) {
      removeSignalListeners();
    }
  }
}

const entryArg = process.argv[1] ? resolve(process.argv[1]) : "";
const selfPath = fileURLToPath(import.meta.url);
const isMain =
  Boolean(entryArg) &&
  (entryArg === selfPath ||
    (basename(dirname(selfPath)) === "chunks" &&
      entryArg === resolve(dirname(selfPath), "..", "daemonMain.mjs")));
if (isMain) {
  runCli().catch((error) => {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
  });
}
