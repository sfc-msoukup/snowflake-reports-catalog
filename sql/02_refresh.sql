-- =============================================================================
-- Snowflake Reports Catalog : 02_refresh.sql
-- SP_REFRESH_CATALOG(): deterministic rebuild of the catalog from Horizon /
-- Snowflake metadata. No AI is used here.
--   1. Inventory   : SHOW APPLICATION SERVICES | SHOW STREAMLITS | SHOW ARTIFACTS
--   2. Metadata    : DESCRIBE STREAMLIT, SHOW output fields (with their source)
--   3. Change log  : field-level diffs vs the previous refresh
--   4. Grants      : SHOW GRANTS ON ... / SYSTEM$SHOW_ARTIFACT_GRANTS
--   5. Sources     : ACCESS_HISTORY (service user / query tag / dashboard tag),
--                    source-code parsing for Streamlit, plus manual sources
--   6. Lineage     : SNOWFLAKE.CORE.GET_LINEAGE upstream from every source
-- =============================================================================
USE ROLE ACCOUNTADMIN;
USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG;

-- Replaces the old zero-argument version (an overload would make CALL SP_REFRESH_CATALOG() ambiguous).
DROP PROCEDURE IF EXISTS SP_REFRESH_CATALOG();
CREATE OR REPLACE PROCEDURE SP_REFRESH_CATALOG(MODE VARCHAR DEFAULT 'AUTO')
RETURNS VARIANT
LANGUAGE PYTHON
RUNTIME_VERSION = '3.11'
PACKAGES = ('snowflake-snowpark-python')
HANDLER = 'run'
EXECUTE AS CALLER
AS
$$
import json, re, hashlib, uuid, datetime

TABLE_LIKE = {'TABLE', 'VIEW', 'MATERIALIZED VIEW', 'DYNAMIC TABLE', 'EXTERNAL TABLE',
              'ICEBERG TABLE', 'EVENT TABLE', 'SEMANTIC VIEW', 'HYBRID TABLE', 'INTERACTIVE TABLE'}
IDENT = r'(?:"[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)'
FQN3 = re.compile(r'(?<![A-Za-z0-9_$."@])(' + IDENT + r')\.(' + IDENT + r')\.(' + IDENT + r')(?![A-Za-z0-9_$(])')
FQN2 = re.compile(r'(?<![A-Za-z0-9_$."@])(' + IDENT + r')\.(' + IDENT + r')(?![A-Za-z0-9_$.(])')
CODE_EXT = ('.py', '.sql', '.ts', '.tsx', '.js', '.jsx', '.yml', '.yaml')


def lit(v):
    """SQL string literal."""
    if v is None:
        return 'NULL'
    return "'" + str(v).replace('\\', '\\\\').replace("'", "''") + "'"


def ident(name):
    """Quote an identifier part only when needed."""
    if re.fullmatch(r'[A-Z_][A-Z0-9_$]*', name or ''):
        return name
    return '"' + str(name).replace('"', '""') + '"'


def fqn(db, sc, nm):
    return '.'.join(ident(p) for p in (db, sc, nm))


def norm(part):
    return part[1:-1] if part.startswith('"') else part.upper()


def rows(session, sql):
    return [r.as_dict() for r in session.sql(sql).collect()]


def s(v):
    if v is None:
        return None
    if isinstance(v, (datetime.datetime, datetime.date)):
        return v.isoformat()
    return v


def jload(v):
    try:
        return json.loads(v) if isinstance(v, str) and v.strip()[:1] in '{[' else None
    except Exception:
        return None


def field(meta, label, value, source):
    meta[label] = {'value': s(value) if value not in ('', None) else None, 'source': source}


# --------------------------------------------------------------------------- inventory
def collect_sar(session, errors):
    out = []
    try:
        svc = rows(session, 'SHOW APPLICATION SERVICES IN ACCOUNT')
    except Exception as e:
        errors.append('SHOW APPLICATION SERVICES: ' + str(e)); return out
    src = 'SHOW APPLICATION SERVICES'
    for r in svc:
        f = fqn(r['database_name'], r['schema_name'], r['name'])
        source = jload(r.get('source')) or {}
        props = jload(r.get('additional_properties')) or {}
        m = {}
        field(m, 'Name', r['name'], src + '.name')
        field(m, 'Database', r['database_name'], src + '.database_name')
        field(m, 'Schema', r['schema_name'], src + '.schema_name')
        field(m, 'Owner', r['owner'], src + '.owner')
        field(m, 'Owner role type', r.get('owner_role_type'), src + '.owner_role_type')
        field(m, 'Created', r['created_on'], src + '.created_on')
        field(m, 'Created by', r.get('created_by'), src + '.created_by')
        field(m, 'Status', r.get('status'), src + '.status')
        field(m, 'Compute resource', r.get('compute_resource'), src + '.compute_resource')
        field(m, 'Compute pool', r.get('compute_pool'), src + '.compute_pool')
        field(m, 'Query warehouse', r.get('query_warehouse'), src + '.query_warehouse')
        field(m, 'Auto resume', r.get('auto_resume'), src + '.auto_resume')
        field(m, 'Auto suspend (secs)', r.get('auto_suspend_secs'), src + '.auto_suspend_secs')
        field(m, 'Version', source.get('version'), src + '.source.version')
        field(m, 'Version alias', source.get('alias'), src + '.source.alias')
        field(m, 'Package', source.get('package'), src + '.source.package')
        field(m, 'Artifact repository', source.get('artifactRepository'), src + '.source.artifactRepository')
        pkg_updated = None
        if source.get('artifactRepository') and source.get('package'):
            try:
                for p in rows(session, 'SHOW PACKAGES IN ARTIFACT REPOSITORY ' + source['artifactRepository']):
                    if str(p.get('name')).upper() == str(source['package']).upper():
                        pkg_updated = p.get('updated_on')
                        field(m, 'Package created', p.get('created_on'), 'SHOW PACKAGES IN ARTIFACT REPOSITORY.created_on')
                        field(m, 'Package last updated', pkg_updated, 'SHOW PACKAGES IN ARTIFACT REPOSITORY.updated_on')
            except Exception as e:
                errors.append('SHOW PACKAGES %s: %s' % (source['artifactRepository'], str(e)[:160]))
            try:   # every published version of the package -> release history
                r['_pkg_versions'] = rows(session, 'SHOW VERSIONS IN ARTIFACT REPOSITORY %s FOR PACKAGE %s'
                                          % (source['artifactRepository'], ident(source['package'])))
            except Exception as e:
                r['_pkg_versions'] = []
                errors.append('SHOW VERSIONS %s: %s' % (source['artifactRepository'], str(e)[:160]))
        field(m, 'URL', r.get('url'), src + '.url')
        field(m, 'Privatelink URL', r.get('privatelink_url'), src + '.privatelink_url')
        field(m, 'URL prefix', r.get('url_prefix'), src + '.url_prefix')
        field(m, 'Execute as role', r.get('execute_as_role'), src + '.execute_as_role')
        field(m, 'Instances (min / max / current)',
              '%s / %s / %s' % (r.get('min_instances'), r.get('max_instances'), r.get('current_instances')),
              src + '.min_instances,max_instances,current_instances')
        field(m, 'Is upgrading', r.get('is_upgrading'), src + '.is_upgrading')
        field(m, 'Last resumed', r.get('resumed_on'), src + '.resumed_on')
        field(m, 'Last suspended', r.get('suspended_on'), src + '.suspended_on')
        field(m, 'External access integrations', r.get('external_access_integrations'),
              src + '.external_access_integrations')
        field(m, 'Comment', r.get('comment'), src + '.comment')
        url = r.get('url')
        out.append(dict(
            report_id='SAR:' + f, report_type='SAR', name=r['name'],
            display_name=props.get('label') or r['name'],
            database_name=r['database_name'], schema_name=r['schema_name'], fqn=f,
            owner_role=r['owner'], owner_role_type=r.get('owner_role_type'),
            created_by=r.get('created_by'), created_on=s(r['created_on']),
            updated_on=s(pkg_updated), status=r.get('status'),
            native_description=props.get('description') or r.get('comment'),
            report_url=('https://' + url) if url and not url.startswith('http') else url,
            metadata=m, _raw=r))
    return out


