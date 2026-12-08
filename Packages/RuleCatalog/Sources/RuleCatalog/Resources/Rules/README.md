# Rule files

Every `.json` file here is loaded, sorted by name. This note is not loaded.

## How old something must be (`minimumAgeDays`)

One age per kind, so an item that is in use stays:

| Kind | Age | Rules |
| --- | --- | --- |
| App caches | 1 day untouched | `system.app-caches`, `system.removed-app-caches`, `apps.web-caches`, `apps.sandbox-caches`, `apps.caches-your-call`, `browser.*`, `jetbrains.caches` |
| Updater downloads and temp copies | 1 day | `system.updater-*`, `leftovers.claude-json-temp` |
| Logs | 7 days | `system.user-logs`, `claude.logs`, `vscode.logs`, `cursor.logs` |
| Crash reports | 14 days | `system.crash-reports` |

The age is the newest change two levels deep, read again right before a clean.

## Caches that are Your call

`../cache-exceptions.json` lists caches that come back only by downloading again, each with
its reason. They are offered as Your call (to the Trash, with Put Back) by `apps.caches-your-call`,
never ticked. Folders in `~/Library/Caches` that no rule and no app names are Your call too.
Its `systemNames` are macOS's own folders there; they are never offered.
