# Project files

A repository can keep automation rules beside its code, in a `.infinitary` folder at its root.
The app reads that folder as committed on the repository's default branch and turns each rule in it into an automation of the project the repository is in.
The rule runs only text the captain approved: by merging the change that wrote it, or by an Apply in Settings.
Everything the app grants stays in the app; a file can declare a rule but never turn it on, approve it or widen what it may do.

## The folder

```
.infinitary/
  settings.json         the repository's settings (none yet beyond "$schema")
  rules/
    outside-intake.json  the rule's name and when it runs
    outside-intake.md    its prompt, as the first mate gets it
```

A rule is a pair: `rules/<key>.json` and `rules/<key>.md`, where the file name is the rule's key.
A key is lowercase words joined by hyphens, at most 64 characters.
The JSON file takes `name` and `when`, and an optional `$schema`:

```json
{
  "$schema": "https://docs.getinfinitary.com/schemas/project-rule.schema.json",
  "name": "Outside intake",
  "when": { "kind": "daily", "times": ["09:00"], "timeZone": "America/New_York" }
}
```

`when` is one of every schedule Setup offers except events: `every` with `minutes`, `daily` with `times` and an optional `timeZone`, `weekly` with `days` too, and `once` with an `at` that names its offset and falls on a whole minute.
A daily or weekly rule without a time zone runs in the time zone of the computer that runs the first mate.
The repeating floor is the app's: a rule may not run more often than every 15 minutes, and two times of one day stay 15 minutes apart.
Each file holds at most 64 KB of UTF-8 text.

The schema the app parses these files with lives in `src/shared/projectFiles.ts`.
Its JSON Schemas for editors are rendered from it into `docs-site/public/schemas/` (`node scripts/generate-project-file-schemas.ts`, checked by `pnpm check`), so the docs site publishes them at `https://docs.getinfinitary.com/schemas/project-rule.schema.json` and `project-settings.schema.json`.

## What stays in the app

A file that names anything the app grants is refused by name, as is any key its schema does not take.
The granted names include turning a rule on (`enabled`, `state`), the captain's authority, autonomy, asking before merging, a cost limit, standing answers, directions, secrets, permissions, the computer it runs on, folders and addresses, and the project (`PROJECT_FILE_GRANTS`).
A rule belongs to the project of the repository whose file declares it, so a file names no project.

## Reading the files

`ProjectFileRules` (`src/core/projectFiles/projectFileRules.ts`) reads every registered repository's folder in its folder on the computer that runs the first mate.
It reads git's object store at the default branch's commit (`git ls-tree`, `git cat-file`), never the checked-out files, so uncommitted edits and other branches never reach a rule.
It reads at start, once a minute when the default branch moved, and before each run of one of a repository's rules, fetching the default branch first.
A read runs in the background and never holds up the Scheduler's tick: a due file rule waits for a read of its repository that fetched first since it came due (`SchedulerOptions.fileRuleReady`), then runs, with what it last applied when the fetch failed.
A repository whose folder or default branch cannot be read changes nothing: its rules keep what they last applied.
The personal workspace has no project files.

Every write goes through the Scheduler, the rules' one writer (`Scheduler.adoptFileRule`, `applyFileRule`, `retireFileRule` and `followRepository`).
A file rule's row keeps its repository, key and the commit whose text it runs (`schedules.source_repo`, `source_key`, `source_commit`), and each run keeps the commit it ran (`schedule_runs.source_commit`).

## Which text runs

A new rule arrives turned off, as a draft with no captain behind it, and runs only once the captain turns it on in Settings or asks the first mate to.
Turning it on stamps the captain's authority, as for any draft.
A draft follows its file: each read gives it the file's text.

A rule that is on, or paused, takes new text at a read only when every commit since the text it runs that changed its two files landed through a merge the captain clicked.
A merge commit lands each commit it brings in; a squash or a batch lands its one commit.
A change merged any other way, by the project's autonomy, by someone else on the project's host, or pushed straight to the default branch, waits: Settings shows Before, After and Apply, and the rule runs its last applied text until the captain applies it.
A default branch rewritten so it no longer holds the commit a rule runs also waits for Apply.
A change that removes a rule's files deletes a draft at once and otherwise waits for Apply, which deletes the rule.

Changed text is a new revision of the rule, and a delivery not yet handed to the first mate is taken back, as for an edit in Setup.
No read turns a rule on, pauses it or stamps the captain's authority; only the captain's merge or Apply stamps it.

## Apply

Apply in Settings → Automation, or on the phone's rule page, sends `inf:automation:apply` with the rule and the commit of the change it showed (`automation-apply` in the catalog, the captain's alone).
The app reads the repository again and refuses when the waiting change is no longer at that commit, so Apply never takes text the captain did not see.

## Faults

A file that cannot be read, is not text, is not valid JSON, names a grant, holds a key its schema does not take, or holds an invalid value is a fault named by its path.
A rule file with no partner, an empty prompt, a key that is not lowercase words, a schedule under the floor, a time zone that does not exist, or a changed `once` time that has passed is a fault too.
Any other file in the folder is named as one the app does not read.

A fault holds back only what it declares: a rule file holds back its own rule, `settings.json` holds back the settings, and the rest stays applied.
Whatever is held back keeps its last applied version.
Settings → Projects names each fault and the commit read, on the project's page.
The first mate hears once per default-branch commit that holds faults (the `project-files-faulty` wake) and tells the captain on a note.

## Projects and moves

A file rule belongs to the project its repository is in.
A repository moved to another project takes its rules along, and the move card counts them in a sentence of their own that says they arrive turned off (`moveImpact`).
They arrive turned off with no captain behind them, as a repository joining a project brings its rules, and keep their history; the captain turns each on again in its new project.
A repository taken off the app retires its rules with their history.
A repository joining the app brings its rules turned off, each waiting for the captain to turn it on.

## In Settings and on the phone

Settings → Automation lists file rules with the others.
A file rule's Setup names its file and commit ("From `<repository>/.infinitary/rules/<key>.md` at `<commit>`"), reads its name, times and prompt without editing them, and says to change the files on the default branch.
Its History names, under each run's details, the file and commit that run took its text from.
`automation-edit` and Save refuse a change to a file rule's name, schedule, prompt or project, naming its files, and `automation-delete` and `cancel_schedule` refuse to delete it; pausing and resuming work as for any rule.
A computer or phone on a build from before file rules does not see them, and its save of one is refused (`src/core/connection/automationCompatibility.ts`).
The phone's rule page shows the source line, the waiting change and Apply.

## On a merge card

The merge card's host strip says what merging does to the repository's rules, one sentence each, from the paths the change touches under `.infinitary/`, such as "Merging changes the Outside intake rule's prompt."
The paths are read with the change's lines (`WorkspaceService.changeLines`, `projectFileChanges`).

## What the first mate hears

The first mate's prompt for a file rule's run names the repository, the file and the commit it was declared at.
`automation.list` gives each file rule its `source` and any waiting change (`pending`), and `files` lists each repository's faults.
