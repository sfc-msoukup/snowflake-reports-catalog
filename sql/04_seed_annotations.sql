-- =============================================================================
-- Snowflake Reports Catalog : 04_seed_annotations.sql
-- The ONLY AI step. Writes an initial summary + description for reports that
-- have no annotation row yet. Existing rows (and every human edit) are never
-- overwritten. AI_GENERATED stays TRUE until a person saves an edit.
-- =============================================================================
USE ROLE ACCOUNTADMIN;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

CREATE OR REPLACE PROCEDURE SP_SEED_ANNOTATIONS()
RETURNS NUMBER
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
  model VARCHAR DEFAULT (SELECT VALUE FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.CONFIG WHERE KEY = 'AI_MODEL');
  n NUMBER DEFAULT 0;
BEGIN
  INSERT INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS
    (REPORT_ID, SUMMARY, DESCRIPTION, AI_GENERATED, UPDATED_BY, UPDATED_AT)
  WITH todo AS (
    SELECT r.REPORT_ID, r.REPORT_TYPE, r.DISPLAY_NAME, r.FQN, r.OWNER_ROLE, r.NATIVE_DESCRIPTION,
           (SELECT LISTAGG(s.OBJECT_FQN, ', ') WITHIN GROUP (ORDER BY s.OBJECT_FQN)
              FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_SOURCES s WHERE s.REPORT_ID = r.REPORT_ID) AS SOURCES
    FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORTS r
    LEFT JOIN SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS a ON a.REPORT_ID = r.REPORT_ID
    WHERE a.REPORT_ID IS NULL AND r.IS_ACTIVE
  ), gen AS (
    SELECT REPORT_ID,
      AI_COMPLETE(
        model => :model,
        prompt => 'You write catalog entries for a data catalog of business reports in Snowflake. '
               || 'Use ONLY the facts below; do not invent metrics, users or purposes that are not implied. '
               || 'If facts are thin, say what the report appears to cover based on its name and sources. '
               || 'Report type: ' || REPORT_TYPE
               || ' | Name: ' || DISPLAY_NAME
               || ' | Object: ' || COALESCE(FQN, '')
               || ' | Owner role: ' || COALESCE(OWNER_ROLE, '')
               || ' | Native description: ' || COALESCE(NATIVE_DESCRIPTION, 'none')
               || ' | Data sources: ' || COALESCE(SOURCES, 'none detected'),
        response_format => {
          'type': 'json',
          'schema': {
            'type': 'object',
            'properties': {
              'summary':     {'type': 'string', 'description': 'One sentence, max 160 characters'},
              'description': {'type': 'string', 'description': '2-4 sentences: what it shows, data it relies on, who would use it'}
            },
            'required': ['summary', 'description']
          }
        }
      ) AS OUT
    FROM todo
  )
  SELECT REPORT_ID, OUT:summary::STRING, OUT:description::STRING, TRUE, 'AI_COMPLETE', CURRENT_TIMESTAMP()
  FROM gen;
  n := SQLROWCOUNT;
  RETURN n;
END;
$$;
