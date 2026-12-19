-- =============================================================================
-- Snowflake Reports Catalog : 01_setup.sql
-- Creates the catalog database, schema and tables. Idempotent (IF NOT EXISTS),
-- so re-running never drops user-edited annotations or contacts.
-- Run as a role with MONITOR / MANAGE GRANTS visibility (default ACCOUNTADMIN).
-- =============================================================================
USE ROLE ACCOUNTADMIN;

CREATE DATABASE IF NOT EXISTS SNOWFLAKE_REPORTS_CATALOG
  COMMENT = 'Reports Catalog: SAR, Streamlit, Dashboard and HTML report inventory, metadata and lineage';
CREATE SCHEMA IF NOT EXISTS SNOWFLAKE_REPORTS_CATALOG.CATALOG;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

-- Scratch copies of report source code (code-scan sources) and app icons, read by SP_REFRESH_CATALOG.
CREATE STAGE IF NOT EXISTS CODE_CACHE
  COMMENT = 'Copies of report source code used for deterministic lineage parsing';
CREATE FILE FORMAT IF NOT EXISTS FF_WHOLE_FILE
  TYPE = CSV RECORD_DELIMITER = NONE FIELD_DELIMITER = NONE ESCAPE_UNENCLOSED_FIELD = NONE
  COMMENT = 'Reads an entire source file as one value';

-- Configuration (key/value). Values are used by the refresh procedure and UI.
CREATE TABLE IF NOT EXISTS CONFIG (
  KEY         VARCHAR PRIMARY KEY,
  VALUE       VARCHAR,
  DESCRIPTION VARCHAR
);
MERGE INTO CONFIG t USING (
  SELECT * FROM VALUES
    ('LOOKBACK_DAYS',        '90',  'ACCESS_HISTORY lookback window for source detection'),
    ('LINEAGE_DEPTH',        '5',   'GET_LINEAGE upstream distance (max 5)'),
    ('ARTIFACT_URL_TEMPLATE','https://app.snowflake.com/{org}/{account}/#/artifacts/{id}',
                             'Go To Report URL for Dashboard/HTML artifacts. Placeholders: {org},{account},{id}. Verify for your account.'),
    ('STREAMLIT_URL_TEMPLATE','https://app.snowflake.com/{org}/{account}/#/streamlit-apps/{fqn}',
                             'Go To Report URL for Streamlit apps. Placeholders: {org},{account},{fqn}'),
    ('AI_MODEL',             'claude-sonnet-4-5', 'Model used only to seed initial summaries/descriptions'),
    ('CATALOG_STEWARD_ROLE', 'REPORTS_CATALOG_STEWARD',
                             'Role that may edit any report''s summary, description, contacts and curated sources in the SAR app (report owners can always edit their own)'),
    ('FULL_REFRESH_MINUTES', '60',
                             'Minutes between FULL refreshes (sources, lineage, release history, identities, access). Runs in between are FAST: inventory, grants, contacts, icons, catalog document.')
  AS v(KEY, VALUE, DESCRIPTION)
) s ON t.KEY = s.KEY
WHEN NOT MATCHED THEN INSERT (KEY, VALUE, DESCRIPTION) VALUES (s.KEY, s.VALUE, s.DESCRIPTION);

-- One row per report. Rebuilt deterministically from SHOW / DESCRIBE output.
CREATE TABLE IF NOT EXISTS REPORTS (
  REPORT_ID         VARCHAR PRIMARY KEY,   -- SAR:<fqn> | STREAMLIT:<fqn> | ARTIFACT:<uuid>
  REPORT_TYPE       VARCHAR,               -- SAR | STREAMLIT | DASHBOARD | HTML
  NAME              VARCHAR,               -- object name or artifact title
  DISPLAY_NAME      VARCHAR,               -- label/title shown in the UI
  DATABASE_NAME     VARCHAR,
  SCHEMA_NAME       VARCHAR,
  FQN               VARCHAR,
  OWNER_ROLE        VARCHAR,
  OWNER_ROLE_TYPE   VARCHAR,
  CREATED_BY        VARCHAR,
  CREATED_ON        TIMESTAMP_LTZ,
  UPDATED_ON        TIMESTAMP_LTZ,
  STATUS            VARCHAR,               -- SAR: RUNNING/SUSPENDED ; others: ACTIVE / PUBLISHED / DRAFT
  NATIVE_DESCRIPTION VARCHAR,              -- description/comment found in Snowflake metadata
  REPORT_URL        VARCHAR,
  METADATA          VARIANT,               -- type-specific fields: { field: {value, source} }
  METADATA_HASH     VARCHAR,
  FIRST_SEEN_AT     TIMESTAMP_LTZ,
  LAST_SEEN_AT      TIMESTAMP_LTZ,
  IS_ACTIVE         BOOLEAN                -- FALSE once the object no longer appears in SHOW
);

