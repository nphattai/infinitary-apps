import { execFileSync } from "node:child_process";
import { EventEmitter } from "node:events";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { waitCap } from "../../../tests/helpers/budgets";
import { deferred } from "../../../tests/helpers/deferred";
import { scratchDir } from "../../../tests/helpers/scratchDirs";
import { hostEnv } from "../hostEnv";
import { forkChildProcess } from "./forkChildProcess";

// Batch #154: a pending AXI reply can reach Node before the parent sees IPC close.
it("survives a reply after the peer closes IPC but before the parent sees it", async () => {
  const entry = join(scratchDir("infinitary-fork-close-"), "command.cjs");
  writeFileSync(
    entry,
    `const net = require('node:net');
     const server = net.createServer(socket => {
       server.close();
       process.once('disconnect', () => socket.end('peer disconnected'));
       process.disconnect();
     });
     server.listen(0, '127.0.0.1', () => process.send({ port: server.address().port }));`,
  );
  const child = forkChildProcess(entry).spawn();
  const ready = deferred<string>();
  const exit = deferred<number | null>();
  child.onExit(exit.resolve);
  child.onMessage((message) => {
    try {
      const { port } = message as { port: number };
      // Keep the parent's event loop in this turn until the separate socket confirms closure.
      const marker = execFileSync(
        process.execPath,
        [
          "-e",
          "require('node:net').connect(+process.argv[1], '127.0.0.1').pipe(process.stdout)",
          String(port),
        ],
        { env: hostEnv(), encoding: "utf8", timeout: waitCap(5_000) },
      );
      child.postMessage({ type: "result", id: 1, reply: { kind: "ok" } });
      ready.resolve(marker);
    } catch (error) {
      ready.reject(error instanceof Error ? error : new Error(String(error)));
    }
  });
  try {
    const marker = await Promise.race([
      ready.promise,
      exit.promise.then(() => {
        throw new Error("Command exited before the reply was attempted");
      }),
    ]);
    expect(marker).toBe("peer disconnected");
    const exitCode = await exit.promise;
    console.info(
      "Late fork reply proof",
      JSON.stringify({ marker, replyAttempted: true, exitCode }),
    );
  } finally {
    child.kill();
    await exit.promise;
  }
});

describe("forkChildProcess exit and error lifecycle", () => {
  it("invokes late onExit listeners immediately with cached code when a fast child exits before registration", async () => {
    const entry = join(scratchDir("infinitary-fork-fast-exit-"), "fast-exit.cjs");
    writeFileSync(entry, "process.exit(42);\n");

    const spawned = forkChildProcess(entry, { stdio: "ignore" }).spawn();
    const pid = spawned.pid;
    expect(pid).toBeGreaterThan(0);

    // Wait until the OS process has actually terminated before registering onExit.
    const deadline = Date.now() + waitCap(5_000);
    while (Date.now() < deadline) {
      let alive = true;
      try {
        process.kill(pid ?? 0, 0);
      } catch {
        alive = false;
      }
      if (!alive) break;
      await new Promise((resolve) => setTimeout(resolve, 15));
    }
    // Give Node's libuv exit watcher a moment to emit "exit" on the ChildProcess object.
    await new Promise((resolve) => setTimeout(resolve, 100));

    const lateExit = deferred<number | null>();
    spawned.onExit(lateExit.resolve);
    const code = await Promise.race([
      lateExit.promise,
      new Promise<never>((_, reject) =>
        setTimeout(() => reject(new Error("late onExit listener was dropped")), waitCap(2_000)),
      ),
    ]);
    expect(code).toBe(42);
  });

  it("handles child 'error' events cleanly without crashing and notifies onExit with null", async () => {
    vi.resetModules();
    const fakeChild = new EventEmitter() as EventEmitter & {
      pid: number;
      connected: boolean;
      send: ReturnType<typeof vi.fn>;
      kill: ReturnType<typeof vi.fn>;
    };
    fakeChild.pid = 424242;
    fakeChild.connected = false;
    fakeChild.send = vi.fn();
    fakeChild.kill = vi.fn();

    vi.doMock("node:child_process", async (importOriginal) => {
      const actual = await importOriginal<typeof import("node:child_process")>();
      return {
        ...actual,
        fork: () => fakeChild,
      };
    });

    try {
      const { forkChildProcess: mockedForkChildProcess } = await import("./forkChildProcess");
      const spawned = mockedForkChildProcess("/nonexistent/worker.mjs", {
        stdio: "ignore",
      }).spawn();

      const seenCodes: Array<number | null> = [];
      spawned.onExit((code) => seenCodes.push(code));

      // Must not throw an unhandled 'error' event.
      fakeChild.emit("error", new Error("spawn ENOENT"));
      expect(seenCodes).toEqual([null]);

      // Subsequent late onExit registration must also receive cached null.
      const late = deferred<number | null>();
      spawned.onExit(late.resolve);
      expect(await late.promise).toBeNull();
    } finally {
      vi.doUnmock("node:child_process");
      vi.resetModules();
    }
  });
});
