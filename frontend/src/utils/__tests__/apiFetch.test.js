const STALE_TOKEN = "stale-token";
const FRESH_TOKEN = "fresh-token";

function json(status, body, headers = {}) {
  return new Response(JSON.stringify(body), { status, headers });
}

// Stands in for the server: like the CSRF middleware, it refuses a write
// whose token is not the current one before running it, and GET /api/users
// answers a signed-in caller with a token for the current session.
function fakeServer({
  validToken = FRESH_TOKEN,
  getUser = () => json(200, { user: {} }, { "X-Csrf-Token": FRESH_TOKEN }),
  onWrite = () => json(200, { ok: true }),
} = {}) {
  const server = { requests: [], writes: 0 };

  global.fetch = jest.fn(async (url, init) => {
    const { method, headers } = init;
    const token = headers.get("X-Csrf-Token");
    server.lastInit = init;
    server.requests.push(token ? `${method} ${url} ${token}` : `${method} ${url}`);

    if (method === "GET") return url === "/api/users" ? getUser() : json(200, {});
    if (token !== validToken) return json(403, { message: "Forbidden" });

    server.writes += 1;
    return onWrite();
  });

  return server;
}

describe("apiFetch", () => {
  let apiFetch;
  let csrfFetch;

  beforeEach(() => {
    // The module reads the token the document was rendered with on import.
    jest.resetModules();
    document.head.innerHTML = `<meta name="csrf" content="${STALE_TOKEN}">`;
    ({ default: apiFetch, csrfFetch } = require("../apiFetch"));
  });

  it("recovers from a stale CSRF token by fetching a fresh one and retrying the write once", async () => {
    const server = fakeServer({ onWrite: () => json(200, { link: { id: "1" } }) });

    await expect(
      apiFetch("/api/links/1/summarize", { method: "POST", body: {} })
    ).resolves.toEqual({ link: { id: "1" } });

    expect(server.requests).toEqual([
      `POST /api/links/1/summarize ${STALE_TOKEN}`,
      "GET /api/users",
      `POST /api/links/1/summarize ${FRESH_TOKEN}`,
    ]);
    expect(server.writes).toBe(1);
  });

  it("asks the server, not the browser cache, for the fresh token", async () => {
    // A page shown from the browser's history gets cached API responses.
    fakeServer();

    await apiFetch("/api/links", { method: "POST", body: {} });

    const [url, init] = global.fetch.mock.calls[1];
    expect(url).toBe("/api/users");
    expect(init.cache).toBe("no-store");
  });

  it("uses the refreshed token for later writes without another round trip", async () => {
    const server = fakeServer();

    await apiFetch("/api/links", { method: "POST", body: {} });
    await apiFetch("/api/links/1", { method: "DELETE" });

    expect(server.requests.slice(3)).toEqual([`DELETE /api/links/1 ${FRESH_TOKEN}`]);
  });

  it("picks up the token from GET /api/users before any write fails", async () => {
    const server = fakeServer();

    await apiFetch("/api/users");
    await apiFetch("/api/links", { method: "POST", body: {} });

    expect(server.requests).toEqual(["GET /api/users", `POST /api/links ${FRESH_TOKEN}`]);
  });

  it("refreshes once when several writes fail together", async () => {
    const server = fakeServer();

    await Promise.all([
      apiFetch("/api/conversations/review", { method: "POST", body: {} }),
      apiFetch("/api/links/1/summarize", { method: "POST", body: {} }),
    ]);

    expect(server.requests.filter((r) => r === "GET /api/users")).toHaveLength(1);
    expect(server.writes).toBe(2);
  });

  it("gives up after one retry", async () => {
    const server = fakeServer({ validToken: "a-token-the-client-never-gets" });

    await expect(
      apiFetch("/api/links", { method: "POST", body: {} })
    ).rejects.toMatchObject({ message: "Forbidden" });

    expect(server.requests).toEqual([
      `POST /api/links ${STALE_TOKEN}`,
      "GET /api/users",
      `POST /api/links ${FRESH_TOKEN}`,
    ]);
    expect(server.writes).toBe(0);
  });

  it("does not retry when there is no fresh token to be had", async () => {
    // Signed out: the anonymous CSRF token cannot be refreshed this way.
    const server = fakeServer({ getUser: () => json(401, { message: "Unauthorized" }) });

    await expect(
      apiFetch("/api/users/forgot-password", { method: "POST", body: {} })
    ).rejects.toMatchObject({ message: "Forbidden" });

    expect(server.requests).toEqual([
      `POST /api/users/forgot-password ${STALE_TOKEN}`,
      "GET /api/users",
    ]);
  });

  it("does not retry when the refresh itself fails", async () => {
    const server = fakeServer({ getUser: () => Promise.reject(new TypeError("Failed to fetch")) });

    await expect(
      apiFetch("/api/links", { method: "POST", body: {} })
    ).rejects.toMatchObject({ message: "Forbidden" });

    expect(server.requests).toEqual([`POST /api/links ${STALE_TOKEN}`, "GET /api/users"]);
  });

  // Uploads and streamed responses cannot use apiFetch; they get the same
  // recovery from csrfFetch, which resolves with the Response itself.
  it("resends a non-JSON write as it was given", async () => {
    const server = fakeServer({ onWrite: () => new Response("streamed", { status: 200 }) });
    const body = new FormData();
    const { signal } = new AbortController();

    const response = await csrfFetch("/api/users/import-pocket", { method: "POST", body, signal });

    expect(response.status).toBe(200);
    await expect(response.text()).resolves.toBe("streamed");
    expect(server.requests).toEqual([
      `POST /api/users/import-pocket ${STALE_TOKEN}`,
      "GET /api/users",
      `POST /api/users/import-pocket ${FRESH_TOKEN}`,
    ]);
    expect(server.lastInit).toMatchObject({ body, signal, credentials: "same-origin" });
  });

  it("leaves other failures alone", async () => {
    const server = fakeServer({
      validToken: STALE_TOKEN,
      onWrite: () => json(500, { message: "Something went wrong" }),
    });

    await expect(
      apiFetch("/api/links/1/summarize", { method: "POST", body: {} })
    ).rejects.toMatchObject({ message: "Something went wrong" });

    expect(server.requests).toEqual([`POST /api/links/1/summarize ${STALE_TOKEN}`]);
    expect(server.writes).toBe(1);
  });
});
