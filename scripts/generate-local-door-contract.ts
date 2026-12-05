import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import type * as ContractChanges from "../src/core/connection/contractChanges.ts";
import type * as Connection from "../src/shared/connection.ts";
import { staleGeneratedFile } from "./github-errors.ts";
import { openModuleRunner, REPO_ROOT } from "./moduleRunner.ts";

type PublishedRequest = {
  effect: string;
  reach: string;
};

type PublishedFile = {
  protocolVersion: string;
  versionRule: { viewFloor: number };
  connection: { path: string; maxFrameBytes: number };
  requests: Record<string, PublishedRequest>;
  pushes: Record<string, unknown>;
};

const OUT_PATH = join(
  REPO_ROOT,
  "ios/Infinitary/InfinitaryKit/Sources/InfinitaryKit/LocalDoorContract.generated.swift",
);

function swiftCaseName(channel: string): string {
  const name = channel
    .replace(/^inf:/, "")
    .replace(/[:-]([a-z0-9])/g, (_, ch: string) => ch.toUpperCase());
  if (!/^[a-z][A-Za-z0-9]*$/.test(name)) {
    throw new Error(`Cannot generate a Swift case for ${channel} (${name})`);
  }
  return name;
}

function uniqueSwiftCases(channels: readonly string[], label: string): [string, string][] {
  const seen = new Map<string, string>();
  return channels.map((channel) => {
    const swift = swiftCaseName(channel);
    const existing = seen.get(swift);
    if (existing) {
      throw new Error(`Swift case collision in ${label}: ${existing} and ${channel} -> ${swift}`);
    }
    seen.set(swift, channel);
    return [swift, channel];
  });
}

function wrapList(items: readonly string[], indent: string, perLine = 4): string {
  const rows: string[] = [];
  for (let i = 0; i < items.length; i += perLine) {
    rows.push(`${indent}${items.slice(i, i + perLine).join(", ")}`);
  }
  return rows.join(",\n");
}

function wrapSwitchCases(items: readonly string[], indent: string, perLine = 6): string {
  if (items.length === 0) {
    throw new Error("wrapSwitchCases requires at least one case");
  }
  const rows: string[] = [];
  for (let i = 0; i < items.length; i += perLine) {
    const chunk = items.slice(i, i + perLine).join(", ");
    const prefix = i === 0 ? `${indent}case ` : `${indent}     `;
    const suffix = i + perLine >= items.length ? ":" : ",";
    rows.push(`${prefix}${chunk}${suffix}`);
  }
  return rows.join("\n");
}

function renderSwitchMatch(
  refs: readonly string[],
  matchedReturn: string,
  defaultReturn: string,
): string {
  if (refs.length === 0) {
    return `        return ${defaultReturn}`;
  }
  return [
    "        switch self {",
    wrapSwitchCases(refs, "        "),
    `            return ${matchedReturn}`,
    "        default:",
    `            return ${defaultReturn}`,
    "        }",
  ].join("\n");
}

const contract = JSON.parse(
  readFileSync(join(REPO_ROOT, "docs/contract.json"), "utf8"),
) as PublishedFile;

if (!contract.requests || !contract.pushes) {
  throw new Error("docs/contract.json is missing requests or pushes");
}

const nonWorkChannels = Object.keys(contract.requests)
  .filter((channel) => contract.requests[channel]?.reach !== "work")
  .sort();

for (const channel of nonWorkChannels) {
  const entry = contract.requests[channel];
  if (entry?.reach !== "views" && entry?.reach !== "home") {
    throw new Error(`Unexpected reach for ${channel}: ${String(entry?.reach)}`);
  }
  if (entry.effect !== "read" && entry.effect !== "change") {
    throw new Error(`Unexpected effect for ${channel}: ${String(entry.effect)}`);
  }
}

const homeChannels = nonWorkChannels.filter(
  (channel) => contract.requests[channel]?.reach === "home",
);
const pushChannels = Object.keys(contract.pushes).sort();

const nonWorkCases = uniqueSwiftCases(nonWorkChannels, "LocalDoorRequest");
const homeCases = uniqueSwiftCases(homeChannels, "LocalDoorHomeRequest");
const pushCases = uniqueSwiftCases(pushChannels, "LocalDoorPush");

const runner = await openModuleRunner();
let generated = "";

