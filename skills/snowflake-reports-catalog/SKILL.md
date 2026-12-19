---
name: snowflake-reports-catalog
description: "Install the Reports - Horizon Catalog in a Snowflake account: a searchable catalog of every Snowflake-native report (SAR apps, Streamlit, Dashboards, HTML artifacts) with owners, contacts, release history, RBAC-aware Go To Report and end-to-end lineage. Builds the catalog data model + refresh task, then an HTML artifact, a serverless SAR app, or both. Triggers: reports catalog, horizon catalog for reports, install reports catalog, catalog my streamlit/SAR/dashboards, report inventory, deploy snowflake-reports-catalog."
---

# Reports - Horizon Catalog installer

Installs this repo (`sql/`, `artifact/`, `sar-app/`) into a new account in one pass. Everything
is generic: reports are discovered with SHOW / DESCRIBE / ACCOUNT_USAGE, never by name. The only
account-specific values are the object names the user picks below, which `scripts/render.py`
substitutes into a copy of the repo (the repo itself is never edited).

Read [references/lessons-learned.md](references/lessons-learned.md) before starting: each item
there cost a failed deploy or a wrong result in the original build.

## Workflow

### Step 1 - Preflight (no changes yet)

Run these and report the results in one short table. Stop on a hard failure; explain the fix.

| Check | How | Needed by |
|---|---|---|
| Snowflake CLI >= 3.34 | `snow --version` | all (SQL deploy, HTML build, SAR deploy) |
| Connection works, and its role | `snow connection test -c <conn>`; `SELECT CURRENT_ROLE(), CURRENT_ACCOUNT_NAME(), CURRENT_ORGANIZATION_NAME()` | all |
| ACCOUNT_USAGE readable | `SELECT COUNT(*) FROM SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_ROLES LIMIT 1` | all (grants, access, sources) |
| Lineage available | Not checkable up front without a known table. After the first FULL refresh, `lineage ...` entries in `REFRESH_LOG.details:errors` for every object mean GET_LINEAGE is unavailable to the role; the catalog still works, the lineage tab shows sources only | lineage tab |
| Serverless tasks allowed | `SHOW GRANTS TO ROLE <admin role>` includes EXECUTE MANAGED TASK (ACCOUNTADMIN has it) | refresh task |
| AI model available | `SELECT AI_COMPLETE('claude-sonnet-4-5','say ok')` - on failure pick a model that works and set CONFIG `AI_MODEL` after install | AI-seeded summaries only |
| Standard warehouse | `SHOW WAREHOUSES` - one the admin role can use | refresh writes, SAR writes, IWH fallback |
| SAR only: compute capability | `snow app setup --capabilities --format json -c <conn>` -> `serverless: true` enables the Serverless option; Managed compute pool works without it | SAR |
| SAR only: Node.js >= 20 + npm | `node --version` | SAR local build |

The admin role runs every file, owns the task, and the procedures run as it (EXECUTE AS CALLER),
so it must see every report it should catalog. **ACCOUNTADMIN is the tested and recommended
choice.** A custom role needs at least: `IMPORTED PRIVILEGES ON DATABASE SNOWFLAKE`, `CREATE
DATABASE` (or ownership of the target database), `EXECUTE TASK` + `EXECUTE MANAGED TASK`,
`CREATE ROLE` (steward role), `CREATE WAREHOUSE` (SAR), `USAGE` on the warehouse,
`MANAGE GRANTS` or USAGE on each report to read its grants and code, plus the SAR create
privileges. Without these it returns partial metadata silently (see lessons-learned "Visibility").

### Step 2 - Ask what to build and where (ask_user_question; a second call for SAR compute)

Before asking, write this comparison in your message so the user decides with the trade-offs in view:

| | HTML artifact | SAR app |
|---|---|---|
| What it is | One self-contained page published to Artifacts | A Next.js app on Snowflake App Runtime with its own URL |
| Data freshness | **Snapshot** at build time; rebuild + republish to update | **Live**: reads tables the 5-minute task refreshes |
| Edits (summary, description, contacts, curated sources) | Exported as SQL for someone to run (the artifact sandbox cannot write back) | Saved directly, with audit history; owners + steward role may edit |
| Pins / favourites | Session only (sandbox blocks localStorage) | Persisted per user in Snowflake |
| Go To Report access check | Precomputed per user at build time | Per signed-in user at page load |
| Sharing | Share the artifact to roles (private by default) | GRANT USAGE ON APPLICATION SERVICE to roles |
| Extra cost | None beyond the refresh task | Interactive warehouse (XS, billed while running, 1 h minimum after each wake) + app compute (see compute choice below) |
| Setup effort / prerequisites | Lowest: python3 + snow CLI | Node.js, SAR enabled in the account |
| Best for | Quick read-only overview, demos, accounts without SAR | The day-to-day catalog people maintain |

