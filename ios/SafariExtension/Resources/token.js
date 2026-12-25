// Shared token helpers for the Safari Web Extension.
//
// The extension asks the native host (SafariWebExtensionHandler) for the bearer
// token stored in the Keychain by the Linksort app, so signing into the app
// signs the extension in too — and signing out of the app (or switching
// accounts) signs it out. Whenever the native host answers, its answer is the
// truth: a token the options page stored in chrome.storage.local is only used
// when native messaging is unavailable, and is discarded as soon as the host
// reports that the app has no token, so it can never keep a signed-out user
// signed in.
(function (global) {
  const NULL = "NULL";
  const runtime = (typeof browser !== "undefined" && browser.runtime) || (typeof chrome !== "undefined" && chrome.runtime);
  const storage = (typeof browser !== "undefined" && browser.storage) || (typeof chrome !== "undefined" && chrome.storage);

  // Resolves with the host's reply, or null when native messaging is unavailable.
  function sendNative(message) {
    return new Promise((resolve) => {
      try {
        if (!runtime || !runtime.sendNativeMessage) { resolve(null); return; }
        const maybePromise = runtime.sendNativeMessage("application.id", message, (response) => {
          if (runtime.lastError) { resolve(null); return; }
          resolve(response || null);
        });
        if (maybePromise && typeof maybePromise.then === "function") {
          maybePromise.then((r) => resolve(r || null), () => resolve(null));
        }
      } catch (e) {
        resolve(null);
      }
    });
  }

  function getStoredToken() {
    return new Promise((resolve) => {
      try {
        storage.local.get(["token"], (store) => {
          const token = store && store.token;
          resolve(token && token !== NULL ? token : null);
        });
      } catch (e) {
        resolve(null);
      }
    });
  }

  function setStoredToken(token) {
    return new Promise((resolve) => {
      try {
        storage.local.set({ token: token || NULL }, () => resolve());
      } catch (e) {
        resolve();
      }
    });
  }

  // { token, source, allowsAI } where source is "native" (the app's Keychain), "storage"
  // (this extension's own copy, native messaging unavailable) or null, and
  // allowsAI is true only when the app says this account has allowed AI.
  async function getToken() {
    const native = await sendNative({ type: "getToken" });
    if (native) {
      if (native.token) {
        return { token: native.token, source: "native", allowsAI: native.allowsAI === true };
      }
      // The app is signed out: drop any copy this page stored earlier.
      await setStoredToken(NULL);
      return { token: null, source: null, allowsAI: false };
    }
    const stored = await getStoredToken();
    return { token: stored, source: stored ? "storage" : null, allowsAI: false };
  }

  // Resolves with the source the token ended up in ("native" or "storage").
  async function setToken(token) {
    const native = await sendNative({ type: "setToken", token: token });
    if (native && native.ok) {
      await setStoredToken(NULL);
      return "native";
    }
    await setStoredToken(token);
    return "storage";
  }

  async function clearToken() {
    await setStoredToken(NULL);
    await sendNative({ type: "clearToken" });
  }

  global.LinksortToken = { getToken, setToken, clearToken, NULL };
})(window);
