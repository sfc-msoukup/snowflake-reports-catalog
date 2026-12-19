---
name: snowflake-reports-catalog-data-model
description: "Sub-skill of snowflake-reports-catalog: deploy and verify the catalog data model, refresh procedures and the serverless refresh task from a rendered build dir."
parent_skill: snowflake-reports-catalog
---

# Data model build

Input: the rendered build dir `<out>` and names from the parent skill (`<DB>.<SCHEMA>`, `<conn>`).
All files are idempotent (IF NOT EXISTS, MERGE, CREATE OR REPLACE for code), so a failed step is
fixed and re-run, never torn down.

## What gets built

| Layer | Objects | Role |
|---|---|---|
| Config | `CONFIG` | Tunables: LOOKBACK_DAYS 90, LINEAGE_DEPTH 5, FULL_REFRESH_MINUTES 60, LINEAGE_CACHE_HOURS 24, AI_MODEL, CATALOG_STEWARD_ROLE, URL templates |
| Inventory | `REPORTS`, `REPORT_GRANTS`, `REPORT_NATIVE_CONTACTS`, `CATALOG_CONTACTS`, `REPORT_ICONS`, `REPORT_CHANGE_LOG` | One row per SAR / Streamlit / Dashboard / HTML (`SAR:<fqn>`, `STREAMLIT:<fqn>`, `ARTIFACT:<uuid>`) |
| Sources + lineage | `SOURCE_MATCHERS`, `SOURCE_DAILY`, `REPORT_SOURCES`, `REPORT_SOURCES_MANUAL`, `LINEAGE_CACHE`, `REPORT_LINEAGE`, `REPORT_SERVICE_IDENTITIES` | ACCESS_HISTORY (incremental per-day counts), code scan, GET_LINEAGE (24 h cache) |
| History | `DDL_HISTORY`, `REPORT_RELEASES` | Append-only release/config/grant events from QUERY_HISTORY |
| Edits | `REPORT_ANNOTATIONS`, `REPORT_ANNOTATION_HISTORY`, `USER_PINS` | Human edits - never overwritten by refresh |
| Access | `V_ROLE_CLOSURE`, `V_USER_EFFECTIVE_ROLES`, `V_REPORT_ACCESS`, `V_CONTAINER_PRIVS`, `V_ACCESS_FRESHNESS`, `V_USER_REPORT_ACCESS`, `SERVING_USER_ROLES`, `USER_REPORT_ACCESS`, `ACCESS_BUILD_STATE` | RBAC for Go To Report; rebuilt only when a grants fingerprint changes |
| Serving | `V_REPORT_CATALOG`, `V_CATALOG_JSON`, `SERVING_CATALOG` | The one catalog document both front ends read |
| Scratch | `CODE_CACHE` stage, `FF_WHOLE_FILE`, transient `_STG_*` tables | Created/overwritten by the refresh for atomic swaps; keep them |
| Code | `SP_REFRESH_CATALOG(MODE)`, `SP_SEED_ANNOTATIONS`, `SP_REFRESH_ACCESS`, `SP_REFRESH_SERVING`, `SP_PATCH_ANNOTATION`, `SP_ADD_MANUAL_SOURCE`, `SP_SET_REPORT_ICON`, `TASK_REFRESH_CATALOG` | |

## Workflow

### Step 1 - Deploy SQL in dependency order

The order is not numeric: `05` reads views defined in `06`, and the task (`03`) must come last
so its first run finds every procedure.

```bash
SNOW_BIN=$(command -v snow) zsh <skill_dir>/scripts/deploy_sql.sh <out> <conn> \
  01_setup 02_refresh 04_seed_annotations 06_access 05_export 07_serving
```
The script stops at the first failing file and prints its error. `07_serving` ends with
`CALL SP_REFRESH_SERVING()`, which succeeds on an empty catalog.

### Step 2 - Point URLs at this account

`CONFIG.ARTIFACT_URL_TEMPLATE` and `STREAMLIT_URL_TEMPLATE` hold Snowsight URL patterns with
`{org}`, `{account}`, `{id}` / `{fqn}` placeholders, filled from CURRENT_ORGANIZATION_NAME /
CURRENT_ACCOUNT_NAME. Open one Streamlit and one artifact in Snowsight, compare the URL shape,
and UPDATE CONFIG if it differs (they are verified for the reference account, not guaranteed).
If preflight showed the default AI model fails, `UPDATE CONFIG SET VALUE='<model>' WHERE KEY='AI_MODEL'`.

### Step 3 - First refresh (FULL, synchronously)

