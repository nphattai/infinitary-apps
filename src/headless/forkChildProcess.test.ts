import { EventEmitter } from "node:events";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { scratchDir } from "../../tests/helpers/scratchDirs";
import { forkChildProcess } from "../core/sql/forkChildProcess";

vi.setConfig({ testTimeout: 10_000 });

afterEach(() => {
  vi.restoreAllMocks();
  vi.resetModules();
  vi.doUnmock("node:child_process");
});

describe("forkChildProcess (S3)", () => {
  it("schedules late onExit callbacks via microtask when child has already exited", async () => {
    const entry = join(scratchDir("infinitary-fork-late-exit-"), "fast-exit.cjs");
    writeFileSync(entry, "process.exit(42);\n");

    const proc = forkChildProcess(entry, { stdio: "ignore" }).spawn();
    const firstExit = await new Promise<number | null>((resolve) => {
      proc.onExit((code) => resolve(code));
    });
    expect(firstExit).toBe(42);

    const lateExit = await new Promise<number | null>((resolve) => {
      let synchronous = true;
      proc.onExit((code) => {
        expect(synchronous).toBe(false);
        resolve(code);
      });
      synchronous = false;
    });
    expect(lateExit).toBe(42);
  });

  it("attaches a child error listener so async spawn/IPC errors notify onExit without crashing", async () => {
    const fakeChild = new EventEmitter() as EventEmitter & {
      pid: number;
      connected: boolean;
      kill: ReturnType<typeof vi.fn>;
      send: ReturnType<typeof vi.fn>;
    };
    fakeChild.pid = 43210;
    fakeChild.connected = false;
    fakeChild.kill = vi.fn();
    fakeChild.send = vi.fn();

    vi.resetModules();
    vi.doMock("node:child_process", () => ({
      fork: () => fakeChild,
    }));

    const { forkChildProcess: mockedFork } = await import("../core/sql/forkChildProcess");
    const proc = mockedFork("/nonexistent/worker.cjs", { stdio: "ignore" }).spawn();

    expect(fakeChild.listenerCount("error")).toBeGreaterThanOrEqual(1);

    const exitCodes: Array<number | null> = [];
    proc.onExit((code) => exitCodes.push(code));

    fakeChild.emit("error", new Error("EMFILE: too many open files"));
    // Duplicate exit after error must not double-notify listeners.
    fakeChild.emit("exit", 1);

    expect(exitCodes).toEqual([null]);

    const lateCode = await new Promise<number | null>((resolve) => {
      proc.onExit(resolve);
    });
    expect(lateCode).toBeNull();
  });
});
