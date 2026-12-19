# Lessons learned (from the original build)

Each item caused a failed deploy, a wrong result or a real cost. The code already handles most of
them; they are listed so the installer recognises the symptom and does not "fix" working code.

## Install mechanics
- **Deploy order** is `01 02 04 06 05 07` then `03` (task) and, for SAR, `08`. `05`'s
  `V_CATALOG_JSON` reads `06`'s `V_ACCESS_FRESHNESS`; numeric order fails on a clean account.
- **01_setup creates the `CODE_CACHE` stage and `FF_WHOLE_FILE` file format.** Without them the
  code scan and icon detection fail per report (about a third of sources were missed in testing).
- **No default warehouse on a new connection**: render.py adds `USE WAREHOUSE <WH>` after each
  `USE ROLE`; manual CALLs need it too.
- **Run the first refresh as `FULL` by hand.** The task's AUTO mode picks FULL only when the last
  FULL is older than FULL_REFRESH_MINUTES; a manual FULL gives a complete catalog immediately.
- **zsh mangles heredocs and inline multi-line Python** in tool shells: write scripts to files.
- **OAuth connections can block on a browser sign-in**; `snow` then hangs. Ask the user to
  approve the sign-in and retry rather than switching credentials.
- **`_STG_*` transient tables are part of the design** (atomic swap of each refresh's results).
  Do not drop them as clutter.

## Visibility and identity
- **Tasks run as their owner role with no secondary roles.** Reports owned by roles the task
  owner cannot see get partial DESCRIBE metadata and no code scan. Personal workspaces
  (`USER$<name>`) are never visible to the task: set curated icons for those with SP_SET_REPORT_ICON.
- **SAR runtime identities differ by compute type**: compute-pool apps query as
  `MANAGED_SERVICE_<n>` (in ACCOUNT_USAGE.USERS, type SNOWFLAKE_SERVICE); serverless apps query as
  `SNOWFLAKE$APPLICATION_SERVICE_<id>` (not in USERS; visible in SESSIONS / QUERY_HISTORY /
  ACCESS_HISTORY). The refresh binds them with three signals (first seen 0-600 s after a deploy,
  app owner/execute role, `SnowflakeAppRuntime` client) and persists exclusive bindings in
  REPORT_SERVICE_IDENTITIES, re-checking so a changed identity is picked up after a redeploy.
- **A SAR's own lineage needs ACCOUNT_USAGE to catch up** (45 min-3 h). Empty lineage for a
  just-deployed app is expected.
- **Exclude the catalog's own database by `CURRENT_DATABASE()`**, not by name, or one install
  hides another's sources. Already done in 02_refresh; keep the catalog in a dedicated database.

## Performance and cost
- **Original task design ran 8-10 min every 5 min** (overlapping runs, ~15-20 serverless credits
  a day). Fixed by AUTO mode (FAST ~25 s, FULL hourly), incremental SOURCE_DAILY, a 24 h
  LINEAGE_CACHE (`CONFIG.LINEAGE_CACHE_HOURS`, inserted only when missing), an append-only
  DDL_HISTORY watermark and an access-build fingerprint.
  Steady-state FULL is ~2 min. Do not replace these with full rebuilds.
- **SAR page loads were 6 s - 3.6 min** reading views directly. Fixed by the serving tables, the
  interactive warehouse, one combined per-user query and an in-memory document cache.
- **Interactive warehouses**: 5-second statement limit (set a fallback warehouse), DML rejected
  (writes use query_warehouse), AUTO_SUSPEND minimum 3600 s (billing), and nesting the large
  CATALOG variant inside OBJECT_CONSTRUCT fails with internal error 300002 - read it separately.

## SAR specifics (validated by deploying in the original account; the rendered app was
compiled but not re-deployed in a second account)
- **url_prefix**: lowercase letters, digits, hyphens only.
- **App icon** comes from `icon:` in app.yml (version 2). Keep `public/icon.svg` (official logo).
- **Health check** must be `/status` (answers without querying) on serverless.
- **Template leftovers** (example `/api/query` route and its test) break type-check if one is
  removed without the other; this repo already removed both.
- **Owner change requires re-creating the service**; pick the owner role before the first deploy.

## HTML artifact specifics
- Static snapshot; sandbox blocks localStorage (pins are session-only) and cannot write back
  (edits export as SQL). Publishing is private; sharing to roles is what makes it discoverable.

## SQL gotchas hit in this code base
- `TRY_TO_TIMESTAMP_LTZ` on an all-NULL column fails; cast with `::TIMESTAMP_LTZ`.
- `BY` is reserved; do not use it as a column alias.
