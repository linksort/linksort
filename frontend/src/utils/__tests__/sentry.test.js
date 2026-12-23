import { stripBreadcrumb, stripEvent } from "../sentry";

const address = "https://linksort.com/change-password?t=1&u=a%40b.com&s=2#x";
const stripped = "https://linksort.com/change-password";

describe("stripEvent", () => {
  it("removes the query from the page address and the referrer", () => {
    const event = {
      message: "boom",
      request: {
        url: address,
        headers: { Referer: address, "User-Agent": "x" },
      },
    };

    expect(stripEvent(event)).toEqual({
      message: "boom",
      request: {
        url: stripped,
        headers: { Referer: stripped, "User-Agent": "x" },
      },
    });
  });

  it("removes the query from the addresses in a stack trace", () => {
    const eventWith = (filename) => ({
      exception: {
        values: [
          { type: "Error", stacktrace: { frames: [{ filename, lineno: 1 }] } },
          { type: "Error" },
        ],
      },
    });

    expect(stripEvent(eventWith(address))).toEqual(eventWith(stripped));
  });

  it("keeps an event without a request", () => {
    expect(stripEvent({ message: "boom" })).toEqual({ message: "boom" });
  });
});

describe("stripBreadcrumb", () => {
  it("removes the query from navigation and request addresses", () => {
    expect(
      stripBreadcrumb({
        category: "navigation",
        data: { from: "/change-password?s=2", to: "/" },
      })
    ).toEqual({
      category: "navigation",
      data: { from: "/change-password", to: "/" },
    });

    expect(
      stripBreadcrumb({ data: { url: "/api/links?search=a", method: "GET" } })
    ).toEqual({ data: { url: "/api/links", method: "GET" } });
  });

  it("keeps a breadcrumb without data", () => {
    expect(stripBreadcrumb({ message: "click" })).toEqual({ message: "click" });
  });
});
