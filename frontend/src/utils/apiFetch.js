import CSRFStore from "./csrf";

const API_ORIGIN = "";
const WRITE_METHODS = ["POST", "PATCH", "PUT", "DELETE"];

export const csrfStore = new CSRFStore();

let csrfRefresh = null;

class ApiError extends Error {
  constructor(json) {
    super();

    const keys = Object.keys(json);

    for (let i = 0; i < keys.length; i++) {
      this[keys[i]] = json[keys[i]];
    }
  }
}

// GET /api/users answers a signed-in user with a CSRF token for their current
// session, which csrfFetch stores like any other. The answer must come from
// the server: a page shown from the browser's history would otherwise get a
// cached one. Concurrent callers share one request. Never rejects: without a
// fresh token there is just nothing to retry.
function refreshCsrfToken() {
  if (!csrfRefresh) {
    csrfRefresh = csrfFetch("/api/users", { cache: "no-store" })
      .catch(() => {})
      .finally(() => {
        csrfRefresh = null;
      });
  }

  return csrfRefresh;
}

/*
 * Sends a request to the API and resolves with the raw Response. Every request
 * to the API goes through here: apiFetch for JSON, and direct callers only for
 * what apiFetch cannot do (uploads, streamed responses).
 *
 * Writes carry the CSRF token. That token can outlive its usefulness (the page
 * was restored from the browser's cache, or the session changed in another
 * tab), in which case the server refuses the write with a 403 before running
 * it. We then fetch a current token and send the write again, once.
 *
 * @param {string} url
 * @param {Object} init - fetch options. The body must be reusable (not a stream).
 */
export async function csrfFetch(url, { method = "GET", headers, ...init } = {}) {
  const isWrite = WRITE_METHODS.includes(method);

  async function send(token) {
    const allHeaders = new Headers(headers);

    if (isWrite) {
      allHeaders.set("X-Csrf-Token", token);
    }

    const response = await fetch(`${API_ORIGIN}${url}`, {
      ...init,
      method,
      headers: allHeaders,
      mode: "same-origin",
      credentials: "same-origin",
    });

    csrfStore.scanResponse(response);

    return response;
  }

  const token = csrfStore.get();
  const response = await send(token);

  if (!isWrite || response.status !== 403) {
    return response;
  }

  if (csrfStore.get() === token) {
    await refreshCsrfToken();
  }

  // Only a token the server has not seen yet is worth another try.
  return csrfStore.get() === token ? response : send(csrfStore.get());
}

export default async function apiFetch(url, data = {}) {
  const init = { method: data.method || "GET" };

  if (WRITE_METHODS.includes(init.method)) {
    init.headers = { "Content-Type": "application/json" };
    init.body = JSON.stringify(data.body);
  }

  const response = await csrfFetch(url, init);

  if (response.status === 204) {
    return {};
  }

  const json = await response.json();

  if (response.status >= 400) {
    throw new ApiError(json);
  }

  return json;
}
