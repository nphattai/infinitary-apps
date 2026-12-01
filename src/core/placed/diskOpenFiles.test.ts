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

test.skipIf(process.platform !== "linux")(
  "retains a native writable descriptor without its label but rejects an unreadable inventory",
  async () => {
    const folder = await realpath(scratchDir("infinitary-brake-proc-"));
    const buildLog = join(folder, "build.log");
    const packageLog = join(folder, "package.log");
    await using build = await open(buildLog, "a+");
    await using packaging = await open(packageLog, "a+");
    try {
      await build.writeFile("Building the desktop installer\n");
      await packaging.writeFile("Assembling the installer archive\n");
      denied.path = `/proc/${process.pid}/exe`;
      const readable = (await readDiskOpenFiles([], true)).filter(
        ({ path }) => path === buildLog || path === packageLog,
      );
      const writer = { pid: process.pid, program: "", read: true, write: true };
      expect(readable).toHaveLength(2);
      expect(readable).toEqual(
        expect.arrayContaining([
          expect.objectContaining({ ...writer, path: buildLog }),
          expect.objectContaining({ ...writer, path: packageLog }),
        ]),
      );

      denied.path = `/proc/${process.pid}/fdinfo/${build.fd}`;
      expect(await readDiskOpenFiles([], true)).toEqual([]);
    } finally {
      denied.path = "";
    }
  },
);
