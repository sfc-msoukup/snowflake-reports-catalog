-- =============================================================================
-- Snowflake Reports Catalog : 05_export.sql
-- Views + a single JSON export consumed by the interactive HTML page and the SAR app.
-- Also the parameterized write path for annotations / contacts.
-- =============================================================================
USE ROLE ACCOUNTADMIN;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

CREATE OR REPLACE VIEW V_REPORT_CATALOG AS
SELECT r.REPORT_ID, r.REPORT_TYPE, r.NAME, r.DISPLAY_NAME, r.DATABASE_NAME, r.SCHEMA_NAME, r.FQN,
       r.OWNER_ROLE, r.OWNER_ROLE_TYPE, r.CREATED_BY, r.CREATED_ON, r.UPDATED_ON, r.STATUS,
       r.NATIVE_DESCRIPTION, r.REPORT_URL, r.METADATA, r.FIRST_SEEN_AT, r.LAST_SEEN_AT, r.IS_ACTIVE,
       a.SUMMARY, a.DESCRIPTION, a.AI_GENERATED, a.UPDATED_BY AS ANNOTATION_UPDATED_BY,
       a.UPDATED_AT AS ANNOTATION_UPDATED_AT,
       a.STEWARD_ROLE, a.STEWARD_CONTACT, a.SUPPORT_ROLE, a.SUPPORT_CONTACT, a.APPROVER_ROLE, a.APPROVER_CONTACT
FROM REPORTS r LEFT JOIN REPORT_ANNOTATIONS a ON a.REPORT_ID = r.REPORT_ID
WHERE r.IS_ACTIVE;

