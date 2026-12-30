import { format, isValid, parseISO } from "date-fns";
import queryString from "query-string";

// Single source of truth for the paid plan display name.
export const PLUS_PLAN_NAME = "Linksort Plus";

// Apple's subscription management page for App Store subscribers.
export const APPLE_SUBSCRIPTIONS_URL =
  "https://apps.apple.com/account/subscriptions";

// Stripe, not the browser's currency data, decides how many decimals an amount
// carries: https://docs.stripe.com/currencies#zero-decimal
// ISK and UGX have no minor unit, but Stripe still sends them as two-decimal
// amounts, so they are not in the zero-decimal list.
const ZERO_DECIMAL_CURRENCIES = new Set([
  "bif",
  "clp",
  "djf",
  "gnf",
  "jpy",
  "kmf",
  "krw",
  "mga",
  "pyg",
  "rwf",
  "vnd",
  "vuv",
  "xaf",
  "xof",
  "xpf",
]);
const THREE_DECIMAL_CURRENCIES = new Set(["bhd", "jod", "kwd", "omr", "tnd"]);

function minorUnitDigits(currency) {
  const code = String(currency).toLowerCase();
  if (ZERO_DECIMAL_CURRENCIES.has(code)) {
    return 0;
  }
  return THREE_DECIMAL_CURRENCIES.has(code) ? 3 : 2;
}

/**
 * Checks whether the user has access to a feature flag.
 * Clients must branch only on `user.features`.
 */
export function hasFeature(user, feature) {
  if (!user || !user.features) {
    return true;
  }
  return Boolean(user.features[feature]);
}

export function isBillingEnabled(user) {
  return Boolean(user?.billing?.enabled);
}

export function getBillingSources(user) {
  return Array.isArray(user?.billing?.sources) ? user.billing.sources : [];
}

export function getAppStoreBilling(user) {
  return user?.billing?.appStore || null;
}

export function hasAppStorePlus(user) {
  if (getBillingSources(user).includes("apple")) {
    return true;
  }
  const status = user?.billing?.appStore?.status;
  return status === "active" || status === "grace_period";
}

export function isAppStoreAutoRenewing(user) {
  return Boolean(user?.billing?.appStore?.autoRenew);
}

/**
 * The ISO-8601 end of the user's free trial, or null when a trial isn't what
 * gives them the paid plan right now.
 */
export function getTrialEnd(user) {
  const end = user?.billing?.trialEndsAt;
  return end && Date.parse(end) > Date.now() ? end : null;
}

/**
 * Whether the visitor picked the paid plan before signing up or signing in.
 * The home page links to `/sign-up?plan=plus`.
 */
function wantsPlus(search) {
  return queryString.parse(search).plan === "plus";
}

/**
 * The query string for links between the signed-out pages. Carries over only
 * the plan: the password reset page's address holds a signature and an email.
 */
export function getPlanSearch(search) {
  return wantsPlus(search) ? "?plan=plus" : "";
}

/**
 * Where to go from the sign-up and sign-in pages once there is a user.
 * Someone on a free trial already has the paid plan, so they go home.
 * PlanSection starts checkout when it sees `billing=start`.
 */
export function getSignedInPath(user, search) {
  return wantsPlus(search) && isBillingEnabled(user) && !getTrialEnd(user)
    ? "/account?billing=start"
    : "/";
}

export function isUpgradeRequiredError(error) {
  if (!error) return false;
  return error.status === 402 || error.code === "upgrade_required";
}

/**
 * Whether the user has explicitly declined AI consent (`aiConsent.allowed === false`).
 * `null` or missing `aiConsent` means unanswered and behaves the same as allowed.
 */
export function isAIConsentDeclined(user) {
  return user?.aiConsent?.allowed === false;
}

/**
 * Whether the AI setting means anything to this user: the plan includes an AI
 * feature, or they have already answered.
 */
export function hasAISetting(user) {
  return (
    Boolean(user?.aiConsent) ||
    ["assistant", "autoTags", "summaries"].some((f) => hasFeature(user, f))
  );
}

export function isAIConsentDeclinedError(error) {
  if (!error) return false;
  return error.code === "ai_consent_declined";
}

/**
 * Formats a Stripe-style price object `{ unitAmount, currency, interval, intervalCount }`.
 * Never hard-codes a price; returns null when price data is absent.
 */
export function formatPrice(price) {
  if (!price || typeof price.unitAmount !== "number" || !price.currency) {
    return null;
  }

  const currency = String(price.currency).toUpperCase();

  const digits = minorUnitDigits(price.currency);
  const divisor = 10 ** digits;
  const majorAmount = price.unitAmount / divisor;
  const fractionDigits = price.unitAmount % divisor === 0 ? 0 : digits;

  let formatted;
  try {
    formatted = new Intl.NumberFormat("en-US", {
      style: "currency",
      currency,
      minimumFractionDigits: fractionDigits,
      maximumFractionDigits: fractionDigits,
    }).format(majorAmount);
  } catch (e) {
    formatted = `${majorAmount} ${currency}`;
  }

  if (price.interval) {
    if (typeof price.intervalCount === "number" && price.intervalCount > 1) {
      return `${formatted} every ${price.intervalCount} ${price.interval}s`;
    }
    return `${formatted}/${price.interval}`;
  }
  return formatted;
}

/**
 * Formats an ISO-8601 timestamp into a readable date such as "January 8, 2027".
 */
export function formatBillingDate(isoDate) {
  if (!isoDate) return null;
  try {
    const dt = parseISO(isoDate);
    if (!isValid(dt)) return null;
    return format(dt, "MMMM d, yyyy");
  } catch (e) {
    return null;
  }
}
