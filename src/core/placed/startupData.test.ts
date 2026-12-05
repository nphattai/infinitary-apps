import { statfs } from "node:fs/promises";
import { freemem, totalmem } from "node:os";
import { PROTOCOL_VERSION } from "@shared/ipc";
import { panelComputerResources, RESOURCE_ORDER } from "@shared/resources";
import { expect, it } from "vitest";
import { ComputerResourceFeed } from "./computerResourceFeed";
import { ComputerResources } from "./computerResources";
import { ResourceSampler } from "./resourceSampler";
import type { WorkDevices } from "./workDevices";

it.skipIf(process.platform !== "darwin")(
  "reads the home Mac's startup Data volume through the panel projection (PERS-7)",
  async () => {
    const sampler = new ResourceSampler({
      memory: () => ({ totalBytes: totalmem(), freeBytes: freemem() }),
    });
    const resources = new ComputerResources({
      local: sampler,
      work: {
        inReach: () => false,
        onWorkDevice: () => () => {},
      } as unknown as WorkDevices,
    });
    const feed = new ComputerResourceFeed({
      resources,
      computers: () => [{ computerId: null, label: "Home" }],
      onComputers: () => () => {},
      onContact: () => () => {},
      emit: () => {},
    });
    try {
      const view = panelComputerResources(await feed.readCurrent());
      const reading = view.computers[0]?.reading;
      expect(reading?.status).toBe("fresh");
      if (reading?.status !== "fresh") return;
      const storage = reading.observation.startupData;
      const volume = await statfs("/System/Volumes/Data", { bigint: true });
      expect(storage?.totalBytes).toBe(Number(volume.blocks * volume.bsize));
      expect(storage?.availableBytes).toBeGreaterThanOrEqual(0);
      expect(storage?.availableBytes).toBeLessThanOrEqual(Number(volume.blocks * volume.bsize));
      console.log("Home panel resource reading:", JSON.stringify(reading));
    } finally {
      feed.dispose();
      resources.dispose();
    }
  },
);

it("serves a peer's startup Data bytes and retains CPU and RAM for an older peer (PERS-7)", async () => {
  const sample = {
    epoch: "4f0c2a8e-6b1d-4c3e-9a57-2d8f1e0b7c64",
    sequence: 1,
    status: "sampled" as const,
    sampleMs: 250,
    cpu: { logicalCpus: 10, idleFraction: 0.4 },
    memory: { totalBytes: 25_769_803_776, freeBytes: 2_147_483_648 },
  };
  const storage = { availableBytes: 107_374_182_400, totalBytes: 494_384_795_648 };
  const resources = new ComputerResources({
    local: { read: async () => sample },
    work: {
      ask: async (id: string, channel: string) => {
        expect(channel).toBe(RESOURCE_ORDER);
        return id === "new-mac" ? { ...sample, startupData: storage } : sample;
      },
      inReach: () => true,
      version: () => ({ contract: PROTOCOL_VERSION, changes: [] }),
      onWorkDevice: () => () => {},
    } as unknown as WorkDevices,
    now: () => 1000,
  });
  try {
    await Promise.all([resources.refresh("new-mac"), resources.refresh("old-mac")]);
    const view = panelComputerResources({
      computers: ["new-mac", "old-mac"].map((computerId) => ({
        computerId,
        label: computerId,
        reading: resources.read(computerId),
      })),
    });
    expect(view.computers[0]?.reading).toMatchObject({
      status: "fresh",
      observation: {
        cpu: sample.cpu,
        memory: { totalBytes: sample.memory.totalBytes },
        startupData: storage,
      },
    });
    expect(view.computers[1]?.reading).toMatchObject({
      status: "fresh",
      observation: { cpu: sample.cpu, memory: { totalBytes: sample.memory.totalBytes } },
    });
    const older = view.computers[1]?.reading;
    expect(older?.status === "fresh" && older.observation.startupData).toBeUndefined();
  } finally {
    resources.dispose();
  }
});
