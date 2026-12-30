import React from "react";
import { act, render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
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

  it("skips summarize endpoint and shows calm AI-off notice when aiConsent.allowed is false", () => {
    const declinedUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
    };

    renderLinkView(declinedUser, baseLink);

    expect(screen.getByText("How index cards work")).toBeInTheDocument();
    expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    expect(screen.getByText(/AI is turned off/i)).toBeInTheDocument();
    expect(screen.queryByTestId("upgrade-prompt")).not.toBeInTheDocument();
    expect(apiFetch).not.toHaveBeenCalledWith(
      "/api/links/link-1/summarize",
      expect.anything()
    );
  });

  it("shows calm AI-off notice without upsell when stale user gets 403 ai_consent_declined", async () => {
    const consoleErrorSpy = jest
      .spyOn(console, "error")
      .mockImplementation(() => {});
    const staleUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: null,
    };
    const refreshedDeclinedUser = {
      ...staleUser,
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
    };

    apiFetch.mockImplementation((url) => {
      if (url === "/api/links/link-1/summarize") {
        return Promise.reject(
          new ApiError(
            {
              message: "AI is turned off for this account.",
              code: "ai_consent_declined",
            },
            403
          )
        );
      }
      if (url === "/api/users") {
        return Promise.resolve({ user: refreshedDeclinedUser });
      }
      return Promise.resolve({ link: baseLink });
    });

    renderLinkView(staleUser, baseLink);

    await waitFor(() => {
      expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    });
    expect(screen.queryByTestId("upgrade-prompt")).not.toBeInTheDocument();
    consoleErrorSpy.mockRestore();
  });

  it.each([
    ["is slow", () => new Promise(() => {})],
    ["fails", () => Promise.reject(new Error("offline"))],
  ])("asks for a summary once when the cached answer is a stale yes and the user refresh %s", async (_, refresh) => {
    const consoleErrorSpy = jest
      .spyOn(console, "error")
      .mockImplementation(() => {});
    const staleUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: { allowed: true, answeredAt: "2026-12-24T12:00:00Z" },
    };

    apiFetch.mockImplementation((url) => {
      if (url === "/api/links/link-1/summarize") {
        return new Promise((resolve, reject) =>
          setTimeout(
            () =>
              reject(
                new ApiError(
                  {
                    message: "AI is turned off for this account.",
                    code: "ai_consent_declined",
                  },
                  403
                )
              ),
            20
          )
        );
      }
      if (url === "/api/users") return refresh();
      return Promise.resolve({ link: baseLink });
    });

    renderLinkView(staleUser, baseLink);

    await waitFor(() => {
      expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    });
    // Long enough for a repeated request to show up.
    await act(() => new Promise((resolve) => setTimeout(resolve, 500)));

    expect(
      apiFetch.mock.calls.filter(([url]) => url === "/api/links/link-1/summarize")
    ).toHaveLength(1);
    expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    consoleErrorSpy.mockRestore();
  });

  it("still requests summarize automatically when aiConsent is null (unanswered)", async () => {
    const unansweredPlusUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: null,
    };

    apiFetch.mockResolvedValue({
      link: { ...baseLink, isSummarized: true, summary: "Auto summary." },
    });

    renderLinkView(unansweredPlusUser, baseLink);

    await waitFor(() => {
      expect(apiFetch).toHaveBeenCalledWith("/api/links/link-1/summarize", {
        body: {},
        method: "POST",
      });
    });
  });

  it("recovers without a page reload when user changes from declined to allowed even after a stale 403 summaryError", async () => {
    const consoleErrorSpy = jest
      .spyOn(console, "error")
      .mockImplementation(() => {});
    const staleUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: null,
    };
    const declinedUser = {
      ...staleUser,
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
    };
    const allowedUser = {
      ...staleUser,
      aiConsent: { allowed: true, answeredAt: "2026-12-24T13:00:00Z" },
    };

    let summarizeCalls = 0;
    apiFetch.mockImplementation((url) => {
      if (url === "/api/links/link-1/summarize") {
        summarizeCalls += 1;
        if (summarizeCalls === 1) {
          return Promise.reject(
            new ApiError(
              {
                message: "AI is turned off for this account.",
                code: "ai_consent_declined",
              },
              403
            )
          );
        }
        return Promise.resolve({
          link: { ...baseLink, isSummarized: true, summary: "Recovered summary." },
        });
      }
      if (url === "/api/users") {
        return Promise.resolve({ user: declinedUser });
      }
      return Promise.resolve({ link: baseLink });
    });

    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    queryClient.setQueryData("user", staleUser);
    queryClient.setQueryData(["links", "detail", baseLink.id], baseLink);

    render(
      <ChakraProvider>
        <QueryClientProvider client={queryClient}>
          <MemoryRouter initialEntries={[`/links/${baseLink.id}`]}>
            <Route path="/links/:linkId">
              <LinkView />
            </Route>
          </MemoryRouter>
        </QueryClientProvider>
      </ChakraProvider>
    );

    await waitFor(() => {
      expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    });
    expect(summarizeCalls).toBe(1);

    // Now user turns AI back on (user query updates without a page reload)
    queryClient.setQueryData("user", allowedUser);

    await waitFor(() => {
      expect(summarizeCalls).toBe(2);
    });
    await waitFor(() => {
      expect(screen.getByText("Recovered summary.")).toBeInTheDocument();
    });
    expect(screen.queryByTestId("ai-disabled-notice")).not.toBeInTheDocument();
    consoleErrorSpy.mockRestore();
  });
});

