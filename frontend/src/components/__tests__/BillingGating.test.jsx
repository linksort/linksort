import React from "react";
import { render, screen } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import ChatSidepanel from "../ChatSidepanel";
import SidebarTagTree from "../SidebarTagTree";
import UpgradePrompt from "../UpgradePrompt";
import { useChatContext } from "../../hooks/chat";
import { getAutoTagTourText } from "../../hooks/tour";
import {
  APPLE_SUBSCRIPTIONS_URL,
  PLUS_PLAN_NAME,
} from "../../utils/billing";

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

  it("shows only the bottom AI-off panel when declined with earlier messages, preserving history and unsent draft", () => {
    const declinedUser = {
      ...freeUser,
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
    };
    const handleCreateConversation = jest.fn();

    useChatContext.mockReturnValue({
      canUseAssistant: false,
      aiConsentDeclined: true,
      unsentDraft: "My pending note",
      activeConversation: {
        id: "conv-1",
        messages: [
          { id: "m1", role: "user", text: "Earlier question", isToolUse: false },
          { id: "m2", role: "assistant", text: "Earlier answer.", isToolUse: false },
        ],
      },
      streamingResponse: { content: [], text: "", toolUses: {} },
      isStreaming: false,
      isLoading: false,
      handleCreateConversation,
      handleSendMessage: jest.fn(),
      abortStreaming: jest.fn(),
    });

    renderWithProviders(<ChatSidepanel />, declinedUser);

    expect(screen.getByText("Earlier question")).toBeInTheDocument();
    expect(screen.getByText("Earlier answer.")).toBeInTheDocument();
    expect(screen.getByTestId("ai-disabled-notice")).toBeInTheDocument();
    expect(screen.getByTestId("unsent-draft")).toHaveTextContent("My pending note");
    expect(
      screen.queryByText(/Saving links, folders, notes, and reading saved pages/i)
    ).not.toBeInTheDocument();
    expect(screen.queryByTestId("upgrade-prompt")).not.toBeInTheDocument();
    expect(screen.queryByPlaceholderText("Ask about your links…")).not.toBeInTheDocument();
    const newChatBtn = screen.getByRole("button", { name: "New chat" });
    expect(newChatBtn).toBeDisabled();
    newChatBtn.click();
    expect(handleCreateConversation).not.toHaveBeenCalled();
  });

  it("shows only the intro once when declined with no messages, keeping unsent draft visible", () => {
    const declinedUser = {
      ...freeUser,
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
    };

    useChatContext.mockReturnValue({
      canUseAssistant: false,
      aiConsentDeclined: true,
      unsentDraft: "Saved draft without history",
      activeConversation: {
        id: "conv-empty",
        messages: [],
      },
      streamingResponse: { content: [], text: "", toolUses: {} },
      isStreaming: false,
      isLoading: false,
      handleCreateConversation: jest.fn(),
      handleSendMessage: jest.fn(),
      abortStreaming: jest.fn(),
    });

    renderWithProviders(<ChatSidepanel />, declinedUser);

    expect(screen.getByText(/AI is turned off for this account/i)).toBeInTheDocument();
    expect(screen.queryByTestId("ai-disabled-notice")).not.toBeInTheDocument();
    expect(screen.getByTestId("unsent-draft")).toHaveTextContent(
      "Saved draft without history"
    );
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

  it("provides truthful welcome tour copy based on autoTags feature and AI consent", () => {
    expect(getAutoTagTourText(true)).toMatch(/automatically tagged/i);
    expect(getAutoTagTourText(false)).toMatch(new RegExp(PLUS_PLAN_NAME));
    expect(getAutoTagTourText(false)).not.toMatch(/will be automatically tagged/i);
    expect(getAutoTagTourText(true, true)).toMatch(/AI is turned off/i);
    expect(getAutoTagTourText(false, true)).not.toMatch(new RegExp(PLUS_PLAN_NAME));
  });

  it("shows calm AI-off copy in SidebarTagTree when aiConsent.allowed is false", () => {
    const declinedUser = {
      id: "u1",
      plan: "free",
      features: { assistant: false, autoTags: false, summaries: false },
      billing: { enabled: true, status: "none" },
      aiConsent: { allowed: false, answeredAt: "2026-12-24T12:00:00Z" },
      tagTree: { children: [] },
    };

    renderWithProviders(<SidebarTagTree />, declinedUser);

    expect(screen.getByText(/AI is turned off/i)).toBeInTheDocument();
    expect(screen.queryByText(new RegExp(PLUS_PLAN_NAME))).not.toBeInTheDocument();
    expect(screen.queryByText("View plan")).not.toBeInTheDocument();
  });

  it("directs App Store billing_retry users to Apple settings in UpgradePrompt", () => {
    renderWithProviders(<UpgradePrompt feature="assistant" />, {
      id: "user-apple-retry",
      plan: "free",
      features: { assistant: false, autoTags: false, summaries: false },
      billing: {
        enabled: true,
        canManage: false,
        status: "none",
        price: { unitAmount: 500, currency: "usd", interval: "month" },
        sources: [],
        appStore: {
          status: "billing_retry",
          autoRenew: true,
          expiresAt: "2027-02-10T12:00:00Z",
          sandbox: false,
        },
      },
    });

    expect(
      screen.getByText(/Your Linksort Plus App Store payment couldn't be processed\./)
    ).toBeInTheDocument();
    const link = screen.getByRole("link", { name: "Manage in the App Store" });
    expect(link).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
    expect(
      screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
    ).not.toBeInTheDocument();
    expect(screen.queryByText("$5/month")).not.toBeInTheDocument();
  });
});
