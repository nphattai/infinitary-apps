import { existsSync, readdirSync, readFileSync } from "node:fs";
import { builtinModules } from "node:module";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "vite";
import { writeCompiledMessages } from "./generate-messages.ts";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");

export const HEADLESS_ENTRIES = {
  daemonMain: "src/headless/daemonMain.ts",
  keychainProcessMain: "src/main/host/keychainProcessMain.ts",
  sqlProcess: "src/core/sql/sqlProcess.ts",
  diskVolumeProcess: "src/core/placed/diskVolumeProcess.ts",
  recordProcess: "src/core/recordReads/recordProcess.ts",
  axiProcess: "src/core/axi/axiProcess.ts",
  programProcess: "src/core/program/programProcess.ts",
  panelProcess: "src/core/panels/panelProcess.ts",
  setAsideProcess: "src/core/files/setAsideProcess.ts",
} as const;

export type HeadlessEntryName = keyof typeof HEADLESS_ENTRIES;
export type BuiltHeadlessEntries = Record<HeadlessEntryName, string>;

export function headlessEntryPaths(outDir = resolve(REPO_ROOT, "out/headless")): BuiltHeadlessEntries {
  return {
    daemonMain: join(outDir, "daemonMain.mjs"),
    keychainProcessMain: join(outDir, "keychainProcessMain.mjs"),
    sqlProcess: join(outDir, "sqlProcess.mjs"),
    diskVolumeProcess: join(outDir, "diskVolumeProcess.mjs"),
    recordProcess: join(outDir, "recordProcess.mjs"),
    axiProcess: join(outDir, "axiProcess.mjs"),
    programProcess: join(outDir, "programProcess.mjs"),
    panelProcess: join(outDir, "panelProcess.mjs"),
    setAsideProcess: join(outDir, "setAsideProcess.mjs"),
  };
}

export function headlessBuildReady(outDir = resolve(REPO_ROOT, "out/headless")): boolean {
  return Object.values(headlessEntryPaths(outDir)).every((file) => existsSync(file));
}

function readDependencyNames(root: string): Set<string> {
  const pkg = JSON.parse(readFileSync(join(root, "package.json"), "utf8")) as {
    dependencies?: Record<string, string>;
    optionalDependencies?: Record<string, string>;
  };
  return new Set([
    ...Object.keys(pkg.dependencies ?? {}),
    ...Object.keys(pkg.optionalDependencies ?? {}),
    "electron",
  ]);
}

function listContractRevisionFiles(root: string): string[] {
  return readdirSync(join(root, "src/core/prompts/contract-revisions"))
    .filter((name) => name.endsWith(".md") && name !== "README.md")
    .sort();
}

function listContractChangeFiles(root: string): string[] {
  return readdirSync(join(root, "src/shared/contract-changes"))
    .filter((name) => name.endsWith(".md") && name !== "README.md")
    .map((file) => file.slice(0, -3))
    .sort()
    .map((name) => `${name}.md`);
}

function packageNameOf(specifier: string): string {
  if (specifier.startsWith("@")) return specifier.split("/").slice(0, 2).join("/");
  return specifier.split("/")[0] ?? specifier;
}

export async function buildHeadless(
  options: { outDir?: string; root?: string; silent?: boolean } = {},
): Promise<BuiltHeadlessEntries> {
  const root = resolve(options.root ?? REPO_ROOT);
  const outDir = resolve(options.outDir ?? join(root, "out/headless"));
  writeCompiledMessages(root);

  const builtins = new Set([...builtinModules, ...builtinModules.map((name) => `node:${name}`)]);
  const externalDeps = readDependencyNames(root);
  const input = Object.fromEntries(
    Object.entries(HEADLESS_ENTRIES).map(([name, rel]) => [name, join(root, rel)]),
  );

  await build({
    configFile: false,
    logLevel: options.silent ? "silent" : "warn",
    root,
    define: {
      "process.env.INFINITARY_BUILD_UMAMI_HOST": JSON.stringify(
        process.env.INFINITARY_UMAMI_HOST || "",
      ),
      "process.env.INFINITARY_BUILD_UMAMI_WEBSITE_ID": JSON.stringify(
        process.env.INFINITARY_UMAMI_WEBSITE_ID || "",
      ),
      __FM_CONTRACT_REVISIONS__: JSON.stringify(listContractRevisionFiles(root)),
      __INF_CONTRACT_CHANGES__: JSON.stringify(listContractChangeFiles(root)),
    },
    resolve: {
      alias: {
        "@core": join(root, "src/core"),
        "@shared": join(root, "src/shared"),
      },
    },
    ssr: {
      target: "node",
    },
    build: {
      ssr: true,
      outDir,
      emptyOutDir: true,
      target: "node24",
      minify: false,
      sourcemap: true,
      rollupOptions: {
        preserveEntrySignatures: "exports-only",
        input,
        external: (id) => {
          if (builtins.has(id)) return true;
          if (id.startsWith(".") || id.startsWith("/") || id.startsWith("\0")) return false;
          if (id.startsWith("@core/") || id.startsWith("@shared/")) return false;
          return externalDeps.has(packageNameOf(id));
        },
        output: {
          format: "es",
          entryFileNames: "[name].mjs",
          chunkFileNames: "chunks/[name]-[hash].mjs",
        },
      },
    },
  });

  return headlessEntryPaths(outDir);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const entries = await buildHeadless();
  console.log(`Built headless entries in ${dirname(entries.daemonMain)}`);
}
