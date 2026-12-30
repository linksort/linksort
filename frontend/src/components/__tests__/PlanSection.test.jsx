import React from "react";
import { render, screen, fireEvent, waitFor, act } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter, Route } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import PlanSection from "../PlanSection";
import apiFetch from "../../utils/apiFetch";
import * as billingHooks from "../../hooks/billing";
import {
  APPLE_SUBSCRIPTIONS_URL,
  PLUS_PLAN_NAME,
} from "../../utils/billing";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
  csrfStore: { get: () => "mock-csrf" },
}));

function makeUser(overrides = {}) {
  return {
    id: "user-1",
    email: "alex@example.com",
    plan: "free",
    features: { assistant: false, autoTags: false, summaries: false },
    billing: {
      enabled: true,
      status: "none",
      currentPeriodEnd: null,
      cancelAtPeriodEnd: false,
      price: { unitAmount: 500, currency: "usd", interval: "month" },
    },
    ...overrides,
  };
}

function renderPlan(user, initialRoute = "/account", extraProps = {}) {
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false, staleTime: Infinity },
      mutations: { retry: false },
    },
  });
  queryClient.setQueryData("user", user);

  let location;
  const utils = render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <MemoryRouter initialEntries={[initialRoute]}>
          <PlanSection {...extraProps} />
          <Route
            render={(route) => {
              location = route.location;
              return null;
            }}
          />
        </MemoryRouter>
      </QueryClientProvider>
    </ChakraProvider>
  );

  return { ...utils, queryClient, location: () => location };
}

