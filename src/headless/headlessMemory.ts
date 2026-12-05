import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
import { totalmem } from "node:os";
import { promisify } from "node:util";
import { hostEnv } from "@core/hostEnv";
import { hostPlatform } from "@core/platform";
import {
  type MacMemoryPressure,
  type ResourceMemory,
  validResourceMemory,
} from "@shared/resources";
import {
  linuxSwapFromMeminfo,
  readMacMemoryFacts,
  withMacMemoryFacts,
} from "../main/host/resourceMemory";

const execFileAsync = promisify(execFile);
const MAC_READ_MS = 1_000;
const MAC_READ_BYTES = 64 * 1024;

function macBaseFromVmStat(text: string, totalBytes: number): ResourceMemory | null {
  const page = /page size of (\d+) bytes/.exec(text);
  const free = /^Pages free:\s+(\d+)\./m.exec(text);
  const purgeable = /^Pages purgeable:\s+(\d+)\./m.exec(text);
  const fileBacked = /^File-backed pages:\s+(\d+)\./m.exec(text);
  if (!page || !free || !purgeable || !fileBacked) return null;
  const pageSize = Number(page[1]);
  const freePages = Number(free[1]);
  const purgeablePages = Number(purgeable[1]);
  const fileBackedPages = Number(fileBacked[1]);
  if (!Number.isInteger(pageSize) || pageSize <= 0 || pageSize > 1024 * 1024) return null;
  if (
    !Number.isInteger(freePages) ||
    freePages < 0 ||
    !Number.isInteger(purgeablePages) ||
    purgeablePages < 0 ||
    !Number.isInteger(fileBackedPages) ||
    fileBackedPages < 0
  ) {
    return null;
  }
  const reading: ResourceMemory = {
    totalBytes,
    freeBytes: freePages * pageSize,
    purgeableBytes: purgeablePages * pageSize,
    fileBackedBytes: fileBackedPages * pageSize,
  };
  return validResourceMemory(reading) ? reading : null;
}

function linuxMemoryFromMeminfo(text: string, totalBytes: number): ResourceMemory | null {
  const freeMatch = /^MemFree:\s+(\d+) kB$/m.exec(text);
  const availableMatch = /^MemAvailable:\s+(\d+) kB$/m.exec(text);
  if (!freeMatch || !availableMatch) return null;
  const swapUsedBytes = linuxSwapFromMeminfo(text);
  const reading: ResourceMemory = {
    totalBytes,
    freeBytes: Number(freeMatch[1]) * 1024,
    availableBytes: Number(availableMatch[1]) * 1024,
    ...(swapUsedBytes === undefined ? {} : { swapUsedBytes }),
  };
  return validResourceMemory(reading) ? reading : null;
}

/**
 * Physical memory facts in bytes without Electron (`process.getSystemMemoryInfo()`).
 * Uses `os.totalmem()` plus async `/usr/bin/vm_stat` + `/usr/sbin/sysctl` on macOS
 * or `/proc/meminfo` on Linux.
 */
export async function readHeadlessResourceMemory(
  pressure?: MacMemoryPressure,
): Promise<ResourceMemory | null> {
  const platform = hostPlatform();
  const totalBytes = totalmem();
  try {
    if (platform === "darwin") {
      const [{ stdout: vmStatText }, facts] = await Promise.all([
        execFileAsync("/usr/bin/vm_stat", [], {
          encoding: "utf8",
          timeout: MAC_READ_MS,
          maxBuffer: MAC_READ_BYTES,
          env: hostEnv(),
          windowsHide: true,
        }),
        readMacMemoryFacts(pressure),
      ]);
      const base = macBaseFromVmStat(vmStatText, totalBytes);
      if (!base) return null;
      return withMacMemoryFacts(base, facts);
    }
    if (platform === "linux") {
      const meminfo = await readFile("/proc/meminfo", "utf8");
      return linuxMemoryFromMeminfo(meminfo, totalBytes);
    }
    return null;
  } catch {
    return null;
  }
}
