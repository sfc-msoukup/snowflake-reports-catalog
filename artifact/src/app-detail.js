/* Reports Catalog - part 2: report detail / metadata overview */
(function () {
  'use strict';
  const RC = window.RC;
  const E = function (s) { return RC.esc(s); };

  // Field order per report type (only fields present in Snowflake metadata are shown)
  const RELEASE_FIELDS = {
    SAR: ['Status', 'Version', 'Version alias', 'Package', 'Artifact repository', 'Package created', 'Package last updated',
      'Created', 'Created by', 'Last resumed', 'Last suspended', 'Is upgrading'],
    STREAMLIT: ['Status', 'Live version', 'Live version created', 'Default version', 'Versions', 'Git commit', 'Created',
      'Last updated (Snowsight)', 'Last updated by'],
    DASHBOARD: ['Created', 'Last updated', 'Creator', 'Published', 'Published to', 'Discoverable', 'Accessible by link'],
    HTML: ['Created', 'Last updated', 'Creator', 'Published', 'Published to', 'Discoverable', 'Accessible by link']
  };
  const RUNTIME_FIELDS = {
    SAR: ['Name', 'Database', 'Schema', 'Compute resource', 'Compute pool', 'Query warehouse', 'Auto resume',
      'Auto suspend (secs)', 'Instances (min / max / current)', 'Execute as role', 'Service user', 'URL', 'URL prefix',
      'Privatelink URL', 'External access integrations', 'Owner role type'],
    STREAMLIT: ['Name', 'Title', 'Database', 'Schema', 'Runtime', 'Runtime (derived)', 'App warehouse', 'Compute pool', 'Source location',
      'Main file', 'Live version location', 'Default packages', 'User packages', 'Import URLs',
      'External access integrations', 'Idle auto-shutdown (secs)', 'Artifact repositories', 'URL ID',
      'Owner role type', 'Metadata visibility'],
    DASHBOARD: ['Title', 'Artifact ID', 'Artifact type'],
    HTML: ['Title', 'Artifact ID', 'Artifact type']
  };

  const STATUS_SRC = { SAR: 'SHOW APPLICATION SERVICES.status', STREAMLIT: 'SHOW VERSIONS IN STREAMLIT.is_live',
    DASHBOARD: 'SHOW ARTIFACTS.discoverable', HTML: 'SHOW ARTIFACTS.discoverable' };
  function statusRow(r) {
    return '<div class="k">Status</div><div class="v">' + (r.status ? '<span class="status">' + E(r.status) + '</span>' : '—') +
      '<span class="src">' + E(r.status ? STATUS_SRC[r.type] : 'Not exposed by Snowflake metadata for this ' + RC.TYPES[r.type]) + '</span></div>';
  }
  function kvRows(r, fields) {
    const m = r.metadata || {};
    return fields.filter(function (f) { return m[f] && m[f].value !== null && m[f].value !== '' && m[f].value !== '[]'; })
      .map(function (f) {
        let v = m[f].value;
        if (/created|updated|resumed|suspended|^last/i.test(f) && /^\d{4}-\d\d-\d\d[ T]\d/.test(String(v))) v = RC.fmtDate(v);
        const isUrl = /^https?:\/\//.test(String(v)) || (f === 'URL' && v);
        const shown = isUrl ? '<a href="' + E(/^http/.test(v) ? v : 'https://' + v) + '">' + E(v) + '</a>' : E(v);
        if (f === 'Service user') {
          // the binding is derived (Snowflake records none) - explain the logic in a tooltip
          return '<div class="k">Service user</div><div class="v">' + shown +
            ' <button type="button" class="info-tip" data-tip="' + E(m[f].source) + '" aria-label="How this was determined" aria-expanded="false">&#9432;</button>' +
            '<span class="src">' + (/^Matched/.test(m[f].source) ? 'three-signal match: creation time + execute role + query warehouse' : E(m[f].source)) + '</span></div>';
        }
        return '<div class="k">' + E(f) + '</div><div class="v">' + shown + '<span class="src">' + E(m[f].source) + '</span></div>';
      }).join('');
  }

  // ---- click-to-open info popovers (e.g. Service user match logic)
  document.addEventListener('click', function (e) {
    const btn = e.target.closest && e.target.closest('.info-tip');
    const open = document.querySelector('.tip-pop');
    if (open && (!btn || open.previousElementSibling !== btn)) {
      if (open.contains(e.target)) return;   // clicks inside the panel keep it open (text selection)
      open.previousElementSibling.setAttribute('aria-expanded', 'false'); open.remove();
    }
    if (!btn) return;
    if (btn.nextElementSibling && btn.nextElementSibling.classList.contains('tip-pop')) {
      btn.setAttribute('aria-expanded', 'false'); btn.nextElementSibling.remove(); return;
    }
    const pop = document.createElement('div');
    pop.className = 'tip-pop'; pop.setAttribute('role', 'dialog');
    pop.innerHTML = '<div class="tip-h">How this was determined</div>' + E(btn.dataset.tip);
    btn.after(pop); btn.setAttribute('aria-expanded', 'true');
  });
  document.addEventListener('keydown', function (e) {
    const open = document.querySelector('.tip-pop');
    if (e.key === 'Escape' && open) { open.previousElementSibling.setAttribute('aria-expanded', 'false'); open.remove(); }
  });

  // ---- Go To Report (RBAC)
  function canOpen(r) {
    const viewer = RC.viewer();
    const acc = (RC.DATA.access || {})[viewer];
    if (!acc) return null;                      // unknown viewer -> cannot evaluate
    return acc.indexOf(r.id) >= 0;
  }
  RC.canOpen = canOpen;
  RC.viewer = function () { return RC.DATA.exported_by || ''; };   // the signed-in user the catalog snapshot was built for

  function goToReport(r) {
    const ok = canOpen(r);
    const contact = RC.ann(r);
    if (ok === true && r.url) { window.open(r.url, '_blank', 'noopener'); return; }
    if (ok === true) {
      RC.modal('<h4>No link available</h4><p class="muted">You have access to this ' + RC.TYPES[r.type] +
        ', but Snowflake metadata did not return a URL for it' + (r.type === 'SAR' ? ' (the service may still be starting or suspended).' : '.') +
        ' Open it from Snowsight, or contact the owner <b>' + E(r.owner_role || '') + '</b>.</p>' +
        '<div style="text-align:right"><button type="button" class="btn primary" data-close>OK</button></div>');
      return;
    }
    const owner = r.owner_role || 'the owner';
    const steward = contact.steward_contact || contact.steward_role;
    RC.modal(
      '<h4><span class="err">&#9888;</span> You don\'t have access to this report</h4>' +
      '<p class="muted">' + (ok === null
        ? 'Access for <b>' + E(RC.viewer() || 'this user') + '</b> could not be evaluated from the catalog snapshot.'
        : '<b>' + E(RC.viewer()) + '</b> has no role that holds ' +
          (r.type === 'SAR' || r.type === 'STREAMLIT' ? 'USAGE or OWNERSHIP' : 'READ, WRITE or OWNERSHIP') + ' on this ' + RC.TYPES[r.type] + '.') +
      '</p><p>Reach out to the owning role <b>' + E(owner) + '</b>' + (steward ? ' or the steward <b>' + E(steward) + '</b>' : '') +
      ' to request access.</p>' +
      (RC.DATA.access_mode === 'session' ? '' : '<p class="dim" style="font-size:12px">Checked for ' + E(RC.viewer()) + ' against the catalog snapshot. Snowflake enforces the real check when the report opens.</p>') +
      '<div class="muted" style="font-size:12px;margin:10px 0">' + (RC.DATA.grants_as_of ? 'Grants evaluated as of ' + E(RC.fmtDate(RC.DATA.grants_as_of)) + '. ' : '') + 'Roles/users with access: ' +
      E(Array.from(new Set((r.grants || []).filter(function (g) {
        return /USAGE|OWNERSHIP|READ|WRITE/.test(g.privilege);
      }).map(function (g) { return g.grantee; }))).join(', ') || owner) + '</div>' +
      '<div style="text-align:right"><button type="button" class="btn primary" data-close>OK</button></div>');
  }

  RC.modal = function (html) {
    const bg = document.getElementById('modal');
    bg.querySelector('.modal').innerHTML = html;
    bg.classList.add('show');
    bg.querySelectorAll('[data-close]').forEach(function (b) { b.addEventListener('click', function () { bg.classList.remove('show'); }); });
  };

  // ---- editable summary / description
  function summaryCard(r) {
    const a = RC.ann(r);
    return '<div class="card" id="report-summary"><h3>Summary &amp; description<span>' +
      (a.ai ? '<span class="ai" title="Generated by AI_COMPLETE from catalog metadata; edit to confirm">&#10022; AI generated</span>' : '') +
      (a.edited ? '<span class="ai" style="color:var(--amber);border-color:#6b5420">Edited - not yet saved to Snowflake</span>' : '') +
      ' <button type="button" class="btn sm" id="edit-summary">Edit</button></span></h3>' +
      '<div id="summary-view"><p style="margin:0 0 8px;font-weight:500">' + E(a.summary || 'No summary yet.') + '</p>' +
      '<p class="muted" style="margin:0">' + E(a.description || '') + '</p>' +
      (r.native_description && r.native_description !== a.summary ? '<p class="dim" style="font-size:12px;margin:10px 0 0">Snowflake description: ' + E(r.native_description) + '</p>' : '') +
      '</div><div id="summary-edit" hidden>' +
      '<label class="muted" style="font-size:12px">Summary</label><textarea id="f-summary" rows="2" maxlength="300">' + E(a.summary || '') + '</textarea>' +
      '<label class="muted" style="font-size:12px;display:block;margin-top:8px">Description</label><textarea id="f-description" rows="5">' + E(a.description || '') + '</textarea>' +
      '<div style="margin-top:10px;display:flex;gap:8px;justify-content:flex-end"><button type="button" class="btn sm" id="cancel-summary">Cancel</button>' +
      '<button type="button" class="btn sm primary" id="save-summary">Save</button></div></div></div>';
  }

  const PURPOSE = { steward: 'STEWARD', support: 'SUPPORT', approver: 'ACCESS_APPROVAL' };
  function methodOf(c) { return c ? (c.email || c.url || c.users || '') : ''; }

  // Effective contact per purpose: catalog assignment wins, else the native Horizon contact
  // inherited from the report's schema / database (SNOWFLAKE.CORE.GET_CONTACTS).
  RC.effContacts = function (r) {
    const a = RC.ann(r), out = {};
    ['steward', 'support', 'approver'].forEach(function (k) {
      const nat = (r.native_contacts || []).filter(function (c) { return c.purpose === PURPOSE[k]; })[0];
      if (a[k + '_role'] || a[k + '_contact']) out[k] = { name: a[k + '_role'], who: a[k + '_contact'], src: 'Assigned in Reports Catalog' };
      else if (nat) out[k] = { name: nat.contact ? nat.contact.split('.').pop() : null, who: methodOf(nat), src: 'Horizon contact of the containing ' + nat.level.toLowerCase() + ' ' + nat.inherited_from };
      else out[k] = null;
    });
    return out;
  };

  function contactsCard(r) {
    const eff = RC.effContacts(r), a = RC.ann(r);
    const dir = RC.DATA.contact_directory || [];
    function link(who) {
      if (!who) return '';
      const href = /^https?:\/\//.test(who) ? who : (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(who) ? 'mailto:' + who : null);
      return href ? '<a href="' + E(href) + '">' + E(who) + '</a>' : E(who);
    }
    function row(label, c) {
      return '<div class="contact"><div class="muted" style="font-size:12px">' + label + '</div>' +
        (c ? '<div class="role">' + E(c.name || '—') + '</div><div class="who">' + link(c.who) + '</div><div class="inherit">' + E(c.src) + '</div>'
           : '<div class="dim">Not assigned</div>') + '</div>';
    }
    const opts = '<option value="">— Choose a Snowflake contact —</option>' + dir.map(function (c) {
      return '<option value="' + E(c.contact) + '">' + E(c.name) + ' (' + E(methodOf(c)) + ')</option>';
    }).join('');
    const roles = '<datalist id="dl-names">' + (RC.DATA.roles || []).concat(dir.map(function (c) { return c.name; }))
      .map(function (n) { return '<option value="' + E(n) + '">'; }).join('') + '</datalist>';
    return '<div class="card" id="report-contacts"><h3>Contacts <button type="button" class="btn ghost sm" id="edit-contacts" title="Edit contacts">&#9998;</button></h3>' +
      '<div id="contacts-view">' + row('Steward', eff.steward) + row('Support', eff.support) + row('Approver', eff.approver) + '</div>' +
      '<div id="contacts-edit" style="display:none">' + roles +
      '<p class="muted" style="font-size:12px;margin-top:0">Pick an existing Snowflake contact object or type a contact/role name and a user, email or URL. Leave blank to show the Horizon contact of the containing schema/database. ' +
      'SAR apps, Streamlit apps and artifacts are not contact-assignable objects in Snowflake, so assignments are stored in the Reports Catalog (REPORT_ANNOTATIONS) rather than with ALTER ... SET CONTACT.</p>' +
      ['steward', 'support', 'approver'].map(function (k) {
        const L = k.charAt(0).toUpperCase() + k.slice(1);
        return '<div style="margin-bottom:12px"><div style="font-weight:500;margin-bottom:4px">' + L + '</div>' +
          '<select class="f" data-pick="' + k + '" style="margin-bottom:6px">' + opts + '</select>' +
          '<input class="f" id="f-' + k + '-role" list="dl-names" value="' + E(a[k + '_role'] || '') + '" placeholder="Contact or role name" style="margin-bottom:6px">' +
          '<input class="f" id="f-' + k + '-contact" value="' + E(a[k + '_contact'] || '') + '" placeholder="User, email or URL">' +
          '<div class="warnline" id="w-' + k + '"></div></div>';
      }).join('') +
      '<div style="display:flex;gap:8px;justify-content:flex-end"><button type="button" class="btn sm" id="cancel-contacts">Cancel</button>' +
      '<button type="button" class="btn sm primary" id="save-contacts">Save</button></div></div></div>';
  }

  function sourcesTable(r) {
    const s = (r.sources || []).slice().sort(function (a, b) { return a.object.localeCompare(b.object); });
    if (!s.length) {
      return '<p class="muted">No direct data sources were detected for this report. ' +
        (r.type === 'HTML' ? 'HTML reports are static snapshots; their source queries are not recorded in Snowflake metadata.'
          : 'The report has not queried any table-like object in the lookback window.') +
        ' A steward can curate sources in <code>REPORT_SOURCES_MANUAL</code>; lineage is then expanded automatically on the next refresh.</p>';
    }
    return '<div style="overflow-x:auto"><table class="mini" id="direct-sources"><thead><tr><th>Object</th><th>Type</th><th>Detected by</th><th>Queries</th><th>Last accessed</th></tr></thead><tbody>' +
      s.map(function (x) {
        return '<tr><td>' + RC.objIcon(x.domain) + ' ' + E(x.object) + '</td><td>' + E(x.domain) + '</td><td title="' + E(x.evidence) + '">' + E(String(x.method).replace(/_/g, ' ').toLowerCase()) +
          '<span class="src">' + E(x.evidence) + '</span></td><td>' + E(x.access_count == null ? '—' : x.access_count) + '</td><td>' + E(RC.fmtDate(x.last_accessed)) + '</td></tr>';
      }).join('') + '</tbody></table></div>';
  }

  function accessTable(r) {
    const g = r.grants || [];
    return '<div style="overflow-x:auto"><table class="mini" id="report-grants"><thead><tr><th>Privilege</th><th>Granted to</th><th>Grantee</th><th>Granted on</th></tr></thead><tbody>' +
      (g.length ? g.map(function (x) {
        return '<tr><td>' + E(x.privilege) + '</td><td>' + E(x.grantee_type) + '</td><td>' + E(x.grantee) + '</td><td>' + E(RC.fmtDate(x.granted_on)) + '</td></tr>';
      }).join('') : '<tr><td colspan="4" class="muted">No grants recorded.</td></tr>') + '</tbody></table></div>' +
      '<p class="dim" style="font-size:12px">Source: ' + (r.type === 'DASHBOARD' || r.type === 'HTML' ? 'SYSTEM$SHOW_ARTIFACT_GRANTS' : 'SHOW GRANTS ON ' + (r.type === 'SAR' ? 'APPLICATION SERVICE' : 'STREAMLIT')) + '</p>';
  }

  function historyTable(r) {
    const rel = r.releases || [];
    const releases = rel.filter(function (x) { return x.type === 'RELEASE' || x.type === 'CREATED' || x.type === 'UPDATED'; });
    const config = rel.filter(function (x) { return x.type === 'CONFIG' || x.type === 'GRANT'; });
    const c = (r.changes || []).filter(function (x) { return x.type !== 'MODIFIED' || x.old; });
    const who = function (x) {
      return x.user ? E(x.user) + (x.role ? '<span class="src">as ' + E(x.role) + '</span>' : '') : '<span class="muted">not recorded</span>';
    };
    const SRC = {
      SAR: 'SHOW VERSIONS IN ARTIFACT REPOSITORY, joined to CREATE OR ALTER APPLICATION SERVICE statements in ACCOUNT_USAGE.QUERY_HISTORY (365-day retention).',
      STREAMLIT: 'SHOW VERSIONS IN STREAMLIT, joined to CREATE / ALTER STREAMLIT statements in ACCOUNT_USAGE.QUERY_HISTORY (365-day retention).',
      DASHBOARD: 'SHOW ARTIFACTS created / updated timestamps. Snowflake records no per-version history or DDL for artifacts.',
      HTML: 'SHOW ARTIFACTS created / updated timestamps. Snowflake records no per-version history or DDL for artifacts.'
    };
    const LABEL = { RELEASE: 'Release', CREATED: 'Created', UPDATED: 'Updated' };
    return '<h3 style="font-size:14px;margin-top:0">Release history</h3>' +
      '<div style="overflow-x:auto"><table class="mini" id="release-history"><thead><tr><th>When</th><th>Event</th><th>Version</th><th>By</th><th>Details</th></tr></thead><tbody>' +
      (releases.length ? releases.map(function (x) {
        return '<tr><td>' + E(RC.fmtDate(x.at)) + '</td><td>' + E(LABEL[x.type] || x.type) + '</td><td>' +
          (x.version ? E(x.version) + (x.live ? ' <span class="status ok">LIVE</span>' : '') : '—') + '</td><td>' + who(x) +
          '</td><td class="muted" style="font-size:12px">' + E(x.detail || '') + '<span class="src">' + E(x.source || '') + '</span></td></tr>';
      }).join('') : '<tr><td colspan="5" class="muted">No release records available.</td></tr>') + '</tbody></table></div>' +
      '<p class="dim" style="font-size:12px">Source: ' + E(SRC[r.type]) + '</p>' +

      (r.type === 'SAR' || r.type === 'STREAMLIT' ?
        '<h3 style="margin-top:16px;font-size:14px">Configuration &amp; access changes</h3>' +
        '<div style="overflow-x:auto"><table class="mini" id="config-history"><thead><tr><th>When</th><th>Change</th><th>By</th><th>Statement</th></tr></thead><tbody>' +
        (config.length ? config.map(function (x) {
          return '<tr><td>' + E(RC.fmtDate(x.at)) + '</td><td>' + (x.type === 'GRANT' ? 'Access' : 'Configuration') + '</td><td>' + who(x) +
            '</td><td><code style="font-size:11px;white-space:normal">' + E(x.detail || '') + '</code></td></tr>';
        }).join('') : '<tr><td colspan="4" class="muted">No ALTER, GRANT or REVOKE statements on this ' + E(RC.TYPES[r.type]) + ' in the last 365 days.</td></tr>') +
        '</tbody></table></div>' : '') +

      '<h3 style="margin-top:16px;font-size:14px">Description &amp; contact edits</h3>' +
      '<div style="overflow-x:auto"><table class="mini" id="annotation-history"><thead><tr><th>Changed</th><th>By</th><th>Field</th><th>Old</th><th>New</th></tr></thead><tbody>' +
      ((r.annotation_history || []).length ? r.annotation_history.map(function (x) {
        return '<tr><td>' + E(RC.fmtDate(x.at)) + '</td><td>' + E(x.by) + '</td><td>' + E(x.field) + '</td><td class="muted">' + E(x.old || '—') + '</td><td>' + E(x.new || '—') + '</td></tr>';
      }).join('') : '<tr><td colspan="5" class="muted">No human edits yet' + (RC.ann(r).ai ? ' - summary and description are AI generated.' : '.') + '</td></tr>') + '</tbody></table></div>' +

      '<details style="margin-top:16px"><summary class="dim" style="cursor:pointer;font-size:13px">Catalog observations (' + c.length + ')</summary>' +
      '<p class="dim" style="font-size:12px">Metadata differences the Reports Catalog noticed between its own refreshes (REPORT_CHANGE_LOG). ' +
      '"Observed" is when the catalog saw the change, not when it happened. Catalog first saw this report ' + E(RC.fmtDate(r.first_seen_at)) + '.</p>' +
      '<div style="overflow-x:auto"><table class="mini" id="change-history"><thead><tr><th>Observed</th><th>Change</th><th>Field</th><th>Old</th><th>New</th></tr></thead><tbody>' +
      (c.length ? c.map(function (x) {
        return '<tr><td>' + E(RC.fmtDate(x.at)) + '</td><td>' + E(x.type) + '</td><td>' + E(x.field || '—') + '</td><td class="muted">' + E(x.old || '—') + '</td><td>' + E(x.new || '—') + '</td></tr>';
      }).join('') : '<tr><td colspan="5" class="muted">No changes observed.</td></tr>') + '</tbody></table></div></details>';
  }

  // ---- page
  RC.detailTab = 'overview';
  RC.renderDetail = function (r) {
    const root = document.getElementById('view');
    const tab = RC.detailTab;
    const nSrc = (r.sources || []).length;
    const nUp = new Set((r.lineage || []).map(function (e) { return e.source; })).size;
    root.innerHTML =
      '<section id="report-detail">' +
      '<div class="crumbs"><img class="sf-logo" alt="Snowflake" src="' + RC.LOGO + '"><a href="#" id="crumb-home">Reports</a><span class="sep">&#8250;</span>' +
      '<span>' + RC.TYPES[r.type] + '</span>' + (r.database ? '<span class="sep">&#8250;</span><span>' + E(r.database) + '</span><span class="sep">&#8250;</span><span>' + E(r.schema) + '</span>' : '') +
      '<span class="sep">&#8250;</span><b>' + E(r.name) + '</b></div>' +
      '<div class="head"><div style="display:flex;gap:14px;align-items:center">' + RC.iconHtml(r, 48) +
      '<div><h1>' + E(r.display_name) + ' <span class="badge b-' + r.type + '" style="vertical-align:middle">' + RC.TYPES[r.type] + '</span></h1>' +
      '<div class="muted" style="font-size:13px">' + E(r.fqn) + ' &middot; Owner <b>' + E(r.owner_role || '—') + '</b> &middot; <span class="status">' + E(r.status || '—') + '</span></div></div></div>' +
      '<div style="display:flex;gap:8px"><button type="button" class="btn ghost" id="pin-detail">' + (RC.isPinned(r.id) ? '&#9733; Pinned' : '&#9734; Pin') + '</button>' +
      '<button type="button" class="btn primary" id="back-to-catalog">&#8592; Back To Reports Catalog</button>' +
      '<button type="button" class="btn primary" id="go-to-report">Go To Report &#8599;</button></div></div>' +
      '<div class="tabs" role="tablist">' + [['overview', 'Overview'], ['lineage', 'Lineage <span class="count">' + nUp + '</span>'], ['access', 'Access'], ['history', 'History']].map(function (t) {
        return '<div class="tab' + (tab === t[0] ? ' active' : '') + '" data-tab="' + t[0] + '" role="tab" tabindex="0">' + t[1] + '</div>';
      }).join('') + '</div>' +
      '<div class="detail' + (tab === 'lineage' ? ' full' : '') + '"><div class="main" id="detail-main"></div><aside class="side" id="detail-side"' + (tab === 'lineage' ? ' hidden' : '') + '></aside></div></section>';

    const main = document.getElementById('detail-main');
    if (tab === 'overview') {
      main.innerHTML = summaryCard(r) +
        '<div class="card" id="release-metadata"><h3>Release &amp; versions</h3><div class="kv">' + statusRow(r) + (kvRows(r, RELEASE_FIELDS[r.type].filter(function (f) { return f !== 'Status'; })) || '') + '</div>' +
        (r.metadata && r.metadata['Execution model'] ? '<p class="dim" style="font-size:12px;margin:10px 0 0">' + E(r.metadata['Execution model'].value) + ' <span class="src" style="display:inline">(' + E(r.metadata['Execution model'].source) + ')</span></p>' : '') + '</div>' +
        '<div class="card" id="data-sources"><h3>Direct data sources <span class="muted" style="font-weight:400;font-size:12px">' + nSrc + ' objects &middot; ' + nUp + ' upstream objects in lineage <a href="#" id="see-lineage">View lineage &#8250;</a></span></h3>' + sourcesTable(r) +
        ((RC.manualSources && RC.manualSources[r.id] || []).length ? '<p class="warnline">Pending curated sources (not yet in Snowflake): ' + E(RC.manualSources[r.id].join(', ')) + '</p>' : '') +
        '<div style="display:flex;gap:8px;margin-top:10px"><input class="f" id="f-source" placeholder="Add a curated source: DATABASE.SCHEMA.OBJECT" aria-label="Curated source">' +
        '<button type="button" class="btn sm" id="add-source">Add source</button></div>' +
        '<p class="dim" style="font-size:11px;margin:6px 0 0">Curated sources go to REPORT_SOURCES_MANUAL; the next refresh expands their upstream lineage with GET_LINEAGE.</p></div>';
    } else if (tab === 'lineage') {
      main.innerHTML = '<div id="report-lineage"></div>';
      RC.renderLineage(r, document.getElementById('report-lineage'));
    } else if (tab === 'access') {
      main.innerHTML = '<div class="card" id="report-access"><h3>Access</h3>' + accessTable(r) +
        '<p class="muted" style="font-size:12px">' + E(RC.DATA.access_note || '') + (RC.DATA.grants_as_of ? ' Grants evaluated as of ' + E(RC.fmtDate(RC.DATA.grants_as_of)) + '.' : '') + ' ' +
        (RC.DATA.access_mode === 'session' ? 'Go To Report checks the signed-in user.' :
         'Go To Report checks access for ' + (RC.viewer() ? E(RC.viewer()) + ' (the user this snapshot was built for)' : 'the user this snapshot was built for') + '; Snowflake still enforces access when the report opens.') + '</p></div>';
    } else {
      main.innerHTML = '<div class="card" id="report-history"><h3>History</h3>' + historyTable(r) + '</div>';
    }
    document.getElementById('detail-side').innerHTML =
      '<div class="card" id="report-details"><h3>' + RC.TYPES[r.type] + ' details</h3><div class="kv">' +
      '<div class="k">' + (r.owner_role_type === 'APPLICATION' ? 'Owner (native app)' : 'Owner role') + '</div><div class="v"><b>' + E(r.owner_role || '—') + '</b><span class="src">' + (r.type === 'SAR' || r.type === 'STREAMLIT' ? 'SHOW ' + (r.type === 'SAR' ? 'APPLICATION SERVICES' : 'STREAMLITS') + '.owner' : 'SHOW ARTIFACTS.owner_role_name') + '</span></div>' +
      kvRows(r, RUNTIME_FIELDS[r.type]) + '</div></div>' + contactsCard(r);

    wire(r);
  };

  function wire(r) {
    document.getElementById('crumb-home').addEventListener('click', function (e) { e.preventDefault(); RC.detailTab = 'overview'; RC.go(null); });
    document.getElementById('back-to-catalog').addEventListener('click', function () { RC.detailTab = 'overview'; RC.go(null); });
    document.getElementById('go-to-report').addEventListener('click', function () { goToReport(r); });
    document.getElementById('pin-detail').addEventListener('click', function () { RC.togglePin(r.id); RC.renderDetail(r); });
    document.querySelectorAll('[data-tab]').forEach(function (t) {
      function go() { RC.detailTab = t.dataset.tab; RC.renderDetail(r); }
      t.addEventListener('click', go); t.addEventListener('keydown', function (e) { if (e.key === 'Enter') go(); });
    });
    const see = document.getElementById('see-lineage');
    if (see) see.addEventListener('click', function (e) { e.preventDefault(); RC.detailTab = 'lineage'; RC.renderDetail(r); });
    const es = document.getElementById('edit-summary');
    if (es) {
      const v = document.getElementById('summary-view'), ed = document.getElementById('summary-edit');
      es.addEventListener('click', function () { v.hidden = true; ed.hidden = false; document.getElementById('f-summary').focus(); });
      document.getElementById('cancel-summary').addEventListener('click', function () { v.hidden = false; ed.hidden = true; });
      document.getElementById('save-summary').addEventListener('click', function () {
        const changed = RC.saveEdit(r.id, { summary: document.getElementById('f-summary').value.trim(), description: document.getElementById('f-description').value.trim() });
        if (changed) RC.afterSave(r); else { v.hidden = false; ed.hidden = true; RC.toast('No changes.'); }
      });
    }
    const cv = document.getElementById('contacts-view'), ce = document.getElementById('contacts-edit');
    document.getElementById('edit-contacts').addEventListener('click', function () { cv.style.display = 'none'; ce.style.display = 'block'; });
    document.getElementById('cancel-contacts').addEventListener('click', function () { cv.style.display = ''; ce.style.display = 'none'; });
    const dir = RC.DATA.contact_directory || [];
    const known = {}; (RC.DATA.roles || []).concat(dir.map(function (c) { return c.name; })).forEach(function (n) { known[String(n).toUpperCase()] = 1; });
    ce.querySelectorAll('[data-pick]').forEach(function (sel) {
      sel.addEventListener('change', function () {
        const c = dir.filter(function (x) { return x.contact === sel.value; })[0]; if (!c) return;
        document.getElementById('f-' + sel.dataset.pick + '-role').value = c.name;
        document.getElementById('f-' + sel.dataset.pick + '-contact').value = c.email || c.url || c.users || '';
      });
    });
    ['steward', 'support', 'approver'].forEach(function (k) {
      const inp = document.getElementById('f-' + k + '-role');
      function check() {
        const v = inp.value.trim().toUpperCase();
        document.getElementById('w-' + k).textContent = v && !known[v] ? 'Not a role or contact in this account - saved as free text.' : '';
      }
      inp.addEventListener('input', check); check();
    });
    document.getElementById('save-contacts').addEventListener('click', function () {
      const p = {};
      ['steward', 'support', 'approver'].forEach(function (k) {
        p[k + '_role'] = document.getElementById('f-' + k + '-role').value.trim().toUpperCase() || null;
        p[k + '_contact'] = document.getElementById('f-' + k + '-contact').value.trim() || null;
      });
      if (RC.saveEdit(r.id, p)) RC.afterSave(r); else { cv.style.display = ''; ce.style.display = 'none'; RC.toast('No changes.'); }
    });
    const ms = document.getElementById('add-source');
    if (ms) ms.addEventListener('click', function () {
      const v = document.getElementById('f-source').value.trim();
      if (!/^("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)\.("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)\.("[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)$/.test(v)) {
        RC.toast('Enter a fully qualified name: DATABASE.SCHEMA.OBJECT'); return;
      }
      RC.addManualSource(r, v.toUpperCase());
    });
  }

  // Persist hook: the SAR app overrides this to write through to Snowflake.
  RC.afterSave = RC.afterSave || function (r) {
    RC.renderDetail(r);
    RC.toast(RC.persistent ? 'Saved in this browser. Use "Save to Snowflake" on the Reports page to persist it.' : 'Saved for this session. Use "Save to Snowflake" on the Reports page to persist it.');
  };
})();