def collect_streamlit(session, errors, cfg, org, acct):
    out = []
    try:
        st = rows(session, 'SHOW STREAMLITS IN ACCOUNT')
    except Exception as e:
        errors.append('SHOW STREAMLITS: ' + str(e)); return out
    src = 'SHOW STREAMLITS'
    for r in st:
        f = fqn(r['database_name'], r['schema_name'], r['name'])
        d = {}
        try:
            dr = rows(session, 'DESCRIBE STREAMLIT ' + f)
            d = dr[0] if dr else {}
        except Exception as e:
            d = {'_describe_error': 'Catalog role lacks a privilege on this Streamlit; grant USAGE to see runtime/source fields'}
            errors.append('DESCRIBE STREAMLIT %s: %s' % (f, str(e).split('.')[0]))
        dsrc = 'DESCRIBE STREAMLIT'
        vers = []
        try:
            vers = rows(session, 'SHOW VERSIONS IN STREAMLIT ' + f)
        except Exception:
            vers = []
        live = next((v for v in vers if str(v.get('is_live')).lower() == 'true'), None)
        dflt = next((v for v in vers if str(v.get('is_default')).lower() == 'true'), None)
        d['_versions'] = vers
        d['_code_location'] = (live or {}).get('location_uri') or d.get('root_location')
        cmt = jload(r.get('comment'))
        m = {}
        field(m, 'Name', r['name'], src + '.name')
        field(m, 'Title', r.get('title'), src + '.title')
        field(m, 'Database', r['database_name'], src + '.database_name')
        field(m, 'Schema', r['schema_name'], src + '.schema_name')
        field(m, 'Owner', r['owner'], src + '.owner')
        field(m, 'Owner role type', r.get('owner_role_type'), src + '.owner_role_type')
        field(m, 'Created', r['created_on'], src + '.created_on')
        if d.get('_describe_error'):
            field(m, 'Metadata visibility', d['_describe_error'], dsrc)
        field(m, 'Runtime', None if d.get('_describe_error') else d.get('runtime_name'), dsrc + '.runtime_name')
        if not d.get('_describe_error') and not d.get('runtime_name') and not d.get('compute_pool'):
            field(m, 'Runtime (derived)', 'Warehouse runtime',
                  'Derived: DESCRIBE STREAMLIT returned no runtime_name and no compute_pool')
        field(m, 'App warehouse', r.get('query_warehouse'), src + '.query_warehouse')
        field(m, 'Compute pool', d.get('compute_pool'), dsrc + '.compute_pool')
        field(m, 'Source location', d.get('root_location') or (live or dflt or {}).get('source_location_uri'),
              dsrc + '.root_location' if d.get('root_location') else 'SHOW VERSIONS IN STREAMLIT.source_location_uri')
        if vers:
            field(m, 'Versions', len([v for v in vers if v.get('name')]), 'SHOW VERSIONS IN STREAMLIT (named versions)')
            field(m, 'Default version', (dflt or {}).get('name'), 'SHOW VERSIONS IN STREAMLIT.is_default')
            field(m, 'Live version', 'Yes' if live else 'No live version', 'SHOW VERSIONS IN STREAMLIT.is_live')
            field(m, 'Live version created', (live or {}).get('created_on'), 'SHOW VERSIONS IN STREAMLIT.created_on (live)')
            field(m, 'Live version location', (live or {}).get('location_uri'), 'SHOW VERSIONS IN STREAMLIT.location_uri')
            field(m, 'Git commit', (live or dflt or {}).get('git_commit_hash'), 'SHOW VERSIONS IN STREAMLIT.git_commit_hash')
        field(m, 'Main file', d.get('main_file'), dsrc + '.main_file')
        field(m, 'Default packages', d.get('default_packages'), dsrc + '.default_packages')
        field(m, 'User packages', d.get('user_packages'), dsrc + '.user_packages')
        field(m, 'Import URLs', d.get('import_urls'), dsrc + '.import_urls')
        field(m, 'External access integrations', d.get('external_access_integrations'),
              dsrc + '.external_access_integrations')
        field(m, 'Idle auto-shutdown (secs)', r.get('idle_auto_shutdown_time_seconds'),
              src + '.idle_auto_shutdown_time_seconds')
        field(m, 'Artifact repositories', r.get('artifact_repositories'), src + '.artifact_repositories')
        field(m, 'URL ID', r.get('url_id'), src + '.url_id')
        updated = None
        if cmt and 'lastUpdatedTime' in cmt:
            try:
                updated = datetime.datetime.fromtimestamp(int(cmt['lastUpdatedTime']) / 1000,
                                                          tz=datetime.timezone.utc).isoformat()
            except Exception:
                updated = None
            field(m, 'Last updated (Snowsight)', updated, src + '.comment.lastUpdatedTime')
            field(m, 'Last updated by', cmt.get('lastUpdatedUser'), src + '.comment.lastUpdatedUser')
        else:
            field(m, 'Comment', r.get('comment'), src + '.comment')
        url = cfg['STREAMLIT_URL_TEMPLATE'].replace('{org}', org.lower()).replace('{account}', acct.lower()) \
            .replace('{fqn}', '%s.%s.%s' % (r['database_name'], r['schema_name'], r['name']))
        out.append(dict(
            report_id='STREAMLIT:' + f, report_type='STREAMLIT', name=r['name'],
            display_name=r.get('title') or r['name'],
            database_name=r['database_name'], schema_name=r['schema_name'], fqn=f,
            owner_role=r['owner'], owner_role_type=r.get('owner_role_type'),
            created_by=None,  # SHOW STREAMLITS does not expose the creator
            created_on=s(r['created_on']), updated_on=updated or s((live or {}).get('created_on')),
            status=('LIVE' if live else 'NO LIVE VERSION') if vers else None,
            native_description=None if cmt else (r.get('comment') or None),
            report_url=url, metadata=m, _raw=dict(r, **{'_describe': d})))
    return out


def collect_artifacts(session, errors, cfg, org, acct):
    out = []
    try:
        ar = rows(session, 'SHOW ARTIFACTS IN ACCOUNT')
    except Exception as e:
        errors.append('SHOW ARTIFACTS: ' + str(e)); return out
    src = 'SHOW ARTIFACTS'
    for r in ar:
        t = (r.get('type') or '').lower()
        if t not in ('dashboard', 'html'):
            continue
        rtype = 'DASHBOARD' if t == 'dashboard' else 'HTML'
        m = {}
        field(m, 'Title', r.get('title'), src + '.title')
        field(m, 'Artifact ID', r['id'], src + '.id')
        field(m, 'Artifact type', r.get('type'), src + '.type')
        field(m, 'Owner', r.get('owner_role_name'), src + '.owner_role_name')
        field(m, 'Creator', r.get('creator_user_name'), src + '.creator_user_name')
        field(m, 'Created', r.get('created_on'), src + '.created_on')
        field(m, 'Last updated', r.get('updated_on'), src + '.updated_on')
        field(m, 'Discoverable', r.get('discoverable'), src + '.discoverable')
        field(m, 'Accessible by link', r.get('accessible_by_link'), src + '.accessible_by_link')
        field(m, 'Published', r.get('published'), src + '.published')
        field(m, 'Published to', r.get('published_to'), src + '.published_to')
        field(m, 'Execution model',
              "Caller's rights - tile queries run live with the viewer's privileges" if rtype == 'DASHBOARD'
              else 'Saved content - static snapshot; viewers do not re-run source queries',
            'Snowflake documentation for this artifact type (not account metadata)')
        url = cfg['ARTIFACT_URL_TEMPLATE'].replace('{org}', org.lower()).replace('{account}', acct.lower()) \
            .replace('{id}', r['id'])
        out.append(dict(
            report_id='ARTIFACT:' + r['id'], report_type=rtype, name=r.get('title') or r['id'],
            display_name=r.get('title') or r['id'], database_name=None, schema_name=None, fqn=r['id'],
            owner_role=r.get('owner_role_name'),
            owner_role_type='USER ROLE' if str(r.get('owner_role_name') or '').startswith('USER$') else 'ROLE',
            created_by=r.get('creator_user_name'), created_on=s(r.get('created_on')),
            updated_on=s(r.get('updated_on')),
            # Status for Dashboard / HTML artifacts comes from SHOW ARTIFACTS.discoverable
            status='DISCOVERABLE' if str(r.get('discoverable')).lower() == 'true' else 'NOT DISCOVERABLE',
            native_description=None, report_url=url, metadata=m, _raw=r))
    return out


# --------------------------------------------------------------------------- grants
def collect_grants(session, rep, errors):
    g = []
    try:
        if rep['report_type'] in ('SAR', 'STREAMLIT'):
            kind = 'APPLICATION SERVICE' if rep['report_type'] == 'SAR' else 'STREAMLIT'
            for r in rows(session, 'SHOW GRANTS ON %s %s' % (kind, rep['fqn'])):
                g.append((r['privilege'], r['granted_to'], r['grantee_name'], s(r['created_on'])))
        else:
            v = session.sql("SELECT SYSTEM$SHOW_ARTIFACT_GRANTS(%s)" % lit(rep['fqn'])).collect()[0][0]
            for x in (json.loads(v).get('grants') or []):
                gt = 'USER' if x.get('granteeUserName') else 'ROLE'
                g.append((x.get('privilege'), gt, x.get('granteeRoleName') or x.get('granteeUserName'),
                          x.get('grantedOn')))
    except Exception as e:
        errors.append('grants %s: %s' % (rep['report_id'], e))
    return g


