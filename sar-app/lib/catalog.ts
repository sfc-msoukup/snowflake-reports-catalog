/**
 * Server-side catalog access for the Reports Catalog app.
 *
 * Reads only the catalog tables built by SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_REFRESH_CATALOG (refreshed
 * every 5 minutes by TASK_REFRESH_CATALOG) - never raw account metadata - so a page load is a handful of
 * small queries. Queries run with owner's rights; the viewer's identity comes from one caller's-rights
 * CURRENT_USER() call per request, and every per-user value (access list, pins, edit rights) is keyed on it.
 */
import { asCaller, snowflake } from '@/lib/snowflake';
import { callersRightsActive } from '@/lib/run-as';
import { UI } from '@/lib/ui-bundle';

export const CAT = 'SNOWFLAKE_REPORTS_CATALOG.CATALOG';

/** Reads go to the interactive warehouse (low latency; it rejects DML). Writes use the app's
 *  query_warehouse from app.yml (a standard warehouse). */
const READ_WH = process.env.READ_WAREHOUSE || 'REPORTS_CATALOG_IWH';
const read = <T = Record<string, unknown>>(sql: string, binds: unknown[] = []) =>
  snowflake.query<T>(sql, { binds: binds as never, warehouse: READ_WH });

/** The signed-in Snowflake user (local dev: the developer's connection user). */
export async function currentUser(): Promise<string> {
  const client = callersRightsActive() ? await asCaller() : snowflake;
  const { rows } = await client.query<{ U: string }>('SELECT CURRENT_USER() AS U');
  const u = rows[0]?.U;
  if (!u) throw new Error('Could not determine the signed-in user');
  return u;
}

type ReportRow = { id: string; owner_role?: string | null };

/** Report ids the user may edit: they hold the report's owner role, or the catalog steward role. */
function editable(reports: ReportRow[], roles: Set<string>, steward: string | null): string[] {
  const isSteward = !!steward && roles.has(steward);
  return reports.filter((r) => isSteward || (!!r.owner_role && roles.has(r.owner_role))).map((r) => r.id);
}

/** Server-side edit check for the write routes (one query: report owner, the user's roles, steward role). */
export async function canEdit(user: string, reportId: string): Promise<boolean> {
  const { rows } = await read<{ OWNER_ROLE: string | null; ROLES: string | null; STEWARD: string | null }>(
    `SELECT r.OWNER_ROLE,
            (SELECT ARRAY_AGG(ROLE_NAME)::STRING FROM ${CAT}.SERVING_USER_ROLES WHERE USER_NAME = ?) AS ROLES,
            (SELECT MAX(VALUE) FROM ${CAT}.CONFIG WHERE KEY = 'CATALOG_STEWARD_ROLE') AS STEWARD
     FROM ${CAT}.REPORTS r WHERE r.REPORT_ID = ? AND r.IS_ACTIVE`, [user, reportId]);
  if (!rows.length) return false;
  const roles = new Set<string>(JSON.parse(rows[0].ROLES || '[]'));
  return editable([{ id: reportId, owner_role: rows[0].OWNER_ROLE }], roles, rows[0].STEWARD).length === 1;
}

type Ann = { report_id: string; summary: string | null; description: string | null; ai_generated: boolean | null;
  steward_role: string | null; steward_contact: string | null; support_role: string | null; support_contact: string | null;
  approver_role: string | null; approver_contact: string | null };
type Hist = { report_id: string; at: string; by: string; field: string; old: string | null; new: string | null };
type Manual = { report_id: string; object: string; domain: string | null; added_by: string | null };
type Payload = { catalog?: { reports: Array<Record<string, any>> } & Record<string, unknown>; access?: string[];
  pins?: string[]; roles?: string[]; steward?: string | null; ann?: Ann[]; hist?: Hist[]; manual?: Manual[] };

/** Catalog document cache: it only changes when the 5-minute refresh rebuilds SERVING_CATALOG, so it is
 *  fetched once per build (keyed on BUILT_AT) and reused for every viewer in between. It carries no
 *  per-viewer data: access, pins, roles and edits are read per request. */
let catalogCache: { builtAt: string; json: string } | null = null;

/**
 * Everything the page needs for one viewer. Steady state is ONE small query on the interactive warehouse
 * (this viewer's access, pins, roles, plus live summaries/contacts/history/curated sources and the catalog's
 * build stamp); the 127 KB catalog document itself is re-read only after a refresh rebuilds it.
 */
