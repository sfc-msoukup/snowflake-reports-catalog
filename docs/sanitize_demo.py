#!/usr/bin/env python3
"""Make a public demo copy of the built catalog page.

    python3 docs/sanitize_demo.py [--src artifact/reports_catalog.html] [--out docs/index.html]
        [--map docs/demo_map.local.json] [--drop-icon "Report name" ...]

artifact/build.py embeds a snapshot of the real account (account locator, user names, emails,
every role, database and report names). This rewrites those values to neutral demo names,
drops icons you name, trims the role list to roles the catalog references, and fails if any
string from the replacement map is still present. The UI, structure and counts are unchanged.

The replacement map is a JSON list of [real, demo] pairs, longest first, e.g.
    [["alice@corp.com", "data.steward@example.com"], ["MYORG-MYACCOUNT", "DEMOORG-DEMO_ACCOUNT"],
     ["ALICE", "DEMO_USER"], ["ACME_CUSTOMER_DB", "RETAIL_DEMO"]]
Keep it in docs/demo_map.local.json (git-ignored): it lists the real names, so it must not be
published. Build it from the account locator, user names, emails and any customer-named
databases or reports visible in the page.
"""
import argparse, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

DEFAULT_MAP_FILE = os.path.join(HERE, 'demo_map.local.json')
# Hosts allowed to remain (set with --allow), e.g. the public GitHub Pages host of this repo.
ALLOW = []
DATA_RE = re.compile(r'(<script type="application/json" id="catalog-data">)(.*?)(</script>)', re.S)


def safe_json(obj):  # same escaping as artifact/build.py
    return json.dumps(obj, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/') \
        .replace('\u2028', '\\u2028').replace('\u2029', '\\u2029')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--src', default=os.path.join(ROOT, 'artifact', 'reports_catalog.html'))
    ap.add_argument('--out', default=os.path.join(HERE, 'index.html'))
    ap.add_argument('--map', default=DEFAULT_MAP_FILE, help='JSON list of [real, demo] pairs')
    ap.add_argument('--allow', action='append', default=[],
                    help='substring that may remain (e.g. your public Pages host)')
    ap.add_argument('--drop-icon', action='append', default=[],
                    help='display name of a report whose icon must not be published')
    a = ap.parse_args()

    if not os.path.exists(a.map):
        sys.exit(f'replacement map not found: {a.map} (see the docstring for its format)')
    pairs = [tuple(p) for p in json.load(open(a.map))]
    ALLOW.extend(a.allow)
    html = open(a.src, encoding='utf-8').read()
    for i, keep in enumerate(ALLOW):
        html = html.replace(keep, f'\x00ALLOW{i}\x00')
    for old, new in pairs:
        html = html.replace(old, new)
    for i, keep in enumerate(ALLOW):
        html = html.replace(f'\x00ALLOW{i}\x00', keep)

    m = DATA_RE.search(html)
    cat = json.loads(m.group(2).replace('<\\/', '</'))
    for r in cat['reports']:
        if (r.get('display_name') or r.get('name')) in a.drop_icon:
            r['icon'] = None
    # Keep only roles the catalog actually references (owners, grants, contacts...).
    roles = cat.get('roles') or []
    body = json.dumps({k: v for k, v in cat.items() if k != 'roles'})
    cat['roles'] = [x for x in roles if f'"{x}"' in body]
    html = html[:m.start(2)] + safe_json(cat) + html[m.end(2):]

    low = html.lower()
    for i, keep in enumerate(ALLOW):
        low = low.replace(keep.lower(), '')
    leaks = sorted({old for old, _ in pairs if old.lower() in low})
    if leaks:
        sys.exit('still present after sanitizing: ' + ', '.join(leaks))
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    open(a.out, 'w', encoding='utf-8').write(html)
    print(f'wrote {a.out}: {len(cat["reports"])} reports, roles {len(roles)} -> {len(cat["roles"])}, '
          f'icons dropped for {a.drop_icon}')


if __name__ == '__main__':
    main()
