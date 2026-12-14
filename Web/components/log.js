// Activity log drawer and status bar.
// createLog({ text, count, body, toggle }) returns { write(level, msg), clear(), exportText() }.
// createStatus({ dot, text, count }, log) returns { set(level, msg), count(n) }.

const TAGS = { info: 'INFO ', ok: 'OK   ', warn: 'WARN ', error: 'ERROR' };

export function createLog({ text, count, body, toggle }) {
  const lines = [];
  const setOpen = (open) => {
    body.hidden = !open;
    toggle.setAttribute('aria-expanded', String(open));
  };
  toggle.addEventListener('click', () => setOpen(body.hidden));
  // Closes on a click elsewhere or Escape, so it never sits on top of the page.
  document.addEventListener('mousedown', (e) => { if (!body.hidden && !body.contains(e.target) && !toggle.contains(e.target)) setOpen(false); });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !body.hidden) setOpen(false); });
  const render = () => {
    text.textContent = lines.join('\n');
    count.textContent = String(lines.length);
    text.scrollTop = text.scrollHeight;
  };
  return {
    write(level, msg) {
      const d = new Date();
      const p = (n) => String(n).padStart(2, '0');
      lines.push(`${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())} [${TAGS[level] || TAGS.info}] ${msg}`);
      if (lines.length > 2000) lines.shift();
      render();
      if (level === 'error' && body.hidden) setOpen(true);
    },
    clear() { lines.length = 0; render(); },
    exportText() { return '﻿' + lines.join('\r\n') + '\r\n'; }
  };
}

export function createStatus({ dot, text, count }, log) {
  return {
    set(level, msg) {
      const first = String(msg).split('\n')[0];
      text.textContent = first.length > 220 ? first.slice(0, 217) + '...' : first;
      text.title = String(msg);
      dot.className = 'dot dot-' + level;
      if (log) log.write(level, String(msg));
    },
    count(n, label = 'items') {
      count.textContent = n === null || n === undefined ? '' : `${n} ${label}`;
    }
  };
}
