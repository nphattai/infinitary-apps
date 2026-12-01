// @vitest-environment node
import { spawn } from "node:child_process";
import { once } from "node:events";
import { mkdirSync, mkdtempSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { expect, test } from "vitest";
import { hostEnv } from "../hostEnv";
import { DiskBrake } from "./diskBrake";
import { DiskPauses } from "./diskPauses";
import { ProcessAttribution, readProcesses } from "./processResources";
import { processRoots } from "./processRoots";

const runsHere = process.platform === "darwin" || process.platform === "linux";
const MIB = 1024 ** 2;
const FILE_FOLLOWER = `
  const fs = require('node:fs');
  const file = fs.openSync(process.argv[1], 'a+');
  fs.writeSync(file, Buffer.alloc(1048576, 48));
  console.log('ready');
  require('node:readline').createInterface({ input: process.stdin }).on('line', () => {
    const bytes = Buffer.alloc(1048576);
    fs.readSync(file, bytes, 0, bytes.length, 0);
    fs.writeSync(file, bytes);
    console.log('appended');
  });`;

// INF-7973: a paused task writer survives a service restart and only the task's close ends it.
test.skipIf(!runsHere)(
  "pauses the sustained native writer, not a burst or an unowned writer",
  async () => {
    const dir = mkdtempSync(join(tmpdir(), "infinitary-disk-brake-"));
    const temp = join(dir, "temp");
    mkdirSync(temp);
    const device = statSync(temp, { bigint: true }).dev;
    const releases: (() => void)[] = [];
    const children: ReturnType<typeof spawn>[] = [];
    const start = async (name: string, owner?: string, protect = false) => {
      const child = spawn(process.execPath, ["-e", FILE_FOLLOWER, join(temp, `${name}.log`)], {
        cwd: temp,
        stdio: ["pipe", "pipe", "inherit"],
        env: hostEnv(),
      });
      children.push(child);
      const lines = createInterface({ input: child.stdout });
      await once(lines, "line");
      const pid = child.pid;
      if (!pid) throw new Error("The file follower did not start");
      if (owner) releases.push(processRoots.add(pid, owner, protect));
      return {
        pid,
        append: async () => {
          const written = once(lines, "line");
          child.stdin.write("append\n");
          await written;
        },
      };
    };
    try {
      const writer = await start("build", "build-task");
      const burst = await start("linker", "build-task");
      const idle = await start("idle", "other-task");
      const model = await start("claude", "other-task", true);
      const unowned = await start("outside");
      const ids = [writer.pid, burst.pid, idle.pid, model.pid, unowned.pid];
      const tasks = () =>
        ["build-task", "other-task"].map((taskId) => ({
          taskId,
          root: dir,
          temp,
          evidence: join(dir, "evidence"),
        }));
      const pauses = new DiskPauses(dir);
      const brake = new DiskBrake({ tasks, pauses });
      const attribution = new ProcessAttribution();
      const source = async () => {
        const processes = (await readProcesses()) ?? [];
        return { processes, owners: attribution.owners(processes, processRoots.read()) };
      };
      const sample = (tick: number, freeBytes: number) =>
        brake.sample(
          tick * 15_000,
          {
            incomplete: false,
            volumes: [
              {
                device,
                mountIdentity: "disposable-work-volume",
                volumeIdentity: "0".repeat(64),
                freeBytes,
                totalBytes: 64 * MIB,
                location: { kind: "app-data" },
              },
            ],
          },
          source,
        );
      for (let tick = 0; tick <= 8; tick++) {
        await writer.append();
        await model.append();
        await unowned.append();
        if (tick === 2) await burst.append();
        await sample(tick, (32 - tick) * MIB);
        expect(pauses.observed()).toHaveLength(0);
      }
      await writer.append();
      await model.append();
      await unowned.append();
      await sample(9, 23 * MIB);
      await expect
        .poll(async () =>
          (await readProcesses())
            ?.filter((row) => ids.includes(row.pid) && row.stopped)
            .map((row) => row.pid),
        )
        .toEqual([writer.pid]);
      const resumed = new DiskPauses(dir);
      expect(resumed.observed()).toEqual([
        {
          id: expect.any(String),
          at: expect.any(Number),
          taskId: "build-task",
          program: "node",
          file: { path: "build.log", root: "temp" },
        },
      ]);
      await sample(10, 50 * MIB);
      expect((await readProcesses())?.find(({ pid }) => pid === writer.pid)?.stopped).toBe(true);
      await resumed.end("build-task");
      expect(
        (await readProcesses())?.some(({ pid, exited }) => pid === writer.pid && !exited),
      ).toBe(false);
      const afterClose = new DiskPauses(dir);
      const delivered = afterClose.observed();
      expect(delivered.map(({ taskId }) => taskId)).toEqual(["build-task"]);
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
      rmSync(dir, { recursive: true, force: true });
    }
  },
  35_000,
);