# --------------------------------------------------------------------------- sources
def sar_service_users(session, sars, lookback=90):
    """Bind each SAR app to the identity (or identities) its code runs as.

    Two identity kinds exist: MANAGED_SERVICE_n users (compute-pool apps; ACCOUNT_USAGE.USERS type
    SNOWFLAKE_SERVICE) and SNOWFLAKE$APPLICATION_SERVICE_* identities (serverless apps; never in USERS).
    Snowflake records no binding from service to identity, so a NEW identity is bound only when THREE signals
    agree on exactly one unbound candidate:
      1. it first appears (USERS.created_on, else its first session) 0-600 s after a deploy of the app - the
         service creation or any later package version (SHOW VERSIONS IN ARTIFACT REPOSITORY.created_on), so
         an identity that changes on a redeploy is picked up;
      2. its queries run as the service's execute role (EXECUTE_AS_ROLE, else the owner role);
      3. its sessions come from the App Runtime client (SESSIONS.client_environment APPLICATION = SnowflakeAppRuntime).
    Bindings persist in REPORT_SERVICE_IDENTITIES: once proven, an identity stays bound to its app (and only that
    app), and every identity the app has used is kept so lineage spans identity changes.
    Returns ({report_id: info}, binding_rows)."""
    cands = session.sql("""
      WITH ids AS (
        SELECT name AS u, created_on AS c FROM SNOWFLAKE.ACCOUNT_USAGE.USERS
        WHERE type = 'SNOWFLAKE_SERVICE' AND deleted_on IS NULL
        UNION ALL
        SELECT user_name, MIN(created_on) FROM SNOWFLAKE.ACCOUNT_USAGE.SESSIONS
        WHERE STARTSWITH(user_name, 'SNOWFLAKE$APPLICATION_SERVICE_') OR STARTSWITH(user_name, 'MANAGED_SERVICE_')
        GROUP BY 1),
      first_seen AS (SELECT u, MIN(c) AS c FROM ids GROUP BY 1),
      sar AS (SELECT user_name AS u, MAX(created_on) AS last_seen FROM SNOWFLAKE.ACCOUNT_USAGE.SESSIONS
              WHERE TRY_PARSE_JSON(client_environment):"APPLICATION"::STRING = 'SnowflakeAppRuntime' GROUP BY 1),
      roles AS (SELECT user_name AS u, ARRAY_AGG(DISTINCT role_name) AS r FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
                WHERE start_time > DATEADD(day, -%d, CURRENT_TIMESTAMP())
                  AND (STARTSWITH(user_name, 'SNOWFLAKE$APPLICATION_SERVICE_') OR STARTSWITH(user_name, 'MANAGED_SERVICE_'))
                GROUP BY 1)
      SELECT f.u AS NAME, f.c AS FIRST_SEEN, s.last_seen AS LAST_SEEN, (s.u IS NOT NULL) AS SAR_CLIENT, rl.r AS ROLES
      FROM first_seen f LEFT JOIN sar s ON s.u = f.u LEFT JOIN roles rl ON rl.u = f.u""" % int(lookback)).collect()
    cands = {c['NAME']: (c['FIRST_SEEN'], c['LAST_SEEN'], bool(c['SAR_CLIENT']), set(json.loads(c['ROLES'] or '[]')))
             for c in cands}
    try:
        known = session.sql('SELECT REPORT_ID, IDENTITY, KIND, FIRST_SEEN, LAST_SEEN, MATCHED_AT, EVIDENCE '
                            'FROM REPORT_SERVICE_IDENTITIES').collect()
    except Exception:
        known = []
    bound = {}                                   # identity -> report_id (exclusive)
    rows = {}                                    # (report_id, identity) -> binding row
    for k in known:
        bound[k['IDENTITY']] = k['REPORT_ID']
        rows[(k['REPORT_ID'], k['IDENTITY'])] = dict(report_id=k['REPORT_ID'], identity=k['IDENTITY'], kind=k['KIND'],
                                                     first_seen=k['FIRST_SEEN'], last_seen=k['LAST_SEEN'],
                                                     matched_at=k['MATCHED_AT'], evidence=k['EVIDENCE'])
    kind_of = lambda n: 'serverless app identity' if n.startswith('SNOWFLAKE$APPLICATION_SERVICE') else 'service user'
    out = {}
    for rep in sars:
        raw, rid = rep['_raw'], rep['report_id']
        role = raw.get('execute_as_role') or raw.get('owner')
        anchors = [('service created', raw['created_on'])] + [
            ('version %s published' % v.get('version'), v['created_on'])
            for v in (raw.get('_pkg_versions') or []) if v.get('created_on')]
        # new identities: unbound, all three signals, measured against the nearest deploy
        hits, near = [], []
        for n, (fs, ls, sar, rs) in cands.items():
            if n in bound or not fs:
                continue
            best = min(((lbl, (fs - t).total_seconds()) for lbl, t in anchors if 0 <= (fs - t).total_seconds() <= 600),
                       key=lambda x: x[1], default=None)
            if not best:
                continue
            near.append(n)
            if sar and role in rs:
                hits.append((n, best))
        info = {'role': role}
        if len(hits) == 1:
            n, (lbl, d) = hits[0]
            bound[n] = rid
            rows[(rid, n)] = dict(report_id=rid, identity=n, kind=kind_of(n), first_seen=cands[n][0],
                                  last_seen=cands[n][1], matched_at=datetime.datetime.now(datetime.timezone.utc),
                                  evidence='first seen %.1f s after %s; queries run as %s; App Runtime sessions' % (d, lbl, role))
        elif len(hits) > 1:
            info['conflict'] = '%d new identities satisfy all three signals (%s); none bound' % (
                len(hits), ', '.join(h[0] for h in hits))
        mine = sorted((r for (r_id, _), r in rows.items() if r_id == rid),
                      key=lambda r: r['first_seen'] or datetime.datetime.min.replace(tzinfo=datetime.timezone.utc))
        for r in mine:                            # refresh activity stamps for known bindings
            if r['identity'] in cands and cands[r['identity']][1]:
                r['last_seen'] = cands[r['identity']][1]
        if mine:
            cur = mine[-1]
            info.update(user=cur['identity'], kind=cur['kind'], evidence=cur['evidence'], status='MATCHED',
                        identities=[r['identity'] for r in mine], history=mine)
        else:
            info.update(status='UNRESOLVED', reason=info.pop('conflict', None) or (
                'identit(ies) %s first seen near a deploy, but none ran App Runtime sessions as %s' % (', '.join(near), role)
                if near else 'no App Runtime identity first seen within 600 s of a deploy (ACCOUNT_USAGE can lag up to 3 hours)'))
        out[rid] = info
    return out, list(rows.values())


def service_user_text(info):
    if info.get('status') == 'MATCHED':
        prev = [i for i in info.get('identities', []) if i != info['user']]
        return ('%s, matched on 3 signals: (1) %s (first appearance from ACCOUNT_USAGE.USERS.created_on or its first '
                'session, within 600 s of a deploy); (2) queries run as the service execute role %s (QUERY_HISTORY.role_name); '
                '(3) sessions come from the App Runtime client (SESSIONS.client_environment APPLICATION = SnowflakeAppRuntime). '
                'Snowflake records no direct service-to-identity binding, so a new identity is bound only when all three '
                'agree on exactly one candidate; the binding is then kept in REPORT_SERVICE_IDENTITIES.%s'
                % (info.get('kind', 'identity').capitalize(), info.get('evidence') or 'first appearance near a deploy',
                   info['role'], (' Earlier identities used by this app (still included in its sources): ' + ', '.join(prev) + '.')
                   if prev else ''))
    return 'Unresolved: ' + info.get('reason', '') + '. Sources for this app are not attributed until the match is unique.'


def ddl_history(session, errors):
    """CREATE / ALTER / GRANT / REVOKE statements on application services and Streamlit apps. Kept in DDL_HISTORY
    (append-only, deduplicated on query id) and topped up from QUERY_HISTORY since the newest statement it holds,
    with a 3-hour overlap for ACCOUNT_USAGE latency; the first run backfills the 365-day retention window."""
    try:
        session.sql("""
          INSERT INTO DDL_HISTORY
          SELECT q.query_id, q.start_time, q.user_name, q.role_name, q.database_name, q.schema_name,
                 REGEXP_REPLACE(LTRIM(q.query_text), '\\\\s+', ' ')
          FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY q
          WHERE q.start_time > COALESCE((SELECT DATEADD(hour, -3, MAX(START_TIME)) FROM DDL_HISTORY),
                                        DATEADD(day, -365, CURRENT_TIMESTAMP()))
            AND q.execution_status = 'SUCCESS'
            AND q.query_type IN ('CREATE', 'ALTER', 'GRANT', 'REVOKE')
            AND (q.query_text ILIKE '%APPLICATION SERVICE%' OR q.query_text ILIKE '%STREAMLIT%')
            AND q.query_id NOT IN (SELECT QUERY_ID FROM DDL_HISTORY)""").collect()
        return session.sql("""SELECT START_TIME, USER_NAME, ROLE_NAME, DATABASE_NAME, SCHEMA_NAME, Q FROM DDL_HISTORY
                              WHERE START_TIME > DATEADD(day, -365, CURRENT_TIMESTAMP()) ORDER BY START_TIME""").collect()
    except Exception as e:
        errors.append('release history (QUERY_HISTORY): ' + str(e)[:200])
        return []


