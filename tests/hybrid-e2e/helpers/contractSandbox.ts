import { spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { scratchDir } from "../../helpers/scratchDirs";
import { REPO_ROOT } from "./daemonHarness";

export const LOCAL_DOOR_SWIFT_REL =
  "ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit/LocalDoorContract.generated.swift";
export const PHONE_CONTRACT_SWIFT_REL =
  "ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit/PhoneContract.generated.swift";
export const PHONE_WORDS_SWIFT_REL = "ios/Infinitary/InfinitaryApp/PhoneCardWords.generated.swift";

const SANDBOX_SCRIPTS = [
  "generate-contract.ts",
  "generate-local-door-contract.ts",
  "generate-phone-contract.ts",
  "moduleRunner.ts",
  "github-errors.ts",
  "phone-word-marks.ts",
  "phone-contract-shapes.ts",
] as const;

export type GeneratorRunResult = {
  status: number | null;
  stdout: string;
  stderr: string;
};

export type GeneratorSandbox = {
  readonly root: string;
  readonly contractJsonPath: string;
  readonly localDoorSwiftPath: string;
  readonly phoneContractSwiftPath: string;
  readonly phoneWordsSwiftPath: string;
  runScript: (scriptName: string, args?: readonly string[]) => GeneratorRunResult;
  readContractJson: () => Record<string, unknown>;
  writeContractJson: (value: unknown) => void;
};

export function createGeneratorSandbox(prefix = "infinitary-f6-gen-"): GeneratorSandbox {
  const root = scratchDir(prefix);
  mkdirSync(join(root, "scripts"), { recursive: true, mode: 0o700 });
  mkdirSync(join(root, "docs"), { recursive: true, mode: 0o700 });
  mkdirSync(join(root, "ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit"), {
    recursive: true,
    mode: 0o700,
  });
  mkdirSync(join(root, "ios/Infinitary/InfinitaryApp"), { recursive: true, mode: 0o700 });

  for (const script of SANDBOX_SCRIPTS) {
    copyFileSync(join(REPO_ROOT, "scripts", script), join(root, "scripts", script));
  }

  const contractJsonPath = join(root, "docs/contract.json");
  const localDoorSwiftPath = join(root, LOCAL_DOOR_SWIFT_REL);
  const phoneContractSwiftPath = join(root, PHONE_CONTRACT_SWIFT_REL);
  const phoneWordsSwiftPath = join(root, PHONE_WORDS_SWIFT_REL);

  copyFileSync(join(REPO_ROOT, "docs/contract.json"), contractJsonPath);
  copyFileSync(join(REPO_ROOT, LOCAL_DOOR_SWIFT_REL), localDoorSwiftPath);
  copyFileSync(join(REPO_ROOT, PHONE_CONTRACT_SWIFT_REL), phoneContractSwiftPath);
  copyFileSync(join(REPO_ROOT, PHONE_WORDS_SWIFT_REL), phoneWordsSwiftPath);

  const linkType = process.platform === "win32" ? "junction" : "dir";
  symlinkSync(join(REPO_ROOT, "node_modules"), join(root, "node_modules"), linkType);
  symlinkSync(join(REPO_ROOT, "src"), join(root, "src"), linkType);
  copyFileSync(join(REPO_ROOT, "package.json"), join(root, "package.json"));

  return {
    root,
    contractJsonPath,
    localDoorSwiftPath,
    phoneContractSwiftPath,
    phoneWordsSwiftPath,
    runScript(scriptName, args = []) {
      const res = spawnSync(process.execPath, [join(root, "scripts", scriptName), ...args], {
        cwd: root,
        encoding: "utf8",
        timeout: 25_000,
      });
      return {
        status: res.status,
        stdout: res.stdout ?? "",
        stderr: res.stderr ?? "",
      };
    },
    readContractJson() {
      return JSON.parse(readFileSync(contractJsonPath, "utf8")) as Record<string, unknown>;
    },
    writeContractJson(value) {
      writeFileSync(contractJsonPath, `${JSON.stringify(value, null, 2)}\n`, "utf8");
    },
  };
}

export function extractSwiftBlock(source: string, headerRegex: RegExp): string {
  const match = headerRegex.exec(source);
  if (!match || match.index === undefined) {
    throw new Error(`Could not find Swift block matching ${String(headerRegex)}`);
  }
  const openBrace = source.indexOf("{", match.index);
  if (openBrace < 0) {
    throw new Error(`Missing opening brace for ${String(headerRegex)}`);
  }
  let depth = 0;
  for (let i = openBrace; i < source.length; i += 1) {
    const ch = source[i];
    if (ch === "{") depth += 1;
    else if (ch === "}") {
      depth -= 1;
      if (depth === 0) {
        return source.slice(openBrace + 1, i);
      }
    }
  }
  throw new Error(`Unclosed Swift block for ${String(headerRegex)}`);
}

export function parseSwiftEnumCases(
  source: string,
  enumName: string,
): Array<{ swiftCase: string; rawValue: string }> {
  const block = extractSwiftBlock(source, new RegExp(`public\\s+enum\\s+${enumName}\\b[^\\{]*\\{`));
  const cases: Array<{ swiftCase: string; rawValue: string }> = [];
  for (const match of block.matchAll(/^\s*case\s+`?([A-Za-z0-9_]+)`?\s*=\s*"([^"]+)"/gm)) {
    if (match[1] && match[2]) {
      cases.push({ swiftCase: match[1], rawValue: match[2] });
    }
  }
  return cases;
}

