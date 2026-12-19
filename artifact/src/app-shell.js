/* Reports Catalog - part 4: shell (viewer identity, persistence of edits) */
(function () {
  'use strict';
  const RC = window.RC;
  const E = function (s) { return RC.esc(s); };
  const FIELDS = ['summary', 'description', 'steward_role', 'steward_contact', 'support_role', 'support_contact',
    'approver_role', 'approver_contact'];

  function sqlLit(v) { return v == null || v === '' ? 'NULL' : "'" + String(v).replace(/\\/g, '\\\\').replace(/'/g, "''") + "'"; }

  // curated (manual) sources, pending until exported
  RC.manualSources = RC.store.get('msrc', {});
  RC.addManualSource = RC.addManualSource || function (r, fqn) {
    const l = RC.manualSources[r.id] = RC.manualSources[r.id] || [];
    if (l.indexOf(fqn) < 0) l.push(fqn);
    RC.store.set('msrc', RC.manualSources); RC.onEditsChanged(); RC.renderDetail(r);
    RC.toast('Source added. Use "Save to Snowflake" in the unsaved-edits banner to persist it.');
  };

  RC.pendingCount = function () {
    const ids = {};
    Object.keys(RC.edits).forEach(function (id) { if (RC.byId[id]) ids[id] = 1; });
    Object.keys(RC.manualSources).forEach(function (id) { if (RC.byId[id] && RC.manualSources[id].length) ids[id] = 1; });
    return Object.keys(ids).length;
  };

  // Only fields that were edited are sent, so a stale snapshot never overwrites other changes.
  RC.exportSql = function () {
    const out = [];
    Object.keys(RC.edits).filter(function (id) { return RC.byId[id]; }).forEach(function (id) {
      const e = RC.edits[id], patch = {};
      FIELDS.forEach(function (k) { if (Object.prototype.hasOwnProperty.call(e, k)) patch[k] = e[k]; });
      if (Object.keys(patch).length) {
        out.push('CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_PATCH_ANNOTATION(' + sqlLit(id) + ', PARSE_JSON(' +
          sqlLit(JSON.stringify(patch)) + '), ' + sqlLit(RC.viewer() || null) + ');');
      }
    });
    Object.keys(RC.manualSources).filter(function (id) { return RC.byId[id]; }).forEach(function (id) {
      RC.manualSources[id].forEach(function (f) {
        out.push('CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_ADD_MANUAL_SOURCE(' + [id, f, 'TABLE', RC.viewer() || null].map(sqlLit).join(', ') + ');');
      });
    });
    if (!out.length) return null;
    return '-- Reports Catalog edits exported ' + new Date().toISOString() + '\n' + out.join('\n') +
      '\n-- Optional: pick up new sources immediately\n-- CALL SNOWFLAKE_REPORTS_CATALOG.CATALOG.SP_REFRESH_CATALOG();';
  };

  RC.onEditsChanged = function () {};   // the unsaved-edits banner is redrawn with the list

  // Statements to persist edits made on this static snapshot (reached from the unsaved-edits banner).
  RC.openExport = function () {
      const sql = RC.exportSql();
      if (!sql) { RC.toast('No edits to export yet.'); return; }
      RC.modal('<h4>Save edits to Snowflake</h4><p class="muted" style="font-size:13px">This page is a static snapshot and cannot write to Snowflake. ' +
        'Run these statements in a worksheet: they change only the fields you edited, are audited in REPORT_ANNOTATION_HISTORY, ' +
        'survive every refresh, and appear the next time this page is rebuilt. (The SAR app version saves directly.)</p>' +
        '<pre id="export-sql" style="max-height:260px;overflow:auto;background:var(--bg);border:1px solid var(--border);border-radius:6px;padding:10px;font-size:12px;white-space:pre-wrap">' + E(sql) + '</pre>' +
        '<p class="muted" id="copy-status" role="status" style="font-size:12px;min-height:16px"></p>' +
        '<div style="display:flex;gap:8px;justify-content:flex-end"><button type="button" class="btn sm" id="copy-sql">Copy</button>' +
        '<button type="button" class="btn sm" id="clear-edits" title="Use after running the statements in Snowflake">I ran it - mark as saved</button><button type="button" class="btn sm primary" data-close>Close</button></div>');
      document.getElementById('copy-sql').addEventListener('click', function () {
        const st = document.getElementById('copy-status');
        const no = function () { st.textContent = 'Not copied. Select the SQL and copy it manually.'; };
        st.textContent = 'Confirm the copy if prompted...';
        try { navigator.clipboard.writeText(sql).then(function () { st.textContent = 'Copied.'; }, no); } catch (e) { no(); }
      });
      document.getElementById('clear-edits').addEventListener('click', function () {
        RC.edits = {}; RC.store.set('edits', {}); RC.manualSources = {}; RC.store.set('msrc', {});
        document.getElementById('modal').classList.remove('show'); RC.onEditsChanged(); RC.route(); RC.toast('Marked as saved. Rebuild the page to load the saved values from Snowflake.');
      });
  };

  function shell() {
    document.getElementById('topbar').innerHTML =
      '<div class="crumbs" style="margin:0"><img class="sf-logo" alt="Snowflake" src="' + RC.LOGO + '"><span>' + E(RC.DATA.account || 'Snowflake') +
      '</span><span class="sep">&#8250;</span><span>Horizon Catalog</span><span class="sep">&#8250;</span><b>Reports</b></div>';
  }

  document.addEventListener('DOMContentLoaded', function () {
    if (!RC.skipShell) shell();
    document.getElementById('modal').addEventListener('click', function (e) { if (e.target.id === 'modal') e.currentTarget.classList.remove('show'); });
    document.addEventListener('keydown', function (e) { if (e.key === 'Escape') document.getElementById('modal').classList.remove('show'); });
    window.addEventListener('beforeunload', function (e) {
      if (!RC.skipShell && RC.pendingCount() && !RC.persistent) { e.preventDefault(); e.returnValue = ''; }
    });
  });
})();