def release_history(rep, ddl):
    """Release / configuration timeline for one report, from Snowflake's own records:
    SAR - SHOW VERSIONS IN ARTIFACT REPOSITORY + CREATE OR ALTER / ALTER APPLICATION SERVICE statements;
    Streamlit - SHOW VERSIONS IN STREAMLIT + CREATE / ALTER STREAMLIT statements;
    Dashboard / HTML - SHOW ARTIFACTS created / updated timestamps (no DDL exists for artifacts).
    Returns rows (event_at, event_type, version, is_live, actor_user, actor_role, detail, source)."""
    t, raw, m = rep['report_type'], rep['_raw'], rep['metadata']
    out = []
    if t in ('DASHBOARD', 'HTML'):
        mv = lambda k: (m.get(k) or {}).get('value')
        if mv('Created'):
            out.append((mv('Created'), 'CREATED', None, None, mv('Creator'), None, 'Artifact created', 'SHOW ARTIFACTS.created_on / creator'))
        if mv('Last updated') and mv('Last updated') != mv('Created'):
            out.append((mv('Last updated'), 'UPDATED', None, None, None, None,
                        'Artifact content last published', 'SHOW ARTIFACTS.updated_on'))
        return out

    kind = 'APPLICATION SERVICE' if t == 'SAR' else 'STREAMLIT'
    db, sch, nm = rep['database_name'], rep['schema_name'], rep['name']
    q = lambda s: '"?%s"?' % re.escape(s)
    full = re.compile(r'%s\s*\.\s*%s\s*\.\s*%s(?![A-Z0-9_$])' % (q(db), q(sch), q(nm)), re.I)
    bare = re.compile(r'%s\s+(IF\s+(NOT\s+)?EXISTS\s+)?%s(?![A-Z0-9_$.])' % (kind, q(nm)), re.I)
    mine = [x for x in ddl if kind in x['Q'].upper() and (full.search(x['Q']) or (
        bare.search(x['Q']) and (x['DATABASE_NAME'] or '').upper() == db.upper()
        and (x['SCHEMA_NAME'] or '').upper() == sch.upper()))]
    deploy_re = re.compile((r'^CREATE\s+(OR\s+(ALTER|REPLACE)\s+)?APPLICATION\s+SERVICE|^ALTER\s+APPLICATION\s+SERVICE\b.*\b(UPGRADE|FROM\s+ARTIFACT)\b'
                            if t == 'SAR' else
                            r'^CREATE\s+(OR\s+(ALTER|REPLACE)\s+)?STREAMLIT|^ALTER\s+STREAMLIT\b.*\b(ADD\s+(LIVE\s+)?VERSION|COMMIT)\b'), re.I)
    deploys = [x for x in mine if deploy_re.search(x['Q'])]
    used = set()

    if t == 'SAR':
        src = jload(raw.get('source')) or {}
        live_v = src.get('version')
        versions = raw.get('_pkg_versions') or []
        for v in versions:
            vt = v.get('created_on')
            dep = next((d for d in deploys if id(d) not in used and vt and
                        0 <= (d['START_TIME'] - vt).total_seconds() <= 900), None)
            if dep:
                used.add(id(dep))
            out.append((vt, 'RELEASE', v.get('version'), v.get('version') == live_v,
                        dep['USER_NAME'] if dep else None, dep['ROLE_NAME'] if dep else None,
                        'Version published to %s; service %s' % (src.get('artifactRepository', 'the artifact repository'),
                                                                'created' if versions and v is versions[0] else 'upgraded')
                        if dep else 'Version published to the artifact repository',
                        'SHOW VERSIONS IN ARTIFACT REPOSITORY' + (' + QUERY_HISTORY' if dep else '')))
    else:
        vers = (raw.get('_describe') or {}).get('_versions') or []
        for v in [x for x in vers if x.get('created_on')]:
            vt = v['created_on']
            dep = next((d for d in deploys if id(d) not in used and abs((d['START_TIME'] - vt).total_seconds()) <= 900), None)
            if dep:
                used.add(id(dep))
            out.append((vt, 'RELEASE', v.get('name') or v.get('alias') or ('LIVE' if str(v.get('is_live')).lower() == 'true' else None),
                        str(v.get('is_live')).lower() == 'true',
                        dep['USER_NAME'] if dep else None, dep['ROLE_NAME'] if dep else None,
                        'Streamlit version' + (' (git %s)' % v['git_commit_hash'][:10] if v.get('git_commit_hash') else ''),
                        'SHOW VERSIONS IN STREAMLIT' + (' + QUERY_HISTORY' if dep else '')))
    # deploy statements not tied to a version (e.g. legacy stage-based Streamlit, or versions older than retention)
    for d in deploys:
        if id(d) not in used:
            used.add(id(d))
            out.append((d['START_TIME'], 'RELEASE', None, None, d['USER_NAME'], d['ROLE_NAME'],
                        d['Q'][:200], 'QUERY_HISTORY'))
    # configuration / access statements; consecutive statements by the same user and role within 30 minutes
    # (e.g. Snowsight editor saves, which issue one ALTER STREAMLIT ... SET per save) are one editing session
    rest = sorted((d for d in mine if id(d) not in used), key=lambda d: d['START_TIME'])
    sessions = []
    for d in rest:
        kindev = 'GRANT' if re.match(r'(GRANT|REVOKE)\b', d['Q'], re.I) else 'CONFIG'
        s = sessions[-1] if sessions else None
        if (s and s['type'] == kindev == 'CONFIG' and s['user'] == d['USER_NAME'] and s['role'] == d['ROLE_NAME']
                and (d['START_TIME'] - s['last']).total_seconds() <= 1800):
            s['n'] += 1; s['last'] = d['START_TIME']
        else:
            sessions.append({'type': kindev, 'user': d['USER_NAME'], 'role': d['ROLE_NAME'], 'first': d['START_TIME'],
                             'last': d['START_TIME'], 'n': 1, 'q': d['Q'][:200]})
    for s in sessions:
        detail = s['q'] if s['n'] == 1 else '%d statements in one editing session (%d min), e.g. %s' % (
            s['n'], max(1, round((s['last'] - s['first']).total_seconds() / 60)), s['q'][:140])
        out.append((s['last'], s['type'], None, None, s['user'], s['role'], detail, 'QUERY_HISTORY'))
    if not any(e[1] == 'RELEASE' for e in out):
        out.append((raw.get('created_on'), 'CREATED', None, None, raw.get('created_by'), raw.get('owner'),
                    '%s created' % kind.title(), 'SHOW %sS.created_on' % ('APPLICATION SERVICE' if t == 'SAR' else 'STREAMLIT')))
    return out


