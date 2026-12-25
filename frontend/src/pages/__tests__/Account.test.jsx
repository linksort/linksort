import React from "react";
import { render, screen, fireEvent, waitFor } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter, Route } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import Account from "../Account";
import apiFetch from "../../utils/apiFetch";
import { APPLE_SUBSCRIPTIONS_URL } from "../../utils/billing";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
  csrfStore: { get: () => "mock-csrf" },
}));

function makeUser(overrides = {}) {
  return {
    id: "user-1",
    firstName: "Alex",
    lastName: "Richey",
    email: "alex@example.com",
    token: "tok-123",
    plan: "free",
    features: { assistant: false, autoTags: false, summaries: false },
    billing: {
      enabled: true,
      canManage: false,
      status: "none",
      price: { unitAmount: 500, currency: "usd", interval: "month" },
    },
    ...overrides,
  };
}

function renderAccount(user) {
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false, staleTime: Infinity },
      mutations: { retry: false },
    },
  });
  queryClient.setQueryData("user", user);

  return render(
    <QueryClientProvider client={queryClient}>
      <ChakraProvider>
        <MemoryRouter initialEntries={["/account"]}>
          <Route path="/account">
            <Account />
          </Route>
        </MemoryRouter>
      </ChakraProvider>
    </QueryClientProvider>
  );
}

describe("Account deletion warning for App Store subscriptions", () => {
  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("shows no App Store warning when appStore is absent", () => {
    renderAccount(makeUser());

    fireEvent.click(screen.getByRole("button", { name: "Delete account" }));

    expect(
      screen.queryByTestId("app-store-delete-warning")
    ).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Yes, Delete" })
    ).toBeInTheDocument();
  });

  it("shows no App Store warning when appStore.autoRenew is false", () => {
    renderAccount(
      makeUser({
        plan: "plus",
        billing: {
          enabled: true,
          canManage: false,
          status: "none",
          sources: ["apple"],
          appStore: {
            status: "active",
            autoRenew: false,
            expiresAt: "2027-03-01T12:00:00Z",
            sandbox: false,
          },
        },
      })
    );

    fireEvent.click(screen.getByRole("button", { name: "Delete account" }));

    expect(
      screen.queryByTestId("app-store-delete-warning")
    ).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Yes, Delete" })
    ).toBeInTheDocument();
  });

  it("warns about active App Store auto-renewal and does not block deletion", async () => {
    apiFetch.mockResolvedValueOnce({});

    renderAccount(
      makeUser({
        plan: "plus",
        billing: {
          enabled: true,
          canManage: false,
          status: "none",
          sources: ["apple"],
          appStore: {
            status: "active",
            autoRenew: true,
            expiresAt: "2027-03-01T12:00:00Z",
            sandbox: false,
          },
        },
      })
    );

    fireEvent.click(screen.getByRole("button", { name: "Delete account" }));

    const warning = screen.getByTestId("app-store-delete-warning");
    expect(warning).toBeInTheDocument();
    expect(warning).toHaveTextContent(
      /Deleting your account does not cancel your App Store subscription\./
    );
    const links = screen.getAllByRole("link", {
      name: "Manage in the App Store",
    });
    expect(
      links.some((link) => link.getAttribute("href") === APPLE_SUBSCRIPTIONS_URL)
    ).toBe(true);

    const deleteButton = screen.getByRole("button", { name: "Delete anyway" });
    expect(deleteButton).not.toBeDisabled();
    fireEvent.click(deleteButton);

    await waitFor(() => {
      expect(apiFetch).toHaveBeenCalledWith(
        "/api/users",
        expect.objectContaining({ method: "DELETE" })
      );
    });
  });
});

describe("AI features setting", () => {
  const plus = {
    plan: "plus",
    features: { assistant: true, autoTags: true, summaries: true },
  };
  const getSwitch = () =>
    screen.queryByRole("checkbox", { name: "Use AI in this account" });

  beforeEach(() => {
    jest.clearAllMocks();
  });

  it("is on for a plan with AI that hasn't answered", () => {
    renderAccount(makeUser({ ...plus, aiConsent: null }));
    expect(getSwitch()).toBeChecked();
  });

  it("is hidden on the free plan, unless there is an answer", () => {
    renderAccount(makeUser({ aiConsent: null })).unmount();
    expect(getSwitch()).not.toBeInTheDocument();

    renderAccount(makeUser({ aiConsent: { allowed: false } }));
    expect(getSwitch()).not.toBeChecked();
  });

  it("saves the answer in both directions", async () => {
    apiFetch.mockImplementation((_, { body }) =>
      Promise.resolve({ user: makeUser({ ...plus, aiConsent: body }) })
    );
    renderAccount(makeUser({ ...plus, aiConsent: null }));

    fireEvent.click(getSwitch());
    await waitFor(() => expect(getSwitch()).not.toBeChecked());
    expect(apiFetch).toHaveBeenLastCalledWith("/api/users/ai-consent", {
      method: "PUT",
      body: { allowed: false },
    });

    await waitFor(() => expect(getSwitch()).toBeEnabled());
    fireEvent.click(getSwitch());
    await waitFor(() => expect(getSwitch()).toBeChecked());
    expect(apiFetch).toHaveBeenLastCalledWith("/api/users/ai-consent", {
      method: "PUT",
      body: { allowed: true },
    });
  });

  it("keeps the old answer and says so when saving fails", async () => {
    apiFetch.mockRejectedValue(new Error("nope"));
    renderAccount(makeUser({ ...plus, aiConsent: { allowed: true } }));

    fireEvent.click(getSwitch());
    expect(
      await screen.findByText("We couldn't turn AI off. Please try again.")
    ).toBeInTheDocument();
    expect(getSwitch()).toBeChecked();
  });
});
