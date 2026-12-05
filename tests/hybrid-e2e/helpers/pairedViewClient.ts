import {
  createPublicKey,
  generateKeyPairSync,
  type KeyObject,
  randomBytes,
  sign,
  X509Certificate,
} from "node:crypto";
import * as https from "node:https";
import {
  CONNECTION_MAX_FRAME_BYTES,
  CONNECTION_PATH,
  PAIR_PATH,
  pairGrantSchema,
} from "@shared/connection";
import { type DeviceKind, parsePairingLink } from "@shared/devices";
import { WebSocket } from "ws";
import {
  attachWireClient,
  connectPinnedTls,
  type LocalDoorClient,
  type LocalDoorHelloOverrides,
  parseLoopbackAddress,
  UpgradeRefusedError,
  type WireDoorClient,
} from "./localDoorClient";

export type PairedViewGrant = {
  readonly at: string;
  readonly homeKey: string;
  readonly deviceId: string;
  readonly kind: DeviceKind;
  readonly key: string;
  readonly cert: string;
};

export type PairedViewClient = WireDoorClient & {
  readonly grant: PairedViewGrant;
};

function derLength(size: number): Buffer {
  if (size < 0x80) return Buffer.from([size]);
  const bytes: number[] = [];
  for (let rest = size; rest > 0; rest >>= 8) bytes.unshift(rest & 0xff);
  return Buffer.from([0x80 | bytes.length, ...bytes]);
}

function derTagged(tag: number, ...parts: Buffer[]): Buffer {
  const body = Buffer.concat(parts);
  return Buffer.concat([Buffer.from([tag]), derLength(body.length), body]);
}

const derSequence = (...parts: Buffer[]) => derTagged(0x30, ...parts);
const derSet = (...parts: Buffer[]) => derTagged(0x31, ...parts);
const derUtf8 = (text: string) => derTagged(0x0c, Buffer.from(text, "utf8"));

function derInteger(bytes: Buffer): Buffer {
  return derTagged(0x02, (bytes[0] ?? 0) & 0x80 ? Buffer.concat([Buffer.from([0]), bytes]) : bytes);
}

function derCertificateTime(ms: number): Buffer {
  const digits = new Date(ms).toISOString().replace(/[-:T]/g, "").slice(0, 14);
  return new Date(ms).getUTCFullYear() < 2050
    ? derTagged(0x17, Buffer.from(`${digits.slice(2)}Z`, "ascii"))
    : derTagged(0x18, Buffer.from(`${digits}Z`, "ascii"));
}

function derObjectId(dotted: string): Buffer {
  const [first = 0, second = 0, ...rest] = dotted.split(".").map(Number);
  const bytes = [40 * first + second];
  for (const arc of rest) {
    const encoded = [arc & 0x7f];
    for (let high = arc >> 7; high > 0; high >>= 7) encoded.unshift(0x80 | (high & 0x7f));
    bytes.push(...encoded);
  }
  return derTagged(0x06, Buffer.from(bytes));
}