describe("LinkView reading settings", () => {
  const user = { id: "u1", plan: "free", features: {} };
  const link = {
    id: "link-1",
    folderId: "root",
    title: "How to read a tide table",
    url: "https://example.com/tides",
    site: "example.com",
    corpus: `<h2>Springs</h2><p>${"The tide comes in twice a day. ".repeat(50)}</p>`,
    createdAt: "2026-12-01T12:00:00Z",
    isSummarized: true,
    summary: "",
    tagPaths: [],
    tagDetails: [],
    userTags: [],
    highlights: [{ id: "h1", exact: "The tide comes in twice a day.", prefix: "", suffix: "", start: 0, end: 30 }],
  };
  const article = () => document.querySelector(".prose-reading");

  function setViewport(isDesktop) {
    window.matchMedia = jest.fn((query) => ({
      matches: isDesktop && query.includes("min-width"),
      media: query,
      addEventListener: jest.fn(),
      removeEventListener: jest.fn(),
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
  }

  const originalMatchMedia = window.matchMedia;

  beforeEach(() => {
    window.localStorage.clear();
    window.scrollBy = jest.fn();
  });

  afterEach(() => {
    window.matchMedia = originalMatchMedia;
    window.__SERVER_DATA__ = {};
  });

  it.each([
    ["popover", true],
    ["sheet", false],
  ])("changes and resets the article from the %s, keeping highlights", async (_, isDesktop) => {
    setViewport(isDesktop);
    renderLinkView(user, link);
    await waitFor(() => expect(article().querySelector("mark")).toBeInTheDocument());
    const button = screen.getByTitle("Reading settings");
    expect(button).toHaveAttribute("aria-expanded", "false");
    expect(button).toHaveAttribute("aria-haspopup", "dialog");

    userEvent.click(button);
    expect(button).toHaveAttribute("aria-expanded", "true");
    const dialog = within(await screen.findByRole("dialog", { name: "Reading settings" }));
    expect(dialog.getByLabelText("Georgia")).toBeChecked();

    userEvent.click(dialog.getByLabelText("Atkinson"));
    userEvent.click(dialog.getByLabelText("Larger text"));
    userEvent.click(dialog.getByLabelText("Relaxed"));
    expect(dialog.getByText("110%")).toBeInTheDocument();
    expect(article().style.getPropertyValue("--reading-font")).toContain("Atkinson");
    expect(article().style.getPropertyValue("--reading-size")).toBe("1.375rem");
    expect(article().style.getPropertyValue("--reading-leading")).toBe("1.8");
    expect(article().querySelector("mark")).toBeInTheDocument();

    userEvent.click(dialog.getByText("Reset to defaults"));
    expect(dialog.getByLabelText("Georgia")).toBeChecked();
    expect(article().style.getPropertyValue("--reading-size")).toBe("1.25rem");
    expect(dialog.getByText("Reset to defaults")).toHaveAttribute("aria-disabled", "true");
  });

  it("closes the sheet with Escape and returns focus to the button", () => {
    setViewport(false);
    renderLinkView(user, link);
    const button = screen.getByTitle("Reading settings");
    userEvent.click(button);
    expect(screen.getByRole("dialog", { name: "Reading settings" })).toHaveFocus();
    userEvent.type(screen.getByRole("dialog", { name: "Reading settings" }), "{esc}", { skipClick: true });
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    expect(button).toHaveFocus();
  });

  it("is hidden when there is no article text", () => {
    setViewport(true);
    renderLinkView(user, { ...link, corpus: "", description: "A tide table.", highlights: [] });
    expect(screen.queryByTitle("Reading settings")).not.toBeInTheDocument();
  });
});
