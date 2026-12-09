// Row drawer. Opens on the right under the top bar, about 560 px wide.
// createDetails(host, { onNavigate(nav), onClose(), onStep(delta), onWide(on) }) returns
//   show({ pill, title, sub, chips, command, actions, links, rows, nav, pos })
//     pill:    { text, accent }           state badge at the top left
//     chips:   [{ label, value }]         key figures under the title
//     command: string                     read command, shown in monospace with Copy
//     actions: [{ label, icon, onClick, danger }]   buttons beside the command
//     links:   [{ label, icon, onClick }]           buttons beside the title
//     rows:    [{ key, value }]           Details list
//     nav:     { view, name, label }      link under the details
//     pos:     { index, total }           "5 of 34" with previous and next
//   setChip(label, value), addRows(rows), addSection(heading, items), addBlock(heading, node, first),
//   hide(), isOpen()

import { el, clear, text } from './util.js';
import { copyText } from './export.js';

const icon = (name) => el('i', { class: `fa-solid fa-${name}`, 'aria-hidden': 'true' });

function iconButton(name, label, onClick, disabled) {
  const b = el('button', { type: 'button', class: 'btn icon', 'aria-label': label, title: label, disabled: Boolean(disabled) }, icon(name));
  b.addEventListener('click', onClick);
  return b;
}

function actionButton({ label, icon: ic, onClick, danger }) {
  const b = el('button', { type: 'button', class: 'btn' + (danger ? ' danger' : '') }, ic ? icon(ic) : null, label);
  b.addEventListener('click', onClick);
  return b;
}

