import { format, isValid, parseISO } from "date-fns";

// Single source of truth for the paid plan display name.
export const PLUS_PLAN_NAME = "Linksort Plus";

// Stripe's API uses 2-decimal minor units for most currencies, 0 for zero-decimal
// currencies, and 3 for three-decimal currencies (BHD, JOD, KWD, OMR, TND).
// A few currencies that Intl/CLDR reports as 0-decimal are still represented as
// two-decimal values in Stripe charges and prices for backwards compatibility:
// https://docs.stripe.com/currencies#special-cases
const STRIPE_TWO_DECIMAL_OVERRIDES = new Set(["isk", "ugx", "huf"]);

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

  let formatted;
  try {
    const baseFormatter = new Intl.NumberFormat("en-US", {
      style: "currency",
      currency,
    });
    const resolvedDigits =
      baseFormatter.resolvedOptions().maximumFractionDigits;
    const minorUnitDigits = STRIPE_TWO_DECIMAL_OVERRIDES.has(
      currency.toLowerCase()
    )
      ? 2
      : resolvedDigits;
    const divisor = 10 ** minorUnitDigits;
    const majorAmount = price.unitAmount / divisor;
    const hasFraction = minorUnitDigits > 0 && price.unitAmount % divisor !== 0;
    const fractionDigits = hasFraction ? minorUnitDigits : 0;

    formatted = new Intl.NumberFormat("en-US", {
      style: "currency",
      currency,
      minimumFractionDigits: fractionDigits,
      maximumFractionDigits: fractionDigits,
    }).format(majorAmount);
  } catch (e) {
    formatted = `${price.unitAmount / 100} ${currency}`;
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
