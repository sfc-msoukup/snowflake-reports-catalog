---
name: snowflake-reports-catalog-html-artifact
description: "Sub-skill of snowflake-reports-catalog: build the self-contained Reports Catalog HTML page from the catalog data model and publish it as a private Snowflake artifact."
parent_skill: snowflake-reports-catalog
---

# HTML artifact build

Prerequisite: the data-model sub-skill passed verification. Input: build dir `<out>`, `<conn>`.

## How the page works (so you can explain it)

`artifact/build.py` runs two read-only queries (the `V_CATALOG_JSON` view and the
`USER_REPORT_ACCESS` table, filled by every FULL refresh) and
inlines the JSON, `artifact/src/*.js`, `styles.css` and the Snowflake logo into one HTML file.
No network calls at view time. Consequences the user should hear:
- It is a **snapshot**: rebuild and republish to refresh (or schedule that yourself).
- Go To Report is enabled per user from the access list embedded at build time; it never grants access.
- Edits made in the page are exported as `CALL SP_PATCH_ANNOTATION(...)` / `SP_ADD_MANUAL_SOURCE(...)`
  SQL for someone with rights to run; the artifact sandbox cannot write back.
- Pins last for the session only (the sandbox blocks localStorage). Persistent pins need the SAR.

## Workflow

### Step 1 - Build

```bash
SNOW_BIN=$(command -v snow) python3 <out>/artifact/build.py -c <conn>
```
Expect `wrote .../reports_catalog.html (<n> reports, <k> KB)` with n = served reports.
The script fails fast if `snow` waits on an interactive sign-in (OAuth): ask the user to complete
the sign-in, then re-run. `--refresh` runs a refresh first; `--offline` re-renders the UI from the
data already embedded in the previous output (no Snowflake calls) for UI-only changes.

### Step 2 - Check the page before publishing

Open the file in the browser tool (or screenshot it) and confirm: report list renders with
icons, a report detail opens, the Lineage tab draws a graph (pan/zoom works) for a report with
sources, and Go To Report is enabled for a report the builder can open.

### Step 3 - Publish privately

Publish with the artifact command (or the `snowflake-publish-report` skill if available):
```
cortex artifact publish <out>/artifact/reports_catalog.html --title="Reports - Horizon Catalog"
```
Give the user the exact `link:` URL the command prints; never construct an artifact URL.
Republishing the same file updates the same artifact.

### Step 4 - Share (stopping point)

The artifact is private. Ask which roles or users should see it, then
`cortex artifact share <id> --role=<ROLE>`. Use PUBLIC only if the user explicitly asks for
everyone (requires `--allow-public`). Shared artifacts show up for viewers after a short delay;
sharing, not the catalog, is what makes the page discoverable.

## Output

HTML path, size and report count; artifact link; roles shared with.
