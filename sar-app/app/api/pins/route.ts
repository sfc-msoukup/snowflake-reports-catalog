import { CAT, currentUser, publicError } from '@/lib/catalog';
import { snowflake } from '@/lib/snowflake';

export const dynamic = 'force-dynamic';

/** Pin or unpin a report for the signed-in user (USER_PINS). Idempotent. */
export async function POST(request: Request) {
  let body: { report_id?: unknown; pinned?: unknown };
  try { body = await request.json(); } catch { return Response.json({ error: 'Invalid JSON body.' }, { status: 400 }); }
  const id = typeof body.report_id === 'string' ? body.report_id : '';
  if (!id || id.length > 600 || typeof body.pinned !== 'boolean')
    return Response.json({ error: 'report_id (string) and pinned (boolean) are required.' }, { status: 400 });
  try {
    const user = await currentUser();
    const exists = await snowflake.query(`SELECT 1 FROM ${CAT}.REPORTS WHERE REPORT_ID = ? AND IS_ACTIVE`, { binds: [id] });
    if (!exists.rows.length) return Response.json({ error: 'Unknown report.' }, { status: 404 });
    if (body.pinned) {
      await snowflake.query(
        `MERGE INTO ${CAT}.USER_PINS t USING (SELECT ? AS U, ? AS R) s ON t.USER_NAME = s.U AND t.REPORT_ID = s.R
         WHEN NOT MATCHED THEN INSERT (USER_NAME, REPORT_ID, PINNED_AT, SORT_ORDER)
           VALUES (s.U, s.R, CURRENT_TIMESTAMP(),
                   (SELECT COALESCE(MAX(SORT_ORDER), 0) + 1 FROM ${CAT}.USER_PINS WHERE USER_NAME = s.U))`,
        { binds: [user, id] });
    } else {
      await snowflake.query(`DELETE FROM ${CAT}.USER_PINS WHERE USER_NAME = ? AND REPORT_ID = ?`, { binds: [user, id] });
    }
    return Response.json({ ok: true, pinned: body.pinned });
  } catch (e) {
    const { status, error } = publicError(e);
    return Response.json({ error }, { status });
  }
}
