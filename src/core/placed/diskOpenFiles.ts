import { readdir, readFile, readlink, stat } from "node:fs/promises";
import { basename, isAbsolute } from "node:path";
import { hostPlatform } from "../platform";
import { procPids, readLsof } from "./openFiles";
import type { ProcessReading } from "./processResources";

export type DiskFile = {
  pid: number;
  program: string;
  path: string;
  device: bigint;
  inode: bigint;
  sizeBytes: number;
  allocatedBytes?: number;
  read: boolean;
  write: boolean;
};

function lsofFiles(text: string): DiskFile[] {
  const files: DiskFile[] = [];
  let pid = 0;
  let program = "";
  let fields = new Map<string, string>();
  const keep = () => {
    const path = fields.get("n");
    const device = fields.get("D");
    const inode = fields.get("i");
    const size = fields.get("s");
    const access = fields.get("a");
    if (
      pid > 0 &&
      program &&
      path &&
      isAbsolute(path) &&
      fields.get("t") === "REG" &&
      device &&
      /^(0x[\da-f]+|\d+)$/i.test(device) &&
      inode &&
      /^\d+$/.test(inode) &&
      size &&
      /^\d+$/.test(size) &&
      Number.isSafeInteger(Number(size)) &&
      access &&
      /^[ruw]$/.test(access) &&
      /^\d+$/.test(fields.get("f") ?? "")
    ) {
      files.push({
        pid,
        program,
        path,
        device: BigInt(device),
        inode: BigInt(inode),
        sizeBytes: Number(size),
        read: access !== "w",
        write: access !== "r",
      });
    }
    fields = new Map();
  };
  for (const record of text.split("\0")) {
    const field = record.replace(/^\n/, "");
    const value = field.slice(1);
    if (field[0] === "p") {
      keep();
      pid = Number(value);
      program = "";
    } else if (field[0] === "c") {
      program = value;
    } else if (field[0] === "f") {
      keep();
      fields.set("f", value);
    } else if (field[0]) fields.set(field[0], value);
  }
  keep();
  return files;
}

async function procFiles(
  processes: readonly ProcessReading[],
  requireComplete: boolean,
): Promise<DiskFile[]> {
  const files: DiskFile[] = [];
  const uid = process.getuid?.();
  const until = performance.now() + 3_000;
  const pids = requireComplete
    ? await procPids()
    : processes.filter(({ exited }) => !exited).map(({ pid }) => pid);
  if (!pids || uid === undefined) return [];
  const alongside = <T>(error: NodeJS.ErrnoException, fallback: T): T => {
    if (requireComplete && error.code !== "ENOENT" && error.code !== "ESRCH") throw error;
    return fallback;
  };
  for (const pid of pids) {
    if (performance.now() >= until) return requireComplete ? [] : files;
    const base = `/proc/${pid}`;
    // As on the Mac, do not inspect another user's open names.
    if ((await stat(base).catch((error) => alongside(error, undefined)))?.uid !== uid) continue;
    const descriptors = await readdir(`${base}/fd`).catch((error) =>
      alongside(error, [] as string[]),
    );
    if (!descriptors.length) continue;
    const executable = await readlink(`${base}/exe`).catch((error) => alongside(error, ""));
    // A process without a readable executable can still be a competing writer.
    const program = basename(executable.replace(/ \(deleted\)$/, ""));
    if (!program && !requireComplete) continue;
    for (const fd of descriptors) {
      if (performance.now() >= until) return requireComplete ? [] : files;
      const handle = `${base}/fd/${fd}`;
      const meta = await stat(handle, { bigint: true }).catch((error) =>
        alongside(error, undefined),
      );
      if (!meta?.isFile() || !Number.isSafeInteger(Number(meta.size))) continue;
      const [path, info] = await Promise.all([
        readlink(handle).catch((error) => alongside(error, "")),
        readFile(`${base}/fdinfo/${fd}`, "utf8").catch((error) => alongside(error, "")),
      ]);
      if (!info) continue;
      const flags = /^flags:\s+([0-7]+)$/m.exec(info)?.[1];
      if (requireComplete && !flags) return [];
      if (!flags || (!requireComplete && !isAbsolute(path))) continue;
      const access = Number.parseInt(flags, 8) & 3;
      if (access === 3) continue;
      const allocated = Number(meta.blocks * 512n);
      files.push({
        pid,
        program,
        path: path.replace(/ \(deleted\)$/, ""),
        device: meta.dev,
        inode: meta.ino,
        sizeBytes: Number(meta.size),
        ...(Number.isSafeInteger(allocated) && allocated >= 0 ? { allocatedBytes: allocated } : {}),
        read: access !== 1,
        write: access !== 0,
      });
    }
  }
  return files;
}

/** No file contents, command-line arguments, or environments are read. */
export async function readDiskOpenFiles(
  processes: readonly ProcessReading[],
  requireComplete = false,
): Promise<DiskFile[]> {
  switch (hostPlatform()) {
    case "darwin": {
      const uid = process.getuid?.();
      if (uid === undefined) return [];
      const text = await readLsof(["-u", String(uid), "-F0pcftasnDi"], {
        timeoutMs: 3_000,
        maxBuffer: 16 * 1024 * 1024,
        requireComplete,
      });
      return text
        ? lsofFiles(text).map((file) => ({ ...file, program: basename(file.program) }))
        : [];
    }
    case "linux":
      return procFiles(processes, requireComplete).catch(() => []);
    default:
      return [];
  }
}
