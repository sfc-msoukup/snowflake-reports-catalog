-- =============================================================================
-- Snowflake Reports Catalog : 07_serving.sql
-- Serving layer for the SAR app. The 5-minute task precomputes the expensive parts
-- (catalog JSON, user -> role closure) into small standard tables, so every page
-- load is a few selective lookups that an INTERACTIVE warehouse answers in well
-- under its 5-second statement limit (zero-copy: interactive warehouses query
-- standard tables directly). Writes from the app stay on a standard warehouse.
-- =============================================================================
USE ROLE ACCOUNTADMIN;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

-- One row: the full catalog document (reports, grants, sources, lineage, releases, ...).
CREATE TABLE IF NOT EXISTS SERVING_CATALOG (
  CATALOG  VARIANT,
  BUILT_AT TIMESTAMP_LTZ
);

-- Effective roles per user (account roles, database roles, personal USER$ role), for edit rights.
-- Built by SP_REFRESH_ACCESS (06_access.sql) only when grants change; read by the app.
CREATE TABLE IF NOT EXISTS SERVING_USER_ROLES (
  USER_NAME VARCHAR,
  ROLE_NAME VARCHAR
) CLUSTER BY (USER_NAME);

CREATE OR REPLACE PROCEDURE SP_REFRESH_SERVING()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
BEGIN
  INSERT OVERWRITE INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.SERVING_CATALOG
    SELECT CATALOG, CURRENT_TIMESTAMP() FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.V_CATALOG_JSON;
  RETURN 'OK';
END;
$$;

CALL SP_REFRESH_SERVING();
