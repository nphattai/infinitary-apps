import { relative, sep } from "node:path";
import { hostPlatform } from "../platform";
import { DISK_BRAKE_SCAN_MS, DiskBrakeWindow, unambiguousVolumes } from "./diskBrakeWindow";
import type { DiskProcessSource } from "./diskDiagnosis";
import { type DiskTaskFolders, diskFolders } from "./diskFolders";
import { readDiskOpenFiles } from "./diskOpenFiles";
import type { DiskPauses } from "./diskPauses";
import type { VolumeRead } from "./diskVolumes";
import { type ProcessReading, readProcesses } from "./processResources";
import { processRoots } from "./processRoots";
import { under } from "./workingFolders";

/** App infrastructure and model clients must not become stoppable by folder attribution. */
function mayPause(row: ProcessReading, byPid: ReadonlyMap<number, ProcessReading>): boolean {
  if (row.exited || row.stopped || row.pid <= 1) return false;
  if (hostPlatform() === "linux" && !row.started.startsWith("linux:")) return false;
  const protectedRoots = processRoots.protected();
  const roots = processRoots.read();
  const groups = processRoots.readGroups();
  let taskBranch = roots.has(row.pid) || groups.has(row.group);
  const seen = new Set<number>();
  for (
    let at: ProcessReading | undefined = row;
    at && !seen.has(at.pid);
    at = byPid.get(at.parent)
  ) {
    if (protectedRoots.has(at.pid)) return false;
    if (at.pid === process.pid) return at.pid !== row.pid && taskBranch;
    seen.add(at.pid);
    taskBranch ||= roots.has(at.pid);
  }
  for (let at = byPid.get(process.pid); at && at.parent > 1; ) {
    if (at.parent === row.pid) return false;
    at = byPid.get(at.parent);
  }
  return true;
}

export class DiskBrake {
  private readonly window: DiskBrakeWindow;
  private lastScan = -Infinity;
  private pending = false;
  private ended = false;
  private latest = new Map<bigint, VolumeRead["volumes"][number]>();

  constructor(
    private readonly options: {
      pauses: DiskPauses;
      tasks: () => readonly DiskTaskFolders[];
      floorBytes?: number;
    },
  ) {
    this.window = new DiskBrakeWindow(options.floorBytes);
  }

  dispose(): void {
    this.ended = true;
  }

  sample(at: number, space: VolumeRead, source: DiskProcessSource): Promise<void> | undefined {
    this.latest = unambiguousVolumes(space.volumes);
    if (
      (hostPlatform() !== "linux" && hostPlatform() !== "darwin") ||
      this.ended ||
      this.pending ||
      at - this.lastScan < DISK_BRAKE_SCAN_MS
    )
      return;
    this.lastScan = at;
    const falling = this.window.falling(at, space.volumes);
    if (!falling.size) {
      this.window.observe(at, falling, [], new Map());
      if (!this.options.pauses.needsReconcile()) return;
    }
    this.pending = true;
    return (async () => {
      const { processes, owners } = typeof source === "function" ? await source() : source;
      this.options.pauses.reconcile(processes.length ? processes : null);
      if (!falling.size) return;
      const byPid = new Map(processes.map((row) => [row.pid, row]));
      const tasks = this.options.tasks();
      const live = new Set(tasks.map(({ taskId }) => taskId));
      const eligible = new Map<number, { taskId: string; started: string }>();
      for (const [pid, taskId] of owners) {
        const row = byPid.get(pid);
        if (row && live.has(taskId) && mayPause(row, byPid))
          eligible.set(pid, { taskId, started: row.started });
      }
      const files = await readDiskOpenFiles(processes, true);
      const candidates = this.window.observe(at, falling, files, eligible);
      if (!candidates.length || this.ended) return;
      const folders = await diskFolders(tasks);
      const listed = await readProcesses();
      if (!listed || this.ended) return;
      const descriptors = await readDiskOpenFiles(listed, true);
      const current = await readProcesses();
      if (!current || this.ended) return;
      const fresh = new Map(current.map((row) => [row.pid, row]));
      const stillLive = new Set(this.options.tasks().map(({ taskId }) => taskId));
      for (const writer of candidates) {
        const { pid, taskId, started, program } = writer;
        const writers = descriptors.filter(
          ({ device, inode, write }) => write && device === writer.device && inode === writer.inode,
        );
        if (
          !writers.length ||
          writers.some((file) => file.pid !== pid || file.sizeBytes < writer.sizeBytes)
        )
          continue;
        const row = fresh.get(pid);
        const currentVolume = this.latest.get(writer.device);
        const scanned = falling.get(writer.device);
        if (
          !currentVolume ||
          !scanned ||
          currentVolume.mountIdentity !== scanned.mountIdentity ||
          currentVolume.freeBytes > scanned.freeBytes
        )
          continue;
        if (row?.started !== started || !stillLive.has(taskId) || !mayPause(row, fresh)) continue;
        const folder = folders.find(
          (folder) =>
            folder.taskId === taskId &&
            folder.device === writer.device &&
            under(writer.path, [folder.path]),
        );
        this.options.pauses.pause({
          pid,
          taskId,
          started,
          program: program.slice(0, 256),
          localFile: writer.path,
          ...(folder
            ? {
                file: {
                  root: folder.root,
                  path: relative(folder.path, writer.path).split(sep).join("/"),
                },
              }
            : {}),
        });
      }
    })()
      .catch(() => {
        this.window.observe(at, new Map(), [], new Map());
      })
      .finally(() => {
        this.pending = false;
      });
  }
}
