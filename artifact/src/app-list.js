/* Reports Catalog - part 1: core state, helpers, list view */
(function () {
  'use strict';
  const RC = window.RC = window.RC || {};
  const DATA = JSON.parse(document.getElementById('catalog-data').textContent);
  RC.DATA = DATA;
  RC.byId = {};
  DATA.reports.forEach(function (r) {
    // Dashboard / HTML status = SHOW ARTIFACTS.discoverable (also derived here so older snapshots render the same)
    const d = r.metadata && r.metadata.Discoverable;
    if ((r.type === 'DASHBOARD' || r.type === 'HTML') && d && d.value != null) {
      r.status = String(d.value).toLowerCase() === 'true' ? 'DISCOVERABLE' : 'NOT DISCOVERABLE';
    }
    RC.byId[r.id] = r;
  });

  // ---- storage: localStorage when allowed (local / SAR), in-memory in the artifact sandbox
  const mem = {};
  RC.store = {
    get: function (k, d) {
      try { const v = window.localStorage.getItem('rc:' + k); return v == null ? d : JSON.parse(v); }
      catch (e) { return k in mem ? mem[k] : d; }
    },
    set: function (k, v) {
      try { window.localStorage.setItem('rc:' + k, JSON.stringify(v)); } catch (e) { mem[k] = v; }
    }
  };
  RC.persistent = (function () { try { localStorage.setItem('rc:t', '1'); return true; } catch (e) { return false; } })();

  RC.TYPES = { SAR: 'SAR', STREAMLIT: 'Streamlit', DASHBOARD: 'Dashboard', HTML: 'HTML' };
  RC.esc = function (s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  };
  RC.el = function (html) { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstChild; };
  RC.parse = function (s) {
    if (!s) return null;
    // Snowflake: 2026-12-16 10:04:24.821 -0800  ->  2026-12-16T10:04:24.821-08:00
    const m = /^(\d{4}-\d\d-\d\d)[ T](\d\d:\d\d(?::\d\d(?:\.\d+)?)?)\s*(Z|[+-]\d\d:?\d\d)?$/.exec(String(s).trim());
    let d = m ? new Date(m[1] + 'T' + m[2] + (m[3] ? (m[3] === 'Z' ? 'Z' : m[3].slice(0, 3) + ':' + m[3].slice(-2)) : '')) : new Date(s);
    return isNaN(d) ? null : d;
  };
  RC.fmtDate = function (s) {
    if (!s) return '—';
    const d = RC.parse(s);
    return !d ? String(s) : d.toLocaleString(undefined, { year: 'numeric', month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
  };
  RC.ago = function (s) {
    if (!s) return '—';
    const d = RC.parse(s); if (!d) return String(s);
    const sec = (Date.now() - d) / 1000, m = sec / 60, h = m / 60, dy = h / 24, mo = dy / 30, y = dy / 365;
    if (sec < 60) return 'just now'; if (m < 60) return Math.round(m) + ' min ago';
    if (h < 24) return Math.round(h) + ' hours ago'; if (dy < 31) return Math.round(dy) + ' days ago';
    if (mo < 12) return Math.round(mo) + ' months ago'; return Math.round(y) + ' years ago';
  };
  // Report icon: the report's own icon from Snowflake (SAR icon file / Streamlit page_icon) or a curated one,
  // falling back to coloured initials. Images render through <img> (data URI), so SVG scripts never execute.
  RC.iconHtml = function (r, size) {
    const st = size ? ' style="width:' + size + 'px;height:' + size + 'px;flex-basis:' + size + 'px;font-size:' + Math.round(size / 3) + 'px"' : '';
    const ic = r.icon || null;
    const tip = ic ? ' title="Icon source: ' + RC.esc(ic.source) + '"' : '';
    if (ic && ic.kind === 'DATA_URI' && /^data:image\/(svg\+xml|png|jpeg|webp|gif);base64,[A-Za-z0-9+/=]+$/.test(ic.value)) {
      return '<div class="icon icon-img i-' + r.type + '"' + st + tip + '><img alt="" src="' + ic.value + '"></div>';
    }
    if (ic && ic.kind === 'EMOJI') {
      return '<div class="icon icon-emoji i-' + r.type + '"' + st + tip + '>' + RC.esc(ic.value) + '</div>';
    }
    return '<div class="icon i-' + r.type + '"' + st + '>' + RC.esc(RC.initials(r.display_name)) + '</div>';
  };
  // Snowsight-style object icons (16px line icons, currentColor). Table and view share one icon, as in Snowsight.
  (function () {
    const svg = function (body) {
      return '<svg class="obj-ic" viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.2" ' +
        'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + body + '</svg>';
    };
    const table = svg('<rect x="2" y="2.5" width="12" height="11" rx="1.5"/><path d="M2 6h12M6 6v7.5"/>');
    const semantic = svg('<path d="M3 4.2 7 2.5v11L3 11.8z"/><path d="M9 2.5l4 1.7v7.6l-4 1.7z" fill="currentColor" fill-opacity=".35"/><path d="M7 5.5 9 6.3M7 9.7 9 10.5"/>');
    const agent = svg('<circle cx="8" cy="8" r="6"/><rect x="5" y="5.6" width="6" height="4.2" rx="1.2"/><path d="M6.8 7.6h.01M9.2 7.6h.01M5.2 12.4c.8-1 1.8-1.5 2.8-1.5s2 .5 2.8 1.5"/>');
    const stage = svg('<path d="M2 4.5A1.5 1.5 0 0 1 3.5 3h2.8l1.4 1.6h4.8A1.5 1.5 0 0 1 14 6.1v5.4A1.5 1.5 0 0 1 12.5 13h-9A1.5 1.5 0 0 1 2 11.5z"/>');
    const database = svg('<ellipse cx="8" cy="3.8" rx="5" ry="1.8"/><path d="M3 3.8v8.4c0 1 2.2 1.8 5 1.8s5-.8 5-1.8V3.8M3 8c0 1 2.2 1.8 5 1.8S13 9 13 8"/>');
    const schema = svg('<path d="M8 2 14 5 8 8 2 5z"/><path d="M2 8l6 3 6-3M2 11l6 3 6-3"/>');
    RC.ICONS = {
      TABLE: table, VIEW: table, 'MATERIALIZED VIEW': table, 'DYNAMIC TABLE': table, 'EVENT TABLE': table,
      'EXTERNAL TABLE': table, 'ICEBERG TABLE': table,
      'SEMANTIC VIEW': semantic, SEMANTIC_VIEW: semantic, AGENT: agent, 'CORTEX AGENT': agent,
      STAGE: stage, DATABASE: database, SCHEMA: schema
    };
    RC.objIcon = function (domain) { return RC.ICONS[String(domain || '').toUpperCase().replace(/_/g, ' ')] || RC.ICONS[String(domain || '').toUpperCase()] || table; };
  })();
  RC.initials = function (name) {
    const w = String(name || '?').replace(/[^A-Za-z0-9 _-]/g, ' ').split(/[\s_-]+/).filter(Boolean);
    return ((w[0] || '?')[0] + ((w[1] || '')[0] || '')).toUpperCase();
  };
  RC.toast = function (msg) {
    const t = document.getElementById('toast'); t.textContent = msg; t.classList.add('show');
    clearTimeout(RC._tt); RC._tt = setTimeout(function () { t.classList.remove('show'); }, 2600);
  };

  // ---- annotations: Snowflake values overlaid by local edits (until exported / saved)
  RC.edits = RC.store.get('edits', {});
  RC.ann = function (r) {
    const e = RC.edits[r.id] || {};
    const c = r.contacts || {};
    function pick(k, v) { return Object.prototype.hasOwnProperty.call(e, k) ? e[k] : v; }
    return {
      summary: pick('summary', r.summary), description: pick('description', r.description),
      steward_role: pick('steward_role', (c.steward || {}).role), steward_contact: pick('steward_contact', (c.steward || {}).contact),
      support_role: pick('support_role', (c.support || {}).role), support_contact: pick('support_contact', (c.support || {}).contact),
      approver_role: pick('approver_role', (c.approver || {}).role), approver_contact: pick('approver_contact', (c.approver || {}).contact),
      ai: e.__edited ? false : r.ai_generated, edited: !!e.__edited
    };
  };
  RC.saveEdit = function (id, patch) {
    // keep only fields that actually differ from what Snowflake (plus earlier edits) has
    const cur = RC.ann(RC.byId[id]);
    const diff = {};
    Object.keys(patch).forEach(function (k) {
      const a = cur[k] == null ? '' : String(cur[k]), b = patch[k] == null ? '' : String(patch[k]);
      if (a !== b) diff[k] = patch[k] === '' ? null : patch[k];
    });
    if (!Object.keys(diff).length) return false;
    RC.edits[id] = Object.assign({}, RC.edits[id] || {}, diff, { __edited: true, __at: new Date().toISOString() });
    RC.store.set('edits', RC.edits);
    if (RC.onEditsChanged) RC.onEditsChanged();
    return true;
  };

  // ---- pins
  RC.pins = RC.store.get('pins', []);
  RC.isPinned = function (id) { return RC.pins.indexOf(id) >= 0; };
  RC.togglePin = function (id) {
    if (RC.isPinned(id)) RC.pins = RC.pins.filter(function (x) { return x !== id; }); else RC.pins.push(id);
    RC.store.set('pins', RC.pins);
  };

  // ---- list view
  const state = { q: '', type: 'ALL', owner: 'ALL' };
  RC.listState = state;

  function matches(r) {
    if (state.type !== 'ALL' && r.type !== state.type) return false;
    if (state.owner !== 'ALL' && r.owner_role !== state.owner) return false;
    if (!state.q) return true;
    const a = RC.ann(r);
    const hay = [r.display_name, r.name, r.fqn, r.owner_role, r.created_by, RC.TYPES[r.type], a.summary, a.description,
      r.native_description, a.steward_role, a.steward_contact, a.support_role, a.support_contact, a.approver_role, a.approver_contact]
      .concat((r.sources || []).map(function (s) { return s.object; }))
      .concat((r.lineage || []).map(function (e) { return e.source; }))
      .concat((r.native_contacts || []).map(function (c) { return c.contact; })).join(' ').toLowerCase();
    return state.q.toLowerCase().split(/\s+/).filter(Boolean).every(function (t) { return hay.indexOf(t) >= 0; });
  }
  RC.sorted = function () {
    return DATA.reports.slice().sort(function (a, b) {
      return String(a.display_name).localeCompare(String(b.display_name), undefined, { sensitivity: 'base' });
    });
  };

  function ribbon(r) {
    const a = RC.ann(r);
    return '<tr class="ribbon' + (RC.canOpen && RC.canOpen(r) === false ? ' locked' : '') + '" data-id="' + RC.esc(r.id) + '" tabindex="0" id="report-row-' + RC.esc(r.id.replace(/[^A-Za-z0-9]/g, '-').toLowerCase()) + '">' +
      '<td><div class="rname">' + RC.iconHtml(r) +
      '<div class="ttl">' + RC.esc(r.display_name) + (RC.edits[r.id] ? '<span class="pending" title="Edited locally - export to save to Snowflake">edited</span>' : '') + '<span class="badge b-' + r.type + ' badge-inline">' + RC.TYPES[r.type] + '</span><small>' + RC.esc(a.summary || r.native_description || r.fqn || '') + '</small></div></div></td>' +
      '<td class="col-type"><span class="badge b-' + r.type + '">' + RC.TYPES[r.type] + '</span></td>' +
      '<td class="col-owner">' + RC.esc(r.owner_role || '—') + (RC.canOpen && RC.canOpen(r) === false ? ' <span class="noaccess" title="' + RC.esc(RC.viewer()) + ' has no role with access to this report">&#128274; No access</span>' : '') + '</td>' +
      '<td class="muted col-mod" title="' + RC.esc(r.updated_on ? 'Last change recorded in Snowflake metadata' : 'No modification timestamp exposed by Snowflake metadata for this report') + '">' + RC.esc(r.updated_on ? RC.ago(r.updated_on) : '—') + '</td>' +
      '<td style="text-align:right"><button type="button" class="pin' + (RC.isPinned(r.id) ? ' on' : '') + '" data-pin="' +
      RC.esc(r.id) + '" aria-label="Pin report" title="' + (RC.isPinned(r.id) ? 'Unpin' : 'Pin to top') + '">&#9733;</button></td></tr>';
  }

  function widget(r) {
    const a = RC.ann(r);
    return '<div class="widget" data-id="' + RC.esc(r.id) + '" tabindex="0">' +
      '<button type="button" class="pin on" data-pin="' + RC.esc(r.id) + '" aria-label="Unpin" title="Unpin">&#9733;</button>' +
      '<div style="display:flex;gap:10px;align-items:center">' + RC.iconHtml(r) + '<span class="badge b-' + r.type + '">' + RC.TYPES[r.type] + '</span></div>' +
      '<div class="t">' + RC.esc(r.display_name) + '</div><div class="s">' + RC.esc(a.summary || '') + '</div>' +
      '<div class="o">' + RC.esc(r.owner_role || '') + '</div></div>';
  }

  RC.renderList = function () {
    const root = document.getElementById('view');
    const all = RC.sorted();
    const rows = all.filter(matches);
    const owners = Array.from(new Set(all.map(function (r) { return r.owner_role; }).filter(Boolean))).sort();
    const counts = { ALL: all.length };
    all.forEach(function (r) { counts[r.type] = (counts[r.type] || 0) + 1; });
    // pinned widgets keep the order in which they were pinned
    const pinned = RC.pins.map(function (id) { return RC.byId[id]; }).filter(Boolean);
    const lr = DATA.last_refresh || {};

    root.innerHTML =
      '<section id="reports-list">' +
      '<div class="head"><div><h1>Reports</h1><div class="sub">Horizon Catalog</div>' +
      '<p class="desc">Every Snowflake-native report in this account - Snowflake App Runtime apps, Streamlit apps, Dashboards and HTML reports - with metadata, owners, contacts and data lineage.</p></div></div>' +
      '<div class="tabs" role="tablist">' + ['ALL', 'SAR', 'STREAMLIT', 'DASHBOARD', 'HTML'].map(function (t) {
        return '<div class="tab' + (state.type === t ? ' active' : '') + '" data-type="' + t + '" role="tab" tabindex="0">' +
          (t === 'ALL' ? 'All reports' : RC.TYPES[t]) + ' <span class="count">' + (counts[t] || 0) + '</span></div>';
      }).join('') + '</div>' +
      '<div class="toolbar"><label class="search"><span class="dim">&#128269;</span><input id="q" type="search" placeholder="Search by name, description, owner, contact or data source" value="' +
      RC.esc(state.q) + '" aria-label="Search reports"></label>' +
      '<label class="chip">Owned by <select id="owner" style="background:transparent;color:var(--text);border:0;font:inherit">' +
      '<option value="ALL">All</option>' + owners.map(function (o) {
        return '<option value="' + RC.esc(o) + '"' + (state.owner === o ? ' selected' : '') + '>' + RC.esc(o) + '</option>';
      }).join('') + '</select></label>' +
      '<span class="chip">Sort by <b>Name (A-Z)</b></span></div>' +
      (RC.pendingCount && RC.pendingCount() && !RC.DATA.live ? '<div class="card" id="unsaved-banner" style="border-color:#6b5420;padding:10px 14px;margin:0 0 6px"><span class="warnline" style="font-size:13px">' +
        RC.pendingCount() + ' report(s) have edits that are not yet saved to Snowflake' + (RC.persistent ? ' (kept in this browser).' : ' (kept only for this session).') +
        '</span> <button type="button" class="btn sm" id="banner-export">Save to Snowflake</button></div>' : '') +
      '<div class="section-title" id="pinned-reports">Pinned</div>' +
      (pinned.length ? '<div class="widgets">' + pinned.map(widget).join('') + '</div>'
        : '<div class="empty">Pin a report with &#9733; to keep it here for quick access.</div>') +
      '<div class="section-title" id="all-reports">' + (state.q || state.type !== 'ALL' || state.owner !== 'ALL' ? 'Results (' + rows.length + ')' : 'All Reports') + '</div>' +
      '<div style="overflow-x:auto"><table class="table" id="reports-table"><thead><tr><th>TITLE &#8593;</th><th class="col-type">TYPE</th><th class="col-owner">OWNER ROLE</th><th class="col-mod">LAST MODIFIED</th><th></th></tr></thead><tbody>' +
      (rows.length ? rows.map(ribbon).join('') : '<tr><td colspan="5" class="muted" style="padding:24px">No reports match your search.</td></tr>') +
      '</tbody></table></div></section>';

    const q = document.getElementById('q');
    q.addEventListener('input', function () {
      clearTimeout(RC._qt);
      RC._qt = setTimeout(function () {
        state.q = q.value; const pos = q.selectionStart; RC.renderList();
        const n = document.getElementById('q'); n.focus(); n.setSelectionRange(pos, pos);
      }, 150);
    });
    const be = document.getElementById('banner-export');
    if (be) be.addEventListener('click', function () { RC.openExport(); });
    document.getElementById('owner').addEventListener('change', function (e) { state.owner = e.target.value; RC.renderList(); });
    root.querySelectorAll('.tab').forEach(function (t) {
      function go() { state.type = t.dataset.type; RC.renderList(); }
      t.addEventListener('click', go);
      t.addEventListener('keydown', function (e) { if (e.key === 'Enter') go(); });
    });
    root.querySelectorAll('[data-pin]').forEach(function (b) {
      b.addEventListener('click', function (e) {
        e.stopPropagation(); RC.togglePin(b.dataset.pin);
        RC.toast(RC.isPinned(b.dataset.pin) ? 'Pinned to top' : 'Unpinned'); RC.renderList();
      });
    });
    root.querySelectorAll('.ribbon,.widget').forEach(function (row) {
      row.addEventListener('click', function () { RC.go(row.dataset.id); });
      row.addEventListener('keydown', function (e) { if (e.key === 'Enter') RC.go(row.dataset.id); });
    });
  };

  // ---- routing (hash based, so the back button works)
  RC.go = function (id) { if (id) location.hash = '#report=' + encodeURIComponent(id); else location.hash = ''; };
  RC.route = function () {
    const m = /^#report=([^&]+)(?:&tab=(overview|lineage|access|history))?$/.exec(location.hash);
    const r = m && RC.byId[decodeURIComponent(m[1])];
    if (r && m[2]) RC.detailTab = m[2];
    window.scrollTo(0, 0);
    if (r) RC.renderDetail(r); else RC.renderList();
  };
  window.addEventListener('hashchange', RC.route);
  document.addEventListener('DOMContentLoaded', RC.route);
})();
