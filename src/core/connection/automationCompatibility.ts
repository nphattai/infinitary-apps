import type { ActionActor } from "@shared/actions";
import type { AutomationSpec } from "@shared/automation";
import * as m from "@shared/i18n/messages.generated";
import { contractChange, listsChange } from "./contractChanges";

/**
 * A schedule's further times of day (`automation-several-times.md`). An
 * older view reads a schedule strictly, so one rule holding `alsoAt` would
 * leave its whole automation list unreadable; it reads every other rule as
 * before, and is refused a change to a rule it cannot show, which would
 * otherwise save it with its first time alone (`keepSeveralTimes`).
 */
export const AUTOMATION_SEVERAL_TIMES = contractChange("automation-several-times");

/**
 * Rules from a project's own files (`project-file-rules.md`): an older view
 * reads a rule and the list strictly, so it reads the list without file
 * rules and without their faults, and is refused a change to a file rule.
 */
export const AUTOMATION_PROJECT_FILES = contractChange("project-file-rules");

type Listed = { rules?: readonly { id?: unknown; spec?: object; source?: unknown }[] };

const severalTimes = (rule: { spec?: object }) =>
  rule.spec !== undefined && "alsoAt" in rule.spec && rule.spec.alsoAt !== undefined;

/** The automation list without the rules a view from before the change cannot read. */
export function automationFor(
  channel: string,
  value: unknown,
  changes: readonly string[] | null | undefined,
): unknown {
  if (channel !== "inf:automation:list") return value;
  const times = listsChange(changes, AUTOMATION_SEVERAL_TIMES);
  const files = listsChange(changes, AUTOMATION_PROJECT_FILES);
  if (times && files) return value;
  const list = value as Listed & { files?: unknown };
  if (!list || !Array.isArray(list.rules)) return value;
  const { files: _faults, ...rest } = list;
  return {
    ...(files ? list : rest),
    rules: list.rules.filter(
      (rule) => (times || !severalTimes(rule)) && (files || rule.source === undefined),
    ),
  };
}

/** The changes that name an existing rule by its id, first in their request. */
const RULE_CHANGES = new Set([
  "inf:automation:save",
  "inf:automation:state",
  "inf:automation:delete",
  "inf:automation:notes-save",
]);

/**
 * Refuses a paired view from before the change a change to a rule that runs
 * at several times a day, read just as the change is made: its save would
 * keep the first time alone. Another device may add times while that view's
 * edit is open, so the list it read proves nothing.
 */
export function keepSeveralTimes(
  channel: string,
  args: readonly unknown[],
  actor: ActionActor,
  saved: (id: string) => { spec: AutomationSpec; source?: unknown } | undefined,
): void {
  if (!RULE_CHANGES.has(channel) || actor.kind !== "captain" || !actor.view) return;
  const times = listsChange(actor.viewChanges, AUTOMATION_SEVERAL_TIMES);
  const files = listsChange(actor.viewChanges, AUTOMATION_PROJECT_FILES);
  if (times && files) return;
  const first = args[0];
  const id = typeof first === "string" ? first : (first as { id?: string } | undefined)?.id;
  const rule = id === undefined ? undefined : saved(id);
  if (!rule) return;
  // A file rule is refused first: an older view could not show it at all.
  if (!files && rule.source !== undefined) throw new Error(m.projectFilesUpdateApp());
  if (!times && severalTimes(rule)) throw new Error(m.settingsAutomationUpdateForTimes());
}
