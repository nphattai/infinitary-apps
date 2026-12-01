// @vitest-environment node
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdirSync, readFileSync, realpathSync, statSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { expect, test, vi } from "vitest";
import { scratchDir } from "../../../tests/helpers/scratchDirs";
import { hostEnv } from "../hostEnv";
import { sweepLeftovers } from "../tasks/leftoverPrograms";
import { DiskBrake } from "./diskBrake";
import { DiskPauses } from "./diskPauses";
import { ProcessAttribution, readProcesses } from "./processResources";
import { processRoots } from "./processRoots";

const runsHere = process.platform === "darwin" || process.platform === "linux";
const MIB = 1024 ** 2;
const FILE_FOLLOWER = `
  const fs = require('node:fs');
  const path = process.argv[1];
  const file = fs.openSync(path, 'a+');
  fs.writeSync(file, Buffer.alloc(1048576, 48));
  fs.fsyncSync(file);
  process.on('SIGTERM', () => {
    fs.writeFileSync(path + '.term', 'closed by SIGTERM');
    process.exit(0);
  });
  console.log('ready');
  require('node:readline').createInterface({ input: process.stdin }).on('line', (command) => {
    if (command === 'sparse') fs.ftruncateSync(file, fs.fstatSync(file).size + 1048576);
    else {
      const bytes = Buffer.alloc(1048576);
      fs.readSync(file, bytes, 0, bytes.length, 0);
      fs.writeSync(file, bytes);
    }
    console.log('appended');
  });`;

