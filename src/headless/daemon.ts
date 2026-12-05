import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import {
  buildHeadless,
  headlessBuildReady,
  headlessEntryPaths,
} from "../../scripts/build-headless.ts";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");

/** Resolves `--headless-dir` when provided so `--rebuild` tests can target an isolated dir. */
function resolveHeadlessOutDir(args: readonly string[]): string {
  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i] ?? "";
    if (arg.startsWith("--headless-dir=")) {
      const value = arg.slice("--headless-dir=".length).trim();
      if (value && !value.startsWith("--")) return resolve(value);
    } else if (arg === "--headless-dir") {
      const next = args[i + 1]?.trim();
      if (next && !next.startsWith("--")) return resolve(next);
    }
  }
  return join(REPO_ROOT, "out/headless");
}

const argv = process.argv.slice(2);
const outDir = resolveHeadlessOutDir(argv);
const forceRebuild = argv.includes("--rebuild");
const forwarded = argv.filter((arg) => arg !== "--rebuild");

if (forceRebuild || !headlessBuildReady(outDir)) {
  await buildHeadless({ root: REPO_ROOT, outDir, silent: true });
}

const entries = headlessEntryPaths(outDir);
const mod = (await import(pathToFileURL(entries.daemonMain).href)) as {
  runCli: (args?: readonly string[]) => Promise<void>;
};

try {
  await mod.runCli(forwarded);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
}
