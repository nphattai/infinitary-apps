import { createHash, type X509Certificate } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import * as https from "node:https";
import { dirname, join, resolve } from "node:path";
import * as tls from "node:tls";
import { fileURLToPath } from "node:url";
import { SPELLINGS } from "@shared/codeNames";
import {
  CONNECTION_MAX_FRAME_BYTES,
  CONNECTION_PATH,
  type HomeFrame,
  homeFrameSchema,
  LOCAL_DOOR_FILES,
  LOCAL_DOOR_KEY_HEADER,
  listedChanges,
} from "@shared/connection";
import { type InvokeChannel, type InvokeResponse, invokeContract } from "@shared/ipc";
import { WebSocket } from "ws";

const HERE = dirname(fileURLToPath(import.meta.url));
const CONTRACT_JSON_PATH = resolve(HERE, "../../../docs/contract.json");
const CONTRACT_CHANGES_DIR = resolve(HERE, "../../../src/shared/contract-changes");
const CHANGES_LISTED_FIRST_PATH = resolve(
  HERE,
  "../../../src/core/connection/changesListedFirst.ts",
);

function readChangesListedFirstSet(): Set<string> {
  const source = readFileSync(CHANGES_LISTED_FIRST_PATH, "utf8");
  const match = /export const CHANGES_LISTED_FIRST[^=]*=\s*\[([\s\S]*?)\];/.exec(source);
  if (!match?.[1]) {
    throw new Error(`Could not parse CHANGES_LISTED_FIRST from ${CHANGES_LISTED_FIRST_PATH}`);
  }
  const names: string[] = [];
  for (const entry of match[1].matchAll(/"([^"]+)"/g)) {
    if (entry[1]) names.push(entry[1]);
  }
  return new Set(names);
}

export function readContractChangeNames(): string[] {
  return readdirSync(CONTRACT_CHANGES_DIR)
    .filter((name) => name.endsWith(".md") && name !== "README.md" && !/^major-\d+\.md$/.test(name))
    .map((name) => name.slice(0, -3))
    .sort();
}

export function defaultHelloChangeLists(): { changes?: string[]; laterChanges?: string[] } {
  const names = readContractChangeNames();
  const listedFirst = readChangesListedFirstSet();
  const changes = names.filter((name) => listedFirst.has(name));
  const laterChanges = names.filter((name) => !listedFirst.has(name));
  return {
    ...(changes.length ? { changes } : {}),
    ...(laterChanges.length ? { laterChanges } : {}),
  };
}

function toMessageBuffer(data: unknown): Buffer {
  if (Buffer.isBuffer(data)) return data;
  if (Array.isArray(data)) return Buffer.concat(data as Buffer[]);
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  if (ArrayBuffer.isView(data)) {
    return Buffer.from(data.buffer, data.byteOffset, data.byteLength);
  }
  return Buffer.from(String(data), "utf8");
}

/**
 * Opaque-box wire frame reassembler for `{ t: "parts", bytes }` UTF-8 chunking.
 * Feeds individual WebSocket message payloads and returns a parsed `HomeFrame`
 * once complete, or `undefined` while waiting for remaining chunks.
 */
export function createWireFrameReader(): { read: (data: unknown) => HomeFrame | undefined } {
  let expectedPartBytes = 0;
  let receivedPartBytes = 0;
  let partChunks: Buffer[] = [];

  return {
    read(data: unknown): HomeFrame | undefined {
      const buf = toMessageBuffer(data);
      if (expectedPartBytes === 0) {
        const json = JSON.parse(buf.toString("utf8")) as unknown;
        if (
          typeof json === "object" &&
          json !== null &&
          !Array.isArray(json) &&
          (json as { t?: unknown }).t === "parts"
        ) {
          const bytes = (json as { bytes?: unknown }).bytes;
          if (
            typeof bytes !== "number" ||
            !Number.isInteger(bytes) ||
            bytes < 1 ||
            bytes > CONNECTION_MAX_FRAME_BYTES
          ) {
            throw new Error(`Invalid parts frame byte length: ${String(bytes)}`);
          }
          expectedPartBytes = bytes;
          receivedPartBytes = 0;
          partChunks = [];
          return undefined;
        }
        return homeFrameSchema.parse(json);
      }

      partChunks.push(buf);
      receivedPartBytes += buf.length;
      if (receivedPartBytes < expectedPartBytes) {
        return undefined;
      }
      const expected = expectedPartBytes;
      const total = receivedPartBytes;
      const joined = Buffer.concat(partChunks);
      expectedPartBytes = 0;
      receivedPartBytes = 0;
      partChunks = [];
      if (total !== expected) {
        throw new Error(`Parts frame overflow: expected ${expected} bytes, got ${total}`);
      }
      const json = JSON.parse(joined.toString("utf8")) as unknown;
      return homeFrameSchema.parse(json);
    },
  };
}

