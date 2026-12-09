import React from "react";
import { render, screen, waitFor } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter, Route } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import LinkView from "../LinkView";
import apiFetch, { ApiError } from "../../utils/apiFetch";

jest.mock("../../utils/apiFetch", () => {
  class MockApiError extends Error {
    constructor(json, status) {
      super(json?.message || "");
      this.status = status;
      Object.assign(this, json);
    }
  }
  return {
    __esModule: true,
    default: jest.fn(),
    ApiError: MockApiError,
    csrfStore: { get: () => "mock-csrf" },
  };
});

jest.mock("../../hooks/chat", () => ({
  useChatContext: () => ({
    isChatOpen: false,
    onToggleChat: jest.fn(),
  }),
}));

function renderLinkView(user, link) {
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false, staleTime: Infinity },
      mutations: { retry: false },
    },
  });
  queryClient.setQueryData("user", user);
  queryClient.setQueryData(["links", "detail", link.id], link);

  return render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <MemoryRouter initialEntries={[`/links/${link.id}`]}>
          <Route path="/links/:linkId">
            <LinkView />
          </Route>
        </MemoryRouter>
      </QueryClientProvider>
    </ChakraProvider>
  );
}

describe("LinkView summary gating", () => {
  const freeUser = {
    id: "u1",
    plan: "free",
    features: { assistant: false, autoTags: false, summaries: false },
    billing: {
      enabled: true,
      status: "none",
      price: { unitAmount: 500, currency: "usd", interval: "month" },
    },
  };

  const baseLink = {
    id: "link-1",
    folderId: "root",
    title: "How index cards work",
    url: "https://example.com/cards",
    site: "example.com",
    corpus: "<p>Body text of the article.</p>",
    createdAt: "2026-12-01T12:00:00Z",
    isFavorite: false,
    isAnnotated: false,
    isSummarized: false,
    summary: "",
    tagPaths: [],
    tagDetails: [],
    userTags: [],
  };

  beforeEach(() => {
    apiFetch.mockReset();
  });

  afterEach(() => {
    window.__SERVER_DATA__ = {};
  });

  it("skips summarize endpoint and shows UpgradePrompt when summaries feature is false and link has no summary", async () => {
    renderLinkView(freeUser, baseLink);

    expect(screen.getByText("How index cards work")).toBeInTheDocument();
    expect(screen.getByTestId("upgrade-prompt")).toBeInTheDocument();
    expect(apiFetch).not.toHaveBeenCalledWith(
      "/api/links/link-1/summarize",
      expect.anything()
    );
  });

  it("shows existing summary without calling summarize when summaries feature is false", () => {
    const summarizedLink = {
      ...baseLink,
      isSummarized: true,
      summary: "Index cards organize thoughts into discrete, portable units.",
    };

    renderLinkView(freeUser, summarizedLink);

    expect(
      screen.getByText("Index cards organize thoughts into discrete, portable units.")
    ).toBeInTheDocument();
    expect(screen.queryByTestId("upgrade-prompt")).not.toBeInTheDocument();
    expect(apiFetch).not.toHaveBeenCalledWith(
      "/api/links/link-1/summarize",
      expect.anything()
    );
  });

  it("shows UpgradePrompt when summarize returns HTTP 402 upgrade_required", async () => {
    const consoleErrorSpy = jest
      .spyOn(console, "error")
      .mockImplementation(() => {});
    const staleUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
    };

    apiFetch.mockImplementation((url) => {
      if (url === "/api/links/link-1/summarize") {
        return Promise.reject(
          new ApiError(
            {
              message: "Upgrade required",
              code: "upgrade_required",
              feature: "summaries",
            },
            402
          )
        );
      }
      if (url === "/api/users") {
        return Promise.resolve({ user: freeUser });
      }
      return Promise.resolve({ link: baseLink });
    });

    renderLinkView(staleUser, baseLink);

    await waitFor(() => {
      expect(screen.getByTestId("upgrade-prompt")).toBeInTheDocument();
    });
    consoleErrorSpy.mockRestore();
  });
});
