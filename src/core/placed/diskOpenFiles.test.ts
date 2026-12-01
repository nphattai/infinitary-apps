// @vitest-environment node
import { open, realpath } from "node:fs/promises";
import { join } from "node:path";
import { expect, test, vi } from "vitest";
import { scratchDir } from "../../../tests/helpers/scratchDirs";
import { readDiskOpenFiles } from "./diskOpenFiles";

const denied = vi.hoisted(() => ({ path: "" }));

vi.mock("./openFiles", async (load) => ({
  ...(await load<typeof import("./openFiles")>()),
  procPids: async () => [process.pid],
}));

vi.mock("node:fs/promises", async (load) => {
  const fs = await load<typeof import("node:fs/promises")>();
  const check = (path: unknown) => {
    if (path === denied.path)
      throw Object.assign(new Error("Permission denied"), { code: "EACCES" });
  };
  return {
    ...fs,
    readlink: async (...args: Parameters<typeof fs.readlink>) => {
      check(args[0]);
      return fs.readlink(...args);
    },
    readFile: async (...args: Parameters<typeof fs.readFile>) => {
      check(args[0]);
      return fs.readFile(...args);
    },
  };
});

// Hosted run 46749337213: denial at the optional label lookup must not discard readable descriptor evidence.
test.skipIf(process.platform !== "linux")(
  "retains a native writable descriptor without its label but rejects an unreadable inventory",
  async () => {
    const folder = await realpath(scratchDir("infinitary-brake-proc-"));
    const path = join(folder, "build.log");
    const file = await open(path, "a+");
    try {
      await file.writeFile("Building the desktop installer\n");
      denied.path = `/proc/${process.pid}/exe`;
      const readable = (await readDiskOpenFiles([], true)).find((entry) => entry.path === path);
      expect(readable).toMatchObject({ pid: process.pid, program: "", read: true, write: true });

      denied.path = `/proc/${process.pid}/fdinfo/${file.fd}`;
      expect(await readDiskOpenFiles([], true)).toEqual([]);
    } finally {
      denied.path = "";
      await file.close();
    }
  },
);
