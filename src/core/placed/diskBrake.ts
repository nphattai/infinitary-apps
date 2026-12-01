import { realpath, stat } from "node:fs/promises";
import { relative, sep } from "node:path";
import { hostPlatform } from "../platform";
import { DISK_BRAKE_SCAN_MS, DiskBrakeWindow } from "./diskBrakeWindow";
import type { DiskProcessSource } from "./diskDiagnosis";
import { type DiskFolder, type DiskTaskFolders, diskFolders } from "./diskFolders";
import { type DiskFile, readDiskOpenFiles } from "./diskOpenFiles";
import type { DiskPauses } from "./diskPauses";
import { type DiskPath, DiskVolumeReader, type VolumeRead, type VolumeSpace } from "./diskVolumes";
import { type ProcessReading, readProcesses } from "./processResources";
import { processRoots } from "./processRoots";
import { under } from "./workingFolders";

/** App infrastructure and model clients must not become stoppable by folder attribution. */
function eligibility(rows: readonly ProcessReading[]) {
  const byPid = new Map(rows.map((row) => [row.pid, row]));
  const protectedRoots = processRoots.protected();
  const roots = processRoots.read();
  const groups = processRoots.readGroups();
  const hostFamily = new Set([process.pid]);
  for (
    let row = byPid.get(process.pid);
    row && row.parent > 1 && !hostFamily.has(row.parent);
    row = byPid.get(row.parent)
  )
    hostFamily.add(row.parent);
  const linux = hostPlatform() === "linux";
  return (pid: number, started: string): boolean => {
    const row = byPid.get(pid);
    if (
      !row ||
      row.started !== started ||
      row.exited ||
      row.stopped ||
      pid <= 1 ||
      hostFamily.has(pid)
    )
      return false;
    if (linux && !started.startsWith("linux:")) return false;
    let taskBranch = roots.has(pid) || groups.has(row.group);
    const seen = new Set<number>();
    for (
      let at: ProcessReading | undefined = row;
      at && !seen.has(at.pid);
      at = byPid.get(at.parent)
    ) {
      if (protectedRoots.has(at.pid)) return false;
      if (at.pid === process.pid) return taskBranch;
      seen.add(at.pid);
      taskBranch ||= roots.has(at.pid);
    }
    return true;
  };
}

async function corroborate(file: DiskFile, taskId: string, folders: readonly DiskFolder[]) {
  const folder = folders.find(
    (root) =>
      root.taskId === taskId && root.device === file.device && under(file.path, [root.path]),
  );
  if (!folder) return;
  // The descriptor lists logical length on Mac. A path names its allocation only
  // if it still resolves to the same inode on the same mounted device.
  const resolved = await realpath(file.path).catch(() => undefined);
  if (!resolved || !under(resolved, [folder.path])) return;
  const meta = await stat(resolved, { bigint: true }).catch(() => undefined);
  if (!meta?.isFile() || meta.dev !== file.device || meta.ino !== file.inode) return;
  const allocatedBytes = Number(meta.blocks * 512n);
  if (!Number.isSafeInteger(allocatedBytes) || allocatedBytes < 0) return;
  return {
    allocatedBytes,
    root: folder.root,
    path: relative(folder.path, resolved).split(sep).join("/"),
  };
}

export class DiskBrake {
  private readonly window: DiskBrakeWindow;
  private readonly stopVolumeReader = new DiskVolumeReader();
  private timer?: ReturnType<typeof setTimeout>;
  private generation = 0;
  private reading = false;
  private scanning = false;
  private ended = false;

  constructor(
    private readonly options: {
      pauses: DiskPauses;
      tasks: () => readonly DiskTaskFolders[];
      floorBytes?: number;
      readStopVolume?: (entry: DiskPath) => Promise<VolumeSpace | undefined>;
    },
  ) {
    this.window = new DiskBrakeWindow(options.floorBytes);
  }