function createEphemeralDeviceIdentity(commonName = "Infinitary Remote View"): {
  key: string;
  cert: string;
} {
  const { privateKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const publicKey: KeyObject = createPublicKey(privateKey);
  const serial = randomBytes(16);
  serial[0] = 0x40 | ((serial[0] ?? 0) & 0x3f);
  const name = derSequence(derSet(derSequence(derObjectId("2.5.4.3"), derUtf8(commonName))));
  const signatureAlgorithm = derSequence(derObjectId("1.2.840.10045.4.3.2"));
  const tbs = derSequence(
    derTagged(0xa0, derInteger(Buffer.from([2]))),
    derInteger(serial),
    signatureAlgorithm,
    name,
    derSequence(derCertificateTime(Date.UTC(2020, 0, 1)), derCertificateTime(Date.UTC(2120, 0, 1))),
    name,
    publicKey.export({ type: "spki", format: "der" }),
  );
  const signature = sign("sha256", tbs, { key: privateKey, dsaEncoding: "der" });
  const x509 = new X509Certificate(
    derSequence(tbs, signatureAlgorithm, derTagged(0x03, Buffer.from([0]), signature)),
  );
  return {
    key: privateKey.export({ type: "pkcs8", format: "pem" }) as string,
    cert: x509.toString(),
  };
}

async function connectPinnedWithRetry(
  address: string,
  homeKey: string,
  clientIdentity?: { key: string; cert: string },
  timeoutMs = 5_000,
) {
  const deadline = Date.now() + timeoutMs;
  while (true) {
    try {
      return await connectPinnedTls(address, homeKey, {
        timeoutMs: 1_000,
        ...(clientIdentity ? { clientIdentity } : {}),
      });
    } catch (error) {
      if (Date.now() >= deadline) throw error;
      await new Promise((resolve) => setTimeout(resolve, 25));
    }
  }
}

export async function pairRemoteMacView(
  localClient: LocalDoorClient,
  loopbackPort: number,
  options: { name?: string } = {},
): Promise<PairedViewGrant> {
  const targetAddress = `127.0.0.1:${loopbackPort}`;
  const invite = await localClient.invoke("inf:devices:invite", [
    { kind: "mac", at: targetAddress },
  ]);
  const parsedLink = parsePairingLink(invite.link);
  const identity = createEphemeralDeviceIdentity(options.name ?? "Remote Mac");

  const tlsInfo = await connectPinnedWithRetry(targetAddress, parsedLink.key, identity);
  const { host, port } = parseLoopbackAddress(targetAddress);
  const body = JSON.stringify({
    code: parsedLink.code,
    kind: "mac",
    name: options.name ?? "Remote Mac",
    window: true,
    system: "macos",
    user: { name: "remote", uid: (process.getuid?.() ?? 1000) + 1 },
  });

  const answer = await new Promise<{ statusCode: number; text: string }>((resolve, reject) => {
    const req = https.request(
      {
        host,
        port,
        method: "POST",
        path: PAIR_PATH,
        headers: {
          "content-type": "application/json",
          "content-length": Buffer.byteLength(body),
        },
        createConnection: () => tlsInfo.socket,
      },
      (res) => {
        const chunks: Buffer[] = [];
        res.on("data", (chunk: Buffer) => chunks.push(chunk));
        res.once("error", reject);
        res.once("end", () =>
          resolve({
            statusCode: res.statusCode ?? 0,
            text: Buffer.concat(chunks).toString("utf8"),
          }),
        );
      },
    );
    req.once("error", reject);
    req.end(body);
  });
  tlsInfo.socket.destroy();

  if (answer.statusCode !== 201) {
    throw new Error(`Remote /pair failed (${answer.statusCode}): ${answer.text}`);
  }
  const grant = pairGrantSchema.parse(JSON.parse(answer.text));
  return {
    at: targetAddress,
    homeKey: parsedLink.key,
    deviceId: grant.deviceId,
    kind: grant.kind,
    key: identity.key,
    cert: identity.cert,
  };
}

export async function connectPairedViewClient(
  grant: PairedViewGrant,
  helloOverrides: LocalDoorHelloOverrides = {},
): Promise<PairedViewClient> {
  const tlsInfo = await connectPinnedTls(grant.at, grant.homeKey, {
    clientIdentity: { key: grant.key, cert: grant.cert },
  });
  const ws = new WebSocket(`wss://${grant.at}${CONNECTION_PATH}`, {
    createConnection: () => tlsInfo.socket,
    perMessageDeflate: false,
    maxPayload: CONNECTION_MAX_FRAME_BYTES,
  });

  await new Promise<void>((resolveOpen, rejectOpen) => {
    const noopError = () => {};
    const cleanup = () => {
      ws.off("open", onOpen);
      ws.off("unexpected-response", onUnexpected);
      ws.off("error", onError);
      ws.off("close", onClose);
    };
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
      rejectOpen(
        new Error(`Paired WebSocket closed before open: ${code} ${reason.toString("utf8")}`),
      );
    };
    ws.once("open", onOpen);
    ws.once("unexpected-response", onUnexpected);
    ws.once("error", onError);
    ws.once("close", onClose);
  });

  const wire = await attachWireClient(ws, tlsInfo, helloOverrides);
  return {
    ...wire,
    grant,
  };
}
