import { Worker } from "node:worker_threads";
import { hostEnv } from "../hostEnv";
import { READ_VOLUME } from "./diskVolumeProbe";

type Port = {
  send: (message: unknown) => void;
  listenOnce: (receive: (data: unknown) => void) => void;
};

function parentPort(): Port | undefined {
  const electronPort = (
    process as typeof process & {
      parentPort?: {
        once: (event: "message", receive: (message: { data: unknown }) => void) => void;
        postMessage: (message: unknown) => void;
      };
    }
  ).parentPort;
  if (electronPort) {
    return {
      send: (message) => electronPort.postMessage(message),
      listenOnce: (receive) => electronPort.once("message", ({ data }) => receive(data)),
    };
  }
  if (process.send) {
    const send = process.send.bind(process);
    return {
      // Node `process.send(undefined)` throws `ERR_MISSING_ARGS`; wrap in a
      // tagged envelope so `undefined` (transient failure) and `null` (`ENOENT`) stay distinct.
      send: (message) => {
        send({ reading: message });
      },
      listenOnce: (receive) => process.once("message", (data) => receive(data)),
    };
  }
  return undefined;
}

const port = parentPort();

port?.listenOnce((data) => {
  if (typeof data !== "string") return;
  let sent = false;
  const reply = (reading: unknown) => {
    if (sent) return;
    sent = true;
    port.send(reading);
  };
  const worker = new Worker(READ_VOLUME, { eval: true, workerData: data, env: hostEnv() });
  worker.once("message", reply);
  worker.once("error", () => reply(undefined));
  worker.once("exit", () => reply(undefined));
});
