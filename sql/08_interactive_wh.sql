-- =============================================================================
-- Snowflake Reports Catalog : 08_interactive_wh.sql   (SAR app only)
-- Interactive warehouse for the SAR app's page reads. Not needed for the HTML artifact.
-- Billing: interactive warehouses have a 3600 s minimum AUTO_SUSPEND.
-- =============================================================================
USE ROLE ACCOUNTADMIN;

-- Interactive warehouse for the app's reads. AUTO_SUSPEND minimum for interactive warehouses is 3600 s.
-- Queries that exceed the interactive 5-second limit are re-run transparently on the fallback warehouse.
CREATE INTERACTIVE WAREHOUSE IF NOT EXISTS REPORTS_CATALOG_IWH
  WAREHOUSE_SIZE = XSMALL
  AUTO_SUSPEND = 3600
  AUTO_RESUME = TRUE
  COMMENT = 'Reports Catalog SAR app: low-latency reads of the catalog serving tables';
ALTER WAREHOUSE REPORTS_CATALOG_IWH SET FALLBACK_WAREHOUSE = ADAPTIVE_LOAD_WH;
ALTER WAREHOUSE REPORTS_CATALOG_IWH RESUME IF SUSPENDED;
