# Reports - Horizon Catalog for Snowflake

A searchable catalog of every Snowflake-native report in an account - **Snowflake App Runtime
(SAR) apps, Streamlit apps, Dashboards and HTML artifacts** - with owners, contacts, release
history, RBAC-aware "Go To Report", and end-to-end data lineage.

**[Live demo (sanitized sample data)](https://sfc-msoukup.github.io/snowflake-reports-catalog/)**

Everything is discovered generically (SHOW / DESCRIBE, ACCOUNT_USAGE, GET_LINEAGE); nothing is
hard-coded to an account. Deploy it as:

| | HTML artifact | SAR app |
|---|---|---|
| What | One self-contained page published to Snowflake Artifacts | Next.js app on Snowflake App Runtime (Serverless or Managed compute pool) |
| Freshness | Snapshot at build time | Live (5-minute refresh task) |
| Edits / pins | Exported as SQL / session only | Saved in Snowflake, with audit history |
| Extra cost | None beyond the refresh task | Interactive warehouse + app compute |

## Quick start with Cortex Code (recommended)

The repo ships a skill that asks where to build, what to build (HTML, SAR or both; Serverless
or Managed) and then installs and verifies everything in one pass:

```
skills/snowflake-reports-catalog/SKILL.md
```
Open the repo in Cortex Code and ask: *"Install the reports catalog using
skills/snowflake-reports-catalog"*.

## Manual install

Prerequisites: Snowflake CLI >= 3.34 (`snow`), python3, a role that can read
`SNOWFLAKE.ACCOUNT_USAGE` and run serverless tasks (ACCOUNTADMIN is the tested choice), a
standard warehouse. For the SAR: Node.js >= 20 and SAR enabled in the account.

1. **Render** the source with your names (the repo itself stays unchanged):
   ```bash
   python3 skills/snowflake-reports-catalog/scripts/render.py --repo . --out /tmp/rc \
     --database REPORTS_CATALOG --schema CATALOG --warehouse <WH> \
     [--admin-role ACCOUNTADMIN] [--app-schema APP] [--app-name SNOWFLAKE_REPORTS] \
     [--url-prefix snowflake-reports] [--interactive-warehouse REPORTS_CATALOG_IWH] \
     [--steward-role REPORTS_CATALOG_STEWARD] [--compute serverless|managed]
   ```
2. **Data model** (order matters - `05` depends on `06`):
   ```bash
   zsh skills/snowflake-reports-catalog/scripts/deploy_sql.sh /tmp/rc <connection> \
     01_setup 02_refresh 04_seed_annotations 06_access 05_export 07_serving
   ```
   Then run once, as the same role: `CALL <DB>.<SCHEMA>.SP_REFRESH_CATALOG('FULL');`,
   `CALL <DB>.<SCHEMA>.SP_SEED_ANNOTATIONS();`, `CALL <DB>.<SCHEMA>.SP_REFRESH_SERVING();`,
   `CREATE ROLE IF NOT EXISTS <STEWARD>;`, and schedule the task:
   `deploy_sql.sh /tmp/rc <connection> 03_task`.
3. **HTML artifact**: `python3 /tmp/rc/artifact/build.py -c <connection>` writes
   `/tmp/rc/artifact/reports_catalog.html`; publish it to Artifacts and share it with roles.
4. **SAR app**: `deploy_sql.sh /tmp/rc <connection> 08_interactive_wh`, create the app schema,
   then `cd /tmp/rc/sar-app && npm ci && npm run build && snow app deploy -c <connection>`, and
   `GRANT USAGE ON APPLICATION SERVICE <DB>.<APP_SCHEMA>.<APP> TO ROLE <ROLE>;`.

Details, verification queries and troubleshooting are in the sub-skills
([data model](skills/snowflake-reports-catalog/data-model/SKILL.md),
[HTML](skills/snowflake-reports-catalog/html-artifact/SKILL.md),
[SAR](skills/snowflake-reports-catalog/sar-app/SKILL.md)) and
[lessons learned](skills/snowflake-reports-catalog/references/lessons-learned.md).

## Repository layout

| Path | Contents |
|---|---|
| `sql/` | Data model, refresh procedures (`SP_REFRESH_CATALOG` FAST/FULL), access model, serving layer, task, interactive warehouse |
| `artifact/` | HTML page sources (`src/`) and `build.py` |
| `sar-app/` | Next.js SAR app (same UI, live reads and write-back) |
| `skills/snowflake-reports-catalog/` | Cortex Code installer skill, render and deploy scripts |
| `docs/` | GitHub Pages demo (`index.html`) and `sanitize_demo.py` |

## How it works

A serverless task runs every 5 minutes. `SP_REFRESH_CATALOG('AUTO')` runs FAST (~30 s:
inventory, grants, contacts, icons) and, hourly, FULL (sources from ACCESS_HISTORY and code
scans, GET_LINEAGE with a 24 h cache, release history, SAR runtime identities, RBAC access).
Results land in small serving tables that both front ends read. Human edits (summaries,
descriptions, contacts, curated sources) are never overwritten by the refresh; summaries are
seeded once with `AI_COMPLETE`.

## Regenerating the demo page

`artifact/reports_catalog.html` contains real account metadata and is git-ignored. To refresh
the public demo: build it, write `docs/demo_map.local.json` (git-ignored list of
`[real, demo]` name pairs; format in the script's docstring), then
`python3 docs/sanitize_demo.py [--drop-icon "<report>"] [--allow <your-pages-host>]` (fails if any
mapped name survives) and commit `docs/index.html`.