export function createDetails(host, { onNavigate, onClose, onStep, onWide } = {}) {
  let current = null;
  let wide = false;

  function hide() {
    if (host.hidden) return;
    host.hidden = true;
    clear(host);
    current = null;
    if (onClose) onClose();
  }

  function show({ pill, title, sub, chips = [], command, actions = [], links = [], rows = [], groups = [], nav, pos }) {
    current = { title, rows: [...rows, ...groups.flatMap((g) => g.rows)], sections: [] };
    clear(host);
    host.hidden = false;
    host.classList.toggle('wide', wide);

    const head = el('div', { class: 'dh' });
    const badges = el('div', { class: 'badges' });
    if (pill) badges.append(el('span', { class: 'pill' + (pill.accent ? ' accent' : '') + (pill.kind ? ' kind' : ''), text: pill.text }));
    const acts = el('div', { class: 'acts' });
    if (pos && pos.total > 0) {
      acts.append(
        el('span', { class: 'pos', text: `${pos.index + 1} of ${pos.total}` }),
        iconButton('chevron-up', 'Previous row', () => onStep && onStep(-1), pos.index <= 0),
        iconButton('chevron-down', 'Next row', () => onStep && onStep(1), pos.index >= pos.total - 1)
      );
    }
    const expand = iconButton(wide ? 'compress' : 'expand', wide ? 'Narrow drawer' : 'Wide drawer', () => {
      wide = !wide;
      host.classList.toggle('wide', wide);
      expand.replaceChildren(icon(wide ? 'compress' : 'expand'));
      expand.setAttribute('aria-label', wide ? 'Narrow drawer' : 'Wide drawer');
      if (onWide) onWide(wide);
    });
    acts.append(expand, iconButton('xmark', 'Close', hide));
    head.append(badges, acts, el('h2', { class: 'dtitle', text: title || '' }));
    if (links.length || actions.length) {
      head.append(el('div', { class: 'btnrow' },
        el('div', { class: 'cmds' }, actions.map(actionButton)),
        el('div', { class: 'links' }, links.map(actionButton))));
    }
    if (sub) head.append(el('div', { class: 'sub', text: sub }));
    const chipBox = el('div', { class: 'chips' });
    for (const c of chips) chipBox.append(chip(c));
    head.append(chipBox);
    chipBox.hidden = !chips.length;
    if (command) {
      const copy = el('button', { type: 'button', text: 'Copy', 'aria-label': 'Copy the command' });
      copy.addEventListener('click', async () => flash(copy, await copyText(command)));
      head.append(el('div', { class: 'cmdrow' }, el('span', { class: 'cmd' }, el('code', { text: command, title: command }), copy)));
    }

    const body = el('div', { class: 'dbody' });
    // groups: [{ heading, rows }] titled lists; an empty value is left out rather than shown as '-'.
    for (const g of groups) {
      const filled = g.rows.filter((r) => text(r.value));
      if (!filled.length) continue;
      const dl = el('dl', { class: 'dl' });
      for (const r of filled) dl.append(el('dt', { text: r.key }), el('dd', { class: r.mono ? 'mono' : '', text: text(r.value), title: r.title || '' }));
      body.append(el('section', { class: 'dsec dsec-group' }, el('h4', { text: g.heading }), dl));
    }
    if (groups.length && !rows.length) {
      const copyAll = el('button', { type: 'button', class: 'linkish', text: 'Copy all details' });
      copyAll.addEventListener('click', async () => {
        const lines = [current.title, ...current.rows.filter((r) => text(r.value)).map((r) => `${r.key}: ${text(r.value)}`)];
        flash(copyAll, await copyText(lines.join('\n')));
      });
      body.append(el('section', { class: 'dsec dsec-details' }, el('p', { class: 'muted' }, copyAll)));
    }
    if (rows.length) {
      const dl = el('dl', { class: 'dl' });
      for (const r of rows) {
        const v = text(r.value);
        dl.append(el('dt', { text: r.key }), el('dd', { class: v ? '' : 'nil', text: v || '-' }));
      }
      const sec = el('section', { class: 'dsec dsec-details' }, el('h4', { text: 'Details' }), dl);
      if (nav && onNavigate) {
        const link = el('button', { type: 'button', class: 'link-btn', text: nav.label });
        link.addEventListener('click', () => onNavigate(nav));
        sec.append(el('p', {}, link));
      }
      const copyAll = el('button', { type: 'button', class: 'linkish', text: 'Copy all details' });
      copyAll.addEventListener('click', async () => {
        const lines = [current.title, ...current.rows.map((r) => `${r.key}: ${text(r.value)}`)];
        for (const s of current.sections) lines.push('', s.heading, ...s.items.map((i) => (typeof i === 'string' ? i : i.text)));
        flash(copyAll, await copyText(lines.join('\n')));
      });
      sec.append(el('p', { class: 'muted' }, copyAll));
      body.append(sec);
    }
    host.append(head, body);
  }

  /** Append rows to the Details list. */
  function addRows(more) {
    if (!current) return;
    const dl = host.querySelector('.dsec-details .dl');
    if (!dl) return;
    for (const r of more) {
      const v = text(r.value);
      current.rows.push(r);
      dl.append(el('dt', { text: r.key }), el('dd', { class: v ? '' : 'nil', text: v || '-' }));
    }
  }

  function chip({ label, value }) {
    return el('span', { class: 'kv', 'data-label': label }, el('span', { text: label }), el('em', { text: text(value) || '-' }));
  }

  function setChip(label, value) {
    if (!current) return;
    const box = host.querySelector('.dh .chips');
    const existing = box.querySelector(`.kv[data-label="${CSS.escape(label)}"]`);
    const node = chip({ label, value });
    if (existing) existing.replaceWith(node); else box.append(node);
    box.hidden = false;
  }

  function flash(btn, ok) {
    const old = btn.textContent;
    btn.textContent = ok ? 'Copied' : 'Copy failed';
    setTimeout(() => { btn.textContent = old; }, 1200);
  }

  /** Add a titled block before the Details section (first) or after it. */
  function addBlock(heading, node, first) {
    if (!current) return null;
    const body = host.querySelector('.dbody');
    const sec = el('section', { class: 'dsec' }, el('h4', { text: heading }), node);
    const details = body.querySelector('.dsec-details');
    if (first && details) body.insertBefore(sec, details); else body.append(sec);
    return sec;
  }

  function addSection(heading, items, first) {
    if (!current) return null;
    const ul = el('ul', { class: 'dlist' });
    for (const item of items) {
      if (typeof item === 'string') { ul.append(el('li', { text: item })); continue; }
      const li = el('li');
      if (item.nav && onNavigate) {
        const b = el('button', { type: 'button', class: 'link-btn', text: item.text });
        b.addEventListener('click', () => onNavigate(item.nav));
        li.append(b);
      } else li.append(item.text);
      if (item.note) li.append(el('span', { class: 's', text: ` ${item.note}` }));
      ul.append(li);
    }
    if (!items.length) ul.append(el('li', { class: 'dempty', text: 'None.' }));
    current.sections.push({ heading, items });
    return addBlock(heading, ul, first);
  }

  return { show, hide, setChip, addRows, addSection, addBlock, isOpen: () => !host.hidden, isWide: () => wide };
}
