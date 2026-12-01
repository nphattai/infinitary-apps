import type { DiskFile } from "./diskOpenFiles";
import type { VolumeSpace } from "./diskVolumes";

export const DISK_BRAKE_FLOOR_BYTES = 10 * 1024 ** 3;
export const DISK_BRAKE_SCAN_MS = 15_000;
const DISK_BRAKE_WINDOW_MS = 2 * 60_000;
const DISK_BRAKE_HORIZON_MS = 30 * 60_000;
const DISK_BRAKE_SCAN_GAP_MS = 20_000;

type Point = { at: number; bytes: number; allocated: number };
export type BrakeWriter = DiskFile & { taskId: string; started: string };
type FileHistory = { writer: BrakeWriter; points: Point[] };

export function unambiguousVolumes(volumes: readonly VolumeSpace[]): Map<bigint, VolumeSpace> {
  const found = new Map<bigint, VolumeSpace>();
  const ambiguous = new Set<bigint>();
  for (const volume of volumes) {
    const { device, mountIdentity } = volume;
    if (ambiguous.has(device)) continue;
    const previous = found.get(device);
    if (previous && previous.mountIdentity !== mountIdentity) {
      ambiguous.add(device);
      found.delete(device);
    } else found.set(device, volume);
  }
  return found;
}

/** Evidence is continuous only while the mount, inode, sole writer and task all stay the same. */
export class DiskBrakeWindow {
  private readonly histories = new Map<string, FileHistory>();
  private previous = new Map<bigint, VolumeSpace>();
  private at = -Infinity;

  constructor(private readonly floorBytes = DISK_BRAKE_FLOOR_BYTES) {}

  resetWriter(pid: number, started: string): void {
    for (const [key, { writer }] of this.histories)
      if (writer.pid === pid && writer.started === started) this.histories.delete(key);
  }

  resetVolume(device: bigint): void {
    this.previous.delete(device);
    for (const [key, { writer }] of this.histories)
      if (writer.device === device) this.histories.delete(key);
  }

  falling(at: number, volumes: readonly VolumeSpace[]): Map<bigint, VolumeSpace> {
    const fresh = unambiguousVolumes(volumes);
    if (at <= this.at || at - this.at > DISK_BRAKE_SCAN_GAP_MS) {
      this.previous.clear();
      this.histories.clear();
    }
    const falling = new Map<bigint, VolumeSpace>();
    for (const [device, volume] of fresh) {
      const old = this.previous.get(device);
      if (
        old?.mountIdentity === volume.mountIdentity &&
        old.freeBytes < this.floorBytes &&
        volume.freeBytes < old.freeBytes
      )
        falling.set(device, volume);
      else if (
        !old ||
        old.mountIdentity !== volume.mountIdentity ||
        volume.freeBytes >= this.floorBytes ||
        volume.freeBytes >= old.freeBytes
      ) {
        for (const [key, history] of this.histories)
          if (history.writer.device === device) this.histories.delete(key);
      }
    }
    this.previous = fresh;
    this.at = at;
    return falling;
  }

  observe(
    at: number,
    falling: ReadonlyMap<bigint, VolumeSpace>,
    files: readonly DiskFile[],
    eligible: ReadonlyMap<number, { taskId: string; started: string }>,
  ): BrakeWriter[] {
    const sole = new Map<string, DiskFile | null>();
    for (const file of files) {
      if (!file.write || !falling.has(file.device)) continue;
      const key = `${file.device}:${file.inode}`;
      const other = sole.get(key);
      if (other === null) continue;
      if (other && other.pid !== file.pid) sole.set(key, null);
      else if (
        !other ||
        other.sizeBytes < file.sizeBytes ||
        (other.sizeBytes === file.sizeBytes &&
          other.allocatedBytes === undefined &&
          file.allocatedBytes !== undefined)
      )
        sole.set(key, file);
    }
    for (const key of this.histories.keys()) if (!sole.get(key)) this.histories.delete(key);
    const candidates: BrakeWriter[] = [];
    for (const [key, file] of sole) {
      if (!file) continue;
      const owner = eligible.get(file.pid);
      const volume = falling.get(file.device);
      const allocated = file.allocatedBytes;
      if (!owner || !volume || allocated === undefined) {
        this.histories.delete(key);
        continue;
      }
      const writer = { ...file, ...owner };
      const previous = this.histories.get(key);
      const last = previous?.points.at(-1);
      const points =
        previous?.writer.pid === writer.pid &&
        previous.writer.started === writer.started &&
        previous.writer.taskId === writer.taskId &&
        last &&
        at > last.at &&
        at - last.at <= DISK_BRAKE_SCAN_GAP_MS &&
        file.sizeBytes > last.bytes &&
        allocated > last.allocated
          ? previous.points
          : [];
      points.push({ at, bytes: file.sizeBytes, allocated });
      const cutoff = at - DISK_BRAKE_WINDOW_MS;
      while ((points[1]?.at ?? Infinity) <= cutoff) points.shift();
      this.histories.set(key, { writer, points });
      const [first, next] = points;
      if (!first || !next || first.at > cutoff) continue;
      const fraction = (cutoff - first.at) / (next.at - first.at);
      const atCutoff = first.allocated + (next.allocated - first.allocated) * fraction;
      if ((allocated - atCutoff) * DISK_BRAKE_HORIZON_MS >= volume.freeBytes * DISK_BRAKE_WINDOW_MS)
        candidates.push(writer);
    }
    return candidates;
  }
}