Recommendation: **both** when the account supports SAR (the HTML page is a cheap
shareable snapshot; the SAR is the maintained catalog); **HTML only** when SAR preflight fails.

If a SAR is (or may be) built, also show the compute comparison:

| | Serverless (`SERVERLESS`) | Managed compute pool (`MANAGED_COMPUTE_POOL`) |
|---|---|---|
| Capacity | Snowflake scales instances on demand; suspends when idle (auto-suspend 1 h minimum, cannot be disabled) | Runs on a Snowflake-managed compute pool chosen by the server; no pool to create or size |
| Cost shape | Pay for active instance time; best for intermittent catalog traffic | Billed as compute-pool usage while the app runs; check current SAR pricing in the docs before quoting numbers |
| Availability | Needs `serverless: true` from the capability check | Works in accounts without serverless apps |
| Readiness | Health checked on `/status` (already in the app) | `health_check` is ignored |
| Runtime identity in the catalog | `SNOWFLAKE$APPLICATION_SERVICE_<id>` | `MANAGED_SERVICE_<n>` |
| Change later | Fixed at creation: switching means dropping and re-creating the app service | same |

Recommend **Serverless** when the capability check allows it (lowest idle cost for a catalog);
otherwise **Managed compute pool**. The refresh binds either identity automatically.

Ask (single call, these questions):
1. **Build** - options: `Both (Recommended)`, `SAR app only`, `HTML artifact only`.
2. **Location** (text) - default `REPORTS_CATALOG.CATALOG`. Recommend a **dedicated database**: the
   refresh excludes its own database from source detection, and drop/re-create stays clean.
   SAR deploy uses a second schema in the same database (default `APP`).
3. **Warehouse and admin role** (text) - default `<warehouse from preflight>, ACCOUNTADMIN`.
   Split the answer into `--database` and `--schema` for render.py. The warehouse is used for
   every deploy/refresh session (and SAR writes), so it is needed for HTML-only installs too.
4. **SAR names** (text; ask in the same call, ignore the answer if HTML only - render defaults apply) - default
   `app=SNOWFLAKE_REPORTS, url_prefix=snowflake-reports, interactive_wh=REPORTS_CATALOG_IWH, steward_role=REPORTS_CATALOG_STEWARD`.
   url_prefix allows only lowercase letters, digits and hyphens.
5. **SAR compute** - options: `Serverless (Recommended)` / `Managed compute pool`; put
   `(Recommended)` on Managed instead, and omit Serverless, when the capability check returned
   `serverless: false`. This is a 5th question: ask it in a second ask_user_question call (the
   tool takes at most 4), only when a SAR is being built.

If the location database already exists and contains a `CONFIG` table, say so: install is
idempotent (IF NOT EXISTS / MERGE) and keeps annotations, contacts and pins.

### Step 3 - Render the repo for this account

```bash
python3 <skill_dir>/scripts/render.py --repo <repo root> --out <new empty dir> \
  --database <DB> --schema <SCHEMA> --app-schema <APP_SCHEMA> --admin-role <ROLE> \
  --warehouse <WH> --interactive-warehouse <IWH> --steward-role <STEWARD> \
  --app-name <APP> --url-prefix <prefix> --compute serverless|managed
```
Check the JSON: `leftover_reference_names` must be `[]`. All later steps run from `<out>`.
Write Python/SQL to files and run them; zsh mangles heredocs and inline multi-line scripts.

### Step 4 - Build, in this order

1. **Load** [data-model/SKILL.md](data-model/SKILL.md) - always (both front ends read it).
2. **Load** [html-artifact/SKILL.md](html-artifact/SKILL.md) - if HTML was chosen.
3. **Load** [sar-app/SKILL.md](sar-app/SKILL.md) - if SAR was chosen.

Each sub-skill ends with its own verification; do not start the next one until it passes.

## Stopping Points

- After preflight, if any hard check fails.
- Step 2 answers (build target and names) - required before anything is created.
- Before sharing anything (artifact or app) with roles: ask which roles; never default to PUBLIC.

## Output

A summary table: objects created (database.schema, task state, warehouse(s)), report counts by
type, sources / lineage edges found, HTML artifact link (from the publish command output)
and/or SAR URL, roles granted, and any warnings from `REFRESH_LOG.details:errors`.
Mention that sources and lineage keep filling in for ~3 h (ACCOUNT_USAGE latency).
