import React, { useMemo } from "react";
import { useHistory, useLocation } from "react-router-dom";
import {
  AddIcon,
  ArrowDownIcon,
  ArrowUpIcon,
  ChatIcon,
  CopyIcon,
  EditIcon,
  ExternalLinkIcon,
  HamburgerIcon,
  LinkIcon,
  QuestionOutlineIcon,
  Search2Icon,
  SettingsIcon,
  StarIcon,
} from "@chakra-ui/icons";

import {
  CondensedListIcon,
  FolderIcon,
  GraphIcon,
  HighlighterIcon,
  MenuIcon,
  StarBorderIcon,
  TagIcon,
  TilesIcon,
} from "../components/CustomIcons";
import {
  getRecents,
  RECENT_FOLDER,
  RECENT_LINK,
  RECENT_TAG,
  RECENT_USER_TAG,
} from "../utils/recents";
import { flattenTree } from "../utils/switcher";
import { suppressMutationErrors } from "../utils/mutations";
import { useUser } from "./auth";
import { useChatContext } from "./chat";
import {
  folderPath,
  searchPath,
  tagPath,
  useFilters,
  userTagPath,
  GROUP_BY_OPTION_NONE,
} from "./filters";
import { useLinkOperations } from "./links";
import { useQuickSwitcher } from "./quickSwitcher";
import { useMatchMedia } from "./utils";
import {
  useViewSetting,
  VIEW_SETTING_CONDENSED,
  VIEW_SETTING_TALL,
  VIEW_SETTING_TILES,
} from "./views";

const VIEWS = [
  [VIEW_SETTING_CONDENSED, "Condensed view", <CondensedListIcon />],
  [VIEW_SETTING_TALL, "Comfy view", <MenuIcon />],
  [VIEW_SETTING_TILES, "Tiled view", <TilesIcon />],
];

// Where AppLayout has room for the chat column. Below it, chat is a drawer.
const CHAT_COLUMN_MEDIA_QUERY = "(min-width: 1280px)";

export const STEP_NEW_LINK = "new-link";
export const STEP_NEW_FOLDER = "new-folder";
export const STEP_PICK_FOLDER = "pick-folder";

/**
 * Everything the quick switcher can list. An item is { id, icon or favicon,
 * label, run }, and may have:
 *   parents       names of the folders or tags above it
 *   detail        quiet text beside the label
 *   kind          what it is, for screen readers, when nothing visible says so
 *   keywords      other words that should find it
 *   openOriginal  for a link, opens the page it was saved from
 *
 * `close(then)` closes the switcher and runs `then` once focus is back on the
 * page. `pushStep` moves to another step of the switcher.
 */
