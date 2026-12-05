import { spawnSync } from "node:child_process";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { SPELLINGS } from "@shared/codeNames";
import {
  CHANGES_LIMIT,
  COMMAND_PATH,
  CONNECTION_CLOSE,
  CONNECTION_MAX_FRAME_BYTES,
  CONNECTION_PATH,
  CONNECTION_PORT,
  type HomeFrame,
  LOCAL_DOOR_FILES,
  LOCAL_DOOR_FOLDER,
  LOCAL_DOOR_KEY_HEADER,
  listedChanges,
} from "@shared/connection";
import { HOME } from "@shared/deviceNames";
import {
  CORE_INVOKE_CHANNELS,
  CORE_PUSH_CHANNELS,
  HOST_INVOKE_CHANNELS,
  INVOKE_CHANNELS,
  invokeContract,
  PROGRAM_ONLY_CHANNELS,
  PROTOCOL_MAJORS_BEHIND,
  PROTOCOL_VERSION,
  VIEW_FLOOR,
} from "@shared/ipc";
import { presetKeymap } from "@shared/keymap";
import { OWN_WINDOW_WORDS, type OwnWindowAsk, type OwnWindowAsked } from "@shared/ownWindow";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { checkScripts } from "../../scripts/check-changed";
import { classify, oldNamesIn } from "../../scripts/old-names";
import { claimedPort } from "../helpers/claimedPort";
import {
  createGeneratorSandbox,
  LOCAL_DOOR_SWIFT_REL,
  PHONE_CONTRACT_SWIFT_REL,
  parseSwiftDotCaseSet,
  parseSwiftEnumCases,
  parseSwiftStaticValue,
  parseSwiftStringArray,
  parseSwiftSwitchTrueCases,
} from "./helpers/contractSandbox";
import {
  createIsolatedDaemonPaths,
  ensureHeadlessBuilt,
  REPO_ROOT,
  reapAllDaemons,
  spawnHeadlessDaemon,
} from "./helpers/daemonHarness";
import {
  buildHelloFrame,
  ClosedBeforeWelcomeError,
  connectLocalDoorClient,
  createWireFrameReader,
  defaultHelloChangeLists,
  type LocalDoorClient,
  openLocalDoorWebSocket,
  rawPinnedHttpsPost,
  readContractChangeNames,
  UpgradeRefusedError,
  type WireDoorClient,
} from "./helpers/localDoorClient";
import {
  HYBRID_MOCK_MODEL_ID,
  type MockProviderHandle,
  startHybridMockProvider,
} from "./helpers/mockProvider";
import {
  connectPairedViewClient,
  type PairedViewClient,
  pairRemoteMacView,
} from "./helpers/pairedViewClient";

vi.setConfig({ testTimeout: 30_000 });

type TrackableClient = LocalDoorClient | PairedViewClient | WireDoorClient;

const activeClients = new Set<TrackableClient>();
const activeProviders = new Set<MockProviderHandle>();

function trackClient<T extends TrackableClient>(client: T): T {
  activeClients.add(client);
  return client;
}

function trackProvider(provider: MockProviderHandle): MockProviderHandle {
  activeProviders.add(provider);
  return provider;
}

type PublishedContractShape = {
  jsonSchemaDialect: string;
  protocolVersion: string;
  versionRule: { viewFloor: number; majorsBehind: number };
  connection: {
    port: number;
    path: string;
    maxFrameBytes: number;
    close: Record<string, number>;
    localDoor: {
      folder: string;
      files: Record<string, string>;
      keyHeader: string;
      commandPath: string;
    };
  };
  requests: Record<string, { effect: string; reach: string }>;
  pushes: Record<string, unknown>;
};

function readPublishedContract(): PublishedContractShape {
  return JSON.parse(
    readFileSync(join(REPO_ROOT, "docs/contract.json"), "utf8"),
  ) as PublishedContractShape;
}

async function waitForMockModelReady(client: LocalDoorClient): Promise<void> {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const models = await client.invoke("inf:models:available", []);
    if (models.some((model) => model.id === HYBRID_MOCK_MODEL_ID)) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error(`Timed out waiting for ${HYBRID_MOCK_MODEL_ID} in inf:models:available`);
}

function createOwnWindowAskPump(client: WireDoorClient) {
  const recordedAsks: OwnWindowAsk[] = [];
  let currentStartAtLogin = false;
  let answerFailureMessage: string | undefined;
  let pushCursor = 0;
  let stopped = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let wake: (() => void) | undefined;
  let pumpError: unknown;

  const drain = async (): Promise<void> => {
    while (pushCursor < client.pushes.length) {
      const entry = client.pushes[pushCursor];
      pushCursor += 1;
      if (entry?.channel !== "inf:own-window:ask") continue;
      const { id, ask } = entry.payload as OwnWindowAsked;
      recordedAsks.push(ask);
      if (answerFailureMessage !== undefined) {
        await client.invoke("inf:own-window:answer", [
          id,
          { kind: "failed", message: answerFailureMessage },
        ]);
        continue;
      }
      if (ask.kind !== "start-at-login") continue;
      if (ask.set !== undefined) currentStartAtLogin = ask.set;
      await client.invoke("inf:own-window:answer", [
        id,
        { kind: "start-at-login", enabled: currentStartAtLogin },
      ]);
    }
  };

  const loop = (async () => {
    try {
      while (!stopped) {
        await drain();
        if (stopped) break;
        await new Promise<void>((resolve) => {
          wake = resolve;
          timer = setTimeout(() => {
            timer = undefined;
            wake = undefined;
            resolve();
          }, 15);
        });
      }
    } catch (error) {
      pumpError = error;
    }
  })();

  return {
    recordedAsks,
    setFailureMessage(message: string) {
      answerFailureMessage = message;
    },
    error: () => pumpError,
    stop: async () => {
      stopped = true;
      if (timer !== undefined) {
        clearTimeout(timer);
        timer = undefined;
      }
      wake?.();
      wake = undefined;
      await loop;
    },
  };
}

beforeAll(async () => {
  await ensureHeadlessBuilt();
});

afterEach(async () => {
  await Promise.all([...activeClients].map((client) => client.close().catch(() => undefined)));
  activeClients.clear();
  await reapAllDaemons();
  await Promise.all(
    [...activeProviders].map((provider) => provider.close().catch(() => undefined)),
  );
  activeProviders.clear();
});

