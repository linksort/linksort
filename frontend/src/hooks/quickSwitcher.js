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
import { useLocalStorage } from "./localStorage";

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
  const [initialStep, setInitialStep] = useState(null);
  const [isHelpOpen, setIsHelpOpen] = useState(false);
  const [hasSingleKeys, setHasSingleKeys] = useLocalStorage(
    "singleKeyShortcuts",
    true
  );
  const notebookToggleRef = useRef(null);
  // Where focus was before the switcher or the help sheet took it. Going from
  // the sheet to the switcher keeps it, as the sheet is gone by the end.
  const returnFocusRef = useRef(null);
  const { id: userId } = useUser();
  const linkId = useRouteMatch({ path: "/links/:linkId", exact: true })?.params
    .linkId;
  // The page fetches the link. This only listens for it.
  const { data: link } = useLink(linkId, { enabled: false });
  const openLink = linkId ? link : undefined;
  const currentPlace = useCurrentPlace(openLink);

  // Opens at `step`, or at the beginning.
  const openSwitcher = useCallback((step = null) => {
    returnFocusRef.current = document.activeElement;
    setInitialStep(step);
    setIsOpen(true);
  }, []);
  const closeSwitcher = useCallback(() => setIsOpen(false), []);
  const openHelp = useCallback(() => {
    returnFocusRef.current = document.activeElement;
    setIsHelpOpen(true);
  }, []);
  const closeHelp = useCallback(() => setIsHelpOpen(false), []);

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
      if (e.repeat) return;
      if (!isOpen && !isHelpOpen) {
        returnFocusRef.current = document.activeElement;
      }
      setInitialStep(null);
      setIsHelpOpen(false);
      setIsOpen((wasOpen) => !wasOpen);
    }

    document.addEventListener("keydown", handleKeyDown);
    return () => document.removeEventListener("keydown", handleKeyDown);
  }, [isOpen, isHelpOpen]);

  const value = useMemo(
    () => ({
      isOpen,
      initialStep,
      openSwitcher,
      closeSwitcher,
      isHelpOpen,
      openHelp,
      closeHelp,
      hasSingleKeys,
      setHasSingleKeys,
      openLink,
      currentPlace,
      notebookToggleRef,
      returnFocusRef,
    }),
    [
      isOpen,
      initialStep,
      openSwitcher,
      closeSwitcher,
      isHelpOpen,
      openHelp,
      closeHelp,
      hasSingleKeys,
      setHasSingleKeys,
      openLink,
      currentPlace,
    ]
  );

  return <Context.Provider value={value}>{children}</Context.Provider>;
}
