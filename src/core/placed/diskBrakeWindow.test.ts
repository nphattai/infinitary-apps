import { expect, test } from "vitest";
import { DiskBrakeWindow } from "./diskBrakeWindow";
import type { DiskFile } from "./diskOpenFiles";
import type { VolumeSpace } from "./diskVolumes";

const MIB = 1024 ** 2;
const volume: VolumeSpace = {
  device: 16777238n,
  freeBytes: 10_400 * MIB,
  totalBytes: 262_144 * MIB,
  mountIdentity: "work-volume",
  volumeIdentity: "b7db4d3eee69de9958f7429d0c8edc58fec8d635d9e8088803b9a5c5ad759cf139",
  location: { kind: "work-area" },
};
const log: DiskFile = {
  pid: 14410,
  program: "tail",
  path: "/work/installer/temp/build.log",
  device: volume.device,
  inode: 30899636n,
  sizeBytes: 72 * MIB,
  read: true,
  write: true,
};
const owner = { taskId: "installer", started: "Tue Dec  1 11:06:54 2026" };

function windowRun(
  free: readonly number[],
  sizes: readonly number[],
  allocated = sizes,
  writer = log,
  competingWriter?: DiskFile,
) {
  const window = new DiskBrakeWindow();
  return free.map((mib, index) => {
    const at = 15_000 * index;
    const falling = window.falling(at, [{ ...volume, freeBytes: mib * MIB }]);
    return window
      .observe(
        at,
        falling,
        [
          {
            ...writer,
            sizeBytes: (sizes[index] ?? 0) * MIB,
            allocatedBytes: (allocated[index] ?? 0) * MIB,
          },
          ...(competingWriter ? [competingWriter] : []),
        ],
        new Map([[writer.pid, owner]]),
      )
      .map(({ pid }) => pid);
  });
}

// INF-7973's approved disk floor: the writer's own rate, not the volume's, establishes urgency.
test("a fast disk fall does not pause a slower writer and steady low space never pauses", () => {
  const falling = [10500, 10200, 9900, 9600, 9300, 9000, 8700, 8400, 8100, 7800, 7500];
  const slowerWriter = [72, 75, 78, 81, 84, 87, 90, 93, 96, 99, 102];
  const fastWriter = [72, 372, 672, 972, 1272, 1572, 1872, 2172, 2472, 2772, 3072];
  expect(windowRun(falling, slowerWriter).flat()).toEqual([]);
  expect(
    windowRun(
      falling.map(() => 7500),
      fastWriter,
    ).flat(),
  ).toEqual([]);
  expect(
    windowRun(
      falling,
      fastWriter,
      fastWriter.map(() => 72),
    ).flat(),
  ).toEqual([]);
  const allocationWithSparseExtension = [
    72, 372, 672, 972, 1272, 1272, 1572, 1872, 2172, 2472, 2772,
  ];
  const unevenAllocation = windowRun(falling, fastWriter, allocationWithSparseExtension);
  expect(unevenAllocation.slice(0, 10).flat()).toEqual([]);
  expect(unevenAllocation[10]).toEqual([14410]);
  const qualified = windowRun(falling, fastWriter);
  expect(qualified.slice(0, 10).flat()).toEqual([]);
  expect(qualified[10]).toEqual([14410]);
});

// INF-7973 only pauses a named sole task writer. Linux can read a descriptor without its executable label.
test("unnamed descriptors can veto a pause but cannot qualify for one", () => {
  const falling = [10500, 10200, 9900, 9600, 9300, 9000, 8700, 8400, 8100, 7800, 7500];
  const fastWriter = [72, 372, 672, 972, 1272, 1572, 1872, 2172, 2472, 2772, 3072];
  const unnamed = { ...log, program: "" };
  expect(windowRun(falling, fastWriter, fastWriter, unnamed).flat()).toEqual([]);
  expect(
    windowRun(falling, fastWriter, fastWriter, log, { ...unnamed, pid: 14411 }).flat(),
  ).toEqual([]);
});
