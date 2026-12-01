import { randomUUID } from "node:crypto";
import { mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { type DiskPause, diskPauseSchema } from "@shared/diskResources";
import { z } from "zod";
import { hostPlatform } from "../platform";
import { endHolder } from "./folderHolders";
import type { ProcessReading } from "./processResources";

const savedPause = diskPauseSchema.extend({
  pid: z.number().int().min(2),
  started: z.string().min(1),
  boot: z.string().min(1).optional(),
  localFile: z.string().min(1),
  confirmed: z.boolean(),
});
type SavedPause = z.infer<typeof savedPause>;
const savedState = z.object({ records: z.array(savedPause), pending: z.array(diskPauseSchema) });
type SavedState = z.infer<typeof savedState>;

function linuxBoot(): string | undefined {
  if (hostPlatform() !== "linux") return undefined;
  try {
    return readFileSync("/proc/sys/kernel/random/boot_id", "utf8").trim() || undefined;
  } catch {
    return undefined;
  }
}

/** The signal is preceded by a durable intent so a restart never strands an unrecorded stop. */
export class DiskPauses {
  private readonly file: string;
  private readonly closing = new Set<string>();
  private readonly boot = linuxBoot();
  private state: SavedState | undefined;

  constructor(dataDir: string) {
    this.file = join(dataDir, "disk", "paused.json");
    try {
      this.state = savedState.parse(JSON.parse(readFileSync(this.file, "utf8")));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT")
        this.state = { records: [], pending: [] };
    }
  }

  private save(next: SavedState): boolean {
    try {
      mkdirSync(dirname(this.file), { recursive: true, mode: 0o700 });
      const pending = `${this.file}.next`;
      writeFileSync(pending, JSON.stringify(next), { mode: 0o600, flush: true });
      renameSync(pending, this.file);
      this.state = next;
      return true;
    } catch {
      return false;
    }
  }

  observed(): DiskPause[] {
    return (this.state?.pending ?? []).slice(0, 32);
  }

  acknowledge(ids: readonly string[]): void {
    const state = this.state;
    if (!ids.length || !state) return;
    const received = new Set(ids);
    const pending = state.pending.filter(({ id }) => !received.has(id));
    if (pending.length !== state.pending.length) this.save({ ...state, pending });
  }

  needsReconcile(): boolean {
    return this.state?.records.some(({ confirmed }) => !confirmed) ?? false;
  }

  private sameBoot(record: SavedPause): boolean {
    return hostPlatform() === "linux"
      ? !!this.boot && record.boot === this.boot
      : record.boot === undefined;
  }

  reconcile(rows: readonly ProcessReading[] | null): void {
    const state = this.state;
    if (!rows || !state || !this.needsReconcile()) return;
    const pending = [...state.pending];
    const records = state.records.flatMap((record) => {
      if (record.confirmed || this.closing.has(record.taskId)) return [record];
      const row = rows.find(({ pid }) => pid === record.pid);
      if (!this.sameBoot(record) || row?.started !== record.started || !row.stopped || row.exited)
        return [];
      pending.push(diskPauseSchema.parse(record));
      return [{ ...record, confirmed: true }];
    });
    this.save({ records, pending });
  }

  pause(input: Omit<SavedPause, "id" | "at" | "confirmed" | "boot">): void {
    const state = this.state;
    if (
      !state ||
      this.closing.has(input.taskId) ||
      (hostPlatform() === "linux" && !this.boot) ||
      state.records.some(
        ({ pid, started, boot }) =>
          pid === input.pid && started === input.started && boot === this.boot,
      )
    )
      return;
    const candidate = savedPause.safeParse({
      ...input,
      boot: this.boot,
      id: randomUUID(),
      at: Date.now(),
      confirmed: false,
    });
    if (!candidate.success) return;
    const record = candidate.data;
    if (!this.save({ ...state, records: [...state.records, record] })) return;
    try {
      process.kill(record.pid, "SIGSTOP");
    } catch {
      this.save(state);
      return;
    }
    this.save({
      records: [...state.records, { ...record, confirmed: true }],
      pending: [...state.pending, diskPauseSchema.parse(record)],
    });
  }

  async end(taskId: string): Promise<void> {
    if (hostPlatform() !== "linux" && hostPlatform() !== "darwin") return;
    this.closing.add(taskId);
    try {
      const records = this.state?.records.filter((record) => record.taskId === taskId);
      if (!records?.length) return;
      const outcomes = await Promise.all(
        records.map((record) =>
          this.sameBoot(record)
            ? endHolder(
                { pid: record.pid, name: record.program, started: record.started },
                { continueAfterTerm: true },
              )
            : undefined,
        ),
      );
      const ended = new Set(
        records.filter((_, index) => outcomes[index]?.outcome !== "survived").map(({ id }) => id),
      );
      if (this.state && ended.size)
        this.save({
          ...this.state,
          records: this.state.records.filter(({ id }) => !ended.has(id)),
        });
    } finally {
      this.closing.delete(taskId);
    }
  }
}

const computers = new Map<string, DiskPauses>();

export function diskPausesAt(dataDir: string): DiskPauses {
  let pauses = computers.get(dataDir);
  if (!pauses) {
    pauses = new DiskPauses(dataDir);
    computers.set(dataDir, pauses);
  }
  return pauses;
}