// INF-7973: a paused task writer survives a service restart and only the task's close ends it.
test.skipIf(!runsHere)(
  "pauses only a corroborated native writer, rearms after continuation, and closes through TERM",
  async () => {
    const dir = scratchDir("infinitary-disk-brake-");
    const root = join(dir, "task");
    const temp = join(root, "temp");
    mkdirSync(temp, { recursive: true });
    const device = statSync(temp, { bigint: true }).dev;
    const releases: (() => void)[] = [];
    const children: ReturnType<typeof spawn>[] = [];
    const hear = (lines: ReturnType<typeof createInterface>) =>
      once(lines, "line", { signal: AbortSignal.timeout(4000) });
    const start = async (name: string, owner?: string, protect = false, outside = false) => {
      const file = join(outside ? dir : temp, `${name}.log`);
      const child = spawn(process.execPath, ["-e", FILE_FOLLOWER, file], {
        cwd: temp,
        stdio: ["pipe", "pipe", "inherit"],
        env: hostEnv(),
      });
      children.push(child);
      const lines = createInterface({ input: child.stdout });
      await hear(lines);
      const pid = child.pid;
      if (!pid) throw new Error("The file follower did not start");
      if (owner) releases.push(processRoots.add(pid, owner, protect));
      return {
        pid,
        file,
        append: async (request = "append") => {
          const written = hear(lines);
          child.stdin.write(`${request}\n`);
          await written;
        },
      };
    };
    try {
      const writer = await start("build", "build-task");
      const peer = await start("package", "other-task");
      const burst = await start("linker", "build-task");
      const idle = await start("idle", "other-task");
      const model = await start("claude", "other-task", true);
      const unowned = await start("outside");
      const outside = await start("outside-task-root", "build-task", false, true);
      const sparse = await start("sparse", "build-task");
      const initialSparseBlocks = statSync(sparse.file).blocks;
      const ids = [
        writer.pid,
        peer.pid,
        burst.pid,
        idle.pid,
        model.pid,
        unowned.pid,
        outside.pid,
        sparse.pid,
      ];
      const tasks = () =>
        ["build-task", "other-task"].map((taskId) => ({
          taskId,
          root,
          temp,
          evidence: join(root, "evidence"),
        }));
      const pauses = new DiskPauses(dir);
      const pauseFile = join(dir, "disk", "paused.json");
      const mismatchedBirth = "replaced-task-writer";
      let beforeSignal: unknown;
      expect(
        await pauses.pause(
          {
            pid: writer.pid,
            started: mismatchedBirth,
            taskId: "build-task",
            program: "node",
            localFile: writer.file,
          },
          async (pid, started) => {
            beforeSignal = JSON.parse(readFileSync(pauseFile, "utf8")).records;
            const row = (await readProcesses())?.find((process) => process.pid === pid);
            return row?.started === started;
          },
        ),
      ).toBe(false);
      expect(beforeSignal).toEqual([
        expect.objectContaining({ pid: writer.pid, started: mismatchedBirth, confirmed: false }),
      ]);
      expect(JSON.parse(readFileSync(pauseFile, "utf8")).records).toEqual([]);
      const volume = (freeBytes: number) => ({
        device,
        mountIdentity: "disposable-work-volume",
        volumeIdentity: "0".repeat(64),
        freeBytes,
        totalBytes: 64 * MIB,
        location: { kind: "app-data" as const },
      });
      const stopReads: string[] = [];
      const brake = new DiskBrake({
        tasks,
        pauses,
        readStopVolume: async ({ path }) => {
          stopReads.push(path);
          return volume((stopReads.length === 1 ? 50 : 20) * MIB);
        },
      });
      const attribution = new ProcessAttribution();
      const source = async () => {
        const processes = (await readProcesses()) ?? [];
        return { processes, owners: attribution.owners(processes, processRoots.read()) };
      };
      const sample = (tick: number, freeBytes: number) =>
        brake.sample(tick * 15_000, { incomplete: false, volumes: [volume(freeBytes)] }, source);
      const stopped = async () =>
        (await readProcesses())
          ?.filter((row) => ids.includes(row.pid) && row.stopped)
          .map((row) => row.pid);
      for (let tick = 0; tick <= 9; tick++) {
        await writer.append();
        await peer.append();
        await model.append();
        await unowned.append();
        await outside.append();
        await sparse.append("sparse");
        if (tick === 2) await burst.append();
        await sample(tick, (32 - tick) * MIB);
        if (tick < 9) expect(pauses.observed()).toHaveLength(0);
      }
      expect(statSync(sparse.file).blocks).toBe(initialSparseBlocks);
      expect(pauses.observed()).toEqual([]);
      expect(await stopped()).toEqual([]);
      expect(stopReads).toHaveLength(1);
      expect([realpathSync(writer.file), realpathSync(peer.file)]).toContain(stopReads[0]);
      for (let tick = 10; tick <= 19; tick++) {
        await writer.append();
        await sample(tick, (51 - tick) * MIB);
        if (tick < 19) expect(pauses.observed()).toEqual([]);
      }
      const first = new DiskPauses(dir).observed();
      expect(first).toEqual([
        {
          id: expect.any(String),
          at: expect.any(Number),
          taskId: "build-task",
          program: "node",
          file: { path: "build.log", root: "temp" },
        },
      ]);
      await expect.poll(stopped).toEqual([writer.pid]);
      await sample(20, 50 * MIB);
      expect(await stopped()).toEqual([writer.pid]);
      process.kill(writer.pid, "SIGCONT");
      for (let tick = 21; tick <= 29; tick++) {
        await writer.append();
        await sample(tick, (68 - tick) * MIB);
        if (tick < 29) expect(pauses.observed()).toEqual(first);
      }
      const resumed = new DiskPauses(dir);
      const delivered = resumed.observed();
      expect(delivered.map(({ taskId }) => taskId)).toEqual(["build-task", "build-task"]);
      expect(new Set(delivered.map(({ id }) => id)).size).toBe(2);
      await expect.poll(stopped).toEqual([writer.pid]);
      const close = await sweepLeftovers({
        taskFolder: root,
        folders: [temp],
        endDiskPauses: () => resumed.end("build-task", 600),
      });
      expect(close.programs).toEqual([
        expect.objectContaining({ pid: writer.pid, outcome: "ended" }),
      ]);
      expect(readFileSync(`${writer.file}.term`, "utf8")).toBe("closed by SIGTERM");
      expect(
        (await readProcesses())?.some(({ pid, exited }) => pid === writer.pid && !exited),
      ).toBe(false);
      const afterClose = new DiskPauses(dir);
      expect(afterClose.needsReconcile()).toBe(false);
      expect(afterClose.observed()).toEqual(delivered);
      afterClose.acknowledge(delivered.map(({ id }) => id));
      expect(new DiskPauses(dir).observed()).toEqual([]);
    } finally {
      for (const release of releases) release();
      await Promise.all(
        children.map(async (child) => {
          if (child.exitCode !== null || child.signalCode !== null) return;
          const exit = once(child, "exit");
          child.kill("SIGKILL");
          await exit;
        }),
      );
    }
  },
  35_000,
);

// INF-7973: descriptor checks run on 15-second deadlines, not 15 seconds after discovery finishes.
test("brake deadlines do not drift with discovery latency", async () => {
  const dir = scratchDir("infinitary-disk-brake-clock-");
  const brake = new DiskBrake({ tasks: () => [], pauses: new DiskPauses(dir) });
  vi.useFakeTimers({ toFake: ["performance", "setTimeout", "clearTimeout"] });
  try {
    const started: number[] = [];
    brake.start(
      async () => {
        started.push(performance.now());
        await new Promise((resolve) => setTimeout(resolve, 300));
        return { volumes: [], incomplete: false };
      },
      { processes: [], owners: new Map() },
    );
    await vi.advanceTimersByTimeAsync(60_400);
    expect(started).toEqual([15_000, 30_000, 45_000, 60_000]);
    brake.dispose();
    await vi.advanceTimersByTimeAsync(30_000);
    expect(started).toHaveLength(4);
  } finally {
    brake.dispose();
    vi.useRealTimers();
  }
});