export function useSwitcherItems({ close, pushStep }) {
  const history = useHistory();
  const { pathname } = useLocation();
  const user = useUser();
  const filters = useFilters();
  const { setting, setSetting } = useViewSetting();
  const { toggleChatVisible, openChatDrawer } = useChatContext();
  const hasChatColumn = useMatchMedia(CHAT_COLUMN_MEDIA_QUERY);
  const { openLink, currentPlace, notebookToggleRef, openHelp } =
    useQuickSwitcher();
  const { handleToggleIsFavorite, handleCopyLink } =
    useLinkOperations(openLink);
  const isHome = pathname === "/";

  function goTo(path) {
    close();
    history.push(path, { isFromSwitcher: true });
  }

  function openOriginal(url) {
    window.open(url, "_blank", "noopener");
    close();
  }

  const folders = useMemo(
    () => flattenTree(user.folderTree),
    [user.folderTree]
  );
  const tags = useMemo(() => flattenTree(user.tagTree), [user.tagTree]);

  function makeFolderItem(folder) {
    return {
      id: `folder:${folder.id}`,
      icon: <FolderIcon />,
      label: folder.name,
      parents: folder.parents,
      kind: "folder",
      run: () => goTo(folderPath(folder.id)),
    };
  }

  function makeTagItem(tag) {
    return {
      id: `tag:${tag.path}`,
      icon: <TagIcon />,
      label: tag.name,
      parents: tag.parents,
      detail: "Auto tag",
      run: () => goTo(tagPath(tag.path)),
    };
  }

  function makeUserTagItem(tag) {
    return {
      id: `usertag:${tag}`,
      icon: <TagIcon />,
      label: tag,
      detail: "Personal tag",
      run: () => goTo(userTagPath(tag)),
    };
  }

  function makeLinkItem(link) {
    return {
      id: `link:${link.id}`,
      favicon: link.favicon || "",
      label: link.title || link.url,
      detail: link.site,
      kind: "link",
      run: () => goTo(`/links/${link.id}`),
      openOriginal: () => openOriginal(link.url),
    };
  }

  // Folders and tags that are gone since are skipped.
  function makeRecentItem({ type, id, ...link }) {
    if (type === RECENT_LINK) return makeLinkItem({ id, ...link });
    if (type === RECENT_FOLDER) {
      const folder = folders.find((f) => f.id === id);
      return folder && makeFolderItem(folder);
    }
    if (type === RECENT_TAG) {
      const tag = tags.find((t) => t.path === id);
      return tag && makeTagItem(tag);
    }
    if (type === RECENT_USER_TAG && user.userTags?.[id]) {
      return makeUserTagItem(id);
    }
    return undefined;
  }

  const recents = getRecents(user.id)
    .filter((r) => r.type !== currentPlace?.type || r.id !== currentPlace?.id)
    .map(makeRecentItem)
    .filter(Boolean);

  const linkActions = openLink
    ? [
        {
          id: "original",
          icon: <ExternalLinkIcon />,
          label: "Open the original page",
          run: () => openOriginal(openLink.url),
        },
        {
          id: "favorite",
          icon: openLink.isFavorite ? <StarIcon /> : <StarBorderIcon />,
          label: openLink.isFavorite
            ? "Remove from favorites"
            : "Add to favorites",
          keywords: "star favorite",
          run: suppressMutationErrors(async () => {
            await handleToggleIsFavorite();
            close();
          }),
        },
        {
          id: "move",
          icon: <FolderIcon />,
          label: "Move to a folder…",
          keywords: "file",
          run: () => pushStep({ name: STEP_PICK_FOLDER, link: openLink }),
        },
        {
          id: "edit",
          icon: <EditIcon />,
          label: "Edit this link",
          keywords: "change title tags",
          run: () => goTo(`/links/${openLink.id}/update`),
        },
        {
          id: "copy",
          icon: <LinkIcon />,
          label: "Copy its URL",
          keywords: "address",
          run: () => close(handleCopyLink),
        },
        {
          id: "notebook",
          icon: <HighlighterIcon />,
          label: "Show or hide the Notebook",
          keywords: "notes highlights",
          run: () => close(() => notebookToggleRef.current?.()),
        },
      ]
    : [];

  const actions = [
    {
      id: "new-link",
      icon: <AddIcon />,
      label: "New link…",
      keywords: "add save url bookmark",
      run: () => pushStep({ name: STEP_NEW_LINK }),
    },
    {
      id: "new-folder",
      icon: <FolderIcon />,
      label: "New folder…",
      keywords: "add create",
      run: () => pushStep({ name: STEP_NEW_FOLDER }),
    },
    {
      id: "all",
      icon: <HamburgerIcon />,
      label: "All links",
      keywords: "home go",
      run: () => goTo("/"),
    },
    {
      id: "favorites",
      icon: <StarBorderIcon />,
      label: "Favorites",
      keywords: "starred go",
      run: () => goTo("/?favorite=1"),
    },
    {
      id: "annotated",
      icon: <HighlighterIcon />,
      label: "Notes & highlights",
      keywords: "annotations go",
      run: () => goTo("/?annotated=1"),
    },
    {
      id: "graph",
      icon: <GraphIcon />,
      label: "Graph",
      keywords: "go",
      run: () => goTo("/graph"),
    },
  ];

  // Sorting, grouping and views change the list, so they need it on screen.
  const listActions = isHome
    ? [
        {
          id: "sort",
          icon:
            filters.sortDirection === "newest first" ? (
              <ArrowUpIcon />
            ) : (
              <ArrowDownIcon />
            ),
          label:
            filters.sortDirection === "newest first"
              ? "Sort oldest first"
              : "Sort newest first",
          keywords: "order",
          run: () => {
            filters.handleToggleSort();
            close();
          },
        },
        {
          id: "group",
          icon: <CopyIcon />,
          label:
            filters.groupName === GROUP_BY_OPTION_NONE
              ? "Group by day"
              : "Stop grouping by day",
          run: () => {
            filters.handleToggleGroup();
            close();
          },
        },
        ...VIEWS.filter(([view]) => view !== setting).map(
          ([view, label, icon]) => ({
            id: `view:${view}`,
            icon,
            label,
            keywords: "layout",
            run: () => {
              setSetting(view);
              close();
            },
          })
        ),
      ]
    : [];

  // Too rarely wanted to list before anything is typed.
  const typedActions = [
    ...listActions,
    {
      id: "chat",
      icon: <ChatIcon />,
      label: "Show or hide chat",
      keywords: "assistant ask",
      run: () => close(hasChatColumn ? toggleChatVisible : openChatDrawer),
    },
    {
      id: "account",
      icon: <SettingsIcon />,
      label: "Manage account",
      keywords: "settings plan",
      run: () => goTo("/account"),
    },
    {
      id: "extensions",
      icon: <ExternalLinkIcon />,
      label: "Browser extension",
      keywords: "chrome firefox safari",
      run: () => goTo("/extensions"),
    },
    {
      id: "help",
      icon: <QuestionOutlineIcon />,
      label: "Keyboard shortcuts",
      keywords: "keys help",
      run: () => close(openHelp),
    },
  ];

  const currentFolder = isHome
    ? folders.find((f) => f.id === filters.folderId)
    : undefined;

  function makeSearchItems(query, label = `Search all links for “${query}”`) {
    const items = [
      {
        id: "search",
        icon: <Search2Icon />,
        label,
        run: () => goTo(searchPath(query)),
      },
    ];
    if (currentFolder) {
      items.push({
        id: "search-folder",
        icon: <Search2Icon />,
        label: `Search only in ${currentFolder.name}`,
        run: () => goTo(searchPath(query, currentFolder.id)),
      });
    }
    return items;
  }

  return {
    folders,
    currentFolder,
    recents,
    linkActions,
    actions,
    typedActions,
    folderItems: folders.map(makeFolderItem),
    tagItems: [
      ...Object.keys(user.userTags || {}).map(makeUserTagItem),
      ...tags.map(makeTagItem),
    ],
    makeLinkItem,
    makeSearchItems,
    goToFolder: (folderId) => goTo(folderPath(folderId)),
  };
}
