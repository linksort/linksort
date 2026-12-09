import React from "react";
import { render, screen } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import ChatSidepanel from "../ChatSidepanel";
import SidebarTagTree from "../SidebarTagTree";
import { useChatContext } from "../../hooks/chat";
import { getAutoTagTourText } from "../../hooks/tour";
import { PLUS_PLAN_NAME } from "../../utils/billing";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(() => Promise.resolve({})),
  csrfStore: { get: () => "mock-csrf" },
}));

jest.mock("marked", () => ({
  marked: (text) => `<p>${text}</p>`,
}));

jest.mock("../../hooks/chat", () => ({
  useChatContext: jest.fn(),
}));

jest.mock("../../hooks/filters", () => ({
  useFilters: () => ({
    makeTagLink: (path) => `/?tag=${path}`,
    tagPath: "",
  }),
}));

function renderWithProviders(ui, user) {
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false, staleTime: Infinity },
      mutations: { retry: false },
    },
  });
  queryClient.setQueryData("user", user);

  return render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <MemoryRouter>{ui}</MemoryRouter>
      </QueryClientProvider>
    </ChakraProvider>
  );
}

describe("ChatSidepanel gating", () => {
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

  it("shows upgrade prompt in place of composer and keeps existing conversation readable", () => {
    useChatContext.mockReturnValue({
      canUseAssistant: false,
      activeConversation: {
        id: "conv-1",
        messages: [
          { id: "m1", role: "user", text: "Summarize my design links", isToolUse: false },
          { id: "m2", role: "assistant", text: "Here is your earlier summary.", isToolUse: false },
        ],
      },
      streamingResponse: { content: [], text: "", toolUses: {} },
      isStreaming: false,
      isLoading: false,
      handleCreateConversation: jest.fn(),
      handleSendMessage: jest.fn(),
      abortStreaming: jest.fn(),
    });

    renderWithProviders(<ChatSidepanel />, freeUser);

    expect(screen.getByText("Summarize my design links")).toBeInTheDocument();
    expect(screen.getByText("Here is your earlier summary.")).toBeInTheDocument();
    expect(screen.getByTestId("upgrade-prompt")).toBeInTheDocument();
    expect(screen.queryByPlaceholderText("Ask about your links…")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "New chat" })).toBeDisabled();
  });

  it("shows the normal composer when assistant feature is enabled", () => {
    const plusUser = {
      ...freeUser,
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
    };

    useChatContext.mockReturnValue({
      canUseAssistant: true,
      activeConversation: { id: "conv-1", messages: [] },
      streamingResponse: { content: [], text: "", toolUses: {} },
      isStreaming: false,
      isLoading: false,
      handleCreateConversation: jest.fn(),
      handleSendMessage: jest.fn(),
      abortStreaming: jest.fn(),
    });

    renderWithProviders(<ChatSidepanel />, plusUser);

    expect(screen.getByPlaceholderText("Ask about your links…")).toBeInTheDocument();
    expect(screen.queryByTestId("upgrade-prompt")).not.toBeInTheDocument();
  });
});

describe("Auto tag truthfulness", () => {
  it("does not promise automatic tagging in SidebarTagTree for free users", () => {
    const freeUser = {
      id: "u1",
      plan: "free",
      features: { assistant: false, autoTags: false, summaries: false },
      tagTree: { children: [] },
    };

    renderWithProviders(<SidebarTagTree />, freeUser);

    expect(
      screen.queryByText(/will be automatically organized/i)
    ).not.toBeInTheDocument();
    expect(
      screen.getByText(new RegExp(`Automatic tagging is part of ${PLUS_PLAN_NAME}`, "i"))
    ).toBeInTheDocument();
  });

  it("still displays existing auto tags for free users", () => {
    const freeUserWithTags = {
      id: "u1",
      plan: "free",
      features: { assistant: false, autoTags: false, summaries: false },
      tagTree: {
        children: [{ name: "Computers", path: "Computers", children: [] }],
      },
    };

    renderWithProviders(<SidebarTagTree />, freeUserWithTags);

    expect(screen.getByText("Computers")).toBeInTheDocument();
  });

  it("provides truthful welcome tour copy based on autoTags feature", () => {
    expect(getAutoTagTourText(true)).toMatch(/automatically tagged/i);
    expect(getAutoTagTourText(false)).toMatch(new RegExp(PLUS_PLAN_NAME));
    expect(getAutoTagTourText(false)).not.toMatch(/will be automatically tagged/i);
  });
});
