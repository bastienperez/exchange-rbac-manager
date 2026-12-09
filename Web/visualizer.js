// RBAC Visualizer. Draws a graph model from GET /api/visualizer as SVG.
// Subjects: Assignment (hub, Role, Assignee and Scope spokes, cmdlets, scope members),
// User (roles in rings of 12), Role (cmdlets in rings of 16, "Used by" column).
// Interaction: wheel zoom on the pointer (1.1, range 0.2 to 5), buttons (1.2), drag empty
// space to pan, drag nodes, click a node for its details. Layouts: Blocks, Fan, Rings.
// Colours are SVG attributes, not inline styles, so the strict CSP holds and PNG export
// keeps them.

const SVGNS = 'http://www.w3.org/2000/svg';

export const PALETTE = {
  user: '#2A78D6', group: '#4A3AA7', device: '#109E94', app: '#008300', role: '#E34948',
  ca: '#EDA100', other: '#71717A', intune: '#B3399A', warn: '#EA580C', hub: '#1F2937'
};
export const GROUP_COLORS = { Read: '#2A78D6', Modify: '#EDA100', Destructive: '#E34948', Create: '#008300', Other: '#71717A' };
const FAMILY = (type) => {
  const t = String(type || '');
  if (/Mailbox/i.test(t)) return { label: 'Mailboxes', color: PALETTE.user };
  if (/Group/i.test(t)) return { label: 'Groups', color: PALETTE.group };
  return { label: 'Other recipients', color: PALETTE.other };
};
const LAYOUTS = ['Blocks', 'Fan', 'Rings'];
const MIN_ZOOM = 0.2;
const MAX_ZOOM = 5;

function tint(hex, t) {
  const n = parseInt(hex.slice(1), 16);
  const mix = (c) => Math.round(c + (255 - c) * t);
  const r = mix((n >> 16) & 255), g = mix((n >> 8) & 255), b = mix(n & 255);
  return '#' + ((1 << 24) + (r << 16) + (g << 8) + b).toString(16).slice(1);
}

function svg(tag, attrs = {}, parent) {
  const n = document.createElementNS(SVGNS, tag);
  for (const [k, v] of Object.entries(attrs)) if (v !== undefined && v !== null) n.setAttribute(k, String(v));
  if (parent) parent.append(n);
  return n;
}

function short(s, max) {
  s = String(s || '');
  return s.length > max ? s.slice(0, max - 1) + '…' : s;
}

function colorFor(node) {
  switch (node.type) {
    case 'hub': case 'rolehub': case 'account': return PALETTE.hub;
    case 'role': return PALETTE.role;
    case 'assignee': case 'usedby': {
      const t = String(node.sub || '');
      if (/ServicePrincipal|App/i.test(t)) return PALETTE.app;
      if (/User/i.test(t)) return PALETTE.user;
      return PALETTE.group;
    }
    case 'scope': return PALETTE.device;
    case 'cmdlet': return GROUP_COLORS[node.group] || PALETTE.other;
    case 'member': case 'bubble': return node.color || PALETTE.other;
    default: return PALETTE.other;
  }
}

