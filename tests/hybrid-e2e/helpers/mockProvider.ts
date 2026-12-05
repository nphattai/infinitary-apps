import { mkdirSync, writeFileSync } from "node:fs";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import type { AddressInfo, Socket } from "node:net";
import { join } from "node:path";

export const HYBRID_MOCK_PROVIDER_ID = "inf-mock";
export const HYBRID_MOCK_MODEL_ID = "inf-mock-1";
export const HYBRID_MOCK_MODEL_LABEL = "Infinitary Mock Model";

export type MockChatCompletionRequest = {
  method: string;
  url: string;
  headers: IncomingMessage["headers"];
  body: unknown;
};

export type MockProviderHandle = {
  readonly port: number;
  readonly baseUrl: string;
  readonly requests: MockChatCompletionRequest[];
  writeModelsJson: (userDataDir: string) => string;
  close: () => Promise<void>;
};

export function buildMockModelsJson(port: number): string {
  return `${JSON.stringify(
    {
      providers: {
        [HYBRID_MOCK_PROVIDER_ID]: {
          name: "Infinitary Mock Provider",
          baseUrl: `http://127.0.0.1:${port}/v1`,
          api: "openai-completions",
          apiKey: "mock-key",
          models: [
            {
              id: HYBRID_MOCK_MODEL_ID,
              name: HYBRID_MOCK_MODEL_LABEL,
              input: ["text", "image"],
            },
          ],
        },
      },
    },
    null,
    2,
  )}\n`;
}

function readJsonBody(req: IncomingMessage): Promise<unknown> {
  return new Promise((resolveBody, rejectBody) => {
    let raw = "";
    req.setEncoding("utf8");
    req.on("data", (chunk: string) => {
      raw += chunk;
    });
    req.on("end", () => {
      if (!raw.trim()) {
        resolveBody(undefined);
        return;
      }
      try {
        resolveBody(JSON.parse(raw));
      } catch {
        resolveBody(raw);
      }
    });
    req.once("error", rejectBody);
  });
}

export async function startHybridMockProvider(options?: {
  replyText?: string;
}): Promise<MockProviderHandle> {
  const replyText =
    options?.replyText ?? "Steady as she goes. The local mock provider answered cleanly.";
  const requests: MockChatCompletionRequest[] = [];
  const sockets = new Set<Socket>();

  const server: Server = createServer(async (req: IncomingMessage, res: ServerResponse) => {
    const url = req.url ?? "/";
    const body = await readJsonBody(req);
    requests.push({
      method: req.method ?? "GET",
      url,
      headers: req.headers,
      body,
    });

    if (req.method === "GET" && (url === "/v1/models" || url.startsWith("/v1/models?"))) {
      res.writeHead(200, { "content-type": "application/json" }).end(
        JSON.stringify({
          object: "list",
          data: [{ id: HYBRID_MOCK_MODEL_ID, object: "model", owned_by: "infinitary" }],
        }),
      );
      return;
    }

    if (req.method === "POST" && url.startsWith("/v1/chat/completions")) {
      const payload = (typeof body === "object" && body !== null ? body : {}) as {
        stream?: boolean;
        model?: string;
      };
      const model = payload.model ?? HYBRID_MOCK_MODEL_ID;
      if (payload.stream) {
        res.writeHead(200, {
          "content-type": "text/event-stream",
          "cache-control": "no-cache",
          connection: "keep-alive",
        });
        const chunk = {
          id: "chatcmpl-inf-mock",
          object: "chat.completion.chunk",
          created: Math.floor(Date.now() / 1000),
          model,
          choices: [
            {
              index: 0,
              delta: { role: "assistant", content: replyText },
              finish_reason: null,
            },
          ],
        };
        const endChunk = {
          id: "chatcmpl-inf-mock",
          object: "chat.completion.chunk",
          created: Math.floor(Date.now() / 1000),
          model,
          choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
        };
        res.write(`data: ${JSON.stringify(chunk)}\n\n`);
        res.write(`data: ${JSON.stringify(endChunk)}\n\n`);
        res.end("data: [DONE]\n\n");
        return;
      }

      res.writeHead(200, { "content-type": "application/json" }).end(
        JSON.stringify({
          id: "chatcmpl-inf-mock",
          object: "chat.completion",
          created: Math.floor(Date.now() / 1000),
          model,
          choices: [
            {
              index: 0,
              message: { role: "assistant", content: replyText },
              finish_reason: "stop",
            },
          ],
          usage: { prompt_tokens: 8, completion_tokens: 12, total_tokens: 20 },
        }),
      );
      return;
    }

    res
      .writeHead(404, { "content-type": "application/json" })
      .end(JSON.stringify({ error: { message: `Unhandled mock path: ${req.method} ${url}` } }));
  });

  server.on("connection", (socket) => {
    sockets.add(socket);
    socket.once("close", () => sockets.delete(socket));
  });

  await new Promise<void>((resolveListen) => {
    server.listen(0, "127.0.0.1", resolveListen);
  });

  const port = (server.address() as AddressInfo).port;
  const baseUrl = `http://127.0.0.1:${port}/v1`;

  return {
    port,
    baseUrl,
    requests,
    writeModelsJson: (userDataDir: string) => {
      const authDir = join(userDataDir, "auth");
      mkdirSync(authDir, { recursive: true, mode: 0o700 });
      const target = join(authDir, "models.json");
      writeFileSync(target, buildMockModelsJson(port), { mode: 0o600 });
      return target;
    },
    close: async () => {
      for (const socket of sockets) {
        socket.destroy();
      }
      sockets.clear();
      await new Promise<void>((resolveClose) => server.close(() => resolveClose()));
    },
  };
}