export async function loadCatalog(user: string) {
  const { rows } = await read<{ P: string }>(`
    SELECT OBJECT_CONSTRUCT_KEEP_NULL(
      'built_at', (SELECT MAX(BUILT_AT)::STRING FROM ${CAT}.SERVING_CATALOG),
      'access',  (SELECT ANY_VALUE(REPORT_IDS) FROM ${CAT}.USER_REPORT_ACCESS WHERE USER_NAME = ?),
      'pins',    (SELECT ARRAY_AGG(OBJECT_CONSTRUCT('id', REPORT_ID, 'o', SORT_ORDER)) FROM ${CAT}.USER_PINS WHERE USER_NAME = ?),
      'roles',   (SELECT ARRAY_AGG(ROLE_NAME) FROM ${CAT}.SERVING_USER_ROLES WHERE USER_NAME = ?),
      'steward', (SELECT MAX(VALUE) FROM ${CAT}.CONFIG WHERE KEY = 'CATALOG_STEWARD_ROLE'),
      'ann',     (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('report_id', REPORT_ID, 'summary', SUMMARY,
                    'description', DESCRIPTION, 'ai_generated', AI_GENERATED, 'steward_role', STEWARD_ROLE,
                    'steward_contact', STEWARD_CONTACT, 'support_role', SUPPORT_ROLE, 'support_contact', SUPPORT_CONTACT,
                    'approver_role', APPROVER_ROLE, 'approver_contact', APPROVER_CONTACT)) FROM ${CAT}.REPORT_ANNOTATIONS),
      'hist',    (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('report_id', REPORT_ID, 'at', CHANGED_AT::STRING,
                    'by', CHANGED_BY, 'field', FIELD, 'old', OLD_VALUE, 'new', NEW_VALUE)) FROM ${CAT}.REPORT_ANNOTATION_HISTORY),
      'manual',  (SELECT ARRAY_AGG(OBJECT_CONSTRUCT_KEEP_NULL('report_id', REPORT_ID, 'object', OBJECT_FQN,
                    'domain', OBJECT_DOMAIN, 'added_by', ADDED_BY)) FROM ${CAT}.REPORT_SOURCES_MANUAL)
    )::STRING AS P`, [user, user, user]);
  const p = JSON.parse(rows[0]?.P || '{}') as Omit<Payload, 'pins'> & { built_at?: string; pins?: { id: string; o: number }[] };
  if (!p.built_at) throw Object.assign(new Error('SERVING_CATALOG is empty'), { details: { errorCode: 'EMPTY' } });
  if (!catalogCache || catalogCache.builtAt !== p.built_at) {
    const c = await read<{ C: string; B: string }>(
      `SELECT CATALOG::STRING AS C, BUILT_AT::STRING AS B FROM ${CAT}.SERVING_CATALOG LIMIT 1`);
    catalogCache = { builtAt: c.rows[0].B, json: c.rows[0].C };
  }
  // Parse a fresh copy per request: the overlay below mutates it with this viewer's data.
  const data = JSON.parse(catalogCache.json) as NonNullable<Payload['catalog']>;
  (p.hist || []).sort((a, b) => (a.at < b.at ? 1 : -1));
  const annBy = new Map((p.ann || []).map((a) => [a.report_id, a]));
  for (const r of data.reports) {
    for (const k of ['grants', 'sources', 'lineage', 'changes']) r[k] = r[k] || [];
    const a = annBy.get(r.id);
    if (a) {
      r.summary = a.summary; r.description = a.description; r.ai_generated = !!a.ai_generated;
      r.contacts = {
        steward: { role: a.steward_role, contact: a.steward_contact },
        support: { role: a.support_role, contact: a.support_contact },
        approver: { role: a.approver_role, contact: a.approver_contact },
      };
    }
    r.annotation_history = (p.hist || []).filter((h) => h.report_id === r.id)
      .map((h) => ({ at: h.at, by: h.by, field: h.field, old: h.old, new: h.new }));
    const known = new Set((r.sources as Array<{ object: string }>).map((s) => String(s.object).toUpperCase()));
    for (const m of (p.manual || []).filter((x) => x.report_id === r.id && !known.has(String(x.object).toUpperCase())))
      r.sources.push({ object: m.object, domain: m.domain || 'TABLE', method: 'MANUAL',
        evidence: `Curated by ${m.added_by ?? 'a steward'} (upstream lineage appears after the next catalog refresh)`,
        access_count: null, last_accessed: null });
  }
  const steward = p.steward || null;
  const ids = editable(data.reports as ReportRow[], new Set(p.roles || []), steward);
  // Only this viewer's access list is sent to the browser (the static artifact embedded everyone's).
  data.access = { [user]: p.access || [] };
  data.exported_by = user;
  data.access_mode = 'session';
  data.live = true;
  data.pins = (p.pins || []).sort((a, b) => (a.o ?? 0) - (b.o ?? 0)).map((x) => x.id);
  data.editable = ids;
  data.steward_role = steward;
  return data;
}

function safeJson(obj: unknown): string {
  return JSON.stringify(obj).replace(/<\//g, '<\\/').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
}

/** The catalog page: the reviewed UI with this viewer's live data embedded. */
export function renderPage(data: unknown): string {
  const meta = { schemaVersion: 1, intent: 'Live catalog of Snowflake-native reports', live: true };
  return UI.template
    .split('__FAVICON__').join(UI.favicon)
    .replace('__METADATA__', JSON.stringify(meta))
    .replace('__CSS__', () => UI.css)
    .replace('__DATA__', () => safeJson(data))
    .replace('__JS__', () => UI.js.replace(/<\/script/g, '<\\/script'));
}

/** Map a Snowflake error to a message that is safe to show (never the raw SQL error text). */
export function publicError(e: unknown): { status: number; error: string } {
  const code = (e as { details?: { errorCode?: string } })?.details?.errorCode;
  if (code === '002003' || code === '003001')
    return { status: 403, error: 'The app role cannot read the Reports Catalog. Grant it the catalog privileges (see README).' };
  if (code === 'EMPTY')
    return { status: 503, error: 'The catalog has not been built yet. It appears after the first refresh of TASK_REFRESH_CATALOG.' };
  console.error(e);
  return { status: 500, error: 'Snowflake request failed. Details are in the app log.' };
}
