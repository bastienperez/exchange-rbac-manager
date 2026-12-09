// Details panel (inspector).
// createDetails(host, { onNavigate(nav) }) returns
//   show({ badge, title, rows: [{ key, value }], nav })  nav: { view, name, label }
//   addSection(heading, items)  items: strings, or { text, nav }; returns the section element
//   hide(), isOpen()

import { el, clear, text } from './util.js';
import { copyText } from './export.js';

export function createDetails(host, { onNavigate, onClose } = {}) {
  let current = null;

  function hide() {
    host.hidden = true;
    clear(host);
    current = null;
    if (onClose) onClose();
  }

  function show({ badge, title, rows = [], nav }) {
    current = { title, rows: [...rows], sections: [] };
    clear(host);
    host.hidden = false;
    const close = el('button', { type: 'button', class: 'icon-btn', 'aria-label': 'Close inspector', text: '×' });
    close.addEventListener('click', hide);
    host.append(
      el('div', { class: 'insp-head' },
        el('div', { class: 'insp-kicker' }, el('span', { text: 'INSPECTOR' }), el('span', { class: 'badge badge-neutral', text: badge || '' })),
        close),
      el('h3', { class: 'insp-title', text: title || '' })
    );
    const dl = el('dl', { class: 'insp-rows' });
    for (const r of rows) {
      const v = text(r.value);
      dl.append(el('dt', { text: r.key }), el('dd', { class: v ? '' : 'nil', text: v || '-' }));
    }
    host.append(dl);
    if (nav && onNavigate) {
      const link = el('button', { type: 'button', class: 'link-btn', text: nav.label + ' →' });
      link.addEventListener('click', () => onNavigate(nav));
      host.append(link);
    }
    const sections = el('div', { class: 'insp-sections' });
    host.append(sections);
    const copyName = el('button', { type: 'button', class: 'btn btn-small', text: 'Copy name' });
    copyName.addEventListener('click', async () => flash(copyName, await copyText(title || '')));
    const copyAll = el('button', { type: 'button', class: 'btn btn-small', text: 'Copy all' });
    copyAll.addEventListener('click', async () => {
      const lines = current.rows.map((r) => `${r.key}: ${text(r.value)}`);
      for (const s of current.sections) lines.push('', s.heading, ...s.items.map((i) => (typeof i === 'string' ? i : i.text)));
      flash(copyAll, await copyText(lines.join('\n')));
    });
    host.append(el('div', { class: 'insp-foot' }, copyName, copyAll));
  }

  function flash(btn, ok) {
    const old = btn.textContent;
    btn.textContent = ok ? 'Copied' : 'Copy failed';
    setTimeout(() => { btn.textContent = old; }, 1200);
  }

  function addSection(heading, items) {
    if (!current) return null;
    const sections = host.querySelector('.insp-sections');
    const sec = el('section', { class: 'insp-section' }, el('h4', { text: heading }));
    const ul = el('ul');
    for (const item of items) {
      if (typeof item === 'string') ul.append(el('li', { text: item }));
      else {
        const li = el('li');
        if (item.nav && onNavigate) {
          const b = el('button', { type: 'button', class: 'link-btn', text: item.text });
          b.addEventListener('click', () => onNavigate(item.nav));
          li.append(b);
        } else li.textContent = item.text;
        ul.append(li);
      }
    }
    sec.append(ul);
    sections.append(sec);
    current.sections.push({ heading, items });
    return sec;
  }

  return { show, hide, addSection, isOpen: () => !host.hidden };
}
