import { format, isValid, parseISO } from "date-fns";

// Single source of truth for the paid plan display name.
export const PLUS_PLAN_NAME = "Linksort Plus";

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

export function isUpgradeRequiredError(error) {
  if (!error) return false;
  return error.status === 402 || error.code === "upgrade_required";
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
