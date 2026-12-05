import { execFile, fork } from "node:child_process";
import { tmpdir } from "node:os";
import { promisify } from "node:util";
import type { HostCapabilities, HostTaskBrowser } from "@core/host";
import { hostEnv } from "@core/hostEnv";
import type { MediaProbe, TypefaceProbe } from "@core/pi/cardImages";
import type { DiskDiscovery, PathReading } from "@core/placed/diskVolumes";
import { hostPlatform } from "@core/platform";
import { forkChildProcess } from "@core/sql/forkChildProcess";
import type { BuildFlavor } from "@shared/userDataFolders";
import { createDarwinSecretClipboard } from "../main/host/darwinSecretClipboard";
import { nativeApprover, nativeSecrets, nativeStandbyLock } from "../main/host/nativeSecrets";
import { memoryPressureStandIn } from "../main/host/resourceMemory";
import { readHeadlessResourceMemory } from "./headlessMemory";
import { createHeadlessKeychain, createNodeKeychainFile } from "./nodeKeychain";

const execFileAsync = promisify(execFile);
const DISCOVERY_TIME_LIMIT_MS = 2_000;

export type HeadlessHostOptions = {
  version: string;
  userDataDir: string;
  appDir: string;
  resourcesDir: string;
  packaged?: boolean;
  isolated: boolean;
  flavor?: BuildFlavor;
  sourceOnOwnData?: boolean;
  temporaryDir?: string;
  disableOpenExternal?: boolean;
  frameLib?: HostCapabilities["frameLib"];
  relaunch?: HostCapabilities["relaunch"];
  resetForController?: HostCapabilities["resetForController"];
  openOwnWindow?: HostCapabilities["openOwnWindow"];
  browser?: HostTaskBrowser;
  mediaProbe?: MediaProbe;
  typefaceProbe?: TypefaceProbe;
  keychainProcessPath?: string;
  sqlProcessPath?: string;
  diskVolumeProcessPath?: string;
  recordProcessPath?: string;
  axiProcessPath?: string;
  programProcessPath?: string;
  panelProcessPath?: string;
  setAsideProcessPath?: string;
};

/**
 * Node `fork` variant of `src/main/host/diskDiscovery.ts` using V8 structured
 * clone (`serialization: "advanced"`) so `PathReading.device` (`bigint`) crosses IPC.
 */
export function createHeadlessDiskDiscovery(entryPath: string): DiskDiscovery {
  return (path) =>
    new Promise((resolve) => {
      let probe: ReturnType<typeof fork>;
      try {
        probe = fork(entryPath, [], {
          execArgv: [],
          stdio: "ignore",
          env: hostEnv(),
          serialization: "advanced",
        });
      } catch {
        resolve(undefined);
        return;
      }
      let reading: PathReading;
      let expired = false;
      const timer = setTimeout(() => {
        expired = true;
        probe.kill("SIGKILL");
      }, DISCOVERY_TIME_LIMIT_MS);
      timer.unref();
      probe.once("message", (message: { reading: PathReading } | PathReading) => {
        reading =
          message !== null && typeof message === "object" && "reading" in message
            ? message.reading
            : (message as PathReading);
        probe.kill("SIGKILL");
      });
      probe.once("error", () => {
        clearTimeout(timer);
        resolve(undefined);
      });
      probe.once("exit", () => {
        clearTimeout(timer);
        resolve(expired ? undefined : reading);
      });
      probe.once("spawn", () => {
        if (probe.connected) probe.send(path);
      });
    });
}

async function openExternalWithSystem(url: string): Promise<void> {
  const platform = hostPlatform();
  if (platform === "darwin") {
    await execFileAsync("/usr/bin/open", [url], { env: hostEnv() });
  } else if (platform === "linux") {
    await execFileAsync("xdg-open", [url], { env: hostEnv() });
  }
}

function headlessSecrets(options: HeadlessHostOptions): HostCapabilities["secrets"] {
  if (options.isolated || hostPlatform() !== "darwin" || !options.keychainProcessPath) {
    return undefined;
  }
  const flavor = options.flavor ?? "dev";
  const choice = { kind: "flavor" as const, flavor, dir: options.userDataDir };
  const ownSecrets = nativeSecrets({
    platform: "darwin",
    choice,
    keychainFile: createNodeKeychainFile(options.keychainProcessPath),
  });
  if (!ownSecrets) return undefined;
  const standbyLock = nativeStandbyLock({ platform: "darwin", flavor });
  const approver = nativeApprover({ platform: "darwin", choice })?.custody;
  const clipboard = createDarwinSecretClipboard();
  return {
    ...ownSecrets,
    ...(standbyLock ? { standbyLock: standbyLock.custody } : {}),
    ...(approver ? { approver } : {}),
    ...(clipboard ? { clipboard } : {}),
  };
}

export function createHeadlessHost(options: HeadlessHostOptions): HostCapabilities {
  const packaged = options.packaged ?? false;
  const flavor: BuildFlavor = options.flavor ?? (options.isolated ? "dev" : "release");
  const secrets = headlessSecrets({ ...options, flavor });

  return {
    ...(secrets ? { secrets } : {}),
    app: {
      version: options.version,
      platform: hostPlatform(),
      packaged,
      userDataDir: options.userDataDir,
      appDir: options.appDir,
      resourcesDir: options.resourcesDir,
      flavor,
      ...(options.sourceOnOwnData ? { sourceOnOwnData: true } : {}),
    },
    openExternal: options.disableOpenExternal ? async () => undefined : openExternalWithSystem,
    temporaryDir: () => options.temporaryDir ?? tmpdir(),
    ...(options.relaunch ? { relaunch: options.relaunch } : {}),
    ...(options.openOwnWindow ? { openOwnWindow: options.openOwnWindow } : {}),
    ...(options.resetForController ? { resetForController: options.resetForController } : {}),
    ...(options.frameLib ? { frameLib: options.frameLib } : {}),
    notifications: {
      supported: () => false,
      focused: () => false,
      show: () => undefined,
    },
    presence: {
      getStartAtLogin: () => false,
      setStartAtLogin: () => undefined,
      setShowInDock: () => undefined,
    },
    keychain: createHeadlessKeychain(options.keychainProcessPath, options.isolated),
    resourceMemory: () => readHeadlessResourceMemory(memoryPressureStandIn(process.env, packaged)),
    ...(options.browser ? { browser: options.browser } : {}),
    ...(options.mediaProbe ? { mediaProbe: options.mediaProbe } : {}),
    ...(options.typefaceProbe ? { typefaceProbe: options.typefaceProbe } : {}),
    ...(options.diskVolumeProcessPath
      ? { diskDiscovery: createHeadlessDiskDiscovery(options.diskVolumeProcessPath) }
      : {}),
    ...(options.recordProcessPath
      ? { recordProcess: forkChildProcess(options.recordProcessPath) }
      : {}),
    ...(options.sqlProcessPath ? { sqlProcess: forkChildProcess(options.sqlProcessPath) } : {}),
    ...(options.axiProcessPath
      ? { axiProcess: forkChildProcess(options.axiProcessPath, { stdio: "ignore" }) }
      : {}),
    ...(options.programProcessPath
      ? { programProcess: forkChildProcess(options.programProcessPath, { stdio: "ignore" }) }
      : {}),
    ...(options.panelProcessPath
      ? { panelProcess: forkChildProcess(options.panelProcessPath, { stdio: "pipe" }) }
      : {}),
    ...(options.setAsideProcessPath
      ? { setAsideProcess: forkChildProcess(options.setAsideProcessPath, { stdio: "ignore" }) }
      : {}),
  };
}
