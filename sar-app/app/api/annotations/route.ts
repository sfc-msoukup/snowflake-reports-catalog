import { CAT, canEdit, currentUser, publicError } from '@/lib/catalog';
import { snowflake } from '@/lib/snowflake';

export const dynamic = 'force-dynamic';

// Only these annotation fields can be written; SP_PATCH_ANNOTATION changes only the keys sent and
// records each change in REPORT_ANNOTATION_HISTORY.
const FIELDS = ['summary', 'description', 'steward_role', 'steward_contact', 'support_role', 'support_contact',
  'approver_role', 'approver_contact'] as const;
const MAX = { summary: 500, description: 8000 } as Record<string, number>;

/** Save summary / description / contact edits for one report, attributed to the signed-in user. */
export async function POST(request: Request) {
  let body: { report_id?: unknown; patch?: unknown };
  try { body = await request.json(); } catch { return Response.json({ error: 'Invalid JSON body.' }, { status: 400 }); }
  const id = typeof body.report_id === 'string' ? body.report_id : '';
  const raw = body.patch && typeof body.patch === 'object' ? (body.patch as Record<string, unknown>) : null;
  if (!id || !raw) return Response.json({ error: 'report_id and patch are required.' }, { status: 400 });

  const patch: Record<string, string | null> = {};
  for (const [k, v] of Object.entries(raw)) {
    if (!(FIELDS as readonly string[]).includes(k)) return Response.json({ error: `Field "${k}" cannot be edited.` }, { status: 400 });
    if (v !== null && typeof v !== 'string') return Response.json({ error: `Field "${k}" must be text or null.` }, { status: 400 });
    if (typeof v === 'string' && v.length > (MAX[k] ?? 500)) return Response.json({ error: `Field "${k}" is too long.` }, { status: 400 });
    patch[k] = v === '' ? null : (v as string | null);
  }
  if (!Object.keys(patch).length) return Response.json({ error: 'Nothing to save.' }, { status: 400 });

  try {
    const user = await currentUser();
    if (!(await canEdit(user, id)))
      return Response.json({ error: "Editing this report needs its owner role or the catalog steward role." }, { status: 403 });
    const { rows } = await snowflake.query<{ R: string }>(
      `CALL ${CAT}.SP_PATCH_ANNOTATION(?, PARSE_JSON(?), ?)`, { binds: [id, JSON.stringify(patch), user] });
    const result = Object.values(rows[0] ?? {})[0];
    if (typeof result === 'string' && result !== 'OK' && !result.startsWith('OK'))
      return Response.json({ error: `Not saved: ${result}` }, { status: 400 });
    const hist = await snowflake.query(
      `SELECT CHANGED_AT::STRING AS "at", CHANGED_BY AS "by", FIELD AS "field", OLD_VALUE AS "old", NEW_VALUE AS "new"
       FROM ${CAT}.REPORT_ANNOTATION_HISTORY WHERE REPORT_ID = ? AND CHANGED_BY = ?
       ORDER BY CHANGED_AT DESC LIMIT ?`, { binds: [id, user, Object.keys(patch).length] });
    return Response.json({ ok: true, history: hist.rows });
  } catch (e) {
    const { status, error } = publicError(e);
    return Response.json({ error }, { status });
  }
}