-- Whole catalog as one JSON document (reports + grants + sources + lineage + change log).
CREATE OR REPLACE VIEW V_CATALOG_JSON AS
SELECT OBJECT_CONSTRUCT(
  'generated_at', CURRENT_TIMESTAMP()::STRING,
  'account', CURRENT_ORGANIZATION_NAME() || '-' || CURRENT_ACCOUNT_NAME(),
  'last_refresh', (SELECT OBJECT_CONSTRUCT('finished_at', FINISHED_AT::STRING, 'status', STATUS, 'details', DETAILS)
                   FROM REFRESH_LOG ORDER BY FINISHED_AT DESC LIMIT 1),
  'reports', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL(
      'id', c.REPORT_ID, 'type', c.REPORT_TYPE, 'name', c.NAME, 'display_name', c.DISPLAY_NAME,
      'database', c.DATABASE_NAME, 'schema', c.SCHEMA_NAME, 'fqn', c.FQN,
      'owner_role', c.OWNER_ROLE, 'owner_role_type', c.OWNER_ROLE_TYPE, 'created_by', c.CREATED_BY,
      'created_on', c.CREATED_ON::STRING, 'updated_on', c.UPDATED_ON::STRING, 'status', c.STATUS,
      'native_description', c.NATIVE_DESCRIPTION, 'url', c.REPORT_URL, 'metadata', c.METADATA,
      'first_seen_at', c.FIRST_SEEN_AT::STRING, 'last_seen_at', c.LAST_SEEN_AT::STRING,
      'summary', c.SUMMARY, 'description', c.DESCRIPTION, 'ai_generated', c.AI_GENERATED,
      'annotation_updated_by', c.ANNOTATION_UPDATED_BY, 'annotation_updated_at', c.ANNOTATION_UPDATED_AT::STRING,
      'contacts', OBJECT_CONSTRUCT_KEEP_NULL(
          'steward',  OBJECT_CONSTRUCT_KEEP_NULL('role', c.STEWARD_ROLE,  'contact', c.STEWARD_CONTACT),
          'support',  OBJECT_CONSTRUCT_KEEP_NULL('role', c.SUPPORT_ROLE,  'contact', c.SUPPORT_CONTACT),
          'approver', OBJECT_CONSTRUCT_KEEP_NULL('role', c.APPROVER_ROLE, 'contact', c.APPROVER_CONTACT)),
      'grants', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT('privilege', g.PRIVILEGE, 'grantee_type', g.GRANTEE_TYPE,
                                                  'grantee', g.GRANTEE_NAME, 'granted_on', g.GRANTED_ON::STRING))
                 FROM REPORT_GRANTS g WHERE g.REPORT_ID = c.REPORT_ID),
      'sources', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('object', s.OBJECT_FQN, 'domain', s.OBJECT_DOMAIN,
                                                  'method', s.DETECTION_METHOD, 'confidence', s.CONFIDENCE,
                                                  'evidence', s.EVIDENCE, 'access_count', s.ACCESS_COUNT,
                                                  'last_accessed', s.LAST_ACCESSED::STRING))
                  FROM REPORT_SOURCES s WHERE s.REPORT_ID = c.REPORT_ID),
      'lineage', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT('source', l.SOURCE_FQN, 'source_domain', l.SOURCE_DOMAIN,
                                                  'target', l.TARGET_FQN, 'target_domain', l.TARGET_DOMAIN,
                                                  'distance', l.DISTANCE))
                  FROM REPORT_LINEAGE l WHERE l.REPORT_ID = c.REPORT_ID),
      'changes', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('at', h.OBSERVED_AT::STRING, 'type', h.CHANGE_TYPE,
                                                  'field', h.FIELD, 'old', h.OLD_VALUE, 'new', h.NEW_VALUE))
                    WITHIN GROUP (ORDER BY h.OBSERVED_AT DESC)
                  FROM REPORT_CHANGE_LOG h WHERE h.REPORT_ID = c.REPORT_ID),
      'native_contacts', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('purpose', n.PURPOSE, 'contact', n.CONTACT_FQN,
                                                  'email', n.EMAIL, 'url', n.URL, 'users', n.USERS,
                                                  'level', n.LEVEL, 'inherited_from', n.INHERITED_FROM))
                  FROM REPORT_NATIVE_CONTACTS n WHERE n.REPORT_ID = c.REPORT_ID),
      'icon', (SELECT MAX_BY(OBJECT_CONSTRUCT('kind', i.ICON_KIND, 'value', i.ICON_VALUE, 'source', i.SOURCE),
                             IFF(i.SOURCE = 'CURATED', 1, 0))
               FROM REPORT_ICONS i WHERE i.REPORT_ID = c.REPORT_ID),
      'releases', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('at', rr.EVENT_AT::STRING, 'type', rr.EVENT_TYPE,
                                                  'version', rr.VERSION, 'live', rr.IS_LIVE, 'user', rr.ACTOR_USER,
                                                  'role', rr.ACTOR_ROLE, 'detail', rr.DETAIL, 'source', rr.SOURCE))
                    WITHIN GROUP (ORDER BY rr.EVENT_AT DESC)
                  FROM REPORT_RELEASES rr WHERE rr.REPORT_ID = c.REPORT_ID),
      'annotation_history', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('at', ah.CHANGED_AT::STRING, 'by', ah.CHANGED_BY,
                                                  'field', ah.FIELD, 'old', ah.OLD_VALUE, 'new', ah.NEW_VALUE))
                    WITHIN GROUP (ORDER BY ah.CHANGED_AT DESC)
                  FROM REPORT_ANNOTATION_HISTORY ah WHERE ah.REPORT_ID = c.REPORT_ID)
    )) WITHIN GROUP (ORDER BY UPPER(c.DISPLAY_NAME)) FROM V_REPORT_CATALOG c),
  'contact_directory', (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('contact', CONTACT_FQN, 'name', NAME,
                          'email', EMAIL, 'url', URL, 'users', USERS)) WITHIN GROUP (ORDER BY NAME) FROM CATALOG_CONTACTS),
  'roles', (SELECT ARRAY_AGG(NAME) WITHIN GROUP (ORDER BY NAME) FROM SNOWFLAKE.ACCOUNT_USAGE.ROLES WHERE DELETED_ON IS NULL),
  'access_note', 'Access is evaluated from ACCOUNT_USAGE grants (latency up to ~2 hours; includes database roles) and live report grants from the last refresh. An artifact link never grants access by itself; READ, WRITE or OWNERSHIP is required.',
  'grants_as_of', (SELECT GRANTS_AS_OF::STRING FROM V_ACCESS_FRESHNESS)
) AS CATALOG;