  start(space: () => Promise<VolumeRead>, source: DiskProcessSource): void {
    let deadline = performance.now() + DISK_BRAKE_SCAN_MS;
    const tick = () => {
      if (this.ended) return;
      const at = performance.now();
      if (at < deadline) return schedule();
      const generation = ++this.generation;
      // Re-anchor to the next deadline, never to completion and never catch up with a burst.
      deadline += (Math.floor((at - deadline) / DISK_BRAKE_SCAN_MS) + 1) * DISK_BRAKE_SCAN_MS;
      schedule();
      if (this.reading) return;
      this.reading = true;
      void Promise.resolve()
        .then(space)
        .catch((): VolumeRead => ({ volumes: [], incomplete: true }))
        .then((reading) => {
          if (generation === this.generation) return this.sample(at, reading, source);
        })
        .finally(() => {
          this.reading = false;
        });
    };
    const schedule = () => {
      this.timer = setTimeout(tick, Math.max(0, Math.ceil(deadline - performance.now())));
      this.timer.unref();
    };
    schedule();
  }

  dispose(): void {
    this.ended = true;
    if (this.timer) clearTimeout(this.timer);
  }

  async sample(at: number, space: VolumeRead, source: DiskProcessSource): Promise<void> {
    if (this.ended || this.scanning) return;
    const falling = this.window.falling(at, space.volumes);
    if (!falling.size) {
      this.window.observe(at, falling, [], new Map());
      if (!this.options.pauses.needsReconcile()) return;
    }
    this.scanning = true;
    const generation = this.generation;
    const current = () => !this.ended && generation === this.generation;
    try {
      const { processes, owners } = typeof source === "function" ? await source() : source;
      this.options.pauses.reconcile(processes.length ? processes : null);
      if (!falling.size || !current()) return;
      const tasks = this.options.tasks();
      const live = new Set(tasks.map(({ taskId }) => taskId));
      const eligible = new Map<number, { taskId: string; started: string }>();
      const mayPause = eligibility(processes);
      for (const { pid, started } of processes) {
        const taskId = owners.get(pid);
        if (taskId && live.has(taskId) && mayPause(pid, started))
          eligible.set(pid, { taskId, started });
      }
      const [folders, files] = await Promise.all([
        diskFolders(tasks),
        readDiskOpenFiles(processes, true),
      ]);
      const measured = await Promise.all(
        files.map(async (file) => {
          const owner = eligible.get(file.pid);
          if (!file.write || !falling.has(file.device) || !owner) return file;
          const check = await corroborate(file, owner.taskId, folders);
          return { ...file, allocatedBytes: check?.allocatedBytes };
        }),
      );
      if (!current()) return;
      const candidates = this.window.observe(at, falling, measured, eligible);
      if (!candidates.length) return;
      const descriptors = await readDiskOpenFiles(processes, true);
      for (const writer of candidates) {
        const { pid, taskId, started, program } = writer;
        const qualifiedVolume = falling.get(writer.device);
        if (!qualifiedVolume) continue;
        const writers = descriptors.filter(
          ({ device, inode, write }) => write && device === writer.device && inode === writer.inode,
        );
        if (
          !writers.length ||
          writers.some((file) => file.pid !== pid || file.sizeBytes < writer.sizeBytes)
        )
          continue;
        const descriptor = writers.find(({ path, program }) => path === writer.path && program);
        const check = descriptor && (await corroborate(descriptor, taskId, folders));
        if (!check || check.allocatedBytes < (writer.allocatedBytes ?? Infinity) || !current())
          continue;
        if (!this.options.tasks().some((task) => task.taskId === taskId)) continue;
        const stopped = await this.options.pauses.pause(
          {
            pid,
            taskId,
            started,
            program: program.slice(0, 256),
            localFile: writer.path,
            file: { root: check.root, path: check.path },
          },
          async () => {
            const entry = { path: writer.path, location: qualifiedVolume.location };
            const latest = await (
              this.options.readStopVolume ?? ((path) => this.stopVolumeReader.readFresh(path))
            )(entry);
            // The scheduled readings establish the fall; the extra read must not show recovery.
            if (
              latest?.device !== qualifiedVolume.device ||
              latest.mountIdentity !== qualifiedVolume.mountIdentity ||
              latest.freeBytes > qualifiedVolume.freeBytes
            ) {
              falling.delete(qualifiedVolume.device);
              this.window.resetVolume(qualifiedVolume.device);
              return false;
            }
            if (!current()) return false;
            const rows = await readProcesses();
            return (
              !!rows &&
              current() &&
              this.options.tasks().some((task) => task.taskId === taskId) &&
              eligibility(rows)(pid, started)
            );
          },
        );
        if (stopped) this.window.resetWriter(pid, started);
      }
    } catch {
      this.window.observe(at, new Map(), [], new Map());
    } finally {
      this.scanning = false;
    }
  }
}
