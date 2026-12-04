import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import {
  buildHeadless,
  headlessBuildReady,
  headlessEntryPaths,
} from "../../scripts/build-headless.ts";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const OUT_DIR = join(REPO_ROOT, "out/headless");

const argv = process.argv.slice(2);
const forceRebuild = argv.includes("--rebuild");
const forwarded = argv.filter((arg) => arg !== "--rebuild");

if (forceRebuild || !headlessBuildReady(OUT_DIR)) {
  await buildHeadless({ root: REPO_ROOT, outDir: OUT_DIR, silent: true });
}

const entries = headlessEntryPaths(OUT_DIR);
const mod = (await import(pathToFileURL(entries.daemonMain).href)) as {
  runCli: (args?: readonly string[]) => Promise<void>;
};

try {
  await mod.runCli(forwarded);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
}