try {
  const { CONTRACT_CHANGES, changeLists } = await runner.import<typeof ContractChanges>(
    join(REPO_ROOT, "src", "core", "connection", "contractChanges.ts"),
  );
  const { CHANGES_LIMIT, LOCAL_DOOR_FILES, LOCAL_DOOR_KEY_HEADER } = await runner.import<
    typeof Connection
  >(join(REPO_ROOT, "src", "shared", "connection.ts"));

  const { changes = [], laterChanges = [] } = changeLists(CONTRACT_CHANGES.names);
  if (changes.length > CHANGES_LIMIT) {
    throw new Error(
      `LocalDoorContract changes (${changes.length}) exceed CHANGES_LIMIT (${CHANGES_LIMIT})`,
    );
  }
  const allChanges = [...CONTRACT_CHANGES.names].sort();
  const recombined = [...changes, ...laterChanges].sort();
  if (JSON.stringify(recombined) !== JSON.stringify(allChanges)) {
    throw new Error("changeLists(CONTRACT_CHANGES.names) did not partition CONTRACT_CHANGES.names");
  }

  const doorFileCases = Object.entries(LOCAL_DOOR_FILES)
    .map(([name, file]) => `        case \`${name}\` = ${JSON.stringify(file)}`)
    .join("\n");

  const homeCaseRefs = homeCases.map(([swift]) => `.${swift}`);
  const nonWorkChangeRefs = nonWorkCases
    .filter(([, channel]) => contract.requests[channel]?.effect === "change")
    .map(([swift]) => `.${swift}`);
  const homeChangeRefs = homeCases
    .filter(([, channel]) => contract.requests[channel]?.effect === "change")
    .map(([swift]) => `.${swift}`);

  const requestLines = nonWorkCases
    .map(([swift, channel]) => `    case \`${swift}\` = ${JSON.stringify(channel)}`)
    .join("\n");
  const homeLines = homeCases
    .map(([swift, channel]) => `    case \`${swift}\` = ${JSON.stringify(channel)}`)
    .join("\n");
  const homeToRequestLines = homeCases
    .map(([swift]) => `        case .${swift}: .${swift}`)
    .join("\n");
  const pushLines = pushCases
    .map(([swift, channel]) => `    case \`${swift}\` = ${JSON.stringify(channel)}`)
    .join("\n");

  generated = `// Generated by scripts/generate-local-door-contract.ts from docs/contract.json, src/core/connection/contractChanges.ts and src/shared/connection.ts.
public enum LocalDoorContract: Sendable {
    public static let version = ${JSON.stringify(contract.protocolVersion)}
    public static let viewFloor = ${contract.versionRule.viewFloor}
    public static let connectionPath = ${JSON.stringify(contract.connection.path)}
    public static let maxFrameBytes = ${contract.connection.maxFrameBytes}
    public static let system = "macos"
    public static let role = "view"
    public static let keyHeader = ${JSON.stringify(LOCAL_DOOR_KEY_HEADER)}
    public enum DoorFile: String, Sendable, CaseIterable {
${doorFileCases}
    }
    public static let changesLimit = ${CHANGES_LIMIT}
    public static let changes: [String] = [
${wrapList(changes.map((name) => JSON.stringify(name)), "        ")}
    ]
    public static let laterChanges: [String] = [
${wrapList(laterChanges.map((name) => JSON.stringify(name)), "        ")}
    ]
    public static let allChanges: [String] = [
${wrapList(allChanges.map((name) => JSON.stringify(name)), "        ")}
    ]
}

public enum LocalDoorReach: String, Sendable, CaseIterable {
    case views
    case home
}

public enum LocalDoorRequest: String, Sendable, CaseIterable {
${requestLines}

    public var reach: LocalDoorReach {
${renderSwitchMatch(homeCaseRefs, ".home", ".views")}
    }

    public var changes: Bool {
${renderSwitchMatch(nonWorkChangeRefs, "true", "false")}
    }

    public static let homeRequests: Set<LocalDoorRequest> = [
${wrapList(homeCaseRefs, "        ", 6)}
    ]
}

public enum LocalDoorHomeRequest: String, Sendable, CaseIterable {
${homeLines}

    public var changes: Bool {
${renderSwitchMatch(homeChangeRefs, "true", "false")}
    }

    public var request: LocalDoorRequest {
        switch self {
${homeToRequestLines}
        }
    }
}

public enum LocalDoorPush: String, Sendable, CaseIterable {
${pushLines}
}
`;
} finally {
  await runner.close();
}

if (process.argv.includes("--check")) {
  if (!existsSync(OUT_PATH) || readFileSync(OUT_PATH, "utf8") !== generated) {
    throw staleGeneratedFile(relative(REPO_ROOT, OUT_PATH), "pnpm generate:contract");
  }
} else {
  writeFileSync(OUT_PATH, generated);
  console.log(`wrote ${relative(REPO_ROOT, OUT_PATH)}`);
}
