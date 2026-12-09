import { format, isValid, parseISO } from "date-fns";

// Single source of truth for the paid plan display name.
export const PLUS_PLAN_NAME = "Linksort Plus";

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
  "ugx",
  "vnd",
  "vuv",
  "xaf",
  "xof",
  "xpf",
]);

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
 * Formats a Stripe-style price object `{ unitAmount, currency, interval }`.
 * Never hard-codes a price; returns null when price data is absent.
 */
export function formatPrice(price) {
  if (!price || typeof price.unitAmount !== "number" || !price.currency) {
    return null;
  }

  const currency = String(price.currency).toUpperCase();
  const isZeroDecimal = ZERO_DECIMAL_CURRENCIES.has(
    String(price.currency).toLowerCase()
  );
  const majorAmount = isZeroDecimal ? price.unitAmount : price.unitAmount / 100;
  const hasFraction = !isZeroDecimal && price.unitAmount % 100 !== 0;

  let formatted;
  try {
    formatted = new Intl.NumberFormat("en-US", {
      style: "currency",
      currency,
      minimumFractionDigits: hasFraction ? 2 : 0,
      maximumFractionDigits: hasFraction ? 2 : 0,
    }).format(majorAmount);
  } catch (e) {
    formatted = `${majorAmount} ${currency}`;
  }

  if (price.interval) {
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