export function parseSwiftStringArray(source: string, enumName: string, letName: string): string[] {
  const block = extractSwiftBlock(source, new RegExp(`public\\s+enum\\s+${enumName}\\b[^\\{]*\\{`));
  const match = new RegExp(
    `public\\s+static\\s+let\\s+${letName}:\\s*\\[String\\]\\s*=\\s*\\[([\\s\\S]*?)\\]`,
  ).exec(block);
  if (!match?.[1]) {
    throw new Error(`Could not find [String] ${enumName}.${letName}`);
  }
  return [...match[1].matchAll(/"([^"]+)"/g)].map((m) => m[1] ?? "").filter(Boolean);
}

export function parseSwiftDotCaseSet(source: string, enumName: string, setName: string): string[] {
  const block = extractSwiftBlock(source, new RegExp(`public\\s+enum\\s+${enumName}\\b[^\\{]*\\{`));
  const match = new RegExp(
    `public\\s+static\\s+let\\s+${setName}:\\s*Set<[^>]+>\\s*=\\s*\\[([\\s\\S]*?)\\]`,
  ).exec(block);
  if (!match?.[1]) {
    throw new Error(`Could not find Set ${enumName}.${setName}`);
  }
  return [...match[1].matchAll(/\.([A-Za-z0-9_]+)/g)].map((m) => m[1] ?? "").filter(Boolean);
}

export function parseSwiftSwitchTrueCases(
  source: string,
  enumName: string,
  propName: string,
): Set<string> {
  const enumBlock = extractSwiftBlock(
    source,
    new RegExp(`public\\s+enum\\s+${enumName}\\b[^\\{]*\\{`),
  );
  const propBlock = extractSwiftBlock(
    enumBlock,
    new RegExp(`public\\s+var\\s+${propName}:\\s*[^\\{]+\\{`),
  );
  const switchBlock = extractSwiftBlock(propBlock, /switch\s+self\s*\{/);
  const defaultIdx = switchBlock.indexOf("default:");
  const activePart = defaultIdx >= 0 ? switchBlock.slice(0, defaultIdx) : switchBlock;
  const colonIdx = activePart.indexOf(":");
  const caseListPart = colonIdx >= 0 ? activePart.slice(0, colonIdx) : activePart;
  const cases = new Set<string>();
  for (const match of caseListPart.matchAll(/\.([A-Za-z0-9_]+)/g)) {
    if (match[1]) cases.add(match[1]);
  }
  return cases;
}

export function parseSwiftStaticValue(source: string, enumName: string, propName: string): string {
  const block = extractSwiftBlock(source, new RegExp(`public\\s+enum\\s+${enumName}\\b[^\\{]*\\{`));
  const match = new RegExp(`public\\s+static\\s+let\\s+${propName}\\s*=\\s*(.+)`).exec(block);
  if (!match?.[1]) {
    throw new Error(`Could not find ${enumName}.${propName}`);
  }
  return match[1].trim();
}