describe("PlanSection", () => {
  let redirectSpy;

  beforeEach(() => {
    apiFetch.mockReset();
    redirectSpy = jest
      .spyOn(billingHooks.billingNavigation, "redirect")
      .mockImplementation(() => {});
  });

  afterEach(() => {
    redirectSpy.mockRestore();
    window.__SERVER_DATA__ = {};
  });

  it("hides the entire section when billing.enabled is false", () => {
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: { enabled: false, status: "none", price: null },
    });
    renderPlan(user);

    expect(screen.queryByTestId("plan-section")).not.toBeInTheDocument();
  });

  it("renders Free plan with dynamic price and starts checkout on Upgrade", async () => {
    apiFetch.mockResolvedValueOnce({ url: "https://checkout.stripe.test/session_1" });
    const user = makeUser({
      billing: {
        enabled: true,
        status: "none",
        currentPeriodEnd: null,
        cancelAtPeriodEnd: false,
        price: { unitAmount: 700, currency: "usd", interval: "month" },
      },
    });

    renderPlan(user);

    expect(screen.getByText("Free")).toBeInTheDocument();
    expect(screen.getByText("$7/month")).toBeInTheDocument();

    const upgradeButton = screen.getByRole("button", {
      name: `Upgrade to ${PLUS_PLAN_NAME}`,
    });
    fireEvent.click(upgradeButton);

    await waitFor(() => {
      expect(apiFetch).toHaveBeenCalledWith("/api/billing/checkout", {
        method: "POST",
        body: {},
      });
    });
    expect(redirectSpy).toHaveBeenCalledWith("https://checkout.stripe.test/session_1");
    expect(upgradeButton).toBeDisabled();

    // Back from the payment page, restored from the back/forward cache.
    const restored = new Event("pageshow");
    restored.persisted = true;
    act(() => {
      window.dispatchEvent(restored);
    });
    expect(upgradeButton).not.toBeDisabled();
  });

  describe("on a free trial", () => {
    const makeTrialUser = (billing = {}) =>
      makeUser({
        plan: "plus",
        features: { assistant: true, autoTags: true, summaries: true },
        billing: {
          enabled: true,
          status: "none",
          canManage: false,
          trialEndsAt: "2999-01-06T17:00:00Z",
          price: { unitAmount: 1000, currency: "usd", interval: "year" },
          ...billing,
        },
      });

    it("shows when it ends and starts checkout", async () => {
      apiFetch.mockResolvedValueOnce({ url: "https://checkout.stripe.test/1" });
      renderPlan(makeTrialUser());

      expect(screen.getByText("Trial")).toBeInTheDocument();
      expect(screen.getByText("$10/year")).toBeInTheDocument();
      expect(
        screen.getByText(/^Your free trial ends on January 6, 2999\./)
      ).toBeInTheDocument();

      fireEvent.click(
        screen.getByRole("button", { name: `Get ${PLUS_PLAN_NAME}` })
      );
      await waitFor(() =>
        expect(redirectSpy).toHaveBeenCalledWith("https://checkout.stripe.test/1")
      );
    });

    it("doesn't take the trial for a confirmed purchase", async () => {
      const { queryClient } = renderPlan(
        makeTrialUser(),
        "/account?billing=success",
        { pollDelaysMs: [60000] }
      );

      expect(screen.getByText(/^Confirming your/)).toBeInTheDocument();
      expect(
        screen.queryByRole("button", { name: `Get ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();

      act(() => {
        queryClient.setQueryData(
          "user",
          makeTrialUser({
            status: "active",
            canManage: true,
            trialEndsAt: undefined,
          })
        );
      });
      expect(await screen.findByText(/^You're on/)).toBeInTheDocument();
      expect(screen.queryByText("Trial")).not.toBeInTheDocument();
    });
  });

  it("renders Plus active with renewal date and opens portal on Manage subscription", async () => {
    apiFetch.mockResolvedValueOnce({ url: "https://billing.stripe.test/portal_1" });
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: {
        enabled: true,
        status: "active",
        currentPeriodEnd: "2027-01-08T12:00:00Z",
        cancelAtPeriodEnd: false,
        price: { unitAmount: 500, currency: "usd", interval: "month" },
      },
    });

    renderPlan(user);

    expect(screen.getByText(PLUS_PLAN_NAME)).toBeInTheDocument();
    expect(screen.getByText("Active")).toBeInTheDocument();
    expect(screen.getByText(/Renews on January 8, 2027/)).toBeInTheDocument();
    expect(screen.getByText("$5/month")).toBeInTheDocument();

    fireEvent.click(
      screen.getByRole("button", { name: "Manage subscription" })
    );

    await waitFor(() => {
      expect(apiFetch).toHaveBeenCalledWith("/api/billing/portal", {
        method: "POST",
        body: {},
      });
    });
    expect(redirectSpy).toHaveBeenCalledWith("https://billing.stripe.test/portal_1");
  });

  it("renders canceling date when cancelAtPeriodEnd is true", () => {
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: {
        enabled: true,
        status: "active",
        currentPeriodEnd: "2027-02-15T12:00:00Z",
        cancelAtPeriodEnd: true,
        price: { unitAmount: 500, currency: "usd", interval: "month" },
      },
    });

    renderPlan(user);

    expect(screen.getByText("Cancels soon")).toBeInTheDocument();
    expect(screen.getByText(/Cancels on February 15, 2027/)).toBeInTheDocument();
  });

  it("renders past due status with keep copy when AI features are still active", () => {
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: {
        enabled: true,
        status: "past_due",
        currentPeriodEnd: null,
        cancelAtPeriodEnd: false,
        price: { unitAmount: 500, currency: "usd", interval: "month" },
      },
    });

    renderPlan(user);

    expect(screen.getByText("Past due")).toBeInTheDocument();
    expect(screen.getByText(/keep AI features active/i)).toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Manage subscription" })
    ).toBeInTheDocument();
  });

  it("renders past due status with restore copy when AI features are off (unpaid or paused)", () => {
    const user = makeUser({
      plan: "free",
      features: { assistant: false, autoTags: false, summaries: false },
      billing: {
        enabled: true,
        status: "past_due",
        currentPeriodEnd: null,
        cancelAtPeriodEnd: false,
        price: { unitAmount: 500, currency: "usd", interval: "month" },
      },
    });

    renderPlan(user);

    expect(screen.getByText("Past due")).toBeInTheDocument();
    expect(screen.getByText(/restore AI features/i)).toBeInTheDocument();
    expect(
      screen.queryByText(/keep AI features active/i)
    ).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", { name: "Manage subscription" })
    ).toBeInTheDocument();
  });

  it("renders grandfathered status with free for early members wording and no billing buttons", () => {
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: {
        enabled: true,
        status: "grandfathered",
        currentPeriodEnd: null,
        cancelAtPeriodEnd: false,
        price: null,
      },
    });

    renderPlan(user);

    expect(screen.getByText("Free for early members")).toBeInTheDocument();
    expect(screen.getByText(/signed up early/i)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Upgrade/i })).not.toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: /Manage subscription/i })
    ).not.toBeInTheDocument();
  });

  it("shows Manage subscription for a grandfathered user with billing.canManage", async () => {
    apiFetch.mockResolvedValueOnce({ url: "https://billing.stripe.test/portal_gf" });
    const user = makeUser({
      plan: "plus",
      features: { assistant: true, autoTags: true, summaries: true },
      billing: {
        enabled: true,
        status: "grandfathered",
        canManage: true,
        currentPeriodEnd: null,
        cancelAtPeriodEnd: false,
        price: null,
      },
    });

    renderPlan(user);

    expect(screen.getByText("Free for early members")).toBeInTheDocument();
    expect(screen.getByText(/paid subscription/i)).toBeInTheDocument();
    expect(screen.getByText(/cancel/i)).toBeInTheDocument();

    fireEvent.click(
      screen.getByRole("button", { name: "Manage subscription" })
    );

    await waitFor(() => {
      expect(apiFetch).toHaveBeenCalledWith("/api/billing/portal", {
        method: "POST",
        body: {},
      });
    });
    expect(redirectSpy).toHaveBeenCalledWith("https://billing.stripe.test/portal_gf");
  });

  it("handles ?billing=canceled return state", () => {
    renderPlan(makeUser(), "/account?billing=canceled");

    expect(screen.getByRole("status")).toHaveTextContent(
      /Checkout was canceled/i
    );
  });

  describe("purchase event", () => {
    const active = (overrides) =>
      makeUser({
        plan: "plus",
        features: { assistant: true, autoTags: true, summaries: true },
        billing: { ...makeUser().billing, status: "active", ...overrides },
      });

    beforeEach(() => {
      window.plausible = jest.fn();
    });

    afterEach(() => {
      delete window.plausible;
    });

    it("is sent once, with only its name, and leaves nothing to count again", async () => {
      const { queryClient, location } = renderPlan(
        active(),
        "/account?billing=success"
      );

      expect(window.plausible.mock.calls).toEqual([["Plus Purchase"]]);
      expect(location().search).toBe("");
      expect(screen.getByRole("status")).toHaveTextContent(
        /You're on Linksort Plus/i
      );

      // A later refetch of the user doesn't count it again.
      act(() => {
        queryClient.setQueryData("user", active({ cancelAtPeriodEnd: true }));
      });
      await screen.findByText(/is set to cancel at the end/i);
      expect(window.plausible).toHaveBeenCalledTimes(1);

      fireEvent.click(screen.getByRole("button", { name: "Dismiss notice" }));
      expect(screen.queryByRole("status")).not.toBeInTheDocument();
    });

    it("waits until the subscription is confirmed", async () => {
      const { queryClient } = renderPlan(
        makeUser(),
        "/account?billing=success",
        { pollDelaysMs: [60000] }
      );
      expect(window.plausible).not.toHaveBeenCalled();

      act(() => {
        queryClient.setQueryData("user", active());
      });
      await waitFor(() =>
        expect(window.plausible.mock.calls).toEqual([["Plus Purchase"]])
      );
    });

    it.each([
      ["a visit to the account page", "/account", "active"],
      ["a canceled checkout", "/account?billing=canceled", "none"],
      ["an early member", "/account?billing=success", "grandfathered"],
    ])("is not sent for %s", (_, route, status) => {
      renderPlan(active({ status }), route);
      expect(window.plausible).not.toHaveBeenCalled();
    });
  });

  it("hides Upgrade while billing=success is unconfirmed and polls until confirmed", async () => {
    jest.useFakeTimers();
    try {
      const plusUser = makeUser({
        plan: "plus",
        features: { assistant: true, autoTags: true, summaries: true },
        billing: {
          enabled: true,
          status: "active",
          currentPeriodEnd: "2027-01-08T12:00:00Z",
          cancelAtPeriodEnd: false,
          price: { unitAmount: 500, currency: "usd", interval: "month" },
        },
      });

      apiFetch
        .mockResolvedValueOnce({ user: makeUser() })
        .mockResolvedValueOnce({ user: plusUser });

      renderPlan(makeUser(), "/account?billing=success");

      expect(screen.getByRole("status")).toHaveTextContent(
        /Confirming your Linksort Plus subscription/i
      );
      expect(
        screen.queryByRole("button", { name: /Upgrade/i })
      ).not.toBeInTheDocument();

      // Immediate first poll (0ms)
      await act(async () => {
        jest.advanceTimersByTime(0);
        await Promise.resolve();
      });
      expect(apiFetch).toHaveBeenCalledTimes(1);

      // Second poll (1500ms) confirms Plus
      await act(async () => {
        jest.advanceTimersByTime(1500);
        await Promise.resolve();
      });

      expect(screen.getByTestId("billing-return-notice")).toHaveTextContent(
        /You're on Linksort Plus/i
      );
      const callsAfterConfirm = apiFetch.mock.calls.length;

      // Polling stops once confirmed
      await act(async () => {
        jest.advanceTimersByTime(60000);
        await Promise.resolve();
      });
      expect(apiFetch).toHaveBeenCalledTimes(callsAfterConfirm);
    } finally {
      jest.useRealTimers();
    }
  });

  it("backs off polling up to about a minute before showing refresh message and stops on unmount", async () => {
    jest.useFakeTimers();
    try {
      apiFetch.mockResolvedValue({ user: makeUser() });

      renderPlan(makeUser(), "/account?billing=success");

      // After 10 seconds, should still be confirming (not timed out at ~6s)
      for (let i = 0; i < 4; i += 1) {
        await act(async () => {
          jest.advanceTimersByTime(2500);
          await Promise.resolve();
        });
      }
      expect(screen.getByRole("status")).toHaveTextContent(
        /Confirming your Linksort Plus subscription/i
      );
      expect(
        screen.queryByRole("button", { name: /Upgrade/i })
      ).not.toBeInTheDocument();

      // Advance past the full ~60s schedule
      for (let i = 0; i < 12; i += 1) {
        await act(async () => {
          jest.advanceTimersByTime(10000);
          await Promise.resolve();
        });
      }

      expect(screen.getByTestId("billing-return-notice")).toHaveTextContent(
        /refresh/i
      );
      expect(
        screen.getByRole("button", { name: /Refresh status/i })
      ).toBeInTheDocument();
      expect(
        screen.queryByRole("button", { name: /Upgrade/i })
      ).not.toBeInTheDocument();

      const callsAtTimeout = apiFetch.mock.calls.length;
      await act(async () => {
        jest.advanceTimersByTime(30000);
        await Promise.resolve();
      });
      expect(apiFetch).toHaveBeenCalledTimes(callsAtTimeout);
    } finally {
      jest.useRealTimers();
    }
  });

  it("stops billing=success polling on unmount", async () => {
    jest.useFakeTimers();
    try {
      apiFetch.mockResolvedValue({ user: makeUser() });

      const { unmount } = renderPlan(makeUser(), "/account?billing=success");

      await act(async () => {
        jest.advanceTimersByTime(0);
        await Promise.resolve();
      });
      const callsBeforeUnmount = apiFetch.mock.calls.length;

      unmount();

      await act(async () => {
        jest.advanceTimersByTime(60000);
        await Promise.resolve();
      });
      expect(apiFetch).toHaveBeenCalledTimes(callsBeforeUnmount);
    } finally {
      jest.useRealTimers();
    }
  });

  it("invalidates user cache on 409 Conflict from checkout", async () => {
    const err = new Error("Already subscribed");
    err.status = 409;
    apiFetch.mockRejectedValueOnce(err);

    const { queryClient } = renderPlan(makeUser());
    const invalidateSpy = jest.spyOn(queryClient, "invalidateQueries");
    const consoleErrorSpy = jest
      .spyOn(console, "error")
      .mockImplementation(() => {});

    fireEvent.click(
      screen.getByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
    );

    await waitFor(() => {
      expect(invalidateSpy).toHaveBeenCalledWith("user");
    });
    consoleErrorSpy.mockRestore();
  });

  describe("arriving with ?billing=start", () => {
    it("starts checkout once", async () => {
      apiFetch.mockResolvedValue({ url: "https://checkout.stripe.test/s" });

      const { queryClient } = renderPlan(
        makeUser(),
        "/account?billing=start"
      );

      await waitFor(() => {
        expect(redirectSpy).toHaveBeenCalledWith(
          "https://checkout.stripe.test/s"
        );
      });
      act(() => {
        queryClient.setQueryData("user", makeUser({ firstName: "New" }));
      });
      expect(apiFetch).toHaveBeenCalledTimes(1);
      expect(apiFetch).toHaveBeenCalledWith("/api/billing/checkout", {
        method: "POST",
        body: {},
      });
    });

    it.each(["grandfathered", "active", "trialing", "past_due"])(
      "shows the plan instead of starting checkout for %s",
      (status) => {
        renderPlan(
          makeUser({ billing: { enabled: true, status } }),
          "/account?billing=start"
        );

        expect(screen.getByText(PLUS_PLAN_NAME)).toBeInTheDocument();
        expect(apiFetch).not.toHaveBeenCalled();
      }
    );

    it("leaves the Upgrade button to retry when checkout fails", async () => {
      const consoleErrorSpy = jest
        .spyOn(console, "error")
        .mockImplementation(() => {});
      apiFetch.mockRejectedValueOnce(new Error("Stripe is down"));

      renderPlan(makeUser(), "/account?billing=start");

      expect(await screen.findByText("Stripe is down")).toBeInTheDocument();
      expect(
        screen.getByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeDisabled();
      consoleErrorSpy.mockRestore();
    });

    it("does not start Stripe checkout when the user has App Store Plus or billing retry", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: ["apple"],
            appStore: {
              status: "active",
              autoRenew: true,
              expiresAt: "2027-02-01T12:00:00Z",
              sandbox: false,
            },
          },
        }),
        "/account?billing=start"
      );

      expect(screen.getByText(PLUS_PLAN_NAME)).toBeInTheDocument();
      expect(apiFetch).not.toHaveBeenCalled();

      renderPlan(
        makeUser({
          plan: "free",
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: [],
            appStore: {
              status: "billing_retry",
              autoRenew: true,
              expiresAt: "2027-01-10T12:00:00Z",
              sandbox: false,
            },
          },
        }),
        "/account?billing=start"
      );

      expect(apiFetch).not.toHaveBeenCalled();
    });
  });

  describe("App Store subscriptions", () => {
    it("renders active auto-renewing App Store Plus without Stripe portal or Upgrade button", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: ["apple"],
            appStore: {
              status: "active",
              autoRenew: true,
              expiresAt: "2027-02-15T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText(PLUS_PLAN_NAME)).toBeInTheDocument();
      expect(screen.getByText("Active")).toBeInTheDocument();
      expect(
        screen.getByText(
          /Billed through the App Store\. Renews on February 15, 2027\./
        )
      ).toBeInTheDocument();

      const manageLink = screen.getByRole("link", {
        name: "Manage in the App Store",
      });
      expect(manageLink).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
      expect(
        screen.queryByRole("button", { name: "Manage subscription" })
      ).not.toBeInTheDocument();
      expect(
        screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();
    });

    it("renders non-renewing App Store Plus with end date and Sandbox badge when sandbox is true", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: ["apple"],
            appStore: {
              status: "active",
              autoRenew: false,
              expiresAt: "2027-03-01T12:00:00Z",
              sandbox: true,
            },
          },
        })
      );

      expect(screen.getByText("Cancels soon")).toBeInTheDocument();
      expect(screen.getByText("Sandbox")).toBeInTheDocument();
      expect(
        screen.getByText(
          /Billed through the App Store\. Ends on March 1, 2027\./
        )
      ).toBeInTheDocument();
      expect(
        screen.getByRole("link", { name: "Manage in the App Store" })
      ).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
      expect(
        screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();
    });

    it("renders App Store grace_period with Plus access continuing while Apple retries", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: ["apple"],
            appStore: {
              status: "grace_period",
              autoRenew: true,
              expiresAt: "2026-02-20T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText("Payment issue")).toBeInTheDocument();
      expect(
        screen.getByText(/access continues while Apple retries/)
      ).toBeInTheDocument();
      // The server sends the end of the paid period, which has already passed.
      expect(screen.queryByText(/February 20, 2026/)).not.toBeInTheDocument();
      expect(
        screen.getByRole("link", { name: "Manage in the App Store" })
      ).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
      expect(
        screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();
    });

    it("renders App Store billing_retry without Stripe upgrade button", () => {
      renderPlan(
        makeUser({
          plan: "free",
          features: { assistant: false, autoTags: false, summaries: false },
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            sources: [],
            appStore: {
              status: "billing_retry",
              autoRenew: true,
              expiresAt: "2027-02-10T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText("Payment issue")).toBeInTheDocument();
      expect(
        screen.getByText(/AI features are paused while Apple retries/)
      ).toBeInTheDocument();
      expect(
        screen.getByRole("link", { name: "Manage in the App Store" })
      ).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
      expect(
        screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();
      expect(
        screen.queryByRole("button", { name: "Manage subscription" })
      ).not.toBeInTheDocument();
    });

    it("renders expired App Store subscription on Free plan with upgrade available", () => {
      renderPlan(
        makeUser({
          plan: "free",
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            price: { unitAmount: 500, currency: "usd", interval: "month" },
            sources: [],
            appStore: {
              status: "expired",
              autoRenew: false,
              expiresAt: "2027-01-15T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText("Free")).toBeInTheDocument();
      expect(screen.getByText("Expired")).toBeInTheDocument();
      expect(
        screen.getByText(/Your App Store subscription ended on January 15, 2027\./)
      ).toBeInTheDocument();
      expect(
        screen.getByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).toBeInTheDocument();
    });

    it("renders revoked App Store subscription on Free plan with upgrade available", () => {
      renderPlan(
        makeUser({
          plan: "free",
          billing: {
            enabled: true,
            canManage: false,
            status: "none",
            price: { unitAmount: 500, currency: "usd", interval: "month" },
            sources: [],
            appStore: {
              status: "revoked",
              autoRenew: false,
              expiresAt: "2027-01-15T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText("Free")).toBeInTheDocument();
      expect(screen.getByText("Refunded")).toBeInTheDocument();
      expect(
        screen.getByText(/Your App Store subscription was refunded or canceled\./)
      ).toBeInTheDocument();
      expect(
        screen.getByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).toBeInTheDocument();
    });

    it("shows both Stripe and App Store controls when both subscriptions are present", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: true,
            status: "active",
            currentPeriodEnd: "2027-02-01T12:00:00Z",
            cancelAtPeriodEnd: false,
            price: { unitAmount: 500, currency: "usd", interval: "month" },
            sources: ["stripe", "apple"],
            appStore: {
              status: "active",
              autoRenew: true,
              expiresAt: "2027-02-15T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(
        screen.getByRole("button", { name: "Manage subscription" })
      ).toBeInTheDocument();
      expect(
        screen.getByTestId("app-store-secondary-section")
      ).toBeInTheDocument();
      expect(
        screen.getByText(/This account also has an App Store subscription\./)
      ).toBeInTheDocument();
      expect(
        screen.getByRole("link", { name: "Manage in the App Store" })
      ).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
      expect(
        screen.queryByRole("button", { name: `Upgrade to ${PLUS_PLAN_NAME}` })
      ).not.toBeInTheDocument();
    });

    it("shows App Store management note alongside grandfathered access", () => {
      renderPlan(
        makeUser({
          plan: "plus",
          features: { assistant: true, autoTags: true, summaries: true },
          billing: {
            enabled: true,
            canManage: false,
            status: "grandfathered",
            sources: ["grandfathered", "apple"],
            appStore: {
              status: "active",
              autoRenew: true,
              expiresAt: "2027-02-15T12:00:00Z",
              sandbox: false,
            },
          },
        })
      );

      expect(screen.getByText("Free for early members")).toBeInTheDocument();
      expect(
        screen.getByTestId("app-store-secondary-section")
      ).toBeInTheDocument();
      expect(
        screen.getByText(/You also have an App Store subscription on file\./)
      ).toBeInTheDocument();
      expect(
        screen.getByRole("link", { name: "Manage in the App Store" })
      ).toHaveAttribute("href", APPLE_SUBSCRIPTIONS_URL);
    });
  });
});
