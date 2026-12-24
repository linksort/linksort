import { renderHook, act } from "@testing-library/react-hooks";
import { QueryClient, QueryClientProvider } from "react-query";
import { Router } from "react-router-dom";
import { createMemoryHistory } from "history";

import apiFetch from "../../utils/apiFetch";
import { GlobalFiltersProvider, useFilters } from "../filters";
import { useLinks } from "../links";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
}));

jest.mock("@chakra-ui/react", () => ({
  useToast: () => jest.fn(),
}));

const user = { id: "u1", folderTree: { id: "root", name: "root", children: [] } };

// The parameters as the server reads them: decoded exactly once.
function paramsOf(url) {
  return new URL(url, "http://localhost").searchParams;
}

function lastLinksRequest() {
  const urls = apiFetch.mock.calls
    .map(([url]) => url)
    .filter((url) => url.startsWith("/api/links?"));

  return paramsOf(urls[urls.length - 1]);
}

describe("useFilters search", () => {
  let history;

  // Renders the filters next to the list that reads them, starting at a URL.
  function renderFilters(url = "/") {
    history = createMemoryHistory({ initialEntries: [url] });
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });

    return renderHook(
      () => {
        useLinks();
        return useFilters();
      },
      {
        wrapper: ({ children }) => (
          <QueryClientProvider client={queryClient}>
            <Router history={history}>
              <GlobalFiltersProvider>{children}</GlobalFiltersProvider>
            </Router>
          </QueryClientProvider>
        ),
      }
    );
  }

  async function search(result, query) {
    await act(async () => {
      result.current.handleSearch(query);
    });
  }

  beforeEach(() => {
    localStorage.clear();
    window.__SERVER_DATA__ = { user };
    apiFetch.mockReset();
    apiFetch.mockImplementation((url) =>
      Promise.resolve(url === "/api/users" ? { user } : { links: [] })
    );
  });

  afterEach(() => {
    delete window.__SERVER_DATA__;
  });

  it("encodes the query once in the URL", async () => {
    const { result } = renderFilters();

    await search(result, "paper lanterns");

    expect(history.location.search).toBe("?search=paper%20lanterns");
  });

  it.each([
    ["spaces", "paper lanterns"],
    ["a percent sign", "100% rye"],
    ["a percent escape", "what %20 means"],
    ["a plus sign", "c++ tips"],
    ["an ampersand", "salt & smoke"],
    ["a hash", "c# notes"],
    ["quotes", "\"paper lanterns\" o'clock"],
    ["accents", "crème brûlée"],
    ["non-Latin text", "東京の喫茶店"],
  ])("keeps %s intact in the URL, the request and the field", async (_, query) => {
    const { result } = renderFilters();

    await search(result, query);

    expect(paramsOf(history.location.search).get("search")).toBe(query);
    expect(lastLinksRequest().get("search")).toBe(query);
    expect(result.current.searchQuery).toBe(query);
  });

  it("keeps the query intact when another link is built from it", async () => {
    const { result } = renderFilters();

    await search(result, "100% rye");
    await act(async () => {
      result.current.handleGoToNextPage();
    });

    expect(lastLinksRequest().get("search")).toBe("100% rye");
    expect(lastLinksRequest().get("page")).toBe("1");
  });

  it.each([
    ["starts", "/?page=3", "rye"],
    ["changes", "/?page=3&search=oats", "rye"],
    ["clears", "/?page=3&search=oats", ""],
  ])("goes back to the first page when a search %s", async (_, url, query) => {
    const { result } = renderFilters(url);
    expect(result.current.pageNumber).toBe("3");

    await search(result, query);

    expect(paramsOf(history.location.search).has("page")).toBe(false);
    expect(lastLinksRequest().get("page")).toBe("0");
    expect(lastLinksRequest().get("search")).toBe(query);
    expect(result.current.pageNumber).toBe("0");
  });

  it("keeps the other filters when a search starts", async () => {
    const { result } = renderFilters("/?folder=f1&favorite=1&page=2");

    await search(result, "rye");

    expect(lastLinksRequest().get("folder")).toBe("f1");
    expect(lastLinksRequest().get("favorite")).toBe("1");
  });

  it("reads a search parameter without a value as no search", () => {
    const { result } = renderFilters("/?search");

    expect(result.current.searchQuery).toBe("");
  });
});
