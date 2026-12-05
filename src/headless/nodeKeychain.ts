import { fork } from "node:child_process";
import { absentKeychain, type HostKeychain } from "@core/host";
import { hostEnv } from "@core/hostEnv";
import { hostPlatform } from "@core/platform";
import {
  createProcessKeychain,
  createProcessKeychainFile,
  type ForkKeychainProcess,
  type KeychainFile,
} from "../main/host/keychainProcess";

const forkNodeKeychain: ForkKeychainProcess = (modulePath, args) =>
  fork(modulePath, args, {
    execArgv: [],
    stdio: "ignore",
    env: hostEnv(),
  });

/** A fresh Node child process owns each read and its macOS interaction policy. */
export function createNodeKeychain(helperPath: string, allowInteraction = false): HostKeychain {
  return createProcessKeychain({ helperPath, allowInteraction, fork: forkNodeKeychain });
}

/** One keychain file by its path, for Mac Secrets Unlock in a fresh child. */
export function createNodeKeychainFile(helperPath: string): KeychainFile {
  return createProcessKeychainFile({
    helperPath,
    allowInteraction: true,
    fork: forkNodeKeychain,
  });
}

/** Isolated launches cannot reach the person's saved-password reader. */
export function createHeadlessKeychain(
  helperPath: string | undefined,
  isolated: boolean,
): HostKeychain {
  if (hostPlatform() !== "darwin" || isolated) return absentKeychain;
  if (helperPath) return createNodeKeychain(helperPath, true);
  return {
    findGenericPassword: async () => ({
      kind: "failed",
      message: "The saved-password reader is unavailable.",
    }),
    readGenericPassword: async () => ({
      kind: "failed",
      message: "The saved-password reader is unavailable.",
    }),
  };
}
