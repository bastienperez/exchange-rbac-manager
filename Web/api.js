// API client. The session token lives in memory only. It is obtained once by
// swapping the one-time launch code (POST /api/session), then sent in the
// X-RBAC-Token header on every call.

let token = null;

export class ApiError extends Error {
  constructor(status, message, detail, body) {
    super(message);
    this.status = status;
    this.detail = detail || '';
    this.body = body || null;
  }
}

/** Swap the launch code for the session token. Removes the code from the address bar first. */
export async function startSession() {
  const url = new URL(window.location.href);
  const code = url.searchParams.get('code');
  if (url.search) history.replaceState(null, '', url.pathname);
  if (!code) throw new ApiError(401, 'No session code in the address.');
  const res = await fetch('/api/session', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    credentials: 'same-origin',
    cache: 'no-store',
    body: JSON.stringify({ code })
  });
  const body = await res.json().catch(() => null);
  if (!res.ok || !body || !body.token) {
    throw new ApiError(res.status, (body && body.error && body.error.message) || 'The session could not start.');
  }
  token = body.token;
}

function buildUrl(path, query) {
  const url = new URL(path, window.location.origin);
  if (query) {
    for (const [k, v] of Object.entries(query)) {
      if (v !== undefined && v !== null && v !== '') url.searchParams.set(k, String(v));
    }
  }
  return url.pathname + url.search;
}

/** Call the API. Throws ApiError with the server message on any non-2xx answer. */
export async function call(method, path, { query, body } = {}) {
  const headers = { 'X-RBAC-Token': token || '' };
  const init = { method, headers, cache: 'no-store', credentials: 'same-origin' };
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    init.body = JSON.stringify(body);
  }
  let res;
  try {
    res = await fetch(buildUrl(path, query), init);
  } catch (e) {
    throw new ApiError(0, 'The local server does not answer. It may have stopped.', String(e));
  }
  const data = await res.json().catch(() => null);
  if (!res.ok) {
    const err = (data && data.error) || {};
    throw new ApiError(res.status, err.message || `Request failed (${res.status}).`, err.detail, data);
  }
  return data;
}

export const get = (path, query) => call('GET', path, { query });
export const post = (path, body) => call('POST', path, { body: body || {} });
export const patch = (path, body) => call('PATCH', path, { body: body || {} });
export const del = (path, query) => call('DELETE', path, { query });
