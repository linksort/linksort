import {
  APPLE_SUBSCRIPTIONS_URL,
  formatBillingDate,
  formatPrice,
  getAppStoreBilling,
  getBillingSources,
  getSignedInPath,
  getTrialEnd,
  hasAppStorePlus,
  hasFeature,
  isAIConsentDeclined,
  isAIConsentDeclinedError,
  isAppStoreAutoRenewing,
  isBillingEnabled,
  isUpgradeRequiredError,
  PLUS_PLAN_NAME,
} from "../billing";

describe("billing utils", () => {
  it("exposes a single plan display name constant", () => {
    expect(PLUS_PLAN_NAME).toBe("Linksort Plus");
  });

  describe("getSignedInPath", () => {
    const user = { billing: { enabled: true } };

    it("continues to checkout only when the paid plan was picked", () => {
      expect(getSignedInPath(user, "?plan=plus")).toBe(
        "/account?billing=start"
      );
      expect(getSignedInPath(user, "")).toBe("/");
      expect(getSignedInPath(user, "?plan=free")).toBe("/");
    });

    it("goes home during a trial, and to checkout after it", () => {
      const onTrial = (trialEndsAt) => ({
        billing: { enabled: true, trialEndsAt },
      });
      expect(getSignedInPath(onTrial("2999-01-01T00:00:00Z"), "?plan=plus")).toBe(
        "/"
      );
      expect(getSignedInPath(onTrial("2020-01-01T00:00:00Z"), "?plan=plus")).toBe(
        "/account?billing=start"
      );
    });

    it("goes home when billing is off", () => {
      expect(
        getSignedInPath({ billing: { enabled: false } }, "?plan=plus")
      ).toBe("/");
    });
  });

  it("getTrialEnd returns only a trial that is still running", () => {
    const end = (trialEndsAt) => getTrialEnd({ billing: { trialEndsAt } });
    expect(end("2999-01-01T00:00:00Z")).toBe("2999-01-01T00:00:00Z");
    expect(end("2020-01-01T00:00:00Z")).toBeNull();
    expect(end(undefined)).toBeNull();
    expect(getTrialEnd(null)).toBeNull();
  });

  describe("hasFeature", () => {
    it("returns the boolean value from user.features", () => {
      const freeUser = {
        plan: "free",
        features: { assistant: false, autoTags: false, summaries: false },
      };
      const plusUser = {
        plan: "plus",
        features: { assistant: true, autoTags: true, summaries: true },
      };

      expect(hasFeature(freeUser, "assistant")).toBe(false);
      expect(hasFeature(freeUser, "autoTags")).toBe(false);
      expect(hasFeature(freeUser, "summaries")).toBe(false);
      expect(hasFeature(plusUser, "assistant")).toBe(true);
      expect(hasFeature(plusUser, "autoTags")).toBe(true);
      expect(hasFeature(plusUser, "summaries")).toBe(true);
    });

    it("defaults to true when user.features is absent", () => {
      expect(hasFeature(null, "assistant")).toBe(true);
      expect(hasFeature({ id: "u1" }, "summaries")).toBe(true);
    });
  });

  describe("isBillingEnabled", () => {
    it("returns true only when user.billing.enabled is truthy", () => {
      expect(isBillingEnabled({ billing: { enabled: true } })).toBe(true);
      expect(isBillingEnabled({ billing: { enabled: false } })).toBe(false);
      expect(isBillingEnabled({})).toBe(false);
      expect(isBillingEnabled(null)).toBe(false);
    });
  });

  describe("isUpgradeRequiredError", () => {
    it("matches HTTP 402 or upgrade_required code", () => {
      expect(isUpgradeRequiredError({ status: 402 })).toBe(true);
      expect(isUpgradeRequiredError({ code: "upgrade_required" })).toBe(true);
      expect(
        isUpgradeRequiredError({
          status: 402,
          code: "upgrade_required",
          feature: "assistant",
        })
      ).toBe(true);
      expect(isUpgradeRequiredError({ status: 500, message: "Oops" })).toBe(false);
      expect(isUpgradeRequiredError(null)).toBe(false);
    });
  });

  describe("AI consent helpers", () => {
    it("treats only aiConsent.allowed === false as declined", () => {
      expect(isAIConsentDeclined({ aiConsent: { allowed: false } })).toBe(true);
      expect(isAIConsentDeclined({ aiConsent: { allowed: true } })).toBe(false);
      expect(isAIConsentDeclined({ aiConsent: null })).toBe(false);
      expect(isAIConsentDeclined({})).toBe(false);
      expect(isAIConsentDeclined(null)).toBe(false);
    });

    it("matches only ai_consent_declined error codes", () => {
      expect(
        isAIConsentDeclinedError({ status: 403, code: "ai_consent_declined" })
      ).toBe(true);
      expect(
        isAIConsentDeclinedError({ status: 403, code: "csrf_invalid" })
      ).toBe(false);
      expect(isAIConsentDeclinedError({ status: 402 })).toBe(false);
      expect(isAIConsentDeclinedError(null)).toBe(false);
    });
  });

  describe("formatPrice", () => {
    it("formats standard currencies without trailing .00", () => {
      expect(
        formatPrice({ unitAmount: 500, currency: "usd", interval: "month" })
      ).toBe("$5/month");
      expect(
        formatPrice({ unitAmount: 550, currency: "usd", interval: "month" })
      ).toBe("$5.50/month");
      expect(
        formatPrice({ unitAmount: 4800, currency: "usd", interval: "year" })
      ).toBe("$48/year");
    });

    it("handles intervalCount greater than 1", () => {
      expect(
        formatPrice({
          unitAmount: 1500,
          currency: "usd",
          interval: "month",
          intervalCount: 3,
        })
      ).toBe("$15 every 3 months");
      expect(
        formatPrice({
          unitAmount: 500,
          currency: "usd",
          interval: "month",
          intervalCount: 1,
        })
      ).toBe("$5/month");
    });

    it("handles zero-decimal, special-case, and three-decimal Stripe currencies", () => {
      expect(
        formatPrice({ unitAmount: 500, currency: "jpy", interval: "month" })
      ).toBe("¥500/month");
      // Stripe special cases: sent as two-decimal amounts, though they have no minor unit
      expect(
        formatPrice({ unitAmount: 500, currency: "ugx", interval: "month" })
      ).toMatch(/^UGX\s5\/month$/);
      expect(
        formatPrice({ unitAmount: 500, currency: "isk", interval: "month" })
      ).toMatch(/^ISK\s5\/month$/);
      expect(
        formatPrice({ unitAmount: 1045, currency: "huf", interval: "month" })
      ).toMatch(/^HUF\s10\.45\/month$/);
      // Two-decimal for Stripe, though browsers format them without decimals
      expect(
        formatPrice({ unitAmount: 2000000, currency: "cop", interval: "month" })
      ).toMatch(/^COP\s20,000\/month$/);
      expect(
        formatPrice({ unitAmount: 2000, currency: "mga", interval: "month" })
      ).toMatch(/^MGA\s2,000\/month$/);
      // Three-decimal currencies
      expect(
        formatPrice({ unitAmount: 5000, currency: "kwd", interval: "month" })
      ).toMatch(/^KWD\s5\/month$/);
      expect(
        formatPrice({ unitAmount: 5120, currency: "kwd", interval: "month" })
      ).toMatch(/^KWD\s5\.120\/month$/);
    });

    it("returns null when price is missing or incomplete", () => {
      expect(formatPrice(null)).toBeNull();
      expect(formatPrice({})).toBeNull();
      expect(formatPrice({ unitAmount: 500 })).toBeNull();
    });
  });

  describe("formatBillingDate", () => {
    it("formats valid ISO dates and returns null for invalid inputs", () => {
      expect(formatBillingDate("2027-01-08T12:00:00Z")).toBe("January 8, 2027");
      expect(formatBillingDate(null)).toBeNull();
      expect(formatBillingDate("not-a-date")).toBeNull();
    });
  });

  describe("App Store helpers", () => {
    it("exposes Apple's subscription management URL", () => {
      expect(APPLE_SUBSCRIPTIONS_URL).toBe(
        "https://apps.apple.com/account/subscriptions"
      );
    });

    it("handles missing sources and appStore fields safely", () => {
      const user = { billing: { enabled: true, status: "none" } };
      expect(getBillingSources(user)).toEqual([]);
      expect(getAppStoreBilling(user)).toBeNull();
      expect(hasAppStorePlus(user)).toBe(false);
      expect(isAppStoreAutoRenewing(user)).toBe(false);
    });

    it("identifies Apple Plus from sources or active/grace_period status", () => {
      expect(
        hasAppStorePlus({
          billing: {
            sources: ["apple"],
            appStore: { status: "active", autoRenew: true },
          },
        })
      ).toBe(true);
      expect(
        hasAppStorePlus({
          billing: {
            appStore: { status: "grace_period", autoRenew: true },
          },
        })
      ).toBe(true);
      expect(
        hasAppStorePlus({
          billing: {
            sources: [],
            appStore: { status: "billing_retry", autoRenew: true },
          },
        })
      ).toBe(false);
      expect(
        hasAppStorePlus({
          billing: {
            sources: [],
            appStore: { status: "expired", autoRenew: false },
          },
        })
      ).toBe(false);
    });

    it("checks autoRenew strictly for deletion warnings", () => {
      expect(
        isAppStoreAutoRenewing({
          billing: { appStore: { status: "active", autoRenew: true } },
        })
      ).toBe(true);
      expect(
        isAppStoreAutoRenewing({
          billing: { appStore: { status: "billing_retry", autoRenew: true } },
        })
      ).toBe(true);
      expect(
        isAppStoreAutoRenewing({
          billing: { appStore: { status: "active", autoRenew: false } },
        })
      ).toBe(false);
    });
  });
});