export type LocalDoorRunInfo = {
  pid: number;
  startedAt: string;
};

export type LocalDoorInfo = {
  address: string;
  pin: string;
  key: string;
  run: LocalDoorRunInfo | null;
};

export type PinnedTlsResult = {
  socket: tls.TLSSocket;
  protocol: string | null;
  pin: string;
  sessionReused: boolean;
};

export type LocalDoorConnectOptions = {
  key?: string | null;
  origin?: string;
  path?: string;
  expectedPin?: string;
  timeoutMs?: number;
};

export type LocalDoorHelloOverrides = {
  protocolVersion?: string;
  as?: "view" | "work";
  system?: string;
  chip?: string;
  spellings?: readonly string[] | null;
  changes?: readonly string[] | null;
  laterChanges?: readonly string[] | null;
  viewFloor?: number;
};

export class UpgradeRefusedError extends Error {
  constructor(
    readonly statusCode: number,
    readonly statusMessage: string,
  ) {
    super(`refused: ${statusCode}`);
    this.name = "UpgradeRefusedError";
  }
}

export class ClosedBeforeWelcomeError extends Error {
  constructor(
    readonly code: number,
    readonly reason: string,
  ) {
    super(`Connection closed before welcome: ${code} ${reason}`);
    this.name = "ClosedBeforeWelcomeError";
  }
}

export function publishedContractProtocolVersion(): string {
  const parsed = JSON.parse(readFileSync(CONTRACT_JSON_PATH, "utf8")) as {
    protocolVersion: string;
  };
  return parsed.protocolVersion;
}

function readRunRecord(doorDir: string): LocalDoorRunInfo | null {
  try {
    const parsed = JSON.parse(readFileSync(join(doorDir, LOCAL_DOOR_FILES.run), "utf8")) as unknown;
    if (typeof parsed !== "object" || parsed === null) return null;
    const { pid, startedAt } = parsed as Record<string, unknown>;
    if (!Number.isInteger(pid) || (pid as number) <= 0 || typeof startedAt !== "string") {
      return null;
    }
    return { pid: pid as number, startedAt };
  } catch {
    return null;
  }
}

/**
 * Opaque-box reader for `<userDataDir>/local-door`:
 * `key` is written last by the server, so returning null until `key` exists
 * guarantees `address`, `pin`, and `run` are already complete on disk.
 * Reads `run` before and after `key` so torn restarts are never misread.
 */
export function readLocalDoorOpaque(doorDir: string): LocalDoorInfo | null {
  try {
    const readTrimmed = (file: string) => readFileSync(join(doorDir, file), "utf8").trim();
    const before = readRunRecord(doorDir);
    const key = readTrimmed(LOCAL_DOOR_FILES.key);
    const address = readTrimmed(LOCAL_DOOR_FILES.address);
    const pin = readTrimmed(LOCAL_DOOR_FILES.pin);
    if (!key || !pin || !address.startsWith("127.0.0.1:")) return null;
    const after = readRunRecord(doorDir);
    const run =
      before && after && before.pid === after.pid && before.startedAt === after.startedAt
        ? before
        : null;
    return { address, pin, key, run };
  } catch {
    return null;
  }
}

export function parseLoopbackAddress(address: string): { host: string; port: number } {
  const match = /^(127\.0\.0\.1):(\d+)$/.exec(address.trim());
  if (!match?.[1] || !match[2]) {
    throw new Error(`Invalid local-door address: ${address}`);
  }
  return { host: match[1], port: Number(match[2]) };
}

export function computeSpkiPin(cert: X509Certificate): string {
  const der = cert.publicKey.export({ format: "der", type: "spki" });
  return createHash("sha256").update(der).digest("base64url");
}

/**
 * Opens a TLS 1.3 loopback socket and verifies the server's SPKI SHA-256
 * fingerprint (`base64url`) BEFORE any HTTP upgrade bytes are sent.
 */
