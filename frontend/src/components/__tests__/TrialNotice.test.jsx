import React from "react";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { QueryClient, QueryClientProvider } from "react-query";

import TrialNotice from "../TrialNotice";
import apiFetch from "../../utils/apiFetch";
import { billingNavigation } from "../../hooks/billing";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
  csrfStore: { get: () => "mock-csrf" },
}));

// Noon, so that the calendar days below don't depend on the time zone.
const NOW = new Date(2027, 0, 5, 12);

function hoursFromNow(hours) {
  return new Date(NOW.getTime() + hours * 60 * 60 * 1000).toISOString();
}

function renderNotice(trialEndsAt, overrides = {}) {
  const user = {
    id: "user-1",
    billing: {
      enabled: true,
      status: "none",
      trialEndsAt,
      price: { unitAmount: 1000, currency: "usd", interval: "year" },
    },
    ...overrides,
  };
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, staleTime: Infinity } },
  });
  queryClient.setQueryData("user", user);

  return render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <TrialNotice />
      </QueryClientProvider>
    </ChakraProvider>
  );
}

describe("TrialNotice", () => {
  beforeEach(() => {
    jest.useFakeTimers("modern").setSystemTime(NOW);
    window.localStorage.clear();
    apiFetch.mockReset();
  });

  afterEach(() => {
    jest.useRealTimers();
    jest.restoreAllMocks();
    window.__SERVER_DATA__ = {};
  });

  it.each([
    [3, "Your Linksort Plus trial ends today. Keep it for $10/year."],
    [24, "Your Linksort Plus trial ends tomorrow. Keep it for $10/year."],
    [47, "Your Linksort Plus trial ends on January 7, 2027. Keep it for $10/year."],
  ])("with %s hours left", (hours, text) => {
    renderNotice(hoursFromNow(hours));
    expect(screen.getByText(text)).toBeInTheDocument();
  });

  it.each([
    ["more than two days are left", hoursFromNow(49), {}],
    ["the trial is over", hoursFromNow(-1), {}],
    ["there is no trial", undefined, {}],
    ["AI is declined", hoursFromNow(24), { aiConsent: { allowed: false } }],
    [
      "there is a subscription to manage",
      hoursFromNow(24),
      { billing: { trialEndsAt: hoursFromNow(24), canManage: true } },
    ],
  ])("is hidden when %s", (_, trialEndsAt, overrides) => {
    renderNotice(trialEndsAt, overrides);
    expect(screen.queryByTestId("trial-notice")).not.toBeInTheDocument();
  });

  it("stays dismissed", () => {
    const { unmount } = renderNotice(hoursFromNow(24));
    fireEvent.click(screen.getByRole("button", { name: "Dismiss notice" }));
    expect(screen.queryByTestId("trial-notice")).not.toBeInTheDocument();

    unmount();
    renderNotice(hoursFromNow(24));
    expect(screen.queryByTestId("trial-notice")).not.toBeInTheDocument();
  });

  it("starts checkout", async () => {
    jest.useRealTimers();
    const redirect = jest
      .spyOn(billingNavigation, "redirect")
      .mockImplementation(() => {});
    apiFetch.mockResolvedValueOnce({ url: "https://checkout.stripe.test/1" });
    const soon = new Date(Date.now() + 60 * 60 * 1000).toISOString();
    renderNotice(soon);

    fireEvent.click(screen.getByRole("button", { name: "Get Linksort Plus" }));
    await waitFor(() =>
      expect(redirect).toHaveBeenCalledWith("https://checkout.stripe.test/1")
    );
  });
});
