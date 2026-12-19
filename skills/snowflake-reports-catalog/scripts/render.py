#!/usr/bin/env python3
"""Render the Reports Catalog source for a target account.

The repo's sql/, artifact/ and sar-app/ are written against reference names
(SNOWFLAKE_REPORTS_CATALOG.CATALOG, ACCOUNTADMIN, ...). This copies them into --out with
the user's chosen names substituted, so the repo itself is never edited.

    python3 render.py --repo <repo root> --out <build dir> \
        --database REPORTS_CATALOG --schema CATALOG --app-schema APP \
        --admin-role ACCOUNTADMIN --warehouse COMPUTE_WH \
        --interactive-warehouse REPORTS_CATALOG_IWH --steward-role REPORTS_CATALOG_STEWARD \
        --app-name SNOWFLAKE_REPORTS --url-prefix snowflake-reports

Prints a JSON summary (files written, substitutions per name, leftover reference names).
"""
import argparse, json, os, re, shutil, sys

IDENT = re.compile(r'^[A-Z][A-Z0-9_$]{0,254}$')   # unquoted Snowflake identifier, upper case
PREFIX = re.compile(r'^[a-z0-9][a-z0-9-]{0,62}$')  # SAR url_prefix: lowercase, digits, hyphens
SKIP_DIRS = {'node_modules', '.next', '.git', '__pycache__', 'output', '.review'}
TEXT_EXT = {'.sql', '.py', '.js', '.mjs', '.ts', '.tsx', '.css', '.html', '.yml', '.yaml', '.json', '.md', '.svg', '.builder', ''}
REF = ['SNOWFLAKE_REPORTS_CATALOG', 'ADAPTIVE_LOAD_WH', 'REPORTS_CATALOG_IWH', 'REPORTS_CATALOG_STEWARD',
       'USE ROLE ACCOUNTADMIN;']


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--repo', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--database', required=True)
    ap.add_argument('--schema', required=True)
    ap.add_argument('--app-schema', default='APP')
    ap.add_argument('--admin-role', default='ACCOUNTADMIN')
    ap.add_argument('--warehouse', required=True, help='standard warehouse: SAR writes + interactive fallback')
    ap.add_argument('--interactive-warehouse', default='REPORTS_CATALOG_IWH')
    ap.add_argument('--steward-role', default='REPORTS_CATALOG_STEWARD')
    ap.add_argument('--app-name', default='SNOWFLAKE_REPORTS')
    ap.add_argument('--url-prefix', default='snowflake-reports')
    ap.add_argument('--compute', choices=['serverless', 'managed'], default='serverless',
                    help='SAR compute_resource: SERVERLESS or MANAGED_COMPUTE_POOL')
    a = ap.parse_args()

    names = {k: getattr(a, k).upper() for k in
             ('database', 'schema', 'app_schema', 'admin_role', 'warehouse',
              'interactive_warehouse', 'steward_role', 'app_name')}
    bad = [f'{k}={v}' for k, v in names.items() if not IDENT.match(v)]
    if not PREFIX.match(a.url_prefix):
        bad.append(f'url_prefix={a.url_prefix} (lowercase letters, digits and hyphens only)')
    if names['schema'] == names['app_schema']:
        bad.append('schema and app-schema must differ (the SAR deploy owns its schema objects)')
    if bad:
        sys.exit('invalid names: ' + '; '.join(bad))

    db, sc = names['database'], names['schema']
    # Order matters: the qualified catalog name first, then the bare database name.
    subs = [
        (r'SNOWFLAKE_REPORTS_CATALOG\.CATALOG\b', f'{db}.{sc}'),
        (r'\bSNOWFLAKE_REPORTS_CATALOG\b', db),
        # Every file starts with USE ROLE; also set the warehouse so a connection without a default works.
        (r'\bUSE ROLE ACCOUNTADMIN;', f'USE ROLE {names["admin_role"]};\nUSE WAREHOUSE {names["warehouse"]};'),
        (r'\bADAPTIVE_LOAD_WH\b', names['warehouse']),
        (r'\bREPORTS_CATALOG_IWH\b', names['interactive_warehouse']),
        (r'\bREPORTS_CATALOG_STEWARD\b', names['steward_role']),
    ]
    yml_subs = [  # sar-app/app.yml only
        (r'(?m)^name: SNOWFLAKE_REPORTS\s*$', f'name: {names["app_name"]}'),
        (r'(?m)^schema: APP\s*$', f'schema: {names["app_schema"]}'),
        (r'(?m)^url_prefix: snowflake-reports\b', f'url_prefix: {a.url_prefix}'),
        (r'(?m)^compute_resource: SERVERLESS\s*$',
         'compute_resource: ' + ('SERVERLESS' if a.compute == 'serverless' else 'MANAGED_COMPUTE_POOL')),
    ]

    repo, out = os.path.abspath(a.repo), os.path.abspath(a.out)
    if os.path.exists(out) and os.listdir(out):
        sys.exit(f'--out {out} is not empty; choose a new directory')
    counts, files, leftovers = {}, 0, []
    for part in ('sql', 'artifact', 'sar-app'):
        for root, dirs, fnames in os.walk(os.path.join(repo, part)):
            dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
            for fn in fnames:
                src = os.path.join(root, fn)
                dst = os.path.join(out, os.path.relpath(src, repo))
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                ext = os.path.splitext(fn)[1]
                if fn.endswith('.tsbuildinfo') or fn == 'reports_catalog.html' or ext not in TEXT_EXT:
                    if ext not in TEXT_EXT:
                        shutil.copy2(src, dst)
                    continue  # stale build outputs are regenerated, not copied
                text = open(src, encoding='utf-8').read()
                rules = subs + (yml_subs if dst.endswith(os.path.join('sar-app', 'app.yml')) else [])
                for pat, rep in rules:
                    text, n = re.subn(pat, rep, text)
                    counts[pat] = counts.get(pat, 0) + n
                for r in REF:
                    if r in text and r.rstrip(';').split()[-1] not in names.values():
                        leftovers.append(f'{os.path.relpath(dst, out)}: {r}')
                open(dst, 'w', encoding='utf-8').write(text)
                files += 1
    print(json.dumps({'out': out, 'files': files, 'names': names, 'url_prefix': a.url_prefix, 'compute': a.compute,
                      'substitutions': counts, 'leftover_reference_names': leftovers}, indent=1))


if __name__ == '__main__':
    main()