def incremental_access_sources(session, reports, lookback, errors):
    """Direct sources observed in ACCESS_HISTORY, for every report in ONE set-based pass, incrementally.

    Each report contributes 'matchers' (how its queries are recognised):
      USER - a SAR app's bound identities (MANAGED_SERVICE_n / SNOWFLAKE$APPLICATION_SERVICE_*)
      TAG  - a Streamlit app's query tag {"StreamlitName": "DB.SCH.NAME"}
      DASH - a dashboard's product=dashboards queries in its authoring window
    Per-day counts live in SOURCE_DAILY. A matcher seen before only re-reads the last 2 days (ACCESS_HISTORY lags
    up to 3 h, so older days are final); a new matcher (new report, newly bound identity) is backfilled once over the
    lookback window. Returns rows (report_id, object, domain, method, confidence, evidence, queries, last_access)."""
    import hashlib as _h
    matchers, meta = [], {}
    for rep in reports:
        rid, t, raw = rep['report_id'], rep['report_type'], rep['_raw']
        if t == 'SAR':
            u = rep.get('_svc') or {}
            ids = u.get('identities') or ([u['user']] if u.get('user') else [])
            for i in ids:
                matchers.append((rid, 'ACCESS_HISTORY_SERVICE_USER', 'USER', i, None, None))
            if ids:
                meta[(rid, 'ACCESS_HISTORY_SERVICE_USER')] = (None, 'Queried by the app %s %s' % (
                    u.get('kind') or 'service user', ', '.join(ids)))
        elif t == 'STREAMLIT':
            plain = '%s.%s.%s' % (rep['database_name'], rep['schema_name'], rep['name'])
            matchers.append((rid, 'ACCESS_HISTORY_QUERY_TAG', 'TAG', plain, None, None))
            meta[(rid, 'ACCESS_HISTORY_QUERY_TAG')] = ('HIGH', 'Queries tagged StreamlitName=%s' % plain)
    dashes = [r for r in reports if r['report_type'] == 'DASHBOARD']
    for rep in dashes:
        raw = rep['_raw']
        if len(dashes) == 1:   # only dashboard in the account: every product=dashboards query since it was created
            matchers.append((rep['report_id'], 'ACCESS_HISTORY_DASHBOARD', 'DASH', '*', s(raw.get('created_on')), None))
            meta[(rep['report_id'], 'ACCESS_HISTORY_DASHBOARD')] = (
                'MEDIUM', 'Queries tagged product=dashboards since the dashboard was created (only dashboard in account)')
        else:                  # several dashboards: the creator's dashboard queries during the authoring window
            matchers.append((rep['report_id'], 'ACCESS_HISTORY_DASHBOARD', 'DASH', raw.get('creator_user_name') or '',
                             s(raw.get('created_on')), s(raw.get('updated_on'))))
            meta[(rep['report_id'], 'ACCESS_HISTORY_DASHBOARD')] = (
                'LOW', 'Queries tagged product=dashboards by the creator during the authoring window')
    key = lambda m: _h.sha1('|'.join(str(x) for x in m).encode()).hexdigest()
    rows = [(key(m),) + m for m in matchers]
    try:
        known = {r[0] for r in session.sql('SELECT MATCHER_KEY FROM SOURCE_MATCHERS').collect()}
    except Exception:
        known = set()
    session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_MATCHERS (MATCHER_KEY VARCHAR, REPORT_ID VARCHAR, METHOD VARCHAR, '
                'KIND VARCHAR, MKEY VARCHAR, WIN_START TIMESTAMP_LTZ, WIN_END TIMESTAMP_LTZ, IS_NEW BOOLEAN)').collect()
    for i in range(0, len(rows), 200):
        session.sql('INSERT INTO _STG_MATCHERS SELECT column1, column2, column3, column4, column5, '
                    'column6::TIMESTAMP_LTZ, column7::TIMESTAMP_LTZ, column8::BOOLEAN FROM VALUES ' + ','.join(
                        '(%s)' % ','.join([lit(x) for x in r] + [lit('true' if r[0] not in known else 'false')])
                        for r in rows[i:i + 200])).collect()
    # Window per matcher: new -> full lookback; known -> since the start of yesterday (those days are recomputed)
    scan = """
      FROM SNOWFLAKE.ACCOUNT_USAGE.ACCESS_HISTORY ah
      JOIN SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY qh ON qh.query_id = ah.query_id
      JOIN _STG_MATCHERS m ON {join}
      , LATERAL FLATTEN(ah.direct_objects_accessed) f
      WHERE ah.query_start_time >= DATEADD(day, -{lb}, CURRENT_DATE())
        AND qh.start_time      >= DATEADD(day, -{lb}, CURRENT_DATE())
        AND ah.query_start_time >= IFF(m.IS_NEW, DATEADD(day, -{lb}, CURRENT_DATE()), DATEADD(day, -1, CURRENT_DATE()))
        AND f.value:"objectName" IS NOT NULL
        AND UPPER(f.value:"objectDomain"::STRING) IN ({dom})
        {own}"""
    dom = ','.join(lit(d) for d in sorted(TABLE_LIKE))
    branches = [
        ("m.KIND = 'USER' AND qh.user_name = m.MKEY", ''),
        ("m.KIND = 'TAG' AND TRY_PARSE_JSON(qh.query_tag):\"StreamlitName\"::STRING = m.MKEY",
         "AND NOT STARTSWITH(f.value:\"objectName\"::STRING, 'SNOWFLAKE_REPORTS_CATALOG.')"),
        ("m.KIND = 'DASH' AND qh.query_tag = 'product=dashboards' AND (m.MKEY = '*' OR qh.user_name = m.MKEY) "
         "AND qh.start_time >= DATEADD(hour, -2, m.WIN_START) "
         "AND (m.WIN_END IS NULL OR qh.start_time <= DATEADD(minute, 10, m.WIN_END))",
         "AND NOT STARTSWITH(f.value:\"objectName\"::STRING, 'SNOWFLAKE_REPORTS_CATALOG.')"),
    ]
    union = '\nUNION ALL\n'.join(
        """SELECT m.MATCHER_KEY, m.REPORT_ID, m.METHOD,
                  IFF(STARTSWITH(f.value:"objectName"::STRING, 'SNOWFLAKE.'),
                      REGEXP_REPLACE(f.value:"objectName"::STRING, '\\\\$V[0-9]+$', ''), f.value:"objectName"::STRING) AS OBJ,
                  UPPER(f.value:"objectDomain"::STRING) AS DOM,
                  ah.query_start_time::DATE AS DAY, ah.query_id AS QID, ah.query_start_time AS AT""" +
        scan.format(join=j, lb=int(lookback), dom=dom, own=o) for j, o in branches)
    try:
        session.sql('BEGIN').collect()
        # recompute the window just scanned: drop those days for known matchers, all days for new ones
        session.sql("""DELETE FROM SOURCE_DAILY d USING _STG_MATCHERS m WHERE d.MATCHER_KEY = m.MATCHER_KEY
                       AND (m.IS_NEW OR d.DAY >= DATEADD(day, -1, CURRENT_DATE()))""").collect()
        session.sql('INSERT INTO SOURCE_DAILY SELECT MATCHER_KEY, REPORT_ID, METHOD, OBJ, DOM, DAY, COUNT(DISTINCT QID), MAX(AT) '
                    'FROM (' + union + ') GROUP BY 1, 2, 3, 4, 5, 6').collect()
        # matchers that no longer exist (report removed, identity retired) and days past the lookback are dropped
        session.sql('DELETE FROM SOURCE_DAILY WHERE MATCHER_KEY NOT IN (SELECT MATCHER_KEY FROM _STG_MATCHERS) '
                    'OR DAY < DATEADD(day, -%d, CURRENT_DATE())' % int(lookback)).collect()
        session.sql('DELETE FROM SOURCE_MATCHERS').collect()
        session.sql('INSERT INTO SOURCE_MATCHERS SELECT MATCHER_KEY, REPORT_ID, METHOD, CURRENT_TIMESTAMP() FROM _STG_MATCHERS').collect()
        session.sql('COMMIT').collect()
    except Exception as e:
        session.sql('ROLLBACK').collect()
        errors.append('sources (incremental ACCESS_HISTORY): ' + str(e)[:200])
    out = []
    for r in session.sql('SELECT REPORT_ID, METHOD, OBJECT_FQN, OBJECT_DOMAIN, SUM(QUERIES) AS N, MAX(LAST_AT)::STRING AS L '
                         'FROM SOURCE_DAILY GROUP BY 1, 2, 3, 4').collect():
        conf, ev = meta.get((r['REPORT_ID'], r['METHOD']), (None, ''))
        out.append((r['REPORT_ID'], r['OBJECT_FQN'], r['OBJECT_DOMAIN'], r['METHOD'], conf, ev, int(r['N']), r['L']))
    return out


def code_sources(session, rep, known, errors):
    """Parse table references from Streamlit source files on the stage."""
    loc = (rep['_raw'].get('_describe') or {}).get('_code_location')
    found = {}
    if not loc or not loc.startswith(('@', 'snow://')):
        return found
    # Copy code files into the catalog's own stage (works for @stages and snow:// version URIs),
    # then read each file whole through SQL. Fully deterministic, no execution of app code.
    cache = '@SNOWFLAKE_REPORTS_CATALOG.CATALOG.CODE_CACHE/' + re.sub(r'[^A-Za-z0-9_]', '_', rep['fqn']) + '/'
    try:
        session.sql('REMOVE ' + cache).collect()
        session.sql("COPY FILES INTO %s FROM %s PATTERN = '.*\\\\.(py|sql|ts|tsx|js|jsx)$'" % (
            cache, lit(loc) if loc.startswith('snow://') else loc)).collect()
        files = session.sql("SELECT METADATA$FILENAME AS f, $1 AS t FROM %s "
                            "(FILE_FORMAT => 'SNOWFLAKE_REPORTS_CATALOG.CATALOG.FF_WHOLE_FILE')" % cache).collect()
    except Exception as e:
        errors.append('code %s: %s' % (loc, str(e)[:200])); return found
    for fr in files:
        rel, text = fr['F'], fr['T'] or ''
        pi = re.search(r'page_icon\s*=\s*["\']([^"\']{1,16})["\']', text)
        if pi and not pi.group(1).startswith(':') and '/' not in pi.group(1) and '.' not in pi.group(1):
            rep['_page_icon'] = (pi.group(1), rel.split('/')[-1])   # emoji given to st.set_page_config
        cands = set()
        for a, b, c in FQN3.findall(text):
            cands.add((norm(a), norm(b), norm(c)))
        for a, b in FQN2.findall(text):
            cands.add((norm(rep['database_name']), norm(a), norm(b)))
        for key in cands:
            if key in known:
                f = fqn(*key)
                found.setdefault(f, (known[key], rel.split('/')[-1]))
    return found


# --------------------------------------------------------------------------- main
def run(session, mode='AUTO'):
    db, sc = session.sql('SELECT CURRENT_DATABASE(), CURRENT_SCHEMA()').collect()[0]
    session.sql('USE SCHEMA SNOWFLAKE_REPORTS_CATALOG.CATALOG').collect()
    try:
        return _run(session, mode)
    finally:
        if db and sc:
            session.sql('USE SCHEMA %s.%s' % (ident(db), ident(sc))).collect()
        elif db:
            session.sql('USE DATABASE %s' % ident(db)).collect()


