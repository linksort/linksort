import React, {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { useLocation, useRouteMatch } from "react-router-dom";

import {
  addRecent,
  RECENT_FOLDER,
  RECENT_LINK,
  RECENT_TAG,
  RECENT_USER_TAG,
} from "../utils/recents";
import { isQuickSwitcherShortcut } from "../utils/keyboard";
import { useUser } from "./auth";
import { useFilterParams } from "./filters";
import { useLink } from "./links";

const Context = createContext({});

export function useQuickSwitcher() {
  return useContext(Context);
}

// Lets the open link's page answer the switcher's Notebook action.
export function useNotebookToggle(toggleNotebook) {
  const { notebookToggleRef } = useQuickSwitcher();

  useEffect(() => {
    if (!notebookToggleRef) return undefined;
    notebookToggleRef.current = toggleNotebook;
    return () => {
      notebookToggleRef.current = null;
    };
  });
}

function decodeTag(tag) {
  try {
    return decodeURIComponent(tag);
  } catch (e) {
    return tag;
  }
}

// The folder, tag or link on screen, in the shape `addRecent` takes, or null.
function useCurrentPlace(openLink) {
  const { pathname } = useLocation();
  const { folder, tag, usertag } = useFilterParams();

  return useMemo(() => {
    if (openLink) {
      const { id, title, url, site, favicon } = openLink;
      return { type: RECENT_LINK, id, title: title || url, url, site, favicon };
    }
    if (pathname !== "/") return null;
    if (usertag) return { type: RECENT_USER_TAG, id: usertag };
    if (tag) return { type: RECENT_TAG, id: decodeTag(tag) };
    if (folder !== "root") return { type: RECENT_FOLDER, id: folder };
    return null;
  }, [openLink, pathname, folder, tag, usertag]);
}

export function QuickSwitcherProvider({ children }) {
  const [isOpen, setIsOpen] = useState(false);
  const notebookToggleRef = useRef(null);
  const { id: userId } = useUser();
  const linkId = useRouteMatch({ path: "/links/:linkId", exact: true })?.params
    .linkId;
  // The page fetches the link. This only listens for it.
  const { data: link } = useLink(linkId, { enabled: false });
  const openLink = linkId ? link : undefined;
  const currentPlace = useCurrentPlace(openLink);

  const openSwitcher = useCallback(() => setIsOpen(true), []);
  const closeSwitcher = useCallback(() => setIsOpen(false), []);

  useEffect(() => {
    if (userId && currentPlace) addRecent(userId, currentPlace);
  }, [userId, currentPlace]);

  // Unlike the other shortcuts this one also works from a field, because
  // Command+K and Control+K don't type anything.
  useEffect(() => {
    function handleKeyDown(e) {
      if (e.defaultPrevented || e.isComposing || !isQuickSwitcherShortcut(e)) {
        return;
      }
      e.preventDefault();
      if (!e.repeat) setIsOpen((wasOpen) => !wasOpen);
    }

    document.addEventListener("keydown", handleKeyDown);
    return () => document.removeEventListener("keydown", handleKeyDown);
  }, []);

  const value = useMemo(
    () => ({
      isOpen,
      openSwitcher,
      closeSwitcher,
      openLink,
      currentPlace,
      notebookToggleRef,
    }),
    [isOpen, openSwitcher, closeSwitcher, openLink, currentPlace]
  );

  return <Context.Provider value={value}>{children}</Context.Provider>;
}
