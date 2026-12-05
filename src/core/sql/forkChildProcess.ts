import { fork } from "node:child_process";
import { createInterface } from "node:readline";
import type { HostChildProcess, HostChildSpawner } from "../host";

export type ForkChildOptions = {
  stdio?: "inherit" | "ignore" | "pipe";
  serialization?: "json" | "advanced";
};

type OutputListener = Parameters<NonNullable<HostChildProcess["onOutput"]>>[0];

/**
 * A `HostChildSpawner` over Node's own `fork`, for a host with no Electron:
 * a headless core and the tests. The Electron app spawns a utility process
 * instead (src/main/host/electronHost.ts), because the packaged binary's
 * run-as-node fuse is off and `fork` would start the whole app.
 */
export function forkChildProcess(
  entryPath: string,
  options: ForkChildOptions = {},
): HostChildSpawner {
  const stdioMode = options.stdio ?? "inherit";
  const stdio: ["ignore", "inherit" | "ignore" | "pipe", "inherit" | "ignore" | "pipe", "ipc"] =
    stdioMode === "pipe"
      ? ["ignore", "pipe", "pipe", "ipc"]
      : stdioMode === "ignore"
        ? ["ignore", "ignore", "ignore", "ipc"]
        : ["ignore", "inherit", "inherit", "ipc"];

  return {
    spawn: (): HostChildProcess => {
      const child = fork(entryPath, [], {
        execArgv: [],
        stdio,
        ...(options.serialization ? { serialization: options.serialization } : {}),
      });
      let stopped = false;
      let exited = false;
      let exitCode: number | null = null;
      const stop = (): void => {
        if (stopped) return;
        stopped = true;
        child.kill("SIGKILL");
      };
      const exitListeners: ((code: number | null) => void)[] = [];
      const outputListeners: OutputListener[] = [];
      const finish = (code: number | null): void => {
        if (exited) return;
        exited = true;
        stopped = true;
        exitCode = code;
        for (const listener of [...exitListeners]) listener(code);
      };
      child.once("exit", (code) => {
        finish(code);
      });
      child.once("error", () => {
        if (child.exitCode === null && child.signalCode === null) {
          child.kill("SIGKILL");
        }
        finish(null);
      });
      if (stdioMode === "pipe") {
        for (const [stream, readable] of [
          ["stdout", child.stdout],
          ["stderr", child.stderr],
        ] as const) {
          if (!readable) continue;
          createInterface({ input: readable, crlfDelay: Number.POSITIVE_INFINITY }).on(
            "line",
            (line) => {
              for (const listener of outputListeners) listener(stream, line);
            },
          );
        }
      }
      return {
        pid: child.pid,
        postMessage: (message) => {
          if (stopped || !child.connected) return;
          // The peer can close before Node updates `connected`. Retire the child
          // on a failed write so its owner gets the same exit as any interruption.
          child.send(message as never, (error) => {
            if (error) stop();
          });
        },
        onMessage: (listener) => child.on("message", listener),
        onExit: (listener) => {
          if (exited) {
            queueMicrotask(() => listener(exitCode));
            return;
          }
          exitListeners.push(listener);
        },
        ...(stdioMode === "pipe"
          ? {
              onOutput: (listener: OutputListener) => {
                outputListeners.push(listener);
              },
            }
          : {}),
        kill: stop,
      };
    },
  };
}