describe("F5: Extended Local Door Contract (home + hello)", () => {
  describe("Tier 1 (Happy Path)", () => {
    it("publishes accurate schema metadata, 392 core requests (39 home), 38 pushes, and zero host channels in docs/contract.json", () => {
      const contract = readPublishedContract();
      expect(contract.jsonSchemaDialect).toBe("https://json-schema.org/draft/2020-12/schema");
      expect(contract.protocolVersion).toBe(PROTOCOL_VERSION);
      expect(contract.versionRule.viewFloor).toBe(VIEW_FLOOR);
      expect(contract.versionRule.majorsBehind).toBe(PROTOCOL_MAJORS_BEHIND);
      expect(contract.connection.port).toBe(CONNECTION_PORT);
      expect(contract.connection.path).toBe(CONNECTION_PATH);
      expect(contract.connection.maxFrameBytes).toBe(CONNECTION_MAX_FRAME_BYTES);
      expect(contract.connection.close).toEqual(CONNECTION_CLOSE);
      expect(contract.connection.localDoor).toEqual({
        folder: LOCAL_DOOR_FOLDER,
        files: LOCAL_DOOR_FILES,
        keyHeader: LOCAL_DOOR_KEY_HEADER,
        commandPath: COMMAND_PATH,
      });

      const publishedRequests = Object.keys(contract.requests).sort();
      expect(publishedRequests).toEqual([...CORE_INVOKE_CHANNELS].sort());
      expect(publishedRequests.length).toBe(392);
      for (const hostChannel of HOST_INVOKE_CHANNELS) {
        expect(publishedRequests).not.toContain(hostChannel);
      }

      const publishedHome = publishedRequests.filter(
        (channel) => contract.requests[channel]?.reach === "home",
      );
      const expectedHome = CORE_INVOKE_CHANNELS.filter(
        (channel) => invokeContract[channel].reach === "home",
      ).sort();
      expect(publishedHome).toEqual(expectedHome);
      expect(publishedHome.length).toBe(39);

      const publishedPushes = Object.keys(contract.pushes).sort();
      expect(publishedPushes).toEqual([...CORE_PUSH_CHANNELS].sort());
      expect(publishedPushes.length).toBe(38);
    });

    it("authenticates system: macos + CONTRACT_CHANGES hello handshake with full access and sorted welcome changes", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: {
            system: "macos",
            chip: "arm64",
            as: "view",
            protocolVersion: PROTOCOL_VERSION,
          },
        }),
      );

      expect(client.welcome.protocolVersion).toBe(PROTOCOL_VERSION);
      expect(client.welcome.access).toBe("full");
      expect(client.welcome.startedByCommand).toBeUndefined();
      expect(client.welcome.spellings).toEqual([...SPELLINGS]);
      const allChangeNames = readContractChangeNames();
      expect(allChangeNames.length).toBe(264);
      expect(client.welcome.changes).toEqual(allChangeNames);

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("partitions hello and welcome frames into CHANGES_LISTED_FIRST (256) and laterChanges (8) on the wire", async () => {
      const lists = defaultHelloChangeLists();
      expect(lists.changes?.length).toBe(CHANGES_LIMIT);
      expect(lists.laterChanges).toEqual([
        "automation-preview-rule",
        "batch-controls",
        "custom-home-checks",
        "firstmate-on-task-view",
        "fseventsd-auto-restart",
        "later-changes",
        "resource-read-without-fseventsd",
        "standby-secrets-hybrid",
      ]);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const { ws } = await openLocalDoorWebSocket(daemon.paths.localDoorDir);
      try {
        const rawWelcomePromise = new Promise<Extract<HomeFrame, { t: "welcome" }>>(
          (resolve, reject) => {
            const reader = createWireFrameReader();
            const cleanup = () => {
              ws.off("message", onMessage);
              ws.off("error", onError);
            };
            const onError = (error: Error) => {
              cleanup();
              reject(error);
            };
            const onMessage = (data: unknown, isBinary: boolean) => {
              if (isBinary) return;
              try {
                const frame = reader.read(data);
                if (frame === undefined) return;
                cleanup();
                if (frame.t !== "welcome") {
                  reject(new Error(`Expected welcome frame, got ${frame.t}`));
                  return;
                }
                resolve(frame);
              } catch (error) {
                cleanup();
                reject(error);
              }
            };
            ws.on("message", onMessage);
            ws.once("error", onError);
          },
        );

        const helloPayload = buildHelloFrame({ system: "macos", chip: "arm64" });
        expect((helloPayload.changes as string[]).length).toBe(256);
        expect((helloPayload.laterChanges as string[]).length).toBe(8);
        ws.send(JSON.stringify(helloPayload));

        const rawWelcome = await rawWelcomePromise;
        expect(rawWelcome.changes?.length).toBe(256);
        expect(rawWelcome.laterChanges).toEqual(lists.laterChanges);
        const combined = listedChanges(rawWelcome);
        expect(combined.changes).toEqual(readContractChangeNames());
      } finally {
        ws.close();
      }
      await daemon.stop("SIGTERM");
    });

    it("delivers capability-gated payloads (crewGrouping) and unnumbered live inf:event frames with MockProvider", async () => {
      const provider = trackProvider(
        await startHybridMockProvider({ replyText: "Harbor channel clear." }),
      );
      const paths = createIsolatedDaemonPaths("infinitary-f5-live-");
      provider.writeModelsJson(paths.userDataDir);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      await waitForMockModelReady(client);

      const setGroup = await client.invoke("inf:settings:crew-grouping:set", [
        { grouping: "project" },
      ]);
      expect(setGroup.grouping).toBe("project");
      const appearance = await client.invoke("inf:settings:appearance:get", []);
      expect(appearance.crewGrouping).toBe("project");

      const liveDeltaPromise = client.waitForLive(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "assistant_delta",
      );
      const replyPushPromise = client.waitForPush(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "firstmate_reply",
      );

      const converse = await client.invoke("inf:converse", ["Report harbor status."]);
      expect(converse.ok).toBe(true);

      const liveDelta = await liveDeltaPromise;
      expect(liveDelta.t).toBe("live");
      expect(liveDelta.payload).toMatchObject({
        type: "assistant_delta",
        text: "Harbor channel clear.",
      });
      const replyPush = await replyPushPromise;
      expect(replyPush.t).toBe("push");

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("grants Local Door unconditional full access at 15.0.0 while enforcing VIEW_FLOOR on paired remote views", async () => {
      const loopbackPort = await claimedPort();
      const paths = createIsolatedDaemonPaths("infinitary-f5-floor-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        env: { INFINITARY_CONNECTION_LOOPBACK_PORT: String(loopbackPort) },
        waitFor: "key",
      });

      const local15 = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: { protocolVersion: "15.0.0", system: "macos" },
        }),
      );
      expect(local15.welcome.access).toBe("full");

      const grant = await pairRemoteMacView(local15, loopbackPort);
      await local15.close();

      const paired15WithFloor = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: "15.0.0",
          system: "macos",
          viewFloor: 15,
        }),
      );
      expect(paired15WithFloor.welcome.access).toBe("full");
      await paired15WithFloor.close();

      const paired15NoFloor = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: "15.0.0",
          system: "macos",
        }),
      );
      expect(paired15NoFloor.welcome.access).toBe("read");
      await paired15NoFloor.close();

      const paired17WithFloor15 = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: "17.0.0",
          system: "macos",
          viewFloor: 15,
        }),
      );
      expect(paired17WithFloor15.welcome.access).toBe("full");
      await paired17WithFloor15.close();

      await daemon.stop("SIGTERM");
    });

    it("matches LocalDoorContract.generated.swift constants, 39 home requests, and 38 pushes against docs/contract.json", () => {
      const contract = readPublishedContract();
      const swift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");

      expect(parseSwiftStaticValue(swift, "LocalDoorContract", "version")).toBe(
        JSON.stringify(contract.protocolVersion),
      );
      expect(parseSwiftStaticValue(swift, "LocalDoorContract", "viewFloor")).toBe(
        String(contract.versionRule.viewFloor),
      );
      expect(parseSwiftStaticValue(swift, "LocalDoorContract", "system")).toBe('"macos"');
      expect(parseSwiftStaticValue(swift, "LocalDoorContract", "changesLimit")).toBe("256");

      const expectedHome = Object.keys(contract.requests)
        .filter((channel) => contract.requests[channel]?.reach === "home")
        .sort();
      const swiftHome = parseSwiftEnumCases(swift, "LocalDoorHomeRequest")
        .map((entry) => entry.rawValue)
        .sort();
      expect(swiftHome).toEqual(expectedHome);
      expect(swiftHome.length).toBe(39);

      const swiftPushes = parseSwiftEnumCases(swift, "LocalDoorPush")
        .map((entry) => entry.rawValue)
        .sort();
      expect(swiftPushes).toEqual(Object.keys(contract.pushes).sort());
      expect(swiftPushes.length).toBe(38);
    });
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("downgrades capabilities, sets startedByCommand at 15.0.0, and sends numbered inf:event pushes when changes are omitted or empty", async () => {
      const provider = trackProvider(
        await startHybridMockProvider({ replyText: "Legacy push delivery." }),
      );
      const paths = createIsolatedDaemonPaths("infinitary-f5-downgrade-");
      provider.writeModelsJson(paths.userDataDir);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
      const modern = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      await waitForMockModelReady(modern);
      await modern.invoke("inf:settings:crew-grouping:set", [{ grouping: "project" }]);
      await modern.close();

      const omittedChanges = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: { changes: null, laterChanges: null },
        }),
      );
      expect(omittedChanges.welcome.changes).toEqual(readContractChangeNames());
      expect(omittedChanges.welcome.startedByCommand).toBeUndefined();
      const omittedAppearance = await omittedChanges.invoke("inf:settings:appearance:get", []);
      expect(omittedAppearance.crewGrouping).toBeUndefined();
      expect(omittedAppearance.colorTheme).toBeUndefined();
      expect(omittedAppearance.ambientMusic).toBeUndefined();
      await omittedChanges.close();

      const legacy15 = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: {
            protocolVersion: "15.0.0",
            system: "macos",
            changes: [],
            laterChanges: [],
          },
        }),
      );
      expect(legacy15.welcome.startedByCommand).toBe(true);
      expect(legacy15.welcome.changes).toEqual(readContractChangeNames());
      const legacyAppearance = await legacy15.invoke("inf:settings:appearance:get", []);
      expect(legacyAppearance.crewGrouping).toBeUndefined();

      const numberedDeltaPromise = legacy15.waitForPush(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "assistant_delta",
      );
      const replyPushPromise = legacy15.waitForPush(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "firstmate_reply",
      );

      expect((await legacy15.invoke("inf:converse", ["Legacy push check."])).ok).toBe(true);
      const numberedDelta = await numberedDeltaPromise;
      expect(numberedDelta.t).toBe("push");
      expect(numberedDelta.seq).toBeGreaterThan(0);
      await replyPushPromise;
      expect(legacy15.lives.some((frame) => frame.channel === "inf:event")).toBe(false);

      await legacy15.close();
      await daemon.stop("SIGTERM");
    });

    it("enforces CHANGES_LIMIT (256) on changes while allowing >256 entries in laterChanges", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const { ws } = await openLocalDoorWebSocket(daemon.paths.localDoorDir);
      const overCapClosed = new Promise<number>((resolve) => {
        ws.once("close", (code) => resolve(code));
      });
      const overCap = Array.from({ length: CHANGES_LIMIT + 1 }, (_, i) => `synthetic-cap-${i}`);
      ws.send(JSON.stringify(buildHelloFrame({ changes: overCap, laterChanges: null })));
      expect(await overCapClosed).toBe(CONNECTION_CLOSE.protocol);

      const baseChanges = (defaultHelloChangeLists().changes ?? []).filter(
        (name) => name !== "crew-grouping",
      );
      baseChanges.push("later-changes");
      expect(baseChanges.length).toBe(CHANGES_LIMIT);
      const syntheticLater = [
        ...Array.from({ length: 300 }, (_, i) => `synthetic-later-${i}`),
        "crew-grouping",
      ];
      const client = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: { changes: baseChanges, laterChanges: syntheticLater },
        }),
      );
      expect(client.welcome.access).toBe("full");
      expect(client.welcome.changes).toEqual(readContractChangeNames());
      await client.invoke("inf:settings:crew-grouping:set", [{ grouping: "project" }]);
      const appearance = await client.invoke("inf:settings:appearance:get", []);
      expect(appearance.crewGrouping).toBe("project");

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("closes invalid hello schemas, as: work on Local Door, and duplicate hello frames with 4400", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const doorDir = daemon.paths.localDoorDir;

      const expectHelloReject4400 = async (
        overrides: Parameters<typeof connectLocalDoorClient>[1],
      ): Promise<number> => {
        try {
          await connectLocalDoorClient(doorDir, overrides);
          throw new Error("Expected hello to close with 4400");
        } catch (error) {
          if (error instanceof ClosedBeforeWelcomeError) {
            return error.code;
          }
          throw error;
        }
      };

      expect(await expectHelloReject4400({ hello: { protocolVersion: "16.0" } })).toBe(
        CONNECTION_CLOSE.protocol,
      );
      expect(await expectHelloReject4400({ hello: { system: "plan9" } })).toBe(
        CONNECTION_CLOSE.protocol,
      );
      expect(await expectHelloReject4400({ hello: { chip: "mips" } })).toBe(
        CONNECTION_CLOSE.protocol,
      );
      expect(await expectHelloReject4400({ hello: { viewFloor: -1 } })).toBe(
        CONNECTION_CLOSE.protocol,
      );
      expect(await expectHelloReject4400({ hello: { as: "work" } })).toBe(
        CONNECTION_CLOSE.protocol,
      );

      const validClient = trackClient(await connectLocalDoorClient(doorDir));
      const dupClosed = validClient.closed;
      validClient.sendRaw(JSON.stringify(buildHelloFrame()));
      expect((await dupClosed).code).toBe(CONNECTION_CLOSE.protocol);

      await daemon.stop("SIGTERM");
    });

    it("downgrades paired views outside VIEW_FLOOR window to read access while preserving READ_ONLY_ASKS inf:converse", async () => {
      const provider = trackProvider(
        await startHybridMockProvider({ replyText: "Read-only converse allowed." }),
      );
      const loopbackPort = await claimedPort();
      const paths = createIsolatedDaemonPaths("infinitary-f5-readonly-");
      provider.writeModelsJson(paths.userDataDir);

      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        env: { INFINITARY_CONNECTION_LOOPBACK_PORT: String(loopbackPort) },
        waitFor: "key",
      });

      const local = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      await waitForMockModelReady(local);
      const grant = await pairRemoteMacView(local, loopbackPort);
      await local.close();

      const pairedBelow = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: "14.0.0",
          system: "macos",
          viewFloor: 14,
        }),
      );
      expect(pairedBelow.welcome.access).toBe("read");

      const mutating = await pairedBelow.invokeRaw("inf:settings:crew-grouping:set", [
        { grouping: "project" },
      ]);
      expect(mutating.ok).toBe(false);
      if (!mutating.ok) {
        expect(mutating.error).toContain("only reads from a home");
      }

      const objectConverse = await pairedBelow.invokeRaw("inf:converse", [
        { text: "Object payload" },
      ]);
      expect(objectConverse.ok).toBe(false);
      if (!objectConverse.ok) {
        expect(objectConverse.error).toContain("only reads from a home");
      }

      const blankConverse = await pairedBelow.invokeRaw("inf:converse", ["   "]);
      expect(blankConverse.ok).toBe(false);
      if (!blankConverse.ok) {
        expect(blankConverse.error).toContain("only reads from a home");
      }

      const health = await pairedBelow.invoke("inf:app:healthcheck", []);
      expect(health.ok).toBe(true);

      const plainConverse = await pairedBelow.invoke("inf:converse", ["Hello across split"]);
      expect(plainConverse.ok).toBe(true);
      await pairedBelow.waitForPush(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "firstmate_reply",
      );
      await pairedBelow.close();

      const pairedAbove = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: "17.0.0",
          system: "macos",
          viewFloor: 17,
        }),
      );
      expect(pairedAbove.welcome.access).toBe("read");
      const aboveMutate = await pairedAbove.invokeRaw("inf:settings:crew-grouping:set", [
        { grouping: "computer" },
      ]);
      expect(aboveMutate.ok).toBe(false);
      await pairedAbove.close();

      await daemon.stop("SIGTERM");
    });

    it("refuses home-reach channels on paired remote macOS views even with system: macos, full access, and full CONTRACT_CHANGES", async () => {
      const loopbackPort = await claimedPort();
      const paths = createIsolatedDaemonPaths("infinitary-f5-remote-home-");
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        paths,
        env: { INFINITARY_CONNECTION_LOOPBACK_PORT: String(loopbackPort) },
        waitFor: "key",
      });

      const local = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const grant = await pairRemoteMacView(local, loopbackPort);
      await local.close();

      const remoteView = trackClient(
        await connectPairedViewClient(grant, {
          protocolVersion: PROTOCOL_VERSION,
          system: "macos",
          chip: "arm64",
        }),
      );
      expect(remoteView.welcome.access).toBe("full");

      const homeChannels = [
        "inf:own-window:here",
        "inf:settings:dictation:get",
        "inf:settings:keys:get",
        "inf:presence:get",
        "inf:voice:status",
        "inf:update:status",
        "inf:release-notes:list",
        "inf:secrets:rehearse",
      ] as const;

      for (const channel of homeChannels) {
        const res = await remoteView.invokeRaw(channel, []);
        expect(res.ok).toBe(false);
        if (!res.ok) {
          expect(res.error).toContain(`answered only on ${HOME.the}`);
        }
      }

      await remoteView.close();
      await daemon.stop("SIGTERM");
    });

    it("recognizes capabilities listed solely in laterChanges when changes is null", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const modern = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      await modern.invoke("inf:settings:crew-grouping:set", [{ grouping: "project" }]);
      await modern.close();

      const laterOnly = trackClient(
        await connectLocalDoorClient(daemon.paths.localDoorDir, {
          hello: { changes: null, laterChanges: ["crew-grouping", "later-changes"] },
        }),
      );
      expect(laterOnly.welcome.access).toBe("full");
      expect(laterOnly.welcome.changes).toEqual(readContractChangeNames());
      const appearance = await laterOnly.invoke("inf:settings:appearance:get", []);
      expect(appearance.crewGrouping).toBe("project");

      await laterOnly.close();
      await daemon.stop("SIGTERM");
    });
  });
});

