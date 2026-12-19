import { currentUser, loadCatalog, publicError, renderPage } from '@/lib/catalog';

export const dynamic = 'force-dynamic';

const HTML_HEADERS = {
  'Content-Type': 'text/html; charset=utf-8',
  'Cache-Control': 'no-store', // per-viewer page: access list, pins and edit rights belong to this user
};

function errorPage(title: string, body: string, status: number) {
  const esc = (s: string) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!);
  return new Response(
    `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Reports - Horizon Catalog</title>
<style>body{margin:0;background:#0f1013;color:#e6e7ea;font:14px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:640px;margin:12vh auto;padding:0 24px}h1{font-size:20px;margin:0 0 8px}p{color:#a3a7b0}</style></head>
<body><main><h1>${esc(title)}</h1><p>${esc(body)}</p></main></body></html>`,
    { status, headers: HTML_HEADERS });
}

/** The catalog, rendered for the signed-in user from the live catalog tables. */
export async function GET() {
  let user: string;
  try {
    user = await currentUser();
  } catch (e) {
    console.error(e);
    return errorPage('Sign-in context unavailable',
      'The app could not identify the signed-in Snowflake user. Open the app from Snowsight or its URL while signed in.', 401);
  }
  try {
    return new Response(renderPage(await loadCatalog(user)), { headers: HTML_HEADERS });
  } catch (e) {
    const { status, error } = publicError(e);
    return errorPage('The Reports Catalog is unavailable', error, status);
  }
}
