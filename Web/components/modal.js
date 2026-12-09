// Modal dialogs: generic open(), the cmdlet preview, a confirm, and an info box.
// Focus is trapped inside the dialog. Escape cancels. The opener gets focus back.

import { el, clear } from './util.js';
import { copyText } from './export.js';

const root = () => document.getElementById('modal-root');

/**
 * Open a dialog. build(body, close) fills the body. buttons: [{ label, kind, value, onClick, default }].
 * Returns a Promise resolved with the value of the button pressed, or null on cancel.
 */
export function openModal({ title, subtitle, width, build, buttons = [], className }) {
  return new Promise((resolve) => {
    const opener = document.activeElement;
    const backdrop = el('div', { class: 'modal-backdrop' });
    const dialog = el('div', { class: 'modal ' + (className || ''), role: 'dialog', 'aria-modal': 'true', 'aria-label': title });
    if (width) dialog.style.width = width;
    const head = el('div', { class: 'modal-head' }, el('h3', { text: title }), subtitle ? el('p', { class: 'muted', text: subtitle }) : null);
    const body = el('div', { class: 'modal-body' });
    const foot = el('div', { class: 'modal-foot' });
    dialog.append(head, body, foot);
    backdrop.append(dialog);
    let done = false;

    const close = (value) => {
      if (done) return;
      done = true;
      backdrop.remove();
      document.removeEventListener('keydown', onKey, true);
      if (opener && opener.focus) opener.focus();
      resolve(value === undefined ? null : value);
    };

    for (const b of buttons) {
      const btn = el('button', { type: 'button', class: 'btn ' + (b.kind ? 'btn-' + b.kind : ''), text: b.label });
      btn.addEventListener('click', async () => {
        if (b.onClick) {
          const r = await b.onClick(close, btn);
          if (r === false) return;
        }
        if (b.value !== undefined) close(b.value);
      });
      if (b.default) btn.dataset.default = '1';
      foot.append(btn);
    }

    function onKey(e) {
      if (e.key === 'Escape') { e.preventDefault(); close(null); return; }
      if (e.key === 'Enter' && e.target.tagName !== 'TEXTAREA' && e.target.tagName !== 'BUTTON' && !e.target.closest('.no-enter')) {
        const def = foot.querySelector('[data-default="1"]');
        if (def) { e.preventDefault(); def.click(); }
        return;
      }
      if (e.key === 'Tab') {
        const focusables = [...dialog.querySelectorAll('button, input, select, textarea, [tabindex="0"]')].filter((n) => !n.disabled && n.offsetParent !== null);
        if (!focusables.length) return;
        const first = focusables[0];
        const last = focusables[focusables.length - 1];
        if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
        else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
      }
    }
    document.addEventListener('keydown', onKey, true);
    if (build) build(body, close);
    root().append(backdrop);
    const firstField = body.querySelector('input:not([readonly]), select, textarea:not([readonly])');
    (firstField || foot.querySelector('[data-default="1"]') || foot.querySelector('button')).focus();
  });
}

/** Show the cmdlet preview. Resolves true when the user presses Run cmdlet. */
export function showPreview(title, preview) {
  return openModal({
    title,
    subtitle: 'Review the command that will be executed on Exchange Online.',
    width: '760px',
    build(body) {
      body.append(el('pre', { class: 'preview', tabindex: '0', text: preview || '(no command)' }));
    },
    buttons: [
      {
        label: 'Copy cmdlet',
        onClick: async (close, btn) => {
          const ok = await copyText(preview);
          btn.textContent = ok ? 'Copied' : 'Copy failed';
          setTimeout(() => { btn.textContent = 'Copy cmdlet'; }, 1500);
          return false;
        }
      },
      { label: 'Cancel', value: false },
      { label: 'Run cmdlet', kind: 'primary', value: true, default: true }
    ]
  }).then((v) => v === true);
}

export function confirmBox(title, message, { okLabel = 'OK', danger = false } = {}) {
  return openModal({
    title,
    width: '460px',
    build(body) { body.append(el('p', { text: message })); },
    buttons: [
      { label: 'Cancel', value: false },
      { label: okLabel, kind: danger ? 'danger' : 'primary', value: true, default: true }
    ]
  }).then((v) => v === true);
}

export function infoBox(title, message) {
  return openModal({
    title,
    width: '520px',
    build(body) {
      for (const p of String(message).split('\n\n')) body.append(el('p', { text: p }));
    },
    buttons: [{ label: 'Close', kind: 'primary', value: true, default: true }]
  });
}

export function closeAll() {
  clear(root());
}