describe("F6: Swift Contract Generator for home + views", () => {
  describe("Tier 1 (Happy Path)", () => {
    it("passes all three contract --check scripts and keeps them registered in package.json checkScripts", () => {
      const pkg = JSON.parse(readFileSync(join(REPO_ROOT, "package.json"), "utf8")) as {
        scripts: { check: string };
      };
      const registered = checkScripts(pkg.scripts.check).map((args) => args.join(" "));
      expect(registered).toContain("scripts/generate-contract.ts --check");
      expect(registered).toContain("scripts/generate-phone-contract.ts --check");
      expect(registered).toContain("scripts/generate-local-door-contract.ts --check");

      for (const script of [
        "scripts/generate-contract.ts",
        "scripts/generate-phone-contract.ts",
        "scripts/generate-local-door-contract.ts",
      ]) {
        const res = spawnSync(process.execPath, [join(REPO_ROOT, script), "--check"], {
          cwd: REPO_ROOT,
          encoding: "utf8",
          timeout: 25_000,
        });
        expect(res.status, `${script} --check stderr: ${res.stderr}`).toBe(0);
      }
    });

    it("exposes all 346 views + home channels in LocalDoorContract.generated.swift with matching .reach, .changes, and homeRequests", () => {
      const contract = readPublishedContract();
      const swift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");

      const expectedNonWork = Object.keys(contract.requests)
        .filter((channel) => contract.requests[channel]?.reach !== "work")
        .sort();
      const expectedHome = expectedNonWork.filter(
        (channel) => contract.requests[channel]?.reach === "home",
      );

      const requestCases = parseSwiftEnumCases(swift, "LocalDoorRequest");
      expect(requestCases.map((c) => c.rawValue).sort()).toEqual(expectedNonWork);
      expect(requestCases.length).toBe(346);

      const homeCases = parseSwiftEnumCases(swift, "LocalDoorHomeRequest");
      expect(homeCases.map((c) => c.rawValue).sort()).toEqual(expectedHome);
      expect(homeCases.length).toBe(39);

      const caseToChannel = new Map(requestCases.map((c) => [c.swiftCase, c.rawValue]));
      const reachHomeCases = parseSwiftSwitchTrueCases(swift, "LocalDoorRequest", "reach");
      expect([...reachHomeCases].map((c) => caseToChannel.get(c)).sort()).toEqual(expectedHome);

      const homeSetCases = parseSwiftDotCaseSet(swift, "LocalDoorRequest", "homeRequests");
      expect(homeSetCases.map((c) => caseToChannel.get(c)).sort()).toEqual(expectedHome);

      const expectedChanges = expectedNonWork.filter(
        (channel) => contract.requests[channel]?.effect === "change",
      );
      const changeCases = parseSwiftSwitchTrueCases(swift, "LocalDoorRequest", "changes");
      expect([...changeCases].map((c) => caseToChannel.get(c)).sort()).toEqual(expectedChanges);
    });

    it("exposes all 38 CORE_PUSH_CHANNELS in LocalDoorPush and partitions all 264 CONTRACT_CHANGES within CHANGES_LIMIT", () => {
      const swift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");
      const pushes = parseSwiftEnumCases(swift, "LocalDoorPush").map((c) => c.rawValue);
      expect(pushes.sort()).toEqual([...CORE_PUSH_CHANNELS].sort());
      expect(pushes.length).toBe(38);

      const changes = parseSwiftStringArray(swift, "LocalDoorContract", "changes");
      const laterChanges = parseSwiftStringArray(swift, "LocalDoorContract", "laterChanges");
      const allChanges = parseSwiftStringArray(swift, "LocalDoorContract", "allChanges");

      expect(changes.length).toBe(CHANGES_LIMIT);
      expect(laterChanges.length).toBe(8);
      const changeSet = new Set(changes);
      for (const name of laterChanges) {
        expect(changeSet.has(name)).toBe(false);
      }
      expect([...changes, ...laterChanges].sort()).toEqual(allChanges);
      expect(allChanges).toEqual(readContractChangeNames());
    });

    it("keeps PhoneContract.generated.swift strictly views-only with zero home, work, or host leakage", () => {
      const contract = readPublishedContract();
      const phoneSwift = readFileSync(join(REPO_ROOT, PHONE_CONTRACT_SWIFT_REL), "utf8");
      const localSwift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");

      const homeSet = new Set(
        parseSwiftEnumCases(localSwift, "LocalDoorHomeRequest").map((c) => c.rawValue),
      );
      const hostSet = new Set<string>(HOST_INVOKE_CHANNELS);

      const phoneChannels = [
        ...parseSwiftEnumCases(phoneSwift, "PhoneCardRequest").map((c) => c.rawValue),
        ...parseSwiftEnumCases(phoneSwift, "PhoneRequest").map((c) => c.rawValue),
        ...parseSwiftEnumCases(phoneSwift, "PhonePanelRequest").map((c) => c.rawValue),
        JSON.parse(parseSwiftStaticValue(phoneSwift, "PhoneContract", "cards")) as string,
        JSON.parse(parseSwiftStaticValue(phoneSwift, "PhoneContract", "feed")) as string,
        JSON.parse(parseSwiftStaticValue(phoneSwift, "PhoneDiagnosticEvent", "request")) as string,
      ];

      expect(phoneChannels.length).toBeGreaterThan(100);
      for (const channel of phoneChannels) {
        expect(contract.requests[channel]?.reach, `${channel} reach`).toBe("views");
        expect(homeSet.has(channel), `${channel} must not be home-reach`).toBe(false);
        expect(hostSet.has(channel), `${channel} must not be host-surface`).toBe(false);
      }
    });

    it("generates LocalDoorContract.generated.swift deterministically and idempotently inside an isolated scratchDir sandbox", () => {
      const sandbox = createGeneratorSandbox("infinitary-f6-idemp-");
      const checkedInBytes = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");

      unlinkSync(sandbox.localDoorSwiftPath);
      const genRes = sandbox.runScript("generate-local-door-contract.ts");
      expect(genRes.status, genRes.stderr).toBe(0);
      expect(readFileSync(sandbox.localDoorSwiftPath, "utf8")).toBe(checkedInBytes);

      const checkRes = sandbox.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(checkRes.status, checkRes.stderr).toBe(0);
    });

    it("maintains metadata parity across docs/contract.json, PhoneContract.generated.swift, and LocalDoorContract.generated.swift", () => {
      const contract = readPublishedContract();
      const localSwift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");
      const phoneSwift = readFileSync(join(REPO_ROOT, PHONE_CONTRACT_SWIFT_REL), "utf8");

      expect(parseSwiftStaticValue(localSwift, "LocalDoorContract", "version")).toBe(
        JSON.stringify(contract.protocolVersion),
      );
      expect(parseSwiftStaticValue(phoneSwift, "PhoneContract", "version")).toBe(
        JSON.stringify(contract.protocolVersion),
      );
      expect(parseSwiftStaticValue(localSwift, "LocalDoorContract", "viewFloor")).toBe(
        String(contract.versionRule.viewFloor),
      );
      expect(parseSwiftStaticValue(phoneSwift, "PhoneContract", "viewFloor")).toBe(
        String(contract.versionRule.viewFloor),
      );
      expect(parseSwiftStaticValue(localSwift, "LocalDoorContract", "connectionPath")).toBe(
        JSON.stringify(contract.connection.path),
      );
      expect(parseSwiftStaticValue(phoneSwift, "PhoneContract", "connectionPath")).toBe(
        JSON.stringify(contract.connection.path),
      );
      expect(parseSwiftStaticValue(localSwift, "LocalDoorContract", "maxFrameBytes")).toBe(
        String(contract.connection.maxFrameBytes),
      );
      expect(parseSwiftStaticValue(phoneSwift, "PhoneContract", "maxFrameBytes")).toBe(
        String(contract.connection.maxFrameBytes),
      );
      expect(parseSwiftStaticValue(localSwift, "LocalDoorContract", "keyHeader")).toBe(
        JSON.stringify(contract.connection.localDoor.keyHeader),
      );

      const doorFiles = Object.fromEntries(
        parseSwiftEnumCases(localSwift, "DoorFile").map((c) => [c.swiftCase, c.rawValue]),
      );
      expect(doorFiles).toEqual(contract.connection.localDoor.files);
    });
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("excludes all work-reach and host-surface invoke and push channels from generated Local Door Swift types", () => {
      const contract = readPublishedContract();
      const swift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");

      const localRequests = new Set(
        parseSwiftEnumCases(swift, "LocalDoorRequest").map((c) => c.rawValue),
      );
      const localHomeRequests = new Set(
        parseSwiftEnumCases(swift, "LocalDoorHomeRequest").map((c) => c.rawValue),
      );
      const localPushes = new Set(
        parseSwiftEnumCases(swift, "LocalDoorPush").map((c) => c.rawValue),
      );

      const workChannels = Object.keys(contract.requests).filter(
        (c) => contract.requests[c]?.reach === "work",
      );
      expect(workChannels.length).toBe(46);
      for (const channel of workChannels) {
        expect(localRequests.has(channel)).toBe(false);
        expect(localHomeRequests.has(channel)).toBe(false);
      }

      expect(HOST_INVOKE_CHANNELS.length).toBeGreaterThan(0);
      expect(CORE_INVOKE_CHANNELS.length + HOST_INVOKE_CHANNELS.length).toBe(
        INVOKE_CHANNELS.length,
      );
      for (const channel of HOST_INVOKE_CHANNELS) {
        expect(localRequests.has(channel)).toBe(false);
        expect(localHomeRequests.has(channel)).toBe(false);
      }

      const hostOnlyChannels = INVOKE_CHANNELS.filter(
        (c) => !CORE_INVOKE_CHANNELS.includes(c as (typeof CORE_INVOKE_CHANNELS)[number]),
      );
      for (const channel of hostOnlyChannels) {
        expect(localRequests.has(channel)).toBe(false);
      }
      expect(localPushes.has("inf:events")).toBe(false);
      expect(localPushes.has("inf:window:state")).toBe(false);
      expect(localPushes.has("inf:cards:notified")).toBe(false);
    });

    it("fails --check cleanly when LocalDoorContract.generated.swift is drifted or missing in scratchDir", () => {
      const sandbox = createGeneratorSandbox("infinitary-f6-drift-");
      const original = readFileSync(sandbox.localDoorSwiftPath, "utf8");
      writeFileSync(sandbox.localDoorSwiftPath, `${original}\n// drifted\n`, "utf8");

      const drifted = sandbox.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(drifted.status).not.toBe(0);
      expect(drifted.stderr).toContain(
        "out of step with its generator; run pnpm generate:contract",
      );

      unlinkSync(sandbox.localDoorSwiftPath);
      const missing = sandbox.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(missing.status).not.toBe(0);
      expect(missing.stderr).toContain(
        "out of step with its generator; run pnpm generate:contract",
      );
    });

    it("refuses any reach !== views leak in generate-phone-contract.ts --check inside scratchDir", () => {
      const sandboxHome = createGeneratorSandbox("infinitary-f6-leak-home-");
      const contractHome = sandboxHome.readContractJson() as PublishedContractShape;
      const converseEntry = contractHome.requests["inf:converse"];
      expect(converseEntry).toBeDefined();
      if (converseEntry) {
        converseEntry.reach = "home";
      }
      sandboxHome.writeContractJson(contractHome);
      const resHome = sandboxHome.runScript("generate-phone-contract.ts", ["--check"]);
      expect(resHome.status).not.toBe(0);
      expect(resHome.stderr).toContain("The phone cannot ask inf:converse");

      const sandboxWork = createGeneratorSandbox("infinitary-f6-leak-work-");
      const contractWork = sandboxWork.readContractJson() as PublishedContractShape;
      const cardActEntry = contractWork.requests["inf:cards:act"];
      expect(cardActEntry).toBeDefined();
      if (cardActEntry) {
        cardActEntry.reach = "work";
      }
      sandboxWork.writeContractJson(contractWork);
      const resWork = sandboxWork.runScript("generate-phone-contract.ts", ["--check"]);
      expect(resWork.status).not.toBe(0);
      expect(resWork.stderr).toContain("The phone cannot ask inf:cards:act");
    });

    it("rejects invalid reach, missing pushes, and Swift case collisions in generate-local-door-contract.ts --check", () => {
      const sandboxReach = createGeneratorSandbox("infinitary-f6-bad-reach-");
      const badReach = sandboxReach.readContractJson() as PublishedContractShape;
      badReach.requests["inf:bogus:test"] = { effect: "read", reach: "bogus" };
      sandboxReach.writeContractJson(badReach);
      const reachRes = sandboxReach.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(reachRes.status).not.toBe(0);
      expect(reachRes.stderr).toContain("Unexpected reach");

      const sandboxMissing = createGeneratorSandbox("infinitary-f6-missing-pushes-");
      const missingPushes = sandboxMissing.readContractJson();
      delete missingPushes.pushes;
      sandboxMissing.writeContractJson(missingPushes);
      const missingRes = sandboxMissing.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(missingRes.status).not.toBe(0);
      expect(missingRes.stderr).toContain("missing requests or pushes");

      const sandboxCollision = createGeneratorSandbox("infinitary-f6-collision-");
      const collision = sandboxCollision.readContractJson() as PublishedContractShape;
      collision.requests["inf:foo-bar"] = { effect: "read", reach: "views" };
      collision.requests["inf:foo:bar"] = { effect: "read", reach: "views" };
      sandboxCollision.writeContractJson(collision);
      const collisionRes = sandboxCollision.runScript("generate-local-door-contract.ts", [
        "--check",
      ]);
      expect(collisionRes.status).not.toBe(0);
      expect(collisionRes.stderr).toContain("Swift case collision");
    });

    it("contains zero unclassified legacy identifiers (oldNamesIn) and keeps every channel rawValue prefixed with inf:", () => {
      const localSwift = readFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), "utf8");
      const phoneSwift = readFileSync(join(REPO_ROOT, PHONE_CONTRACT_SWIFT_REL), "utf8");

      expect(oldNamesIn(localSwift)).toEqual([]);
      for (const line of phoneSwift.split("\n")) {
        for (const found of oldNamesIn(line)) {
          expect(found.family).toBe("3000");
          expect(classify(PHONE_CONTRACT_SWIFT_REL, line, found)).not.toBeNull();
        }
      }

      const allLocalRaw = [
        ...parseSwiftEnumCases(localSwift, "LocalDoorRequest"),
        ...parseSwiftEnumCases(localSwift, "LocalDoorHomeRequest"),
        ...parseSwiftEnumCases(localSwift, "LocalDoorPush"),
      ].map((c) => c.rawValue);
      expect(allLocalRaw.length).toBe(346 + 39 + 38);
      for (const raw of allLocalRaw) {
        expect(raw.startsWith("inf:")).toBe(true);
      }

      const allPhoneRaw = [
        ...parseSwiftEnumCases(phoneSwift, "PhoneCardRequest"),
        ...parseSwiftEnumCases(phoneSwift, "PhoneRequest"),
        ...parseSwiftEnumCases(phoneSwift, "PhonePanelRequest"),
      ].map((c) => c.rawValue);
      for (const raw of allPhoneRaw) {
        expect(raw.startsWith("inf:")).toBe(true);
      }
    });

    it("handles --check with extra flags, missing docs/contract.json, and malformed JSON cleanly in scratchDir", () => {
      const sandboxFlag = createGeneratorSandbox("infinitary-f6-extra-flag-");
      const before = readFileSync(sandboxFlag.localDoorSwiftPath, "utf8");
      const flagRes = sandboxFlag.runScript("generate-local-door-contract.ts", [
        "--check",
        "--unknown-flag",
      ]);
      expect(flagRes.status, flagRes.stderr).toBe(0);
      expect(readFileSync(sandboxFlag.localDoorSwiftPath, "utf8")).toBe(before);

      const sandboxMissing = createGeneratorSandbox("infinitary-f6-no-contract-");
      unlinkSync(sandboxMissing.contractJsonPath);
      const missingRes = sandboxMissing.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(missingRes.status).not.toBe(0);
      expect(missingRes.stderr).toContain("ENOENT");

      const sandboxBadJson = createGeneratorSandbox("infinitary-f6-bad-json-");
      writeFileSync(sandboxBadJson.contractJsonPath, "{bad-json", "utf8");
      const badJsonRes = sandboxBadJson.runScript("generate-local-door-contract.ts", ["--check"]);
      expect(badJsonRes.status).not.toBe(0);
      expect(badJsonRes.stderr.length).toBeGreaterThan(0);
    });
  });
});

