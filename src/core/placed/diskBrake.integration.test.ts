// @vitest-environment node
import { spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdirSync, readFileSync, realpathSync, statSync } from "node:fs";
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

// A close test below makes one process read fail; every other read is the real one.
vi.mock("./processResources", async (original) => {
  const real = await original<typeof import("./processResources")>();
  return { ...real, readProcesses: vi.fn(real.readProcesses) };
});

const runsHere = process.platform === "darwin";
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

async function follower(file: string, cwd: string) {
  const child = spawn(process.execPath, ["-e", FILE_FOLLOWER, file], {
    cwd,
    stdio: ["pipe", "pipe", "inherit"],
    env: hostEnv(),
  });
  const pid = child.pid;
  const end = async () => {
    if (!pid || child.exitCode !== null || child.signalCode !== null) return;
    const exit = once(child, "exit");
    child.kill("SIGKILL");
    await exit;
  };
  try {
    if (!pid) throw new Error("The file follower did not start");
    await once(createInterface({ input: child.stdout }), "line", {
      signal: AbortSignal.timeout(4000),
    });
  } catch (error) {
    await end();
    throw error;
  }
  return { pid, file, end };
}

const reading = async (pid: number) => (await readProcesses())?.find((row) => row.pid === pid);
const signalsTo = (pid: number, sent: { mock: { calls: readonly (readonly unknown[])[] } }) =>
  sent.mock.calls.filter(([target]) => target === pid).map(([, signal]) => signal);

// INF-7973: close checks a recorded writer's birth before it signals.
test.skipIf(!runsHere)(
  "close leaves alone a program that holds a paused writer's process number",
  async () => {
    const dir = scratchDir("infinitary-disk-pause-number-");
    const temp = join(dir, "task", "temp");
    mkdirSync(temp, { recursive: true });
    const other = await follower(join(temp, "package.log"), temp);
    const sent = vi.spyOn(process, "kill");
    try {
      const pauses = new DiskPauses(dir);
      // The record of an earlier writer whose process number `other` now holds.
      expect(
        await pauses.pause(
          {
            pid: other.pid,
            started: "Tue Dec  1 11:06:54 2026",
            taskId: "build-task",
            program: "node",
            localFile: other.file,
          },
          async () => true,
        ),
      ).toBe(true);
      process.kill(other.pid, "SIGCONT");
      sent.mockClear();
      expect(await pauses.end("build-task", 600)).toEqual([
        expect.objectContaining({ pid: other.pid, outcome: "gone" }),
      ]);
      expect(signalsTo(other.pid, sent)).toEqual([]);
      expect(existsSync(`${other.file}.term`)).toBe(false);
      const after = await reading(other.pid);
      expect(after && !after.exited && !after.stopped).toBe(true);
      expect(new DiskPauses(dir).needsReconcile()).toBe(false);
    } finally {
      sent.mockRestore();
      await other.end();
    }
  },
);

// INF-7973: a writer the close cannot verify is reported with the leftovers, and its record stays.
test.skipIf(!runsHere)(
  "a paused writer the close cannot verify is reported and stays recorded",
  async () => {
    const dir = scratchDir("infinitary-disk-pause-unread-");
    const root = join(dir, "task");
    const temp = join(root, "temp");
    mkdirSync(temp, { recursive: true });
    const real = await vi.importActual<typeof import("./processResources")>("./processResources");
    const writer = await follower(join(temp, "build.log"), temp);
    const sent = vi.spyOn(process, "kill");
    try {
      const started = (await reading(writer.pid))?.started;
      if (!started) throw new Error("The writer has no birth");
      const pauses = new DiskPauses(dir);
      expect(
        await pauses.pause(
          {
            pid: writer.pid,
            started,
            taskId: "build-task",
            program: "node",
            localFile: writer.file,
          },
          async () => true,
        ),
      ).toBe(true);
      vi.mocked(readProcesses).mockResolvedValue(null);
      sent.mockClear();
      const close = await sweepLeftovers({
        taskFolder: root,
        folders: [temp],
        endDiskPauses: () => pauses.end("build-task", 600),
      });
      vi.mocked(readProcesses).mockImplementation(real.readProcesses);
      expect(close.programs).toEqual([
        expect.objectContaining({ pid: writer.pid, outcome: "survived" }),
      ]);
      // A stopped program queues TERM without running its handler, so its receipt cannot show this.
      expect(signalsTo(writer.pid, sent)).toEqual([]);
      expect(existsSync(`${writer.file}.term`)).toBe(false);
      expect(await reading(writer.pid)).toMatchObject({ started, stopped: true });
      expect(new DiskPauses(dir).needsReconcile()).toBe(true);
    } finally {
      sent.mockRestore();
      vi.mocked(readProcesses).mockImplementation(real.readProcesses);
      await writer.end();
    }
  },
);