export async function connectPinnedTls(
  address: string,
  expectedPin: string,
  options: {
    timeoutMs?: number;
    session?: Buffer;
    clientIdentity?: { key: string; cert: string };
  } = {},
): Promise<PinnedTlsResult> {
  const { host, port } = parseLoopbackAddress(address);
  const timeoutMs = options.timeoutMs ?? 10_000;

  return await new Promise<PinnedTlsResult>((resolveSocket, rejectSocket) => {
    let settled = false;
    const socket = tls.connect({
      host,
      port,
      minVersion: "TLSv1.3",
      rejectUnauthorized: false,
      ...(options.session ? { session: options.session } : {}),
      ...(options.clientIdentity
        ? { key: options.clientIdentity.key, cert: options.clientIdentity.cert }
        : {}),
    });

    const fail = (error: Error) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      rejectSocket(error);
    };

    const timer = setTimeout(() => {
      fail(new Error(`Timed out connecting TLS to ${address}`));
    }, timeoutMs);
    timer.unref();

    socket.once("error", (error) => {
      clearTimeout(timer);
      fail(error instanceof Error ? error : new Error(String(error)));
    });

    socket.once("secureConnect", () => {
      clearTimeout(timer);
      const protocol = socket.getProtocol();
      if (protocol !== "TLSv1.3") {
        fail(new Error(`Expected TLSv1.3, got ${protocol ?? "none"}`));
        return;
      }
      const peerCert = socket.getPeerX509Certificate();
      if (!peerCert) {
        fail(new Error("Peer presented no X.509 certificate."));
        return;
      }
      const actualPin = computeSpkiPin(peerCert);
      if (actualPin !== expectedPin) {
        fail(new Error(`SPKI pin mismatch: expected ${expectedPin}, got ${actualPin}`));
        return;
      }
      settled = true;
      resolveSocket({
        socket,
        protocol,
        pin: actualPin,
        sessionReused: socket.isSessionReused(),
      });
    });
  });
}

export async function openLocalDoorWebSocket(
  doorDir: string,
  options: LocalDoorConnectOptions = {},
): Promise<{ ws: WebSocket; door: LocalDoorInfo; tlsInfo: PinnedTlsResult }> {
  const door = readLocalDoorOpaque(doorDir);
  if (!door) {
    throw new Error(`Local door is not ready at ${doorDir}`);
  }
  const expectedPin = options.expectedPin ?? door.pin;
  const tlsInfo = await connectPinnedTls(door.address, expectedPin, {
    ...(options.timeoutMs !== undefined ? { timeoutMs: options.timeoutMs } : {}),
  });

  const path = options.path ?? CONNECTION_PATH;
  const key = options.key === undefined ? door.key : options.key;
  const headers: Record<string, string> = {};
  if (key !== null) {
    headers[LOCAL_DOOR_KEY_HEADER] = key;
  }

  const ws = new WebSocket(`wss://${door.address}${path}`, {
    createConnection: () => tlsInfo.socket,
    perMessageDeflate: false,
    maxPayload: CONNECTION_MAX_FRAME_BYTES,
    ...(options.origin !== undefined ? { origin: options.origin } : {}),
    headers,
  });

  await new Promise<void>((resolveOpen, rejectOpen) => {
    const noopError = () => {};
    const onOpen = () => {
      cleanup();
      ws.on("error", noopError);
      resolveOpen();
    };
    const onUnexpected = (_req: unknown, res: { statusCode?: number; statusMessage?: string }) => {
      cleanup();
      ws.on("error", noopError);
      ws.terminate();
      rejectOpen(new UpgradeRefusedError(res.statusCode ?? 0, res.statusMessage ?? ""));
    };
    const onError = (error: Error) => {
      cleanup();
      ws.on("error", noopError);
      rejectOpen(error);
    };
    const onClose = (code: number, reason: Buffer) => {
      cleanup();
      ws.on("error", noopError);
      rejectOpen(new Error(`WebSocket closed before open: ${code} ${reason.toString("utf8")}`));
    };
    const cleanup = () => {
      ws.off("open", onOpen);
      ws.off("unexpected-response", onUnexpected);
      ws.off("error", onError);
      ws.off("close", onClose);
    };
    ws.once("open", onOpen);
    ws.once("unexpected-response", onUnexpected);
    ws.once("error", onError);
    ws.once("close", onClose);
  });

  return { ws, door, tlsInfo };
}

