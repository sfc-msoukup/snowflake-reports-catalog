/* Live adapter: loaded after the catalog UI when it is served by the SAR app (RC.DATA.live).
 * Pins, description/contact edits and curated sources are written straight to Snowflake through the
 * app's API routes (audited stored procedures, attributed to the signed-in user) instead of being kept
 * in the browser and exported as SQL like the static HTML artifact does. */
(function () {
  const RC = window.RC;
  if (!RC || !RC.DATA || !RC.DATA.live) return;
  const E = RC.esc;

  function api(path, body) {
    return fetch(path, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
      credentials: 'same-origin'
    }).then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (j) {
        if (!r.ok) throw new Error(j.error || ('Request failed (' + r.status + ')'));
        return j;
      });
    });
  }
  function rerender() { RC.route(); }

  // ---- server state replaces browser storage
  RC.edits = {};
  RC.manualSources = {};
  RC.pins = (RC.DATA.pins || []).slice();
  RC.persistent = true;
  RC.pendingCount = function () { return 0; };
  RC.canEdit = function (id) { return (RC.DATA.editable || []).indexOf(id) >= 0; };

  // ---- pins: optimistic, written to USER_PINS for the signed-in user
  RC.togglePin = function (id) {
    const was = RC.isPinned(id);
    RC.pins = was ? RC.pins.filter(function (x) { return x !== id; }) : RC.pins.concat([id]);
    api('/api/pins', { report_id: id, pinned: !was }).catch(function (e) {
      RC.pins = was ? RC.pins.concat([id]) : RC.pins.filter(function (x) { return x !== id; });
      RC.toast('Pin not saved: ' + e.message); rerender();
    });
  };

  // ---- summary / description / contacts: SP_PATCH_ANNOTATION (changed keys only, audited)
  const localSave = RC.saveEdit;
  RC.saveEdit = function (id, patch) {
    const r = RC.byId[id];
    if (!RC.canEdit(id)) {
      RC.toast('You can view this report but not edit it. Editing needs the owner role ' + (r.owner_role || '') +
        ' or ' + (RC.DATA.steward_role || 'the catalog steward role') + '.');
      return false;
    }
    const changed = localSave(id, patch);           // computes the diff into RC.edits[id]
    if (!changed) return false;
    const diff = Object.assign({}, RC.edits[id]); delete diff.__edited; delete diff.__at;
    api('/api/annotations', { report_id: id, patch: diff }).then(function (j) {
      // apply the saved values to the in-memory report so the page shows what Snowflake now has
      ['summary', 'description'].forEach(function (k) { if (k in diff) r[k] = diff[k]; });
      r.contacts = r.contacts || {};
      ['steward', 'support', 'approver'].forEach(function (p) {
        if ((p + '_role') in diff || (p + '_contact') in diff) {
          r.contacts[p] = Object.assign({}, r.contacts[p] || {});
          if ((p + '_role') in diff) r.contacts[p].role = diff[p + '_role'];
          if ((p + '_contact') in diff) r.contacts[p].contact = diff[p + '_contact'];
        }
      });
      r.ai_generated = false;
      (r.annotation_history = r.annotation_history || []).unshift.apply(r.annotation_history, j.history || []);
      delete RC.edits[id];
      RC.toast('Saved to Snowflake.'); rerender();
    }).catch(function (e) {
      RC.toast('Not saved: ' + e.message + ' Your text is kept on the page; try again.');
      rerender();
    });
    return true;
  };

  // ---- curated sources: SP_ADD_MANUAL_SOURCE, lineage expands on the next refresh
  RC.addManualSource = function (r, fqn) {
    if (!RC.canEdit(r.id)) { RC.toast('Adding a source needs the owner role ' + (r.owner_role || '') + ' or ' + (RC.DATA.steward_role || 'the catalog steward role') + '.'); return; }
    api('/api/sources', { report_id: r.id, object_fqn: fqn }).then(function (j) {
      (r.sources = r.sources || []).push({ object: fqn, domain: j.domain || 'TABLE', method: 'MANUAL',
        evidence: 'Curated by ' + RC.viewer() + ' (lineage expands on the next catalog refresh)', access_count: null, last_accessed: null });
      RC.toast('Source saved to Snowflake. Its upstream lineage appears after the next catalog refresh (every 5 minutes).');
      rerender();
    }).catch(function (e) { RC.toast('Source not saved: ' + e.message); });
  };
  RC.openExport = function () {};

  // Saves report their own outcome (toasts above), so the static page's "kept in this browser" hint is not shown.
  RC.afterSave = function (r) { RC.renderDetail(r); };

  // Viewers who cannot edit a report see it read-only: no Edit buttons, no curated-source input.
  const renderDetail = RC.renderDetail;
  RC.renderDetail = function (r) {
    renderDetail(r);
    if (RC.canEdit(r.id)) return;
    ['edit-summary', 'edit-contacts'].forEach(function (id) { const b = document.getElementById(id); if (b) b.remove(); });
    const src = document.getElementById('f-source');
    if (src && src.parentElement) {
      const note = document.createElement('p');
      note.className = 'dim'; note.style.fontSize = '12px'; note.style.margin = '10px 0 0';
      note.textContent = 'Read only: editing this report needs its owner role ' + (r.owner_role || '') +
        (RC.DATA.steward_role ? ' or ' + RC.DATA.steward_role : '') + '.';
      const hint = src.parentElement.nextElementSibling;
      src.parentElement.replaceWith(note);
      if (hint && hint.tagName === 'P') hint.remove();
    }
  };
})();
