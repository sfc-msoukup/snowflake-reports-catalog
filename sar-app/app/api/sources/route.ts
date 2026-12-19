import { CAT, canEdit, currentUser, publicError } from '@/lib/catalog';
import { snowflake } from '@/lib/snowflake';

export const dynamic = 'force-dynamic';

// DATABASE.SCHEMA.OBJECT, each part a plain or double-quoted identifier.
const PART = '(?:[A-Za-z_][A-Za-z0-9_$]*|"(?:[^"]|"")+")';
const FQN = new RegExp(`^${PART}\\.${PART}\\.${PART}$`);

/** Add a curated direct source to a report (REPORT_SOURCES_MANUAL); lineage expands on the next refresh. */
export async function POST(request: Request) {
  let body: { report_id?: unknown; object_fqn?: unknown };
  try { body = await request.json(); } catch { return Response.json({ error: 'Invalid JSON body.' }, { status: 400 }); }
  const id = typeof body.report_id === 'string' ? body.report_id : '';
  const fqn = typeof body.object_fqn === 'string' ? body.object_fqn.trim() : '';
  if (!id || !FQN.test(fqn) || fqn.length > 765)
    return Response.json({ error: 'Enter the source as DATABASE.SCHEMA.OBJECT.' }, { status: 400 });
  try {
    const user = await currentUser();
    if (!(await canEdit(user, id)))
      return Response.json({ error: 'Adding a source needs the report owner role or the catalog steward role.' }, { status: 403 });
    // Resolve the object's domain from the catalog's view of the account; default TABLE (covers views too).
    const { rows } = await snowflake.query<{ R: string }>(
      `CALL ${CAT}.SP_ADD_MANUAL_SOURCE(?, ?, ?, ?)`, { binds: [id, fqn, 'TABLE', user] });
    const result = Object.values(rows[0] ?? {})[0];
    if (typeof result === 'string' && !result.startsWith('OK'))
      return Response.json({ error: `Not saved: ${result}` }, { status: 400 });
    return Response.json({ ok: true, domain: 'TABLE' });
  } catch (e) {
    const { status, error } = publicError(e);
    return Response.json({ error }, { status });
  }
}