-- Change log: every metadata delta observed between refreshes (versions, status, owner ...).
CREATE TABLE IF NOT EXISTS REPORT_CHANGE_LOG (
  REPORT_ID   VARCHAR,
  OBSERVED_AT TIMESTAMP_LTZ,
  CHANGE_TYPE VARCHAR,     -- DISCOVERED | MODIFIED | REMOVED
  FIELD       VARCHAR,
  OLD_VALUE   VARCHAR,
  NEW_VALUE   VARCHAR
);

-- Grants on each report (SHOW GRANTS ON ... / SYSTEM$SHOW_ARTIFACT_GRANTS).
CREATE TABLE IF NOT EXISTS REPORT_GRANTS (
  REPORT_ID    VARCHAR,
  PRIVILEGE    VARCHAR,
  GRANTEE_TYPE VARCHAR,
  GRANTEE_NAME VARCHAR,
  GRANTED_ON   TIMESTAMP_LTZ
);

-- Direct data sources of each report.
CREATE TABLE IF NOT EXISTS REPORT_SOURCES (
  REPORT_ID        VARCHAR,
  OBJECT_FQN       VARCHAR,
  OBJECT_DOMAIN    VARCHAR,
  DETECTION_METHOD VARCHAR,   -- ACCESS_HISTORY_SERVICE_USER | ACCESS_HISTORY_QUERY_TAG | SOURCE_CODE | ACCESS_HISTORY_DASHBOARD | MANUAL
  CONFIDENCE       VARCHAR,   -- HIGH | MEDIUM | LOW
  EVIDENCE         VARCHAR,
  ACCESS_COUNT     NUMBER,
  LAST_ACCESSED    TIMESTAMP_LTZ
);