-- Patch-style write: only keys present in P_PATCH are changed (so a stale client never
-- overwrites fields it did not edit). Every change is written to REPORT_ANNOTATION_HISTORY.
-- Allowed keys: summary, description, steward_role, steward_contact, support_role,
-- support_contact, approver_role, approver_contact. A JSON null clears the field.
CREATE OR REPLACE PROCEDURE SP_PATCH_ANNOTATION(P_REPORT_ID VARCHAR, P_PATCH VARIANT, P_UPDATED_BY VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  who VARCHAR DEFAULT COALESCE(:P_UPDATED_BY, CURRENT_USER());
BEGIN
  IF (NOT EXISTS (SELECT 1 FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORTS WHERE REPORT_ID = :P_REPORT_ID)) THEN
    RETURN 'UNKNOWN_REPORT';
  END IF;
  INSERT INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS (REPORT_ID, AI_GENERATED)
    SELECT :P_REPORT_ID, FALSE WHERE NOT EXISTS
      (SELECT 1 FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS WHERE REPORT_ID = :P_REPORT_ID);
  INSERT INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATION_HISTORY
    SELECT :P_REPORT_ID, CURRENT_TIMESTAMP(), :who, f.key,
      CASE f.key WHEN 'summary' THEN a.SUMMARY WHEN 'description' THEN a.DESCRIPTION
        WHEN 'steward_role' THEN a.STEWARD_ROLE WHEN 'steward_contact' THEN a.STEWARD_CONTACT
        WHEN 'support_role' THEN a.SUPPORT_ROLE WHEN 'support_contact' THEN a.SUPPORT_CONTACT
        WHEN 'approver_role' THEN a.APPROVER_ROLE WHEN 'approver_contact' THEN a.APPROVER_CONTACT END,
      f.value::STRING
    FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS a, LATERAL FLATTEN(INPUT => :P_PATCH) f
    WHERE a.REPORT_ID = :P_REPORT_ID
      AND f.key IN ('summary','description','steward_role','steward_contact','support_role','support_contact','approver_role','approver_contact');
  UPDATE SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ANNOTATIONS SET
    SUMMARY          = IFF(:P_PATCH:summary          IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:summary),          :P_PATCH:summary::STRING,          SUMMARY),
    DESCRIPTION      = IFF(:P_PATCH:description      IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:description),      :P_PATCH:description::STRING,      DESCRIPTION),
    STEWARD_ROLE     = IFF(:P_PATCH:steward_role     IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:steward_role),     :P_PATCH:steward_role::STRING,     STEWARD_ROLE),
    STEWARD_CONTACT  = IFF(:P_PATCH:steward_contact  IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:steward_contact),  :P_PATCH:steward_contact::STRING,  STEWARD_CONTACT),
    SUPPORT_ROLE     = IFF(:P_PATCH:support_role     IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:support_role),     :P_PATCH:support_role::STRING,     SUPPORT_ROLE),
    SUPPORT_CONTACT  = IFF(:P_PATCH:support_contact  IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:support_contact),  :P_PATCH:support_contact::STRING,  SUPPORT_CONTACT),
    APPROVER_ROLE    = IFF(:P_PATCH:approver_role    IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:approver_role),    :P_PATCH:approver_role::STRING,    APPROVER_ROLE),
    APPROVER_CONTACT = IFF(:P_PATCH:approver_contact IS NOT NULL OR IS_NULL_VALUE(:P_PATCH:approver_contact), :P_PATCH:approver_contact::STRING, APPROVER_CONTACT),
    AI_GENERATED = IFF(:P_PATCH:summary IS NOT NULL OR :P_PATCH:description IS NOT NULL, FALSE, AI_GENERATED),
    UPDATED_BY = :who, UPDATED_AT = CURRENT_TIMESTAMP()
  WHERE REPORT_ID = :P_REPORT_ID;
  RETURN 'OK';
END;
$$;

-- Manual sources (e.g. for static HTML reports); lineage is expanded on the next refresh.
CREATE OR REPLACE PROCEDURE SP_ADD_MANUAL_SOURCE(P_REPORT_ID VARCHAR, P_OBJECT_FQN VARCHAR, P_DOMAIN VARCHAR, P_ADDED_BY VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  IF (NOT EXISTS (SELECT 1 FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORTS WHERE REPORT_ID = :P_REPORT_ID)) THEN
    RETURN 'UNKNOWN_REPORT';
  END IF;
  IF (NOT REGEXP_LIKE(:P_OBJECT_FQN, '^("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)\\.("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)\\.("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)$')) THEN
    RETURN 'INVALID_FQN';
  END IF;
  INSERT INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_SOURCES_MANUAL (REPORT_ID, OBJECT_FQN, OBJECT_DOMAIN, ADDED_BY)
    SELECT :P_REPORT_ID, UPPER(:P_OBJECT_FQN), UPPER(COALESCE(:P_DOMAIN, 'TABLE')), COALESCE(:P_ADDED_BY, CURRENT_USER())
    WHERE NOT EXISTS (SELECT 1 FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_SOURCES_MANUAL
                      WHERE REPORT_ID = :P_REPORT_ID AND OBJECT_FQN = UPPER(:P_OBJECT_FQN));
  RETURN 'OK';
END;
$$;

-- Curated icon (e.g. for SAR apps whose package files Snowflake does not expose). P_DATA_URI = data:image/...;base64,...
CREATE OR REPLACE PROCEDURE SP_SET_REPORT_ICON(P_REPORT_ID VARCHAR, P_DATA_URI VARCHAR, P_UPDATED_BY VARCHAR)
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  IF (NOT EXISTS (SELECT 1 FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORTS WHERE REPORT_ID = :P_REPORT_ID)) THEN
    RETURN 'UNKNOWN_REPORT';
  END IF;
  IF (NOT REGEXP_LIKE(:P_DATA_URI, '^data:image/(svg\\+xml|png|jpeg|webp|gif);base64,[A-Za-z0-9+/=]+$')) THEN
    RETURN 'INVALID_DATA_URI';
  END IF;
  DELETE FROM SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ICONS WHERE REPORT_ID = :P_REPORT_ID AND SOURCE = 'CURATED';
  INSERT INTO SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_ICONS
    VALUES (:P_REPORT_ID, 'DATA_URI', :P_DATA_URI, 'CURATED', COALESCE(:P_UPDATED_BY, CURRENT_USER()), CURRENT_TIMESTAMP());
  RETURN 'OK';
END;
$$;
