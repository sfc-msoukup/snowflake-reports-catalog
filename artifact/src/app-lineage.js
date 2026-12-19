/* Reports Catalog - part 3: data model lineage graph (Snowsight lineage style) */
(function () {
  'use strict';
  const RC = window.RC;
  const E = function (s) { return RC.esc(s); };

  function graph(r, maxDepth, hideStages) {
    const seenE = {};
    const edges = (r.lineage || []).filter(function (e) {
      const k = e.source + '\u0001' + e.target;
      if (e.source === e.target || seenE[k]) return false;
      seenE[k] = 1; return true;
    });
    const dom = {}; dom[r.id] = 'REPORT';
    edges.forEach(function (e) { dom[e.source] = dom[e.source] || e.source_domain; dom[e.target] = dom[e.target] || e.target_domain; });
    // hop = shortest number of hops to the report (used for the depth filter)
    const hop = {}; hop[r.id] = 0; let frontier = [r.id];
    while (frontier.length) {
      const next = [];
      edges.forEach(function (e) {
        if (frontier.indexOf(e.target) >= 0 && hop[e.source] == null) { hop[e.source] = hop[e.target] + 1; next.push(e.source); }
      });
      frontier = next;
    }
    const keep = function (n) {
      return n === r.id || (hop[n] != null && hop[n] <= maxDepth && !(hideStages && /STAGE/.test(dom[n] || '')));
    };
    const es = edges.filter(function (e) { return keep(e.source) && keep(e.target); });
    // lvl = longest path to the report among kept edges (used for column placement, left = furthest upstream)
    const lvl = {}; lvl[r.id] = 0;
    for (let i = 0; i < 25; i++) {
      let changed = false;
      es.forEach(function (e) {
        if (lvl[e.target] == null) return;
        const v = lvl[e.target] + 1;
        if ((lvl[e.source] == null || v > lvl[e.source]) && v <= 25) { lvl[e.source] = v; changed = true; }
      });
      if (!changed) break;
    }
    const nodes = Object.keys(lvl);
    return { nodes: nodes, edges: es, lvl: lvl, dom: dom, hop: hop };
  }

  function split(fqn) {
    const p = String(fqn).split('.');
    return p.length >= 3 ? { db: p[0], sc: p[1], nm: p.slice(2).join('.') } : { db: '(external)', sc: '', nm: fqn };
  }

  RC.lineageOpts = { depth: 99, hideStages: false, zoom: 'fit', focus: null, panX: 0, panY: 0 };
  let refitTimer = null;
  window.addEventListener('resize', function () {   // keep the DAG centred when the window size changes
    clearTimeout(refitTimer);
    refitTimer = setTimeout(function () { if (document.getElementById('lineage-canvas')) RC.applyZoom('fit'); }, 150);
  });
  // The diagram is positioned with a CSS transform (pan + zoom) inside a fixed canvas, so it can be
  // dragged freely at any zoom level - the canvas itself never scrolls.
  RC.applyTransform = function () {
    const inner = document.getElementById('lin-inner'), o = RC.lineageOpts;
    if (inner) inner.style.transform = 'translate(' + o.panX + 'px,' + o.panY + 'px) scale(' + o.zoom + ')';
  };
  RC.applyZoom = function (z) {
    const wrap = document.getElementById('lineage-canvas'), inner = document.getElementById('lin-inner'),
      sz = RC._linSize;
    if (!wrap || !inner || !sz) return;
    const o = RC.lineageOpts;
    if (z === 'fit') {
      o.zoom = Math.max(0.35, Math.min(1, (wrap.clientWidth - 16) / sz.W, (wrap.clientHeight - 16) / sz.H));
      o.panX = Math.max(8, (wrap.clientWidth - sz.W * o.zoom) / 2);
      o.panY = Math.max(8, (wrap.clientHeight - sz.H * o.zoom) / 2);
    } else {
      // zoom around the centre of the visible canvas
      const cx = wrap.clientWidth / 2, cy = wrap.clientHeight / 2, k = z / o.zoom;
      o.panX = cx - (cx - o.panX) * k; o.panY = cy - (cy - o.panY) * k; o.zoom = z;
    }
    o.fitNext = false;
    RC.applyTransform();
  };

  RC.renderLineage = function (r, host) {
    const o = RC.lineageOpts;
    const g = graph(r, o.depth, o.hideStages);
    const maxL = Math.max.apply(null, g.nodes.map(function (n) { return g.lvl[n]; }).concat([0]));
    const nSrc = g.nodes.length - 1;

    host.innerHTML =
      '<div class="lin-tools" id="lineage-tools">' +
      '<button type="button" class="btn sm" data-z="1.15" title="Zoom in">+</button><button type="button" class="btn sm" data-z="0.87" title="Zoom out">&minus;</button>' +
      '<button type="button" class="btn sm" data-z="fit" title="Fit to width">&#9974;</button><button type="button" class="btn sm" data-z="reset" title="Actual size">1:1</button>' +
      '<label class="chip">Depth <select id="lin-depth" style="background:transparent;color:var(--text);border:0;font:inherit">' +
      [1, 2, 3, 4, 5, 6, 8, 10, 99].map(function (d) { return '<option value="' + d + '"' + (d === o.depth ? ' selected' : '') + '>' + (d === 99 ? 'All' : d) + '</option>'; }).join('') + '</select></label>' +
      '<label class="chip"><input type="checkbox" id="lin-stages"' + (o.hideStages ? ' checked' : '') + '> Hide stages</label>' +
      '<label class="search" style="flex:0 0 240px;padding:4px 8px"><input id="lin-find" placeholder="Find object in lineage"></label>' +
      '<span class="muted" style="font-size:12px;margin-left:auto">' + nSrc + ' upstream objects &middot; ' + g.edges.length + ' edges &middot; ' + maxL + ' levels</span></div>' +
      (nSrc === 0 ? '<div class="empty" id="lineage-empty">No lineage is available for this report yet. ' +
        (r.type === 'HTML' ? 'HTML reports are static snapshots, so Snowflake does not record the queries behind them. ' : '') +
        'Add curated sources to <code>SNOWFLAKE_REPORTS_CATALOG.CATALOG.REPORT_SOURCES_MANUAL</code> and the next refresh expands them upstream with GET_LINEAGE.</div>'
        : '<div class="lin-wrap" id="lineage-canvas"><div id="lin-spacer" style="position:relative"><div id="lin-inner" style="position:absolute;left:0;top:0;transform-origin:0 0"></div></div></div>') +
      '<div class="legend"><span>' + RC.objIcon('TABLE') + ' Table / view</span><span>' + RC.objIcon('SEMANTIC VIEW') + ' Semantic view</span><span>' + RC.objIcon('STAGE') + ' Stage</span>' +
      '<span>Depth = hops from the report (1 = direct sources). Edges: detected report sources + SNOWFLAKE.CORE.GET_LINEAGE upstream, re-expanded past its 5-hop limit</span><span>Drag to pan · scroll to zoom · click a node to trace its path to the report</span></div>' +
      '<details style="margin-top:12px" id="lineage-edge-list"><summary class="muted" style="cursor:pointer">Edge list (' + g.edges.length + ')</summary>' +
      '<div style="overflow-x:auto"><table class="mini"><thead><tr><th>Source</th><th>Type</th><th>Target</th><th>Type</th></tr></thead><tbody>' +
      g.edges.map(function (e) {
        return '<tr><td>' + E(e.source) + '</td><td>' + E(e.source_domain) + '</td><td>' + E(e.target === r.id ? r.display_name + ' (report)' : e.target) + '</td><td>' + E(e.target === r.id ? RC.TYPES[r.type] : e.target_domain) + '</td></tr>';
      }).join('') + '</tbody></table></div></details>';

    wireTools(r, host);
    if (nSrc === 0) return;

    // ---- columns (left = furthest upstream); each column groups db > schema
    const inner = document.getElementById('lin-inner');
    const COLW = 280, GAP = 90, PAD = 24;
    const cols = {};
    g.nodes.forEach(function (n) { if (n !== r.id) (cols[g.lvl[n]] = cols[g.lvl[n]] || []).push(n); });
    let maxH = 0;
    for (let L = maxL; L >= 1; L--) {
      const x = PAD + (maxL - L) * (COLW + GAP);
      const byDb = {};
      (cols[L] || []).sort().forEach(function (n) {
        const p = split(n); ((byDb[p.db] = byDb[p.db] || {})[p.sc] = byDb[p.db][p.sc] || []).push({ id: n, nm: p.nm });
      });
      let y = PAD;
      Object.keys(byDb).sort().forEach(function (db) {
        const scs = byDb[db];
        const cnt = Object.keys(scs).reduce(function (a, s) { return a + scs[s].length; }, 0);
        const box = RC.el('<div class="lgroup" style="left:' + x + 'px;top:' + y + 'px;width:' + COLW + 'px"><div class="gh"><img class="sf-logo" alt="Snowflake" src="' + RC.LOGO + '">' + RC.objIcon('DATABASE') + ' ' +
          E(db) + ' <span class="n">' + cnt + '</span></div></div>');
        Object.keys(scs).sort().forEach(function (sc) {
          const s = RC.el('<div class="lschema"><div class="sh">' + RC.objIcon('SCHEMA') + ' ' + E(sc) + ' <span class="dim">' + scs[sc].length + '</span></div></div>');
          scs[sc].forEach(function (n) {
            s.appendChild(RC.el('<div class="lnode" data-node="' + E(n.id) + '" title="' + E(n.id) + ' (' + E(g.dom[n.id]) + ')">' +
              RC.objIcon(g.dom[n.id]) + ' ' + E(n.nm) + '<span class="d">' + E(String(g.dom[n.id] || '').toLowerCase()) + '</span></div>'));
          });
          box.appendChild(s);
        });
        inner.appendChild(box);
        y += box.offsetHeight + 16;
      });
      maxH = Math.max(maxH, y);
    }
    const rx = PAD + maxL * (COLW + GAP);
    const rep = RC.el('<div class="lreport" data-node="' + E(r.id) + '" style="left:' + rx + 'px;top:' + Math.max(PAD, maxH / 2 - 40) + 'px;width:230px">' +
      '<div class="muted" style="font-size:11px">' + RC.TYPES[r.type] + ' report</div><b>' + E(r.display_name) + '</b><div class="dim" style="font-size:11px">' + E(r.owner_role || '') + '</div></div>');
    inner.appendChild(rep);
    const W = rx + 260, H = Math.max(maxH, rep.offsetTop + rep.offsetHeight + PAD);
    inner.style.width = W + 'px'; inner.style.height = H + 'px';

    // ---- edges (SVG bezier curves)
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('width', W); svg.setAttribute('height', H);
    svg.style.cssText = 'position:absolute;left:0;top:0;pointer-events:none;overflow:visible';
    inner.insertBefore(svg, inner.firstChild);
    const pos = {};
    inner.querySelectorAll('[data-node]').forEach(function (el) {
      let x = 0, y = 0, n = el;
      while (n && n !== inner) { x += n.offsetLeft; y += n.offsetTop; n = n.offsetParent; }
      pos[el.dataset.node] = { l: x, r: x + el.offsetWidth, y: y + el.offsetHeight / 2 };
    });
    const paths = [];
    g.edges.forEach(function (e) {
      const a = pos[e.source], b = pos[e.target]; if (!a || !b) return;
      const x1 = a.r, y1 = a.y, x2 = b.l, y2 = b.y, dx = Math.max(40, (x2 - x1) / 2);
      const p = document.createElementNS(ns, 'path');
      p.setAttribute('d', 'M' + x1 + ',' + y1 + ' C' + (x1 + dx) + ',' + y1 + ' ' + (x2 - dx) + ',' + y2 + ' ' + x2 + ',' + y2);
      p.setAttribute('fill', 'none'); p.setAttribute('stroke', '#5b6170'); p.setAttribute('stroke-width', '1.3');
      p.dataset.s = e.source; p.dataset.t = e.target;
      svg.appendChild(p); paths.push(p);
      const dot = document.createElementNS(ns, 'circle');
      dot.setAttribute('cx', x2); dot.setAttribute('cy', y2); dot.setAttribute('r', 2.5); dot.setAttribute('fill', '#5b6170');
      svg.appendChild(dot);
    });
    RC._linSize = { W: W, H: H };
    // Every time the lineage is drawn (opening the tab, another report, depth / stage filters) fit and centre the DAG.
    // Wait a frame so the canvas has its final size before measuring.
    RC.applyZoom('fit');
    requestAnimationFrame(function () { RC.applyZoom('fit'); });

    // ---- click a node: highlight its path down to the report
    function downstream(id) {
      const seen = {}; const st = [id];
      while (st.length) { const n = st.pop(); if (seen[n]) continue; seen[n] = 1; g.edges.forEach(function (e) { if (e.source === n) st.push(e.target); }); }
      return seen;
    }
    function upstream(id) {
      const seen = {}; const st = [id];
      while (st.length) { const n = st.pop(); if (seen[n]) continue; seen[n] = 1; g.edges.forEach(function (e) { if (e.target === n) st.push(e.source); }); }
      return seen;
    }
    function highlight(id) {
      const on = id ? Object.assign({}, downstream(id), id === r.id ? upstream(id) : {}) : null;
      inner.querySelectorAll('.lnode').forEach(function (n) {
        n.classList.toggle('hl', !!on && !!on[n.dataset.node]);
        n.style.opacity = on && !on[n.dataset.node] ? '.45' : '';
      });
      paths.forEach(function (p) {
        const hit = on && on[p.dataset.s] && on[p.dataset.t];
        p.setAttribute('stroke', hit ? '#4c93ff' : '#5b6170'); p.setAttribute('stroke-width', hit ? '2.2' : '1.3');
        p.style.opacity = on && !hit ? '.25' : '';
      });
    }
    inner.querySelectorAll('[data-node]').forEach(function (n) {
      n.style.cursor = 'pointer';
      n.addEventListener('click', function () {
        if (RC._linDragged) return;   // a drag that ended on a node is a pan, not a click
        o.focus = o.focus === n.dataset.node ? null : n.dataset.node; highlight(o.focus);
      });
    });

    // ---- click-and-drag to pan the diagram (like Snowsight's lineage canvas)
    (function () {
      const wrap = document.getElementById('lineage-canvas');
      let sx = 0, sy = 0, px = 0, py = 0, down = false;
      wrap.style.cursor = 'grab';
      wrap.addEventListener('pointerdown', function (e) {
        if (e.button !== 0) return;
        down = true; RC._linDragged = false;
        sx = e.clientX; sy = e.clientY; px = o.panX; py = o.panY;
      });
      window.addEventListener('pointermove', function (e) {
        if (!down) return;
        const dx = e.clientX - sx, dy = e.clientY - sy;
        if (!RC._linDragged && Math.abs(dx) + Math.abs(dy) < 4) return;   // small moves stay clicks
        RC._linDragged = true;
        wrap.style.cursor = 'grabbing'; document.body.style.userSelect = 'none';
        o.panX = px + dx; o.panY = py + dy; RC.applyTransform();
      });
      window.addEventListener('pointerup', function () {
        if (!down) return;
        down = false; wrap.style.cursor = 'grab'; document.body.style.userSelect = '';
        setTimeout(function () { RC._linDragged = false; }, 0);   // let the click handler see the drag first
      });
      // Mouse wheel / trackpad pinch zooms around the cursor (Snowsight-style); Shift + wheel pans.
      wrap.addEventListener('wheel', function (e) {
        e.preventDefault();
        if (e.shiftKey) { o.panX -= (e.deltaX || e.deltaY); o.panY -= e.deltaX ? e.deltaY : 0; RC.applyTransform(); return; }
        const rect = wrap.getBoundingClientRect();
        const mx = e.clientX - rect.left, my = e.clientY - rect.top;
        const factor = Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0015));   // pinch sends ctrlKey + small deltas
        const z = Math.min(2.5, Math.max(0.2, o.zoom * factor)), k = z / o.zoom;
        o.panX = mx - (mx - o.panX) * k; o.panY = my - (my - o.panY) * k; o.zoom = z;
        RC.applyTransform();
      }, { passive: false });
    })();
    if (o.focus && pos[o.focus]) highlight(o.focus);

    const find = document.getElementById('lin-find');
    find.addEventListener('input', function () {
      const q = find.value.trim().toLowerCase();
      let first = null;
      inner.querySelectorAll('.lnode').forEach(function (n) {
        const hit = q && n.dataset.node.toLowerCase().indexOf(q) >= 0;
        n.classList.toggle('hl', !!hit); if (hit && !first) first = n;
      });
      if (first && pos[first.dataset.node]) {
        // pan so the first match sits in the centre of the canvas
        const p = pos[first.dataset.node], w = document.getElementById('lineage-canvas');
        o.panX = w.clientWidth / 2 - ((p.l + p.r) / 2) * o.zoom;
        o.panY = w.clientHeight / 2 - p.y * o.zoom;
        RC.applyTransform();
      }
    });
  };

  function wireTools(r, host) {
    const o = RC.lineageOpts;
    host.querySelectorAll('[data-z]').forEach(function (b) {
      b.addEventListener('click', function () {
        if (b.dataset.z === 'fit') RC.applyZoom('fit');
        else RC.applyZoom(b.dataset.z === 'reset' ? 1 : Math.min(2.5, Math.max(0.2, o.zoom * parseFloat(b.dataset.z))));
      });
    });
    document.getElementById('lin-depth').addEventListener('change', function (e) { o.depth = parseInt(e.target.value, 10); o.focus = null; o.zoom = 'fit'; RC.renderLineage(r, host); });
    document.getElementById('lin-stages').addEventListener('change', function (e) { o.hideStages = e.target.checked; o.focus = null; o.zoom = 'fit'; RC.renderLineage(r, host); });
  }
})();
