---
name: snowflake-reports-catalog-sar-app
description: "Sub-skill of snowflake-reports-catalog: create the interactive warehouse, build the Reports Catalog Next.js app and deploy it as a Snowflake App Runtime (SAR) app on Serverless or Managed compute pool, then grant viewers."
parent_skill: snowflake-reports-catalog
---

# SAR app build

Prerequisite: the data-model sub-skill passed verification; SAR preflight (CLI >= 3.34, Node >= 20)
passed, and for Serverless `snow app setup --capabilities --format json` -> `serverless: true`.
Input: build dir `<out>`, `<conn>`, `<DB>`, `<SCHEMA>`, `<APP_SCHEMA>`, `<APP>`, `<IWH>`, `<WH>`, url_prefix,
and the compute choice already rendered into `app.yml` by `render.py --compute serverless|managed`
(`compute_resource: SERVERLESS` or `MANAGED_COMPUTE_POOL`). Confirm that line before deploying:
compute is fixed when the app service is created.

## How the app works (so you can explain it)

- `sar-app/app/route.ts` server-renders the same UI as the HTML artifact (`scripts/sync-ui.mjs`
  bundles `../artifact/src` into `lib/ui-bundle.ts` at build time) plus `lib/app-live.js`, which
  turns edits, pins and curated sources into live API calls.
- **Identity**: `CURRENT_USER()` runs with caller's rights; every catalog read and write runs with
  the **owner's** rights, so viewers need only USAGE on the app service - no grants on the catalog.
- **Reads** (`lib/catalog.ts`) run on `READ_WAREHOUSE` (the interactive warehouse): one small
  combined per-user query plus the catalog document, cached in memory by `SERVING_CATALOG.BUILT_AT`.
  Page loads are ~1-2 s. **Writes** (`app/api/pins`, `annotations`, `sources`) run on
  `query_warehouse`, because interactive warehouses reject DML.
- Edit rights: report owner role, or `CONFIG.CATALOG_STEWARD_ROLE`, checked against `SERVING_USER_ROLES`.

## Workflow

### Step 1 - Interactive warehouse and app schema

```bash
SNOW_BIN=$(command -v snow) zsh <skill_dir>/scripts/deploy_sql.sh <out> <conn> 08_interactive_wh
```
```bash
snow sql -c <conn> -q "CREATE SCHEMA IF NOT EXISTS <DB>.<APP_SCHEMA>"
```
`08` creates `<IWH>` (XSMALL, AUTO_SUSPEND 3600 - the interactive minimum) with
`FALLBACK_WAREHOUSE = <WH>`, so a query over the 5-second interactive limit re-runs on `<WH>`.
If `CREATE INTERACTIVE WAREHOUSE` is not available in the account, skip it and set the
`READ_WAREHOUSE` env value in `<out>/sar-app/app.yml` to `<WH>`; the app works, page loads are slower.

Owner role: the deploying role owns the app and must have USAGE on `<IWH>` and `<WH>` plus read
on `<DB>.<SCHEMA>` and USAGE on its procedures (automatic when it is the admin role that ran the
data model). Decide now if a dedicated owner role is wanted: changing the owner later means
dropping and re-creating the app service (new URL identity, re-grant viewers).

### Step 2 - Build locally

```bash
cd <out>/sar-app && npm ci && npm run build
```
Must end with the route table including `/`, `/api/annotations`, `/api/pins`, `/api/sources`, `/status`.
`next.config.mjs` pins the Turbopack root; a lockfile in a parent directory of `<out>` can still
re-root the build (404 on `/`) - render to a directory without one (e.g. under `/tmp`). Do not
symlink `node_modules` (Turbopack refuses files outside the root).

Optional local check: `npm run dev` uses the local `snow` connection (caller-as-owner), then open
http://localhost:3000 and confirm the list, a detail page and lineage render.

### Step 3 - Deploy

```bash
cd <out>/sar-app && snow app deploy -c <conn>
```
`app.yml` (rendered) sets: `name: <APP>`, `database: <DB>`, `schema: <APP_SCHEMA>`,
`query_warehouse: <WH>`, `compute_resource: SERVERLESS | MANAGED_COMPUTE_POOL`, `url_prefix`,
`health_check: /status` (used on Serverless, ignored on Managed - keep it either way),
label/description, `icon: public/icon.svg` (official Snowflake logo - keep it; it is what the app
list shows), and env `READ_WAREHOUSE=<IWH>`. The command builds in Snowflake and prints
`App ready at https://...`. On a build failure read the log query it prints.
Known failures: url_prefix with `_` or capitals is rejected (fix in app.yml, redeploy);
`compute_resource SERVERLESS is not enabled` -> stop and offer Managed compute pool (re-render
with `--compute managed`); do not just delete the field.

### Step 4 - Verify

1. Open the printed URL (browser tool or ask the user): list loads in a few seconds, a report
   detail opens, an edit saves (summary) and survives reload, a pin survives reload.
2. `SHOW APPLICATION SERVICES IN SCHEMA <DB>.<APP_SCHEMA>` shows the app.
3. The app catalogs itself: after the next **FULL** refresh (`CALL <DB>.<SCHEMA>.SP_REFRESH_CATALOG('FULL')`
   once ACCESS_HISTORY has caught up, ~45 min-3 h) the app appears with Service user
   `SNOWFLAKE$APPLICATION_SERVICE_<id>` (Serverless) or `MANAGED_SERVICE_<n>` (Managed) in
   `REPORT_SERVICE_IDENTITIES` and its catalog tables as
   sources. Until then "no lineage yet" for the app itself is expected, not a bug.

### Step 5 - Grant viewers (stopping point)

Ask which roles should use the app, then:
```sql
GRANT USAGE ON APPLICATION SERVICE <DB>.<APP_SCHEMA>.<APP> TO ROLE <ROLE>;
```
Never default to PUBLIC. Grant `<STEWARD>` to people who should edit every report.

## Stopping Points

- Serverless chosen but capability false or deploy reports SERVERLESS not enabled: stop, offer
  Managed compute pool (or HTML only).
- Before the first deploy: confirm the owner role (cannot change without re-creating the app).
- Viewer grants: ask which roles.

## Output

App URL, owner role, warehouses (read / write), roles granted, verification results.