export function createVisualizer(host, { onNodeClick, onStatus } = {}) {
  const wrap = document.createElement('div');
  wrap.className = 'viz-wrap';
  const root = svg('svg', { class: 'viz-svg', role: 'img', 'aria-label': 'RBAC graph', 'font-family': 'IBM Plex Sans, Segoe UI, system-ui, sans-serif' });
  const defs = svg('defs', {}, root);
  const marker = svg('marker', { id: 'viz-arrow', viewBox: '0 0 10 10', refX: '10', refY: '5', markerWidth: '7', markerHeight: '7', orient: 'auto-start-reverse' }, defs);
  svg('path', { d: 'M 0 0 L 10 5 L 0 10 z', fill: '#94A3B8' }, marker);
  const bg = svg('rect', { x: '-50000', y: '-50000', width: '100000', height: '100000', fill: 'transparent', class: 'viz-bg' }, root);
  const scene = svg('g', { class: 'viz-scene' }, root);
  const edgeLayer = svg('g', {}, scene);
  const nodeLayer = svg('g', {}, scene);
  const legend = document.createElement('div');
  legend.className = 'viz-legend';
  const empty = document.createElement('div');
  empty.className = 'viz-empty';
  wrap.append(root, legend, empty);
  host.replaceChildren(wrap);

  let model = null;
  let nodes = new Map();
  let edges = [];
  let view = { x: 0, y: 0, k: 1 };
  let layout = 0;
  let members = null;     // { data, openType }
  let size = { w: 1000, h: 700 };

  function applyView() {
    scene.setAttribute('transform', `translate(${view.x} ${view.y}) scale(${view.k})`);
  }

  function measure() {
    const r = wrap.getBoundingClientRect();
    size = { w: Math.max(600, r.width || 1000), h: Math.max(400, r.height || 700) };
  }

  function nodeSize(n) {
    const big = ['hub', 'rolehub', 'account'].includes(n.type);
    const spoke = ['role', 'assignee', 'scope'].includes(n.type) && model.kind === 'Assignment';
    const label = short(n.label, big ? 34 : spoke ? 30 : 26);
    const subLen = n.sub ? short(n.sub, 40).length * 6.2 + 20 : 0;
    const w = Math.max(big ? 180 : 110, label.length * (big ? 7.6 : 6.6) + 28, subLen);
    return { w, h: big ? 58 : spoke ? 50 : (n.sub ? 40 : 30), label, big };
  }

  /** Place children around a parent. away: direction (radians) away from the hub. */
  function place(parent, children, away, ringSize) {
    const mode = LAYOUTS[layout];
    const n = children.length;
    if (!n) return;
    if (mode === 'Blocks') {
      const cw = Math.max(...children.map((c) => c.size.w)) + 14;
      const ch = 40;
      const cols = Math.max(1, Math.min(n, Math.round(Math.sqrt(n * 1.2))));
      const rows = Math.ceil(n / cols);
      const W = cols * cw, H = rows * ch;
      // Grid centre pushed out along the away direction, clear of the parent box.
      const ox = parent.x + Math.cos(away) * (W / 2 + parent.size.w / 2 + 40);
      const oy = parent.y + Math.sin(away) * (H / 2 + parent.size.h / 2 + 40);
      children.forEach((c, i) => {
        c.x = ox + ((i % cols) - (cols - 1) / 2) * cw;
        c.y = oy + (Math.floor(i / cols) - (rows - 1) / 2) * ch;
      });
      return;
    }
    const per = ringSize || (mode === 'Fan' ? 14 : 18);
    children.forEach((c, i) => {
      const ring = Math.floor(i / per);
      const inRing = Math.min(per, n - ring * per);
      const pos = i % per;
      const radius = 150 + ring * 95;
      let a;
      if (mode === 'Fan') {
        const spread = Math.min(Math.PI * 1.1, 0.3 * inRing);
        a = away - spread / 2 + (inRing === 1 ? spread / 2 : (spread * pos) / (inRing - 1));
      } else {
        a = away + (2 * Math.PI * pos) / inRing + ring * 0.2;
      }
      c.x = parent.x + Math.cos(a) * radius;
      c.y = parent.y + Math.sin(a) * radius * 0.82;
    });
  }

  /** Push fan nodes off the hub and spokes, a few passes. */
  function relax(fixedIds) {
    const all = [...nodes.values()];
    for (let pass = 0; pass < 6; pass++) {
      let moved = false;
      for (const a of all) {
        if (fixedIds.has(a.id)) continue;
        for (const b of all) {
          if (a === b) continue;
          const dx = a.x - b.x, dy = a.y - b.y;
          const minX = (a.size.w + b.size.w) / 2 + 8, minY = (a.size.h + b.size.h) / 2 + 6;
          if (Math.abs(dx) < minX && Math.abs(dy) < minY) {
            const push = (minY - Math.abs(dy)) / (fixedIds.has(b.id) ? 1 : 2) + 1;
            a.y += dy >= 0 ? push : -push;
            moved = true;
          }
        }
      }
      if (!moved) break;
    }
  }

  function layoutModel() {
    const cx = 0, cy = 0;
    const byType = (t) => [...nodes.values()].filter((n) => n.type === t);
    const hub = nodes.get('hub');
    hub.x = cx; hub.y = cy;
    const fixed = new Set(['hub']);
    if (model.kind === 'Assignment') {
      const role = nodes.get('role'), asg = nodes.get('assignee'), scope = nodes.get('scope');
      role.x = cx - 320; role.y = cy;
      asg.x = cx + 320; asg.y = cy;
      scope.x = cx; scope.y = cy + 200;
      ['role', 'assignee', 'scope'].forEach((id) => fixed.add(id));
      place(role, byType('cmdlet'), Math.PI);
      place(scope, [...byType('member'), ...byType('bubble')], Math.PI / 2, 10);
    } else if (model.kind === 'User') {
      place(hub, byType('role'), -Math.PI / 2, 12);
    } else {
      place(hub, byType('cmdlet'), 0, 16);
      const used = byType('usedby');
      used.forEach((u, i) => { u.x = cx - 520; u.y = cy + (i - (used.length - 1) / 2) * 48; fixed.add(u.id); });
    }
    relax(fixed);
  }

  function edgePath(e) {
    const s = nodes.get(e.source), t = nodes.get(e.target);
    if (!s || !t) return '';
    // End at the target box border.
    const dx = t.x - s.x, dy = t.y - s.y;
    const scale = Math.min(Math.abs((t.size.w / 2) / (dx || 1e-6)), Math.abs((t.size.h / 2) / (dy || 1e-6)));
    const ex = t.x - dx * Math.min(1, scale), ey = t.y - dy * Math.min(1, scale);
    return `M ${s.x} ${s.y} L ${ex} ${ey}`;
  }

  function drawEdges() {
    edgeLayer.replaceChildren();
    for (const e of edges) {
      const color = e.kind === 'cmdlet' ? tint(GROUP_COLORS[e.group] || PALETTE.other, 0.45) : '#94A3B8';
      e.el = svg('path', {
        d: edgePath(e), fill: 'none', stroke: color, 'stroke-width': e.kind === 'spoke' ? 2 : 1.2,
        'marker-end': e.kind === 'spoke' || e.kind === 'usedby' ? 'url(#viz-arrow)' : null,
        'data-s': e.source, 'data-t': e.target
      }, edgeLayer);
    }
  }

  function drawNode(n) {
    const color = colorFor(n);
    const g = svg('g', { class: 'viz-node', tabindex: '0', role: 'button', 'aria-label': `${n.badge || n.type}: ${n.label}`, 'data-id': n.id }, nodeLayer);
    const { w, h, label, big } = n.size;
    const filled = big;
    svg('rect', {
      x: -w / 2, y: -h / 2, width: w, height: h, rx: big ? 14 : 9,
      fill: filled ? color : tint(color, 0.88), stroke: color, 'stroke-width': big ? 0 : 1.4
    }, g);
    if (n.sub) {
      svg('text', { x: 0, y: -h / 2 + 15, 'text-anchor': 'middle', 'font-size': 9.5, 'font-weight': 600, 'letter-spacing': '0.04em', fill: filled ? '#E5E7EB' : color }, g).textContent = short(n.sub, 40);
      svg('text', { x: 0, y: h / 2 - (big ? 15 : 11), 'text-anchor': 'middle', 'font-size': big ? 14 : 12, 'font-weight': big ? 700 : 500, fill: filled ? '#FFFFFF' : '#111827' }, g).textContent = label;
    } else {
      svg('text', { x: 0, y: 4, 'text-anchor': 'middle', 'font-size': 11.5, fill: '#111827' }, g).textContent = label;
    }
    if (n.tooltip) svg('title', {}, g).textContent = n.tooltip;
    if (n.type === 'scope' && model.meta.customWriteScope) addPlus(g, w / 2, 0, () => host.dispatchEvent(new CustomEvent('viz-toggle-members')), members ? 'Hide scope members' : 'Show scope members', members ? '−' : '+');
    if (n.type === 'bubble') addPlus(g, w / 2, 0, () => { members.openType = members.openType === n.memberType ? null : n.memberType; rebuild(true); }, 'Show these recipients', members && members.openType === n.memberType ? '−' : '+');
    n.el = g;
    g.setAttribute('transform', `translate(${n.x} ${n.y})`);
    attachDrag(n, g);
  }

  function addPlus(g, x, y, onClick, title, glyph) {
    const b = svg('g', { class: 'viz-plus', transform: `translate(${x} ${y})`, tabindex: '0', role: 'button', 'aria-label': title }, g);
    svg('circle', { r: 10, fill: '#FFFFFF', stroke: '#64748B', 'stroke-width': 1.4 }, b);
    svg('text', { y: 4.5, 'text-anchor': 'middle', 'font-size': 14, 'font-weight': 700, fill: '#334155' }, b).textContent = glyph;
    svg('title', {}, b).textContent = title;
    const fire = (e) => { e.stopPropagation(); onClick(); };
    b.addEventListener('pointerdown', (e) => e.stopPropagation());
    b.addEventListener('click', fire);
    b.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); fire(e); } });
  }

  function attachDrag(n, g) {
    let start = null;
    g.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      e.stopPropagation();
      start = { x: e.clientX, y: e.clientY, nx: n.x, ny: n.y, moved: false };
      g.setPointerCapture(e.pointerId);
    });
    g.addEventListener('pointermove', (e) => {
      if (!start) return;
      const dx = (e.clientX - start.x) / view.k, dy = (e.clientY - start.y) / view.k;
      if (Math.abs(e.clientX - start.x) + Math.abs(e.clientY - start.y) > 3) start.moved = true;
      if (!start.moved) return;
      n.x = start.nx + dx; n.y = start.ny + dy;
      g.setAttribute('transform', `translate(${n.x} ${n.y})`);
      for (const ed of edges) if (ed.source === n.id || ed.target === n.id) ed.el.setAttribute('d', edgePath(ed));
    });
    g.addEventListener('pointerup', () => {
      if (start && !start.moved) select(n);
      start = null;
    });
    g.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); select(n); } });
    g.addEventListener('mouseenter', () => highlight(n.id));
    g.addEventListener('mouseleave', () => highlight(null));
  }

  function highlight(id) {
    if (!id) { wrap.classList.remove('viz-focus'); nodeLayer.querySelectorAll('.lit').forEach((x) => x.classList.remove('lit')); edgeLayer.querySelectorAll('.lit').forEach((x) => x.classList.remove('lit')); return; }
    wrap.classList.add('viz-focus');
    const near = new Set([id]);
    for (const e of edges) {
      if (e.source === id || e.target === id) { near.add(e.source); near.add(e.target); e.el.classList.add('lit'); }
    }
    for (const n of nodes.values()) if (near.has(n.id)) n.el.classList.add('lit');
  }

  function select(n) {
    nodeLayer.querySelectorAll('.selected').forEach((x) => x.classList.remove('selected'));
    n.el.classList.add('selected');
    if (onNodeClick) onNodeClick(n);
  }

  // Pan on empty space, wheel zoom.
  let pan = null;
  bg.addEventListener('pointerdown', (e) => { pan = { x: e.clientX, y: e.clientY, vx: view.x, vy: view.y }; bg.setPointerCapture(e.pointerId); wrap.classList.add('panning'); });
  bg.addEventListener('pointermove', (e) => { if (!pan) return; view.x = pan.vx + e.clientX - pan.x; view.y = pan.vy + e.clientY - pan.y; applyView(); });
  bg.addEventListener('pointerup', () => { pan = null; wrap.classList.remove('panning'); });
  root.addEventListener('wheel', (e) => {
    if (!model) return;
    e.preventDefault();
    const r = root.getBoundingClientRect();
    zoomAt(e.deltaY < 0 ? 1.1 : 1 / 1.1, e.clientX - r.left, e.clientY - r.top);
  }, { passive: false });

  function zoomAt(f, px, py) {
    const k = Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, view.k * f));
    const real = k / view.k;
    view.x = px - (px - view.x) * real;
    view.y = py - (py - view.y) * real;
    view.k = k;
    applyView();
  }

  function fit() {
    measure();
    const all = [...nodes.values()];
    if (!all.length) return;
    const minX = Math.min(...all.map((n) => n.x - n.size.w / 2)) - 30;
    const maxX = Math.max(...all.map((n) => n.x + n.size.w / 2)) + 30;
    const minY = Math.min(...all.map((n) => n.y - n.size.h / 2)) - 30;
    const maxY = Math.max(...all.map((n) => n.y + n.size.h / 2)) + 30;
    const k = Math.min(1.2, Math.max(MIN_ZOOM, Math.min(size.w / (maxX - minX), size.h / (maxY - minY))));
    view = { k, x: size.w / 2 - ((minX + maxX) / 2) * k, y: size.h / 2 - ((minY + maxY) / 2) * k };
    applyView();
  }

  function memberNodes() {
    if (!members || model.kind !== 'Assignment') return { list: [], links: [] };
    const recips = members.data.Recipients || [];
    const list = [];
    const links = [];
    const mk = (r, i) => ({
      id: `m${i}`, type: 'member', label: r.Name, sub: r.RecipientTypeDetails, badge: 'RECIPIENT', color: FAMILY(r.RecipientTypeDetails).color,
      tooltip: `${r.Name} (${r.RecipientTypeDetails})`,
      rows: [{ key: 'Type', value: r.RecipientTypeDetails }, { key: 'Primary SMTP', value: r.PrimarySmtpAddress }, { key: 'Organizational unit', value: r.OrganizationalUnit }],
      nav: { view: 'UserRights', name: r.PrimarySmtpAddress || r.Name, label: 'Look up in User Rights' }
    });
    if (recips.length <= 5) {
      recips.forEach((r, i) => { list.push(mk(r, i)); links.push({ source: 'scope', target: `m${i}`, kind: 'member' }); });
    } else {
      const groups = new Map();
      for (const r of recips) {
        const t = r.RecipientTypeDetails || 'Unknown';
        if (!groups.has(t)) groups.set(t, []);
        groups.get(t).push(r);
      }
      let gi = 0;
      for (const [t, rs] of groups) {
        const id = `b${gi++}`;
        list.push({
          id, type: 'bubble', memberType: t, label: `${t} (${rs.length})`, sub: 'RECIPIENTS', badge: 'RECIPIENTS', color: FAMILY(t).color,
          tooltip: `${rs.length} ${t}`, rows: [{ key: 'Type', value: t }, { key: 'Count', value: rs.length }]
        });
        links.push({ source: 'scope', target: id, kind: 'member' });
        if (members.openType === t) {
          rs.slice(0, 60).forEach((r, i) => {
            const m = mk(r, `${gi}_${i}`);
            list.push(m);
            links.push({ source: id, target: m.id, kind: 'member' });
          });
        }
      }
    }
    return { list, links };
  }

  function rebuild(keepView) {
    nodes = new Map();
    edges = [];
    if (!model) return;
    const extra = memberNodes();
    for (const n of [...model.nodes, ...extra.list]) {
      const copy = { ...n };
      nodes.set(copy.id, copy);
      copy.size = nodeSize(copy);
    }
    edges = [...model.edges, ...extra.links].map((e) => ({ ...e }));
    layoutModel();
    nodeLayer.replaceChildren();
    drawEdges();
    for (const n of nodes.values()) drawNode(n);
    renderLegend();
    if (!keepView) fit();
  }

  function renderLegend() {
    legend.replaceChildren();
    const add = (color, label) => {
      const item = document.createElement('div');
      item.className = 'viz-legend-item';
      const sw = document.createElement('span');
      sw.className = 'viz-swatch';
      sw.style.background = color;
      item.append(sw, document.createTextNode(label));
      legend.append(item);
    };
    const counts = {};
    for (const n of nodes.values()) if (n.type === 'cmdlet') counts[n.group] = (counts[n.group] || 0) + 1;
    for (const g of Object.keys(GROUP_COLORS)) if (counts[g]) add(GROUP_COLORS[g], `${g} (${counts[g]})`);
    if (members && model.kind === 'Assignment') {
      const fams = new Map();
      for (const r of members.data.Recipients || []) { const f = FAMILY(r.RecipientTypeDetails); fams.set(f.label, f.color); }
      for (const [l, c] of fams) add(c, l);
    }
    legend.hidden = !legend.childElementCount;
  }

  function serialize() {
    const all = [...nodes.values()];
    const minX = Math.min(...all.map((n) => n.x - n.size.w / 2)) - 40;
    const maxX = Math.max(...all.map((n) => n.x + n.size.w / 2)) + 40;
    const minY = Math.min(...all.map((n) => n.y - n.size.h / 2)) - 40;
    const maxY = Math.max(...all.map((n) => n.y + n.size.h / 2)) + 40;
    const clone = root.cloneNode(true);
    clone.querySelector('.viz-bg').remove();
    clone.querySelector('.viz-scene').removeAttribute('transform');
    clone.querySelectorAll('.viz-plus').forEach((p) => p.remove());
    clone.setAttribute('xmlns', SVGNS);
    clone.setAttribute('viewBox', `${minX} ${minY} ${maxX - minX} ${maxY - minY}`);
    clone.setAttribute('width', String(Math.round(maxX - minX)));
    clone.setAttribute('height', String(Math.round(maxY - minY)));
    return { markup: new XMLSerializer().serializeToString(clone), w: Math.round(maxX - minX), h: Math.round(maxY - minY) };
  }

  return {
    render(m) {
      model = m;
      members = null;
      empty.hidden = true;
      rebuild(false);
    },
    clear(message) {
      model = null;
      nodes = new Map();
      edges = [];
      nodeLayer.replaceChildren();
      edgeLayer.replaceChildren();
      legend.hidden = true;
      empty.textContent = message || '';
      empty.hidden = !message;
    },
    model: () => model,
    setMembers(data) { members = data ? { data, openType: null } : null; rebuild(true); },
    membersOpen: () => Boolean(members),
    zoom(f) { measure(); zoomAt(f, size.w / 2, size.h / 2); },
    /** Shift the drawing sideways, for example when the inspector covers the right side. */
    panBy(dx) { view.x += dx; applyView(); },
    center() { if (model) fit(); },
    cycleLayout() { layout = (layout + 1) % LAYOUTS.length; if (model) rebuild(true); return LAYOUTS[layout]; },
    layoutName: () => LAYOUTS[layout],
    resize() { if (model) fit(); },

    /** PNG at 2x through a canvas. Resolves a Blob. */
    toPng() {
      const { markup, w, h } = serialize();
      return new Promise((resolve, reject) => {
        const img = new Image();
        const url = URL.createObjectURL(new Blob([markup], { type: 'image/svg+xml' }));
        img.onload = () => {
          const scale = 2;
          const c = document.createElement('canvas');
          c.width = w * scale; c.height = h * scale;
          const ctx = c.getContext('2d');
          ctx.fillStyle = '#FFFFFF';
          ctx.fillRect(0, 0, c.width, c.height);
          ctx.drawImage(img, 0, 0, c.width, c.height);
          URL.revokeObjectURL(url);
          c.toBlob((b) => (b ? resolve(b) : reject(new Error('PNG export failed.'))), 'image/png');
        };
        img.onerror = () => { URL.revokeObjectURL(url); reject(new Error('PNG export failed.')); };
        img.src = url;
      });
    },

    /** Self-contained HTML file: the drawing plus wheel zoom and pan. Resolves a Blob. */
    toHtml() {
      const { markup } = serialize();
      const title = (model.meta && model.meta.title) || 'RBAC graph';
      const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
      const doc = `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>${esc(title)}</title>
<style>html,body{margin:0;height:100%;font-family:IBM Plex Sans,Segoe UI,system-ui,sans-serif;background:#FAFAFA}header{padding:10px 16px;border-bottom:1px solid #E2E8F0;background:#fff}h1{font-size:16px;margin:0}p{margin:2px 0 0;color:#64748B;font-size:12px}#c{position:absolute;inset:58px 0 0 0;overflow:hidden;cursor:grab}#c svg{width:100%;height:100%}</style></head>
<body><header><h1>${esc(title)}</h1><p>Exported ${esc(new Date().toISOString().slice(0, 16).replace('T', ' '))} from Exchange RBAC Manager. Wheel to zoom, drag to pan.</p></header><div id="c">${markup}</div>
<script>(function(){var s=document.querySelector('#c svg');s.removeAttribute('width');s.removeAttribute('height');var v=s.viewBox.baseVal,d=null;
s.addEventListener('wheel',function(e){e.preventDefault();var f=e.deltaY<0?0.9:1.1,r=s.getBoundingClientRect(),px=v.x+(e.clientX-r.left)/r.width*v.width,py=v.y+(e.clientY-r.top)/r.height*v.height;v.x=px-(px-v.x)*f;v.y=py-(py-v.y)*f;v.width*=f;v.height*=f;},{passive:false});
s.addEventListener('pointerdown',function(e){d={x:e.clientX,y:e.clientY,vx:v.x,vy:v.y};});window.addEventListener('pointerup',function(){d=null;});
s.addEventListener('pointermove',function(e){if(!d)return;var r=s.getBoundingClientRect();v.x=d.vx-(e.clientX-d.x)*v.width/r.width;v.y=d.vy-(e.clientY-d.y)*v.height/r.height;});})();</script></body></html>`;
      return Promise.resolve(new Blob([doc], { type: 'text/html;charset=utf-8' }));
    }
  };
}
