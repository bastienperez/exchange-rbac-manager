// Browser-side exports (Blob downloads) and clipboard.

/** Download a Blob under a file name. */
export function download(blob, filename) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 2000);
}

/** Neutralise spreadsheet formulas, as Export-RBACReport does on the CLI side. */
function safeCell(value) {
  let s = value === null || value === undefined ? '' : Array.isArray(value) ? value.join('; ') : String(value);
  if (/^[=+\-@\t\r]/.test(s)) s = "'" + s;
  return '"' + s.replace(/"/g, '""') + '"';
}

/** Rows to CSV text. columns: optional list of property names. Skips _* properties. */
export function toCsv(rows, columns) {
  const cols = columns && columns.length ? columns
    : [...new Set(rows.flatMap((r) => Object.keys(r)))].filter((k) => !k.startsWith('_'));
  const lines = [cols.map(safeCell).join(',')];
  for (const r of rows) lines.push(cols.map((c) => safeCell(r[c])).join(','));
  return '﻿' + lines.join('\r\n') + '\r\n';
}

export function downloadCsv(rows, filename, columns) {
  download(new Blob([toCsv(rows, columns)], { type: 'text/csv;charset=utf-8' }), filename);
}

export async function copyText(value) {
  try {
    await navigator.clipboard.writeText(value);
    return true;
  } catch {
    return false;
  }
}