-- Manually curated sources (e.g. for static HTML reports). Never touched by refresh.
CREATE TABLE IF NOT EXISTS REPORT_SOURCES_MANUAL (
  REPORT_ID     VARCHAR,
  OBJECT_FQN    VARCHAR,
  OBJECT_DOMAIN VARCHAR DEFAULT 'TABLE',
  ADDED_BY      VARCHAR DEFAULT CURRENT_USER(),
  ADDED_AT      TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Full upstream lineage edges per report (source -> target), including the
-- final hop source_object -> report.
CREATE TABLE IF NOT EXISTS REPORT_LINEAGE (
  REPORT_ID     VARCHAR,
  SOURCE_FQN    VARCHAR,
  SOURCE_DOMAIN VARCHAR,
  TARGET_FQN    VARCHAR,
  TARGET_DOMAIN VARCHAR,
  DISTANCE      NUMBER       -- 0 = direct edge into the report
);

-- User-editable descriptions and contacts. Refresh only inserts rows for NEW reports.
CREATE TABLE IF NOT EXISTS REPORT_ANNOTATIONS (
  REPORT_ID        VARCHAR PRIMARY KEY,
  SUMMARY          VARCHAR,
  DESCRIPTION      VARCHAR,
  STEWARD_ROLE     VARCHAR,
  STEWARD_CONTACT  VARCHAR,
  SUPPORT_ROLE     VARCHAR,
  SUPPORT_CONTACT  VARCHAR,
  APPROVER_ROLE    VARCHAR,
  APPROVER_CONTACT VARCHAR,
  AI_GENERATED     BOOLEAN DEFAULT TRUE,  -- flips to FALSE on first human edit
  UPDATED_BY       VARCHAR,
  UPDATED_AT       TIMESTAMP_LTZ
);

CREATE TABLE IF NOT EXISTS REFRESH_LOG (
  RUN_ID      VARCHAR,
  STARTED_AT  TIMESTAMP_LTZ,
  FINISHED_AT TIMESTAMP_LTZ,
  STATUS      VARCHAR,
  DETAILS     VARIANT
);

-- Native Horizon contact objects (SHOW CONTACTS IN ACCOUNT), used by the Contacts picker.
CREATE TABLE IF NOT EXISTS CATALOG_CONTACTS (
  CONTACT_FQN VARCHAR, NAME VARCHAR, EMAIL VARCHAR, URL VARCHAR, USERS VARCHAR, COMMENT VARCHAR
);

-- Contacts each report inherits from its schema / database / account via SNOWFLAKE.CORE.GET_CONTACTS.
-- (SAR, Streamlit and artifacts are not contact-assignable objects, so inheritance is the native path.)
CREATE TABLE IF NOT EXISTS REPORT_NATIVE_CONTACTS (
  REPORT_ID VARCHAR, PURPOSE VARCHAR, CONTACT_FQN VARCHAR, EMAIL VARCHAR, URL VARCHAR, USERS VARCHAR,
  LEVEL VARCHAR, INHERITED_FROM VARCHAR
);

-- Per-user pinned reports (used by the SAR app; the static page keeps pins in the browser).
CREATE TABLE IF NOT EXISTS USER_PINS (
  USER_NAME VARCHAR, REPORT_ID VARCHAR, PINNED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(), SORT_ORDER NUMBER
);

-- Audit trail of human edits to annotations / contacts.
CREATE TABLE IF NOT EXISTS REPORT_ANNOTATION_HISTORY (
  REPORT_ID VARCHAR, CHANGED_AT TIMESTAMP_LTZ, CHANGED_BY VARCHAR, FIELD VARCHAR, OLD_VALUE VARCHAR, NEW_VALUE VARCHAR
);

-- Report icons. SOURCE = 'AUTO:<where>' rows are rebuilt by the refresh; 'CURATED' rows are never touched by it.
CREATE TABLE IF NOT EXISTS REPORT_ICONS (
  REPORT_ID VARCHAR, ICON_KIND VARCHAR,   -- DATA_URI | EMOJI
  ICON_VALUE VARCHAR, SOURCE VARCHAR, UPDATED_BY VARCHAR, UPDATED_AT TIMESTAMP_LTZ
);

-- Release / configuration history per report, rebuilt each refresh from Snowflake's own records
-- (SHOW VERSIONS IN ARTIFACT REPOSITORY / SHOW VERSIONS IN STREAMLIT / SHOW ARTIFACTS + QUERY_HISTORY DDL).
CREATE TABLE IF NOT EXISTS REPORT_RELEASES (
  REPORT_ID VARCHAR, EVENT_AT TIMESTAMP_LTZ,
  EVENT_TYPE VARCHAR,   -- CREATED | RELEASE | CONFIG | GRANT | UPDATED
  VERSION VARCHAR, IS_LIVE BOOLEAN, ACTOR_USER VARCHAR, ACTOR_ROLE VARCHAR, DETAIL VARCHAR, SOURCE VARCHAR
);

-- A field the collector starts reading is not a change to the report; drop any such rows logged as MODIFIED.
DELETE FROM REPORT_CHANGE_LOG WHERE CHANGE_TYPE = 'MODIFIED' AND OLD_VALUE IS NULL;

-- SAR app -> the identity its code runs as (MANAGED_SERVICE_n for compute-pool apps,
-- SNOWFLAKE$APPLICATION_SERVICE_* for serverless). Bindings persist across refreshes; a redeploy that
-- brings a new identity adds a row, so lineage keeps every identity the app has used.
CREATE TABLE IF NOT EXISTS REPORT_SERVICE_IDENTITIES (
  REPORT_ID   VARCHAR,
  IDENTITY    VARCHAR,
  KIND        VARCHAR,          -- service user | serverless app identity
  FIRST_SEEN  TIMESTAMP_LTZ,
  LAST_SEEN   TIMESTAMP_LTZ,
  MATCHED_AT  TIMESTAMP_LTZ,
  EVIDENCE    VARCHAR
);

-- ---- Incremental refresh state (FULL runs) --------------------------------------------------------------
-- How each report's queries are recognised in ACCESS_HISTORY (SAR identity / Streamlit tag / dashboard window).
CREATE TABLE IF NOT EXISTS SOURCE_MATCHERS (MATCHER_KEY VARCHAR, REPORT_ID VARCHAR, METHOD VARCHAR, SEEN_AT TIMESTAMP_LTZ);
-- Per-day direct-source counts; FULL runs re-read only the last 2 days (a new matcher backfills the lookback once).
CREATE TABLE IF NOT EXISTS SOURCE_DAILY (
  MATCHER_KEY VARCHAR, REPORT_ID VARCHAR, METHOD VARCHAR, OBJECT_FQN VARCHAR, OBJECT_DOMAIN VARCHAR,
  DAY DATE, QUERIES NUMBER, LAST_AT TIMESTAMP_LTZ
) CLUSTER BY (DAY);
-- Upstream GET_LINEAGE edges per object, re-fetched when older than LINEAGE_CACHE_HOURS.
CREATE TABLE IF NOT EXISTS LINEAGE_CACHE (OBJECT_FQN VARCHAR, EDGES VARIANT, FETCHED_AT TIMESTAMP_LTZ);
-- App / Streamlit DDL from QUERY_HISTORY (release history), topped up incrementally.
CREATE TABLE IF NOT EXISTS DDL_HISTORY (
  QUERY_ID VARCHAR, START_TIME TIMESTAMP_LTZ, USER_NAME VARCHAR, ROLE_NAME VARCHAR,
  DATABASE_NAME VARCHAR, SCHEMA_NAME VARCHAR, Q VARCHAR
);
MERGE INTO CONFIG t USING (SELECT 'LINEAGE_CACHE_HOURS' AS KEY, '24' AS VALUE,
  'Hours an object''s cached GET_LINEAGE upstream edges are reused before being re-fetched' AS DESCRIPTION) s
ON t.KEY = s.KEY WHEN NOT MATCHED THEN INSERT VALUES (s.KEY, s.VALUE, s.DESCRIPTION);
