// The names must match the goals in Plausible's settings, letter for letter.
export const SIGNUP_EVENT = "Signup";
export const PLUS_PURCHASE_EVENT = "Plus Purchase";

/**
 * Sends a custom event to Plausible. Takes only a name, so that nothing about
 * the user can be sent with it. Does nothing where analytics isn't loaded.
 */
export function trackEvent(name) {
  if (typeof window.plausible === "function") {
    window.plausible(name);
  }
}