export async function rawPinnedHttpsGet(
  door: LocalDoorInfo,
  path: string,
  headers: Record<string, string> = {},
): Promise<{ statusCode: number; body: string }> {
  return await rawPinnedHttpsRequest(door, "GET", path, headers);
}

export async function rawPinnedHttpsPost(
  door: LocalDoorInfo,
  path: string,
  headers: Record<string, string> = {},
  body = "",
): Promise<{ statusCode: number; body: string }> {
  return await rawPinnedHttpsRequest(door, "POST", path, headers, body);
}

async function rawPinnedHttpsRequest(
  door: LocalDoorInfo,
  method: "GET" | "POST",
  path: string,
  headers: Record<string, string>,
  body?: string,
): Promise<{ statusCode: number; body: string }> {
  const tlsInfo = await connectPinnedTls(door.address, door.pin);
  const { host, port } = parseLoopbackAddress(door.address);

  return await new Promise<{ statusCode: number; body: string }>((resolveRes, rejectRes) => {
    const req = https.request(
      {
        host,
        port,
        path,
        method,
        headers:
          body !== undefined
            ? {
                "content-length": String(Buffer.byteLength(body)),
                ...headers,
              }
            : headers,
        createConnection: () => tlsInfo.socket,
      },
      (res) => {
        let resBody = "";
        res.setEncoding("utf8");
        res.on("data", (chunk: string) => {
          resBody += chunk;
        });
        res.on("end", () => {
          resolveRes({ statusCode: res.statusCode ?? 0, body: resBody });
        });
      },
    );
    req.once("error", rejectRes);
    req.end(body);
  });
}

export type WelcomeFrame = Extract<HomeFrame, { t: "welcome" }>;
export type ReceivedPushFrame = Extract<HomeFrame, { t: "push" }>;
export type ReceivedLiveFrame = Extract<HomeFrame, { t: "live" }>;

export type WireDoorClient = {
  readonly tlsInfo: PinnedTlsResult;
  readonly welcome: WelcomeFrame;
  readonly rawWelcome: WelcomeFrame;
  readonly pushes: ReceivedPushFrame[];
  readonly lives: ReceivedLiveFrame[];
  invoke: <C extends InvokeChannel>(channel: C, args: unknown[]) => Promise<InvokeResponse<C>>;
  invokeRaw: (
    channel: string,
    args: unknown[],
  ) => Promise<{ ok: true; value: unknown } | { ok: false; error: string }>;
  waitForPush: (
    predicate: (push: ReceivedPushFrame) => boolean,
    timeoutMs?: number,
  ) => Promise<ReceivedPushFrame>;
  waitForLive: (
    predicate: (live: ReceivedLiveFrame) => boolean,
    timeoutMs?: number,
  ) => Promise<ReceivedLiveFrame>;
  sendRaw: (payload: string | Buffer) => void;
  closed: Promise<{ code: number; reason: string }>;
  close: () => Promise<{ code: number; reason: string }>;
};

export type LocalDoorClient = WireDoorClient & {
  readonly door: LocalDoorInfo;
};

export function buildHelloFrame(
  helloOverrides: LocalDoorHelloOverrides = {},
): Record<string, unknown> {
  const useDefaultLists =
    helloOverrides.changes === undefined && helloOverrides.laterChanges === undefined;
  const defaultChanges = useDefaultLists ? defaultHelloChangeLists() : {};
  const changes =
    helloOverrides.changes === undefined ? defaultChanges.changes : helloOverrides.changes;
  const laterChanges =
    helloOverrides.laterChanges === undefined
      ? defaultChanges.laterChanges
      : helloOverrides.laterChanges;

  return {
    t: "hello",
    protocolVersion: helloOverrides.protocolVersion ?? publishedContractProtocolVersion(),
    as: helloOverrides.as ?? "view",
    system: helloOverrides.system ?? "macos",
    chip: helloOverrides.chip ?? "arm64",
    ...(helloOverrides.spellings === null
      ? {}
      : { spellings: helloOverrides.spellings ?? [...SPELLINGS].reverse() }),
    ...(helloOverrides.viewFloor !== undefined ? { viewFloor: helloOverrides.viewFloor } : {}),
    ...(changes !== undefined && changes !== null ? { changes } : {}),
    ...(laterChanges !== undefined && laterChanges !== null ? { laterChanges } : {}),
  };
}