describe("F7: Local Door home Auth & Round-Trip Tests", () => {
  describe("Tier 1 (Happy Path)", () => {
    it("authenticates TLS 1.3 SPKI + x-infinitary-local-key and records matching daemon PID in local-door/run", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--started-by-command"],
        waitFor: "key",
      });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      expect(client.tlsInfo.protocol).toBe("TLSv1.3");
      expect(client.tlsInfo.sessionReused).toBe(false);
      expect(client.tlsInfo.pin).toBe(daemon.localDoor?.pin);
      expect(client.door.run?.pid).toBe(daemon.pid);
      expect(client.welcome.access).toBe("full");

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("executes home settings, voice, update, and release-notes round-trips with persistence and pushes", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const firstRun = await client.invoke("inf:app:first-run", []);
      expect(typeof firstRun.gateOpen).toBe("boolean");

      const initialKeys = await client.invoke("inf:settings:keys:get", []);
      expect(initialKeys.unreadable).toBe(false);
      const customKeys = {
        ...presetKeymap("emacs"),
        keys: { "composer.send": [{ key: "Enter", meta: true }] },
      };
      expect(await client.invoke("inf:settings:keys:set", [customKeys])).toEqual({ ok: true });
      expect(await client.invoke("inf:settings:keys:get", [])).toEqual({
        saved: customKeys,
        unreadable: false,
      });

      const dictationPushPromise = client.waitForPush(
        (frame) => frame.channel === "inf:settings:dictation",
      );
      const nextDictation = { enabled: true, key: "MetaRight" as const };
      expect(await client.invoke("inf:settings:dictation:set", [nextDictation])).toEqual(
        nextDictation,
      );
      expect(await client.invoke("inf:settings:dictation:get", [])).toEqual(nextDictation);
      expect((await dictationPushPromise).payload).toEqual(nextDictation);

      const voiceBefore = await client.invoke("inf:voice:status", []);
      expect(voiceBefore.firstUse).toBe(true);
      expect(await client.invoke("inf:voice:primed", [])).toEqual({ ok: true });
      const voiceAfter = await client.invoke("inf:voice:status", []);
      expect(voiceAfter.firstUse).toBe(false);

      const updateStatus = await client.invoke("inf:update:status", []);
      expect(typeof updateStatus.channel).toBe("string");

      const releaseNotes = await client.invoke("inf:release-notes:list", []);
      expect(Array.isArray(releaseNotes.notes)).toBe(true);

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("handles own-window lifecycle, live inf:own-window:ask/answer, and inf:presence:dock push", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--started-by-command"],
        waitFor: "key",
      });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const pump = createOwnWindowAskPump(client);

      try {
        expect(await client.invoke("inf:own-window:here", [])).toEqual({ ok: true });
        expect(await client.invoke("inf:own-window:focused", [])).toEqual({ ok: true });
        expect(await client.invoke("inf:window:front", [true])).toEqual({ ok: true });
        expect(await client.invoke("inf:window:someone-here", [true])).toEqual({ ok: true });

        const dockPushPromise = client.waitForPush(
          (frame) => frame.channel === "inf:presence:dock",
        );
        const setRes = await client.invoke("inf:presence:set", [
          { startAtLogin: true, showInDock: false },
        ]);
        expect(setRes).toEqual({ startAtLogin: true, showInDock: false });
        expect(pump.recordedAsks).toContainEqual({ kind: "start-at-login", set: true });
        expect((await dockPushPromise).payload).toEqual({ showInDock: false });
        expect(await client.invoke("inf:presence:get", [])).toEqual({
          startAtLogin: true,
          showInDock: false,
        });
        await pump.stop();
        expect(pump.error()).toBeUndefined();
      } finally {
        await pump.stop();
      }

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("completes views + MockProvider First Mate round-trip over Local Door (converse, live delta, reply push, thread, last-turn)", async () => {
      const provider = trackProvider(
        await startHybridMockProvider({ replyText: "Lookout watch complete." }),
      );
      const paths = createIsolatedDaemonPaths("infinitary-f7-converse-");
      provider.writeModelsJson(paths.userDataDir);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", paths, waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      await waitForMockModelReady(client);

      const firstRun = await client.invoke("inf:app:first-run", []);
      expect(firstRun.gateOpen).toBe(false);

      const cards = await client.invoke("inf:cards:list", []);
      expect(Array.isArray(cards)).toBe(true);

      const livePromise = client.waitForLive(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "assistant_delta",
      );
      const replyPromise = client.waitForPush(
        (frame) =>
          frame.channel === "inf:event" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { type?: unknown }).type === "firstmate_reply",
      );

      expect(await client.invoke("inf:converse", ["Summarize harbor watch."])).toEqual({
        ok: true,
      });
      const liveFrame = await livePromise;
      expect(liveFrame.payload).toMatchObject({
        type: "assistant_delta",
        text: "Lookout watch complete.",
      });
      await replyPromise;

      const lastTurn = await client.invoke("inf:conversation:last-turn", []);
      expect(lastTurn?.you).toBe("Summarize harbor watch.");
      expect(lastTurn?.reply?.text.length).toBeGreaterThan(0);

      const thread = await client.invoke("inf:conversation:thread", [{}]);
      expect(thread.rounds.length).toBeGreaterThan(0);

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("fans out CORE_PUSH_CHANNELS pushes to concurrent Local Door clients and keeps state consistent", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--started-by-command"],
        waitFor: "key",
      });
      const clientA = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const clientB = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const dictationPushA = clientA.waitForPush((f) => f.channel === "inf:settings:dictation");
      const dictationPushB = clientB.waitForPush((f) => f.channel === "inf:settings:dictation");
      const dictationConfig = { enabled: true, key: "ControlRight" as const };
      await clientA.invoke("inf:settings:dictation:set", [dictationConfig]);
      expect((await dictationPushA).payload).toEqual(dictationConfig);
      expect((await dictationPushB).payload).toEqual(dictationConfig);
      expect(await clientB.invoke("inf:settings:dictation:get", [])).toEqual(dictationConfig);

      const dockPushA = clientA.waitForPush((f) => f.channel === "inf:presence:dock");
      const dockPushB = clientB.waitForPush((f) => f.channel === "inf:presence:dock");
      await clientA.invoke("inf:own-window:here", []);
      const pump = createOwnWindowAskPump(clientA);
      try {
        await clientA.invoke("inf:presence:set", [{ startAtLogin: true, showInDock: false }]);
        expect((await dockPushA).payload).toEqual({ showInDock: false });
        expect((await dockPushB).payload).toEqual({ showInDock: false });
        expect(await clientB.invoke("inf:presence:get", [])).toEqual({
          startAtLogin: true,
          showInDock: false,
        });
      } finally {
        await pump.stop();
      }

      await clientA.close();
      await clientB.close();
      await daemon.stop("SIGTERM");
    });

    it("releases inf:own-window:here on client disconnect and allows a second client to re-claim it", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--started-by-command"],
        waitFor: "key",
      });
      const clientA = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const clientB = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      expect(await clientA.invoke("inf:own-window:here", [])).toEqual({ ok: true });
      await clientA.close();

      // Wait briefly for server close handler to clear ownWindow ownership before clientB tests missing window.
      await new Promise((resolve) => setTimeout(resolve, 100));
      const noWindow = await clientB.invokeRaw("inf:presence:set", [
        { startAtLogin: true, showInDock: true },
      ]);
      expect(noWindow.ok).toBe(false);
      if (!noWindow.ok) {
        expect(noWindow.error).toBe(OWN_WINDOW_WORDS.noWindowForLogin);
      }

      expect(await clientB.invoke("inf:own-window:here", [])).toEqual({ ok: true });
      const pumpB = createOwnWindowAskPump(clientB);
      try {
        const res = await clientB.invoke("inf:presence:set", [
          { startAtLogin: true, showInDock: true },
        ]);
        expect(res).toEqual({ startAtLogin: true, showInDock: true });
        expect(pumpB.recordedAsks).toContainEqual({ kind: "start-at-login", set: true });
      } finally {
        await pumpB.stop();
      }

      await clientB.close();
      await daemon.stop("SIGTERM");
    });

    it("persists inf:settings:appearance:set and inf:settings:layout:set round-trips and emits inf:shell:preferences pushes", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const currentAppearance = await client.invoke("inf:settings:appearance:get", []);
      const nextTheme = currentAppearance.theme === "dark" ? "light" : "dark";
      const prefPush1 = client.waitForPush(
        (frame) =>
          frame.channel === "inf:shell:preferences" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { appearance?: { theme?: string } }).appearance?.theme === nextTheme,
      );
      const updatedAppearance = await client.invoke("inf:settings:appearance:set", [
        { ...currentAppearance, theme: nextTheme, washStrength: 25 },
      ]);
      expect(updatedAppearance.theme).toBe(nextTheme);
      expect(updatedAppearance.washStrength).toBe(25);
      expect((await prefPush1).payload).toMatchObject({
        appearance: { theme: nextTheme, washStrength: 25 },
      });
      expect(await client.invoke("inf:settings:appearance:get", [])).toMatchObject({
        theme: nextTheme,
        washStrength: 25,
      });

      const currentLayout = await client.invoke("inf:settings:layout:get", []);
      const nextCollapsed = {
        ...currentLayout.collapsedPanels,
        activity: !(currentLayout.collapsedPanels.activity ?? false),
      };
      const prefPush2 = client.waitForPush(
        (frame) =>
          frame.channel === "inf:shell:preferences" &&
          typeof frame.payload === "object" &&
          frame.payload !== null &&
          (frame.payload as { layout?: { collapsedPanels?: Record<string, boolean> } }).layout
            ?.collapsedPanels?.activity === nextCollapsed.activity,
      );
      const updatedLayout = await client.invoke("inf:settings:layout:set", [
        { ...currentLayout, collapsedPanels: nextCollapsed },
      ]);
      expect(updatedLayout.collapsedPanels.activity).toBe(nextCollapsed.activity);
      await prefPush2;
      expect((await client.invoke("inf:settings:layout:get", [])).collapsedPanels.activity).toBe(
        nextCollapsed.activity,
      );

      await client.close();
      await daemon.stop("SIGTERM");
    });
  });

  describe("Tier 2 (Boundary & Negative)", () => {
    it("enforces Local Door auth negative matrix across /connection and POST /command", async () => {
      const daemon1 = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const door1 = daemon1.localDoor;
      expect(door1).toBeDefined();
      const doorDir1 = daemon1.paths.localDoorDir;

      const wsStatus = (opts: Parameters<typeof openLocalDoorWebSocket>[1]) =>
        openLocalDoorWebSocket(doorDir1, opts).then(
          ({ ws }) => {
            ws.close();
            return 200;
          },
          (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
        );

      expect(await wsStatus({ key: null })).toBe(401);
      expect(await wsStatus({ key: "0".repeat(64) })).toBe(401);
      expect(await wsStatus({ origin: "https://evil.example" })).toBe(403);

      const wrongPin = Buffer.alloc(32, 0xbb).toString("base64url");
      const pinErr = await openLocalDoorWebSocket(doorDir1, { expectedPin: wrongPin }).then(
        () => "ok",
        (err: Error) => err.message,
      );
      expect(pinErr).toContain("SPKI pin mismatch");

      if (door1) {
        const badKeyCmd = await rawPinnedHttpsPost(
          door1,
          COMMAND_PATH,
          { [LOCAL_DOOR_KEY_HEADER]: "0".repeat(64) },
          "healthcheck",
        );
        expect(badKeyCmd.statusCode).toBe(401);

        const originCmd = await rawPinnedHttpsPost(
          door1,
          COMMAND_PATH,
          { [LOCAL_DOOR_KEY_HEADER]: door1.key, origin: "https://evil.example" },
          "healthcheck",
        );
        expect(originCmd.statusCode).toBe(403);
      }

      const staleKey = door1?.key ?? "";
      await daemon1.stop("SIGTERM");

      const daemon2 = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const staleAttempt = await openLocalDoorWebSocket(daemon2.paths.localDoorDir, {
        key: staleKey,
      }).then(
        ({ ws }) => {
          ws.close();
          return 200;
        },
        (error: unknown) => (error instanceof UpgradeRefusedError ? error.statusCode : -1),
      );
      expect(staleAttempt).toBe(401);
      await daemon2.stop("SIGTERM");
    });

    it("rejects work-reach, host-surface, and unknown channels over Local Door", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      for (const workChannel of [
        "inf:work:progress",
        "inf:work:private-sites",
        "inf:work:report",
      ]) {
        const res = await client.invokeRaw(workChannel, [{}]);
        expect(res.ok).toBe(false);
        if (!res.ok) {
          expect(res.error).toContain("asked only by a computer that runs work");
        }
      }

      for (const badChannel of ["inf:app:quit", "inf:unknown:channel"]) {
        const res = await client.invokeRaw(badChannel, []);
        expect(res.ok).toBe(false);
        if (!res.ok) {
          expect(res.error).toContain("is not a request this home answers");
        }
      }

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("enforces PROGRAM_ONLY_CHANNELS boundaries for inf:secrets:paired-copy and inf:home-reset:start on Local Door", async () => {
      expect(PROGRAM_ONLY_CHANNELS.has("inf:secrets:paired-copy")).toBe(true);
      expect(PROGRAM_ONLY_CHANNELS.has("inf:home-reset:start")).toBe(true);

      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const pairedCopy = await client.invokeRaw("inf:secrets:paired-copy", [{}]);
      expect(pairedCopy.ok).toBe(false);
      if (!pairedCopy.ok) {
        expect(pairedCopy.error).toBe(`inf:secrets:paired-copy is answered only on ${HOME.the}.`);
      }

      const homeReset = await client.invokeRaw("inf:home-reset:start", []);
      expect(homeReset.ok).toBe(false);
      if (!homeReset.ok) {
        expect(homeReset.error).toBe("Only a computer that controls this first mate can reset it.");
      }

      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("rejects schema-invalid payloads via parseInvokeRequest without dropping the Local Door socket", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const invalidCalls: Array<[string, unknown[]]> = [
        ["inf:settings:keys:set", []],
        ["inf:settings:dictation:set", [{ enabled: true, key: "NotAKey" }]],
        ["inf:presence:get", ["extra"]],
        ["inf:converse", [""]],
      ];

      for (const [channel, args] of invalidCalls) {
        const res = await client.invokeRaw(channel, args);
        expect(res.ok).toBe(false);
        if (!res.ok) {
          expect(res.error).toContain(`Rejected ${channel}`);
        }
      }

      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);

      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("rejects presence:set cleanly when own-window is absent or answers with kind: failed", async () => {
      const daemon = await spawnHeadlessDaemon({
        entrypoint: "built",
        args: ["--started-by-command"],
        waitFor: "key",
      });
      const client = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      const withoutWindow = await client.invokeRaw("inf:presence:set", [
        { startAtLogin: true, showInDock: true },
      ]);
      expect(withoutWindow.ok).toBe(false);
      if (!withoutWindow.ok) {
        expect(withoutWindow.error).toBe(OWN_WINDOW_WORDS.noWindowForLogin);
      }

      expect(await client.invoke("inf:own-window:here", [])).toEqual({ ok: true });
      const pump = createOwnWindowAskPump(client);
      pump.setFailureMessage("system denied");
      try {
        const failed = await client.invokeRaw("inf:presence:set", [
          { startAtLogin: true, showInDock: true },
        ]);
        expect(failed.ok).toBe(false);
        if (!failed.ok) {
          expect(failed.error).toBe("system denied");
        }
      } finally {
        await pump.stop();
      }

      expect((await client.invoke("inf:app:healthcheck", [])).ok).toBe(true);
      await client.close();
      await daemon.stop("SIGTERM");
    });

    it("fails invokeRaw, invoke, waitForPush, and waitForLive immediately without hanging after close or daemon SIGTERM", async () => {
      const daemon = await spawnHeadlessDaemon({ entrypoint: "built", waitFor: "key" });
      const clientA = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));
      const clientB = trackClient(await connectLocalDoorClient(daemon.paths.localDoorDir));

      await clientA.close();
      const postCloseRaw = await clientA.invokeRaw("inf:app:healthcheck", []);
      expect(postCloseRaw.ok).toBe(false);
      await expect(clientA.invoke("inf:app:healthcheck", [])).rejects.toThrow();
      await expect(clientA.waitForPush(() => true, 500)).rejects.toThrow();
      await expect(clientA.waitForLive(() => true, 500)).rejects.toThrow();

      const pushRejection = expect(
        clientB.waitForPush((f) => f.channel === "inf:presence:dock", 5_000),
      ).rejects.toThrow(/Connection closed before waiter matched/);
      const liveRejection = expect(
        clientB.waitForLive((f) => f.channel === "inf:event", 5_000),
      ).rejects.toThrow(/Connection closed before waiter matched/);
      const closedPromiseB = clientB.closed;
      await daemon.stop("SIGTERM");

      expect((await closedPromiseB).code).toBe(CONNECTION_CLOSE.closing);
      await pushRejection;
      await liveRejection;
      const postStopRaw = await clientB.invokeRaw("inf:app:healthcheck", []);
      expect(postStopRaw.ok).toBe(false);
    });
  });
});