def _run(session, mode='AUTO'):
    run_id = str(uuid.uuid4())
    started = datetime.datetime.now(datetime.timezone.utc).isoformat()
    errors = []
    cfg = {r['KEY']: r['VALUE'] for r in session.sql('SELECT KEY, VALUE FROM CONFIG').collect()}
    lookback = int(cfg.get('LOOKBACK_DAYS', '90'))
    depth = min(int(cfg.get('LINEAGE_DEPTH', '5')), 5)
    org, acct = session.sql('SELECT CURRENT_ORGANIZATION_NAME(), CURRENT_ACCOUNT_NAME()').collect()[0]

    # FULL: everything. FAST: live metadata only (inventory, grants, contacts, icons, change log) - sources,
    # lineage, release history and identity bindings are reused from the last FULL run, because they come from
    # ACCOUNT_USAGE, which lags 45 min - 3 h. AUTO (the task's mode): FULL once FULL_REFRESH_MINUTES have passed
    # since the last FULL run, otherwise FAST.
    mode = (mode or 'AUTO').upper()
    if mode == 'AUTO':
        every = int(cfg.get('FULL_REFRESH_MINUTES', '60'))
        last = session.sql("SELECT DATEDIFF('minute', MAX(FINISHED_AT), CURRENT_TIMESTAMP()) AS M FROM REFRESH_LOG "
                           "WHERE COALESCE(DETAILS:mode::STRING, 'FULL') = 'FULL'").collect()[0]['M']
        mode = 'FULL' if last is None or last >= every - 5 else 'FAST'
    full = mode == 'FULL'

    import time
    _t = {'label': 'inventory + service users', 'at': time.time()}
    timings = {}
    def mark(label):   # seconds spent in each step, reported in REFRESH_LOG.details.timings
        now = time.time(); timings[_t['label']] = round(now - _t['at'], 1); _t['label'], _t['at'] = label, now
    reports = collect_sar(session, errors) + collect_streamlit(session, errors, cfg, org, acct) \
        + collect_artifacts(session, errors, cfg, org, acct)
    # SAR service identity (three-signal match) - recorded as metadata and used for source detection
    svc, svc_rows = {}, None
    if full:
        try:
            svc, svc_rows = sar_service_users(session, [r for r in reports if r['report_type'] == 'SAR'], lookback)
        except Exception as e:
            errors.append('service users: ' + str(e)[:200])
        for rep in reports:
            if rep['report_id'] in svc:
                rep['_svc'] = svc[rep['report_id']]
                field(rep['metadata'], 'Service user', rep['_svc'].get('user') or 'Unresolved', service_user_text(rep['_svc']))
    else:
        prev_svc = {r['ID']: json.loads(r['F']) for r in session.sql(
            "SELECT REPORT_ID AS ID, METADATA:\"Service user\"::STRING AS F FROM REPORTS "
            "WHERE REPORT_TYPE = 'SAR' AND METADATA:\"Service user\" IS NOT NULL").collect()}
        for rep in reports:
            if rep['report_id'] in prev_svc:
                rep['metadata']['Service user'] = prev_svc[rep['report_id']]
    now_sql = 'CURRENT_TIMESTAMP()'

    mark('merge inventory')
    # ---- 1-3: merge inventory + change log ------------------------------------------
    prev = {r['REPORT_ID']: (r['METADATA_HASH'], json.loads(r['METADATA']) if r['METADATA'] else {}, r['IS_ACTIVE'])
            for r in session.sql('SELECT REPORT_ID, METADATA_HASH, METADATA, IS_ACTIVE FROM REPORTS').collect()}
    changes = []
    stage_rows = []
    for rep in reports:
        old = prev.get(rep['report_id'])
        if old and (rep['_raw'].get('_describe') or {}).get('_describe_error'):
            # visibility gap (this role cannot DESCRIBE), not an edit: keep the last visible values, labelled
            for k, v in (old[1] or {}).items():
                cur = rep['metadata'].get(k)
                if cur is not None and cur.get('value') is None and (v or {}).get('value') is not None:
                    src = v.get('source', '')
                    rep['metadata'][k] = {'value': v['value'], 'source': src if '(last visible value' in src
                                          else src + ' (last visible value; refresh role cannot DESCRIBE this app)'}
        h = hashlib.sha256(json.dumps(rep['metadata'], sort_keys=True, default=str).encode()).hexdigest()
        rep['metadata_hash'] = h
        if old is None:
            changes.append((rep['report_id'], 'DISCOVERED', None, None, rep['display_name']))
        else:
            if old[0] != h:
                for k, v in rep['metadata'].items():
                    if k not in old[1] or k == 'Metadata visibility':
                        continue   # new metadata field / visibility note, not a report edit
                    ov = (old[1].get(k) or {}).get('value')
                    if str(ov) != str(v['value']) and k not in ('Instances (min / max / current)',):
                        changes.append((rep['report_id'], 'MODIFIED', k,
                                        None if ov is None else str(ov), None if v['value'] is None else str(v['value'])))
            if old[2] is False:
                changes.append((rep['report_id'], 'DISCOVERED', 'IS_ACTIVE', 'FALSE', 'TRUE'))
        stage_rows.append(rep)

    session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_REPORTS LIKE REPORTS').collect()
    if stage_rows:
        values = []
        for r in stage_rows:
            values.append('(' + ','.join([
                lit(r['report_id']), lit(r['report_type']), lit(r['name']), lit(r['display_name']),
                lit(r['database_name']), lit(r['schema_name']), lit(r['fqn']), lit(r['owner_role']),
                lit(r['owner_role_type']), lit(r['created_by']), lit(r['created_on']), lit(r['updated_on']),
                lit(r['status']), lit(r['native_description']), lit(r['report_url']),
                lit(json.dumps(r['metadata'], default=str)), lit(r['metadata_hash'])]) + ')')
        session.sql("""INSERT INTO _STG_REPORTS (REPORT_ID, REPORT_TYPE, NAME, DISPLAY_NAME, DATABASE_NAME,
              SCHEMA_NAME, FQN, OWNER_ROLE, OWNER_ROLE_TYPE, CREATED_BY, CREATED_ON, UPDATED_ON, STATUS,
              NATIVE_DESCRIPTION, REPORT_URL, METADATA, METADATA_HASH)
            SELECT column1, column2, column3, column4, column5, column6, column7, column8, column9, column10,
                   TRY_TO_TIMESTAMP_LTZ(column11), TRY_TO_TIMESTAMP_LTZ(column12), column13, column14, column15,
                   PARSE_JSON(column16), column17
            FROM VALUES """ + ','.join(values)).collect()

    session.sql('BEGIN').collect()   # inventory merge + removals + change log commit together
    session.sql(f"""MERGE INTO REPORTS t USING _STG_REPORTS s ON t.REPORT_ID = s.REPORT_ID
      WHEN MATCHED THEN UPDATE SET REPORT_TYPE=s.REPORT_TYPE, NAME=s.NAME, DISPLAY_NAME=s.DISPLAY_NAME,
        DATABASE_NAME=s.DATABASE_NAME, SCHEMA_NAME=s.SCHEMA_NAME, FQN=s.FQN, OWNER_ROLE=s.OWNER_ROLE,
        OWNER_ROLE_TYPE=s.OWNER_ROLE_TYPE, CREATED_BY=s.CREATED_BY, CREATED_ON=s.CREATED_ON,
        UPDATED_ON=s.UPDATED_ON, STATUS=s.STATUS, NATIVE_DESCRIPTION=s.NATIVE_DESCRIPTION,
        REPORT_URL=s.REPORT_URL, METADATA=s.METADATA, METADATA_HASH=s.METADATA_HASH,
        LAST_SEEN_AT={now_sql}, IS_ACTIVE=TRUE
      WHEN NOT MATCHED THEN INSERT (REPORT_ID, REPORT_TYPE, NAME, DISPLAY_NAME, DATABASE_NAME, SCHEMA_NAME, FQN,
        OWNER_ROLE, OWNER_ROLE_TYPE, CREATED_BY, CREATED_ON, UPDATED_ON, STATUS, NATIVE_DESCRIPTION, REPORT_URL,
        METADATA, METADATA_HASH, FIRST_SEEN_AT, LAST_SEEN_AT, IS_ACTIVE)
      VALUES (s.REPORT_ID, s.REPORT_TYPE, s.NAME, s.DISPLAY_NAME, s.DATABASE_NAME, s.SCHEMA_NAME, s.FQN,
        s.OWNER_ROLE, s.OWNER_ROLE_TYPE, s.CREATED_BY, s.CREATED_ON, s.UPDATED_ON, s.STATUS, s.NATIVE_DESCRIPTION,
        s.REPORT_URL, s.METADATA, s.METADATA_HASH, {now_sql}, {now_sql}, TRUE)""").collect()

    seen = {r['report_id'] for r in reports}
    # Only mark removals when every inventory command succeeded (avoid false REMOVED on errors)
    inventory_ok = not any(e.startswith(('SHOW APPLICATION', 'SHOW STREAMLITS', 'SHOW ARTIFACTS')) for e in errors)
    if inventory_ok:
        for rid, (_, _, active) in prev.items():
            if rid not in seen and active:
                changes.append((rid, 'REMOVED', 'IS_ACTIVE', 'TRUE', 'FALSE'))
        if prev.keys() - seen:
            session.sql('UPDATE REPORTS SET IS_ACTIVE = FALSE WHERE REPORT_ID NOT IN (SELECT REPORT_ID FROM _STG_REPORTS)').collect()

    if changes:
        session.sql('INSERT INTO REPORT_CHANGE_LOG (REPORT_ID, OBSERVED_AT, CHANGE_TYPE, FIELD, OLD_VALUE, NEW_VALUE) '
                    'SELECT column1, CURRENT_TIMESTAMP(), column2, column3, column4, column5 FROM VALUES ' +
                    ','.join('(%s,%s,%s,%s,%s)' % tuple(lit(x) for x in c) for c in changes)).collect()
    session.sql('COMMIT').collect()

    mark('grants')
    # ---- 4: grants --------------------------------------------------------------------
    grant_rows = []
    for rep in reports:
        for g in collect_grants(session, rep, errors):
            grant_rows.append((rep['report_id'],) + g)
    session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_GRANTS LIKE REPORT_GRANTS').collect()
    if grant_rows:
        session.sql('INSERT INTO _STG_GRANTS SELECT column1, column2, column3, column4, TRY_TO_TIMESTAMP_LTZ(column5) FROM VALUES ' +
                    ','.join('(%s,%s,%s,%s,%s)' % tuple(lit(x) for x in g) for g in grant_rows)).collect()

    src_rows, lin_rows, rel_rows = [], [], []
    if full:   # sources, lineage, release history: ACCOUNT_USAGE-based, FULL runs only
        mark('sources')
        # ---- 5: sources -------------------------------------------------------------------
        src_rows = []   # (report_id, fqn, domain, method, confidence, evidence, count, last)
        known = {}
        for r in session.sql("""SELECT table_catalog, table_schema, table_name, table_type
                                FROM SNOWFLAKE.ACCOUNT_USAGE.TABLES WHERE deleted IS NULL""").collect():
            tt = (r['TABLE_TYPE'] or 'TABLE').upper()
            known[(r['TABLE_CATALOG'], r['TABLE_SCHEMA'], r['TABLE_NAME'])] = \
                'VIEW' if tt == 'VIEW' else ('MATERIALIZED VIEW' if tt == 'MATERIALIZED VIEW' else 'TABLE')
        try:
            for r in session.sql("""SELECT semantic_view_database_name, semantic_view_schema_name, semantic_view_name
                                    FROM SNOWFLAKE.ACCOUNT_USAGE.SEMANTIC_VIEWS WHERE deleted IS NULL""").collect():
                known[(r[0], r[1], r[2])] = 'SEMANTIC VIEW'
        except Exception as e:
            errors.append('SEMANTIC_VIEWS: ' + str(e))

        # ACCESS_HISTORY attribution for all reports in one incremental, set-based pass (SAR identities,
        # Streamlit query tags, dashboard windows); per-day counts persist in SOURCE_DAILY.
        src_rows.extend(incremental_access_sources(session, reports, lookback, errors))
        # Streamlit source code references (reads the app's own files; no ACCOUNT_USAGE)
        for rep in [r for r in reports if r['report_type'] == 'STREAMLIT']:
            for f, (dom, fname) in code_sources(session, rep, known, errors).items():
                src_rows.append((rep['report_id'], f, dom, 'SOURCE_CODE', 'MEDIUM',
                                 'Referenced in %s' % fname, None, None))

        for r in session.sql('SELECT REPORT_ID, OBJECT_FQN, OBJECT_DOMAIN FROM REPORT_SOURCES_MANUAL').collect():
            src_rows.append((r[0], r[1], (r[2] or 'TABLE').upper(), 'MANUAL', 'HIGH', 'Curated by a data steward', None, None))

        # de-duplicate: one row per (report, object). Prefer observed access over code references over curated
        # entries (ties: more queries); the other methods are kept in the evidence as "also: ...".
        def strength(row):
            m = str(row[3] or '').upper()
            tier = 3 if m.startswith('ACCESS_HISTORY') else 2 if 'CODE' in m else 1
            return (tier, row[6] or 0)
        dedup = {}
        for row in src_rows:
            k = (row[0], row[1].upper())
            if k not in dedup or strength(row) > strength(dedup[k]):
                if k in dedup and dedup[k][3] != row[3]:
                    row = row[:5] + (row[5] + ' ; also: ' + dedup[k][5],) + row[6:]
                dedup[k] = row
            elif dedup[k][3] != row[3]:
                dedup[k] = dedup[k][:5] + (dedup[k][5] + ' ; also: ' + row[5],) + dedup[k][6:]
        src_rows = list(dedup.values())

        session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_SOURCES LIKE REPORT_SOURCES').collect()
        if src_rows:
            session.sql('INSERT INTO _STG_SOURCES SELECT column1, column2, column3, column4, column5, column6, '
                        'column7::NUMBER, TRY_TO_TIMESTAMP_LTZ(column8) FROM VALUES ' +
                        ','.join('(%s)' % ','.join(lit(x) for x in r) for r in src_rows)).collect()

        mark('lineage')
        # ---- 6: lineage -------------------------------------------------------------------
        lin_rows = []
        # Per-object GET_LINEAGE cache: an object's upstream edges are re-fetched only when its cached copy is
        # older than LINEAGE_CACHE_HOURS (lineage changes rarely); every report sharing it reuses one fetch.
        ttl = int(cfg.get('LINEAGE_CACHE_HOURS', '24'))
        cache, fresh = {}, set()
        for r in session.sql("SELECT OBJECT_FQN, EDGES::STRING AS E FROM LINEAGE_CACHE "
                             "WHERE FETCHED_AT > DATEADD(hour, -%d, CURRENT_TIMESTAMP())" % ttl).collect():
            cache[r['OBJECT_FQN']] = [tuple(e) for e in json.loads(r['E'])]

        def upstream(obj, dom):
            """GET_LINEAGE upstream from obj; cached. Returns (src, src_dom, tgt, tgt_dom, distance)."""
            if obj in cache:
                return cache[obj]
            if obj.upper().startswith('SNOWFLAKE.') or (dom or '').upper() == 'STAGE':
                cache[obj] = []   # system views and stages: nothing further upstream to trace
                return cache[obj]
            gdom = 'SEMANTIC_VIEW' if (dom or '').upper() in ('SEMANTIC VIEW', 'SEMANTIC_VIEW') else 'TABLE'
            edges = []
            try:
                for e in session.sql(
                        "SELECT source_object_database, source_object_schema, source_object_name, source_object_domain, "
                        "target_object_database, target_object_schema, target_object_name, target_object_domain, distance "
                        "FROM TABLE(SNOWFLAKE.CORE.GET_LINEAGE(%s, %s, 'UPSTREAM', %d))" % (lit(obj), lit(gdom), depth)
                ).collect():
                    sf = '.'.join(x for x in (e[0], e[1], e[2]) if x)
                    tf = '.'.join(x for x in (e[4], e[5], e[6]) if x)
                    if sf != tf:
                        edges.append((sf, e[3], tf, e[7], e[8]))
            except Exception as ex:
                errors.append('lineage %s: %s' % (obj, str(ex)[:200]))
            cache[obj] = edges
            fresh.add(obj)
            return edges

        for rid, obj, dom, *_ in src_rows:
            rtype = next((r['report_type'] for r in reports if r['report_id'] == rid), 'REPORT')
            lin_rows.append((rid, obj, dom, rid, rtype, 0))
            # GET_LINEAGE stops at distance 5; keep tracing from the frontier (up to 3 rounds = 20 hops)
            frontier, offset = [(obj, dom)], 0
            for _round in range(4):
                nxt = []
                for fo, fd in frontier:
                    for sf, sd, tf, td, dist in upstream(fo, fd):
                        lin_rows.append((rid, sf, sd, tf, td, dist + offset))
                        if dist == depth:
                            nxt.append((sf, sd))
                if not nxt:
                    break
                frontier, offset = list(dict.fromkeys(nxt)), offset + depth
        best = {}
        for row in lin_rows:   # one row per edge, at its shortest distance from the report's source
            k = (row[0], row[1], row[3])
            if k not in best or row[5] < best[k][5]:
                best[k] = row
        lin_rows = list(best.values())

        session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_LINEAGE LIKE REPORT_LINEAGE').collect()
        for i in range(0, len(lin_rows), 1000):
            chunk = lin_rows[i:i + 1000]
            session.sql('INSERT INTO _STG_LINEAGE SELECT column1, column2, column3, column4, column5, column6::NUMBER FROM VALUES ' +
                        ','.join('(%s)' % ','.join(lit(x) for x in r) for r in chunk)).collect()

        if fresh:
            session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_LCACHE (OBJECT_FQN VARCHAR, EDGES VARCHAR)').collect()
            items = [(o, json.dumps(cache[o], default=str)) for o in sorted(fresh)]
            for i in range(0, len(items), 100):
                session.sql('INSERT INTO _STG_LCACHE SELECT column1, column2 FROM VALUES ' +
                            ','.join('(%s, %s)' % (lit(o), lit(e)) for o, e in items[i:i + 100])).collect()
            session.sql('MERGE INTO LINEAGE_CACHE t USING _STG_LCACHE s ON t.OBJECT_FQN = s.OBJECT_FQN '
                        'WHEN MATCHED THEN UPDATE SET EDGES = PARSE_JSON(s.EDGES), FETCHED_AT = CURRENT_TIMESTAMP() '
                        'WHEN NOT MATCHED THEN INSERT VALUES (s.OBJECT_FQN, PARSE_JSON(s.EDGES), CURRENT_TIMESTAMP())').collect()
        mark('release history')
        # ---- 6a: release history (Snowflake version lists + DDL in QUERY_HISTORY) ------------
        ddl = ddl_history(session, errors)
        rel_rows = []
        for rep in reports:
            try:
                for e in release_history(rep, ddl):
                    if e[0]:
                        rel_rows.append((rep['report_id'],) + tuple(e))
            except Exception as ex:
                errors.append('release history %s: %s' % (rep['report_id'], str(ex)[:160]))
        session.sql('CREATE OR REPLACE TRANSIENT TABLE _STG_RELEASES LIKE REPORT_RELEASES').collect()
        for i in range(0, len(rel_rows), 200):
            session.sql('INSERT INTO _STG_RELEASES SELECT column1, column2::TIMESTAMP_LTZ, column3, column4, column5::BOOLEAN, '
                        'column6, column7, column8, column9 FROM VALUES ' +
                        ','.join('(%s)' % ','.join(lit(None if x is None else str(x)) for x in r) for r in rel_rows[i:i + 200])).collect()

    mark('report icons')
    # ---- 6b: report icons (deterministic; curated rows are never touched) ------------------
    import base64
    icon_rows = []
    for rep in reports:
        if rep.get('_page_icon'):
            icon_rows.append((rep['report_id'], 'EMOJI', rep['_page_icon'][0],
                              'AUTO:st.set_page_config(page_icon) in ' + rep['_page_icon'][1]))
    sar_icons = {r['report_id']: (jload(r['_raw'].get('additional_properties')) or {}).get('icon')
                 for r in reports if r['report_type'] == 'SAR'}
    sar_icons = {k: v for k, v in sar_icons.items() if v and v.lower().endswith('.svg')}
    if sar_icons:
        # SAR package files are not readable via SQL; the CLI's deploy workspace keeps a readable copy.
        try:
            wss = rows(session, 'SHOW WORKSPACES IN ACCOUNT')
        except Exception as e:
            wss = []; errors.append('SHOW WORKSPACES: ' + str(e)[:160])
        listing = []
        for w in wss:
            base = 'snow://workspace/%s.%s.%s/versions/live/' % (ident(w['database_name']), ident(w['schema_name']),
                                                               '"' + w['name'].replace('"', '""') + '"')
            try:
                for f in session.sql("LIST %s PATTERN = '.*\\.svg'" % lit(base)).collect():
                    listing.append((base, f['name']))
            except Exception:
                pass
        for rep in reports:
            path = sar_icons.get(rep['report_id'])
            if not path:
                continue
            want = '/' + rep['name'].upper() + '/' + path.lstrip('/')
            hit = next(((b, n) for b, n in listing if n.upper().endswith(want.upper())), None)
            if not hit:
                continue
            cache = '@SNOWFLAKE_REPORTS_CATALOG.CATALOG.CODE_CACHE/icons/' + re.sub(r'[^A-Za-z0-9_]', '_', rep['fqn']) + '/'
            try:
                session.sql('REMOVE ' + cache).collect()
                session.sql('COPY FILES INTO %s FROM %s FILES = (%s)' % (
                    cache, lit(hit[0]), lit(hit[1].split('/versions/live/', 1)[1]))).collect()
                svg = session.sql("SELECT $1 FROM %s (FILE_FORMAT => 'SNOWFLAKE_REPORTS_CATALOG.CATALOG.FF_WHOLE_FILE')"
                                  % cache).collect()[0][0]
                if svg and '<svg' in svg[:500].lower():
                    icon_rows.append((rep['report_id'], 'DATA_URI',
                                      'data:image/svg+xml;base64,' + base64.b64encode(svg.encode()).decode(),
                                      'AUTO:' + hit[0] + hit[1].split('/versions/live/', 1)[1]))
            except Exception as e:
                errors.append('icon %s: %s' % (rep['report_id'], str(e)[:160]))

    mark('native Horizon contacts')
    # ---- 7: native Horizon contacts ------------------------------------------------------
    def ukey(email, url, users):
        return ((email or '').lower(), (url or '').lower(),
                ','.join(sorted(u.strip().strip('"').upper() for u in str(users or '').strip('[]').split(',') if u.strip())))
    contact_rows, by_method = [], {}
    try:
        for c in rows(session, 'SHOW CONTACTS IN ACCOUNT'):
            cf = fqn(c['database_name'], c['schema_name'], c['name'])
            contact_rows.append((cf, c['name'], c.get('email_distribution_list') or None, c.get('url') or None,
                                 str(c.get('users') or '').strip('[]') or None, c.get('comment') or None))
            by_method.setdefault(ukey(c.get('email_distribution_list'), c.get('url'), c.get('users')), cf)
    except Exception as e:
        errors.append('SHOW CONTACTS: ' + str(e)[:200])
    native_rows = []
    for rep in reports:
        if not rep['database_name']:
            continue   # artifacts live outside databases; only catalog-assigned contacts apply
        try:
            for c in session.sql("SELECT PURPOSE, EMAIL, URL, \"USER\" AS U, LEVEL FROM TABLE(SNOWFLAKE.CORE.GET_CONTACTS(%s, 'SCHEMA'))"
                                 % lit(ident(rep['database_name']) + '.' + ident(rep['schema_name']))).collect():
                lvl = (c['LEVEL'] or '').upper()
                frm = rep['database_name'] if lvl == 'DATABASE' else (
                    '%s.%s' % (rep['database_name'], rep['schema_name']) if lvl == 'SCHEMA' else 'ACCOUNT')
                native_rows.append((rep['report_id'], c['PURPOSE'], by_method.get(ukey(c['EMAIL'], c['URL'], c['U'])),
                                    c['EMAIL'], c['URL'], c['U'], lvl, frm))
        except Exception as e:
            errors.append('GET_CONTACTS %s: %s' % (rep['report_id'], str(e)[:160]))

    # atomic swap of derived tables
    session.sql('BEGIN').collect()
    # Replace an auto-detected icon only when this run detected a new one for that report; otherwise keep the
    # last one found (the task role may not see a source this run - e.g. a personal USER$ workspace - and an
    # icon should not flicker away because of that). Icons of removed reports are dropped.
    detected = sorted({r[0] for r in icon_rows})
    session.sql("DELETE FROM REPORT_ICONS WHERE SOURCE LIKE 'AUTO:%' AND (REPORT_ID IN (" +
                (','.join(lit(x) for x in detected) or "''") +
                ") OR REPORT_ID NOT IN (SELECT REPORT_ID FROM REPORTS WHERE IS_ACTIVE))").collect()
    for i in range(0, len(icon_rows), 50):
        session.sql('INSERT INTO REPORT_ICONS SELECT column1, column2, column3, column4, NULL, CURRENT_TIMESTAMP() FROM VALUES ' +
                    ','.join('(%s)' % ','.join(lit(x) for x in r) for r in icon_rows[i:i + 50])).collect()
    session.sql('DELETE FROM CATALOG_CONTACTS').collect()
    if contact_rows:
        session.sql('INSERT INTO CATALOG_CONTACTS SELECT * FROM VALUES ' +
                    ','.join('(%s)' % ','.join(lit(x) for x in r) for r in contact_rows)).collect()
    session.sql('DELETE FROM REPORT_NATIVE_CONTACTS').collect()
    if native_rows:
        session.sql('INSERT INTO REPORT_NATIVE_CONTACTS SELECT * FROM VALUES ' +
                    ','.join('(%s)' % ','.join(lit(x) for x in r) for r in native_rows)).collect()
    session.sql('DELETE FROM REPORT_GRANTS').collect()
    session.sql('INSERT INTO REPORT_GRANTS SELECT * FROM _STG_GRANTS').collect()
    if full:
        session.sql('DELETE FROM REPORT_SOURCES').collect()
        session.sql('INSERT INTO REPORT_SOURCES SELECT * FROM _STG_SOURCES').collect()
        session.sql('DELETE FROM REPORT_LINEAGE').collect()
        session.sql('INSERT INTO REPORT_LINEAGE SELECT * FROM _STG_LINEAGE').collect()
        session.sql('DELETE FROM REPORT_RELEASES').collect()
        if svc_rows is not None:   # persist identity bindings (kept across refreshes; skipped if matching failed)
            session.sql('DELETE FROM REPORT_SERVICE_IDENTITIES').collect()
            for i in range(0, len(svc_rows), 100):
                session.sql('INSERT INTO REPORT_SERVICE_IDENTITIES SELECT column1, column2, column3, column4::TIMESTAMP_LTZ, '
                            'column5::TIMESTAMP_LTZ, column6::TIMESTAMP_LTZ, column7 FROM VALUES ' + ','.join(
                                '(%s)' % ','.join(lit(None if r[k] is None else str(r[k])) for k in
                                                  ('report_id', 'identity', 'kind', 'first_seen', 'last_seen', 'matched_at', 'evidence'))
                                for r in svc_rows[i:i + 100])).collect()
        session.sql('INSERT INTO REPORT_RELEASES SELECT * FROM _STG_RELEASES').collect()
    session.sql('COMMIT').collect()

    if full:
        try:
            session.sql('CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_REFRESH_ACCESS()').collect()
        except Exception as e:
            errors.append('access: ' + str(e)[:200])
        mark('access')
    details = {'mode': mode, 'reports': len(reports), 'by_type': {}, 'changes': len(changes), 'grants': len(grant_rows),
               'sources': len(src_rows), 'lineage_edges': len(lin_rows), 'errors': errors[:50], 'timings': (mark('end') or timings)}
    for r in reports:
        details['by_type'][r['report_type']] = details['by_type'].get(r['report_type'], 0) + 1
    session.sql('INSERT INTO REFRESH_LOG SELECT %s, %s::TIMESTAMP_LTZ, CURRENT_TIMESTAMP(), %s, PARSE_JSON(%s)' % (
        lit(run_id), lit(started), lit('SUCCEEDED_WITH_WARNINGS' if errors else 'SUCCEEDED'),
        lit(json.dumps(details, default=str)))).collect()
    return details
$$;