export async function attachWireClient(
  ws: WebSocket,
  tlsInfo: PinnedTlsResult,
  helloOverrides: LocalDoorHelloOverrides = {},
): Promise<WireDoorClient> {
  const pushes: ReceivedPushFrame[] = [];
  const lives: ReceivedLiveFrame[] = [];
  const pendingInvokes = new Map<
    number | string,
    { resolve: (result: { ok: true; value: unknown } | { ok: false; error: string }) => void }
  >();
  const pushWaiters: Array<{
    predicate: (frame: ReceivedPushFrame) => boolean;
    resolve: (frame: ReceivedPushFrame) => void;
    reject: (error: Error) => void;
  }> = [];
  const liveWaiters: Array<{
    predicate: (frame: ReceivedLiveFrame) => boolean;
    resolve: (frame: ReceivedLiveFrame) => void;
    reject: (error: Error) => void;
  }> = [];

  let nextId = 1;
  let closeError: Error | undefined;
  let resolveWelcome!: (frames: { raw: WelcomeFrame; merged: WelcomeFrame }) => void;
  let rejectWelcome!: (error: Error) => void;
  const welcomePromise = new Promise<{ raw: WelcomeFrame; merged: WelcomeFrame }>(
    (resolve, reject) => {
      resolveWelcome = resolve;
      rejectWelcome = reject;
    },
  );
  let welcomed = false;
  let welcomeSettled = false;
  const settleWelcome = (raw: WelcomeFrame) => {
    if (welcomeSettled) return;
    welcomeSettled = true;
    welcomed = true;
    resolveWelcome({ raw, merged: listedChanges(raw) });
  };
  const failWelcome = (error: Error) => {
    if (welcomeSettled) return;
    welcomeSettled = true;
    rejectWelcome(error);
  };

  const closed = new Promise<{ code: number; reason: string }>((resolveClose) => {
    ws.once("close", (code, reason) => {
      const text = reason.toString("utf8");
      const closedErr = new Error(
        `Connection closed before waiter matched (${code}${text ? `: ${text}` : ""})`,
      );
      closeError = closedErr;
      if (!welcomed) {
        failWelcome(new ClosedBeforeWelcomeError(code, text));
      }
      for (const pending of pendingInvokes.values()) {
        pending.resolve({ ok: false, error: `Connection closed (${code})` });
      }
      pendingInvokes.clear();
      for (const waiter of pushWaiters.splice(0)) {
        waiter.reject(closedErr);
      }
      for (const waiter of liveWaiters.splice(0)) {
        waiter.reject(closedErr);
      }
      resolveClose({ code, reason: text });
    });
  });

  const handleFrame = (parsed: HomeFrame) => {
    if (parsed.t === "welcome") {
      settleWelcome(parsed);
      return;
    }
    if (parsed.t === "result") {
      const pending = pendingInvokes.get(parsed.id);
      if (pending) {
        pendingInvokes.delete(parsed.id);
        pending.resolve(
          parsed.ok ? { ok: true, value: parsed.value } : { ok: false, error: parsed.error },
        );
      }
      return;
    }
    if (parsed.t === "push") {
      pushes.push(parsed);
      for (let i = pushWaiters.length - 1; i >= 0; i -= 1) {
        const waiter = pushWaiters[i];
        if (waiter?.predicate(parsed)) {
          pushWaiters.splice(i, 1);
          waiter.resolve(parsed);
        }
      }
      return;
    }
    if (parsed.t === "live") {
      lives.push(parsed);
      for (let i = liveWaiters.length - 1; i >= 0; i -= 1) {
        const waiter = liveWaiters[i];
        if (waiter?.predicate(parsed)) {
          liveWaiters.splice(i, 1);
          waiter.resolve(parsed);
        }
      }
    }
  };

  const wireReader = createWireFrameReader();

  ws.on("message", (data, isBinary) => {
    if (isBinary) return;
    try {
      const frame = wireReader.read(data);
      if (frame !== undefined) {
        handleFrame(frame);
      }
    } catch (error) {
      const err = error instanceof Error ? error : new Error(String(error));
      failWelcome(err);
      for (const pending of pendingInvokes.values()) {
        pending.resolve({ ok: false, error: err.message });
      }
      pendingInvokes.clear();
      try {
        if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
          ws.close();
        }
      } catch {
        // Ignore close errors after frame failure.
      }
    }
  });

  const helloFrame = buildHelloFrame(helloOverrides);
  ws.send(JSON.stringify(helloFrame), (err) => {
    if (err) failWelcome(err);
  });

  const { raw: rawWelcome, merged: welcome } = await welcomePromise;

  const invokeRaw = async (
    channel: string,
    args: unknown[],
  ): Promise<{ ok: true; value: unknown } | { ok: false; error: string }> => {
    if (closeError) {
      return { ok: false, error: closeError.message };
    }
    if (ws.readyState !== WebSocket.OPEN) {
      return { ok: false, error: "Connection is closing or closed" };
    }
    const id = nextId;
    nextId += 1;
    const payload = JSON.stringify({ t: "invoke", id, channel, args });
    return await new Promise<{ ok: true; value: unknown } | { ok: false; error: string }>(
      (resolve) => {
        pendingInvokes.set(id, { resolve });
        ws.send(payload, (err) => {
          if (!err) return;
          const entry = pendingInvokes.get(id);
          if (entry) {
            pendingInvokes.delete(id);
            entry.resolve({ ok: false, error: err.message });
          }
        });
      },
    );
  };

  const invoke = async <C extends InvokeChannel>(
    channel: C,
    args: unknown[],
  ): Promise<InvokeResponse<C>> => {
    const result = await invokeRaw(channel, args);
    if (!result.ok) {
      throw new Error(result.error);
    }
    return invokeContract[channel].response.parse(result.value) as InvokeResponse<C>;
  };

  const waitForPush = async (
    predicate: (push: ReceivedPushFrame) => boolean,
    timeoutMs = 10_000,
  ): Promise<ReceivedPushFrame> => {
    const existing = pushes.find(predicate);
    if (existing) return existing;
    if (closeError) throw closeError;
    if (ws.readyState === WebSocket.CLOSING || ws.readyState === WebSocket.CLOSED) {
      throw new Error("Connection is closing or closed");
    }
    return await new Promise<ReceivedPushFrame>((resolve, reject) => {
      const entry = {
        predicate,
        resolve: (frame: ReceivedPushFrame) => {
          clearTimeout(timer);
          resolve(frame);
        },
        reject: (error: Error) => {
          clearTimeout(timer);
          reject(error);
        },
      };
      const timer = setTimeout(() => {
        const idx = pushWaiters.indexOf(entry);
        if (idx >= 0) pushWaiters.splice(idx, 1);
        reject(new Error(`Timed out after ${timeoutMs}ms waiting for push frame`));
      }, timeoutMs);
      pushWaiters.push(entry);
    });
  };

  const waitForLive = async (
    predicate: (live: ReceivedLiveFrame) => boolean,
    timeoutMs = 10_000,
  ): Promise<ReceivedLiveFrame> => {
    const existing = lives.find(predicate);
    if (existing) return existing;
    if (closeError) throw closeError;
    if (ws.readyState === WebSocket.CLOSING || ws.readyState === WebSocket.CLOSED) {
      throw new Error("Connection is closing or closed");
    }
    return await new Promise<ReceivedLiveFrame>((resolve, reject) => {
      const entry = {
        predicate,
        resolve: (frame: ReceivedLiveFrame) => {
          clearTimeout(timer);
          resolve(frame);
        },
        reject: (error: Error) => {
          clearTimeout(timer);
          reject(error);
        },
      };
      const timer = setTimeout(() => {
        const idx = liveWaiters.indexOf(entry);
        if (idx >= 0) liveWaiters.splice(idx, 1);
        reject(new Error(`Timed out after ${timeoutMs}ms waiting for live frame`));
      }, timeoutMs);
      liveWaiters.push(entry);
    });
  };

  const close = async (): Promise<{ code: number; reason: string }> => {
    if (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING) {
      ws.close();
    }
    return await closed;
  };

  return {
    tlsInfo,
    welcome,
    rawWelcome,
    pushes,
    lives,
    invoke,
    invokeRaw,
    waitForPush,
    waitForLive,
    sendRaw: (payload) => ws.send(payload),
    closed,
    close,
  };
}

export async function connectLocalDoorClient(
  doorDir: string,
  options: LocalDoorConnectOptions & { hello?: LocalDoorHelloOverrides } = {},
): Promise<LocalDoorClient> {
  const { ws, door, tlsInfo } = await openLocalDoorWebSocket(doorDir, options);
  const client = await attachWireClient(ws, tlsInfo, options.hello);
  return {
    ...client,
    door,
  };
}