```sql
CALL <DB>.<SCHEMA>.SP_REFRESH_CATALOG('FULL');   -- a few minutes on first run (no caches yet)
CALL <DB>.<SCHEMA>.SP_SEED_ANNOTATIONS();         -- AI summaries for reports without one
CALL <DB>.<SCHEMA>.SP_REFRESH_SERVING();
```
Run with a 20-minute statement timeout (`snow sql -c <conn> -q "USE WAREHOUSE <WH>; CALL ..."`,
or the SQL tool). FULL computes sources, lineage, releases, SAR service identities and calls
`SP_REFRESH_ACCESS()` (fills `SERVING_USER_ROLES` and `USER_REPORT_ACCESS`, which Go To Report
and the HTML build read); AUTO (the task) picks FULL hourly and FAST (~30 s) in between.

### Step 3b - Steward role (required)

`CONFIG.CATALOG_STEWARD_ROLE` names the role allowed to edit every report. Create it now so the
setting is not dangling: `CREATE ROLE IF NOT EXISTS <STEWARD>;` (and `GRANT ROLE <STEWARD> TO ROLE
<admin role>` so the hierarchy stays tidy). Which people get it is a stopping point at the end.

### Step 4 - Verify (all must pass before the task or a front end)

```sql
SELECT STATUS, DETAILS:mode::STRING AS MODE, ARRAY_SIZE(DETAILS:errors) AS N_ERRORS, DETAILS:errors
FROM <DB>.<SCHEMA>.REFRESH_LOG ORDER BY STARTED_AT DESC LIMIT 1;
SELECT REPORT_TYPE, COUNT(*) FROM <DB>.<SCHEMA>.REPORTS WHERE IS_ACTIVE GROUP BY 1;
SELECT (SELECT COUNT(*) FROM <DB>.<SCHEMA>.REPORT_SOURCES)   AS SOURCES,
       (SELECT COUNT(*) FROM <DB>.<SCHEMA>.REPORT_LINEAGE)   AS EDGES,
       (SELECT COUNT(*) FROM <DB>.<SCHEMA>.USER_REPORT_ACCESS) AS USERS_WITH_ACCESS_ROWS,   -- must be > 0
       (SELECT ARRAY_SIZE(CATALOG:reports) FROM <DB>.<SCHEMA>.SERVING_CATALOG) AS SERVED_REPORTS;
```
Pass: STATUS `SUCCEEDED` or `SUCCEEDED_WITH_WARNINGS`; REPORTS counts match
`SHOW APPLICATION SERVICES / SHOW STREAMLITS / SHOW ARTIFACTS IN ACCOUNT` (inactive and
personal-workspace items may differ); SERVED_REPORTS = active reports.

Triage errors by prefix (they are warnings, the run still completes):
- `DESCRIBE ...` / `Metadata visibility` - admin role lacks privileges on that report; grant or accept partial metadata.
- `code ...: Stage ... does not exist` / `File format ...` - `01_setup` did not run fully; re-run it.
- `icon ...` on `USER$<name>` items - personal workspaces are invisible to the task role; set a curated icon (Step 6).
- `lineage ...` on every object - GET_LINEAGE unavailable; sources still work.
- Zero sources on a brand-new account is normal: ACCESS_HISTORY lags up to ~3 h. Re-check after the task has run a FULL later.

### Step 5 - Schedule the task

```bash
SNOW_BIN=$(command -v snow) zsh <skill_dir>/scripts/deploy_sql.sh <out> <conn> 03_task
```
Serverless, every 5 minutes, `SERVERLESS_TASK_MAX_STATEMENT_SIZE='SMALL'`, 15-minute timeout,
one task for both modes so FAST and FULL never overlap. Confirm with
`SHOW TASKS LIKE 'TASK_REFRESH_CATALOG' IN SCHEMA <DB>.<SCHEMA>` (state `started`) and, after
~5 minutes, a new REFRESH_LOG row with `mode` FAST.

Cost lever: the schedule and `FULL_REFRESH_MINUTES` are the knobs. Tell the user to check
`SNOWFLAKE.ACCOUNT_USAGE.SERVERLESS_TASK_HISTORY` after a day; a 10-minute schedule halves it.

### Step 6 - Optional: curated icons

- Icons are auto-detected from each app's code when visible. For any report without one:
  `CALL <DB>.<SCHEMA>.SP_SET_REPORT_ICON('<report_id>', 'data:image/svg+xml;base64,<...>', CURRENT_USER());`
  Curated icons win over auto ones and are never removed by refresh.

## Stopping Points

- Any verification check in Step 4 fails: triage before scheduling the task.
- Granting the steward role to people: ask who.

## Output

Deployed objects, verification query results, and the error triage summary.
