import fs from "fs";
import path from "path";

import { trackEvent } from "../utils/analytics";

const html = fs.readFileSync(
  path.join(__dirname, "../../public/index.html"),
  "utf8"
);

// The page template with its inline analytics script run at the given address.
function loadHead(address) {
  window.history.replaceState(null, "", address);
  document.head.innerHTML = "";
  delete window.plausible;

  const page = new DOMParser().parseFromString(html, "text/html");
  const inline = [...page.querySelectorAll("script:not([src])")].find((s) =>
    s.textContent.includes("plausible.io")
  );
  // eslint-disable-next-line no-new-func
  new Function(inline.textContent)();

  return {
    static: page.querySelector('script[src*="plausible.io"]'),
    analytics: document.head.querySelector('script[src*="plausible.io"]'),
    referrer: document.head.querySelector('meta[name="referrer"]'),
  };
}

describe("analytics in index.html", () => {
  it.each(["/change-password?t=1&u=a%40example.com&s=2", "/change-password/"])(
    "stays off %s and hides the address from later pages",
    (address) => {
      const head = loadHead(address);

      expect(head.static).toBeNull();
      expect(head.analytics).toBeNull();
      expect(head.referrer.content).toBe("no-referrer");
      expect(() => trackEvent("Signup")).not.toThrow();
    }
  );

  it.each(["/", "/sign-in", "/account", "/change-password-help"])(
    "loads on %s",
    (address) => {
      const head = loadHead(address);

      expect(head.analytics.getAttribute("data-domain")).toBe("linksort.com");
      expect(head.referrer).toBeNull();
    }
  );

  it("holds events until the script has loaded", () => {
    loadHead("/sign-up");
    trackEvent("Signup");

    expect(window.plausible.q.map((args) => [...args])).toEqual([["Signup"]]);
  });
});
