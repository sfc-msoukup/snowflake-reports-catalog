#!/usr/bin/env python3
"""Build the self-contained Reports Catalog HTML page.

Runs the deterministic export queries against Snowflake (via the `snow` CLI) and inlines
the catalog JSON, CSS and JS into artifact/reports_catalog.html.

    python3 artifact/build.py [--connection NAME] [--out PATH] [--refresh]

--refresh calls SP_REFRESH_CATALOG() + SP_SEED_ANNOTATIONS() first.
"""
import argparse, datetime, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'src')
DB = 'SNOWFLAKE_REPORTS_CATALOG.CATALOG'


def snow(sql, conn):
    exe = os.environ.get('SNOW_BIN', 'snow')
    cmd = [exe, 'sql', '--format', 'json', '-q', sql] + (['-c', conn] if conn else [])
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=int(os.environ.get('SNOW_TIMEOUT', '600')))
    except subprocess.TimeoutExpired:
        sys.exit('snow sql timed out (is the connection waiting for an interactive sign-in?): ' + sql[:80])
    if out.returncode != 0:
        sys.exit('snow sql failed:\n' + out.stderr + out.stdout)
    return json.loads(out.stdout)


def safe_json(obj):
    # Safe inside <script type="application/json">: no "</" sequences, no U+2028/2029
    return json.dumps(obj, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/') \
        .replace('\u2028', '\\u2028').replace('\u2029', '\\u2029')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--connection', '-c', default=os.environ.get('SNOWFLAKE_CONNECTION'))
    ap.add_argument('--out', default=os.path.join(HERE, 'reports_catalog.html'))
    ap.add_argument('--refresh', action='store_true')
    ap.add_argument('--offline', action='store_true',
                    help='Reuse the catalog data embedded in the existing output (no Snowflake calls)')
    a = ap.parse_args()

    if a.offline:
        import re
        prev = open(a.out).read()
        m = re.search(r'<script type="application/json" id="catalog-data">(.*?)</script>', prev, re.S)
        cat = json.loads(m.group(1).replace('<\\/', '</'))
    else:
        cat = None

    if a.refresh and not a.offline:
        snow('CALL %s.SP_REFRESH_CATALOG()' % DB, a.connection)
        snow('CALL %s.SP_SEED_ANNOTATIONS()' % DB, a.connection)
        snow('CALL %s.SP_REFRESH_ACCESS()' % DB, a.connection)

    if cat is None:
        cat = json.loads(snow('SELECT CATALOG::STRING AS C FROM %s.V_CATALOG_JSON' % DB, a.connection)[0]['C'])
        acc = snow('SELECT USER_NAME, REPORT_IDS::STRING AS IDS FROM %s.USER_REPORT_ACCESS' % DB, a.connection)
        me = snow('SELECT CURRENT_USER() AS U', a.connection)[0]['U']
        cat['access'] = {r['USER_NAME']: json.loads(r['IDS']) for r in acc}
        cat['exported_by'] = me
    for r in cat['reports']:
        for k in ('grants', 'sources', 'lineage', 'changes'):
            r[k] = r.get(k) or []

    today = datetime.date.today().isoformat()
    meta = {
        'schemaVersion': 1,
        'generated': today,
        'intent': 'Catalog of Snowflake-native reports (SAR, Streamlit, Dashboard, HTML) with metadata, contacts, access and data lineage',
        'dataSources': [
            {'type': 'query', 'sql': 'SELECT CATALOG FROM %s.V_CATALOG_JSON' % DB},
            {'type': 'query', 'sql': 'SELECT USER_NAME, REPORT_IDS FROM %s.V_USER_REPORT_ACCESS' % DB},
        ],
        'sections': [
            {'id': 'reports-list', 'title': 'Reports list (pinned + all, alphabetical)'},
            {'id': 'report-detail', 'title': 'Report metadata overview, contacts, access, history and lineage',
             'producerNotes': 'Rebuilt from SP_REFRESH_CATALOG output (SHOW APPLICATION SERVICES / STREAMLITS / ARTIFACTS, '
                              'ACCESS_HISTORY, GET_LINEAGE). Summaries/descriptions seeded once by AI_COMPLETE and editable.'},
        ],
        'producerNotes': 'Run python3 artifact/build.py --refresh to regenerate. Edits are written through SP_PATCH_ANNOTATION.'
    }

    css = open(os.path.join(SRC, 'styles.css')).read()
    js = '\n'.join(open(os.path.join(SRC, f)).read() for f in
                   ('app-list.js', 'app-detail.js', 'app-lineage.js', 'app-shell.js'))
    html = open(os.path.join(SRC, 'template.html')).read()
    # Favicon: the official Snowflake logo (artifact/snowflake.svg), inlined so the page stays self-contained
    import base64
    fav = 'data:image/svg+xml;base64,' + base64.b64encode(open(os.path.join(HERE, 'snowflake.svg'), 'rb').read()).decode()
    html = html.replace('__FAVICON__', fav)
    html = html.replace('__METADATA__', json.dumps(meta, indent=1)).replace('__CSS__', css) \
        .replace('__DATA__', safe_json(cat)).replace('__JS__', js.replace('</script', '<\\/script'))
    with open(a.out, 'w') as f:
        f.write(html)
    print('wrote %s (%d reports, %d KB)' % (a.out, len(cat['reports']), len(html) // 1024))


if __name__ == '__main__':
    main()
