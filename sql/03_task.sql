-- =============================================================================
-- Snowflake Reports Catalog : 03_task.sql
-- Serverless task, every 5 minutes. SP_REFRESH_CATALOG('AUTO') decides the run type:
--   FAST (most runs, ~1 min): inventory, grants, contacts, icons, change log -> catalog document.
--   FULL (every FULL_REFRESH_MINUTES, default 60): FAST + sources, lineage, release history,
--        SAR identities (ACCOUNT_USAGE-based, which lags 45 min - 3 h anyway) + access build
--        (skipped when grants are unchanged).
-- One task (not two) so a FAST and a FULL run can never overlap on the same tables.
-- NOTE: tasks run as their owner role (no secondary roles). Reports owned by
-- roles the task owner cannot see return partial DESCRIBE metadata; grant the
-- task owner USAGE on those objects (or own the task with a role that inherits them).
-- =============================================================================
USE ROLE ACCOUNTADMIN;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

CREATE OR REPLACE TASK TASK_REFRESH_CATALOG
  SCHEDULE = '5 MINUTE'
  SERVERLESS_TASK_MAX_STATEMENT_SIZE = 'SMALL'
  USER_TASK_TIMEOUT_MS = 900000
  COMMENT = 'Reports Catalog: FAST refresh every 5 min, FULL (sources, lineage, releases, access) hourly'
AS
EXECUTE IMMEDIATE $$
BEGIN
  CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_REFRESH_CATALOG('AUTO');
  CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_SEED_ANNOTATIONS();
  CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_REFRESH_SERVING();
END;
$$;

ALTER TASK TASK_REFRESH_CATALOG RESUME;
