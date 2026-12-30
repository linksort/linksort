import React, { useEffect, useRef, useState } from "react";
import {
  Box,
  Button,
  Flex,
  IconButton,
  Input,
  Modal,
  ModalContent,
  ModalOverlay,
  Skeleton,
  Spinner,
  Text,
  VisuallyHidden,
  useToast,
} from "@chakra-ui/react";
import {
  AddIcon,
  ArrowBackIcon,
  LinkIcon,
  Search2Icon,
} from "@chakra-ui/icons";

import { useCreateFolder } from "../hooks/folders";
import {
  useLinkSuggestions,
  useSaveLink,
  useUpdateLink,
} from "../hooks/links";
import { useQuickSwitcher } from "../hooks/quickSwitcher";
import {
  STEP_NEW_FOLDER,
  STEP_NEW_LINK,
  STEP_PICK_FOLDER,
  useSwitcherItems,
} from "../hooks/switcherItems";
import { useDebounce, useMatchMedia } from "../hooks/utils";
import {
  hasShortcutModifier,
  isQuickSwitcherShortcut,
  MOD,
} from "../utils/keyboard";
import {
  flattenTree,
  hasScheme,
  parseAddress,
  rankItems,
} from "../utils/switcher";
import { keysFor } from "../utils/shortcuts";
import { suppressMutationErrors } from "../utils/mutations";
import { FolderIcon } from "./CustomIcons";
import KeyHint from "./KeyHint";
import QuickSwitcherRow from "./QuickSwitcherRow";

const COMPACT_MEDIA_QUERY = "(max-width: 639px), (pointer: coarse)";
const MIN_LINK_QUERY_LENGTH = 2;
const MAX_FOLDERS = 5;
const MAX_TAGS = 4;
const MAX_ACTIONS = 5;
const MAX_RECENTS = 5;
const MAX_RECENTS_ON_LINK = 3;

const STEP_ROOT = "root";
const STEPS = {
  [STEP_ROOT]: { placeholder: "Jump to a folder, tag, link or action" },
  [STEP_NEW_LINK]: { title: "New link", placeholder: "Paste or type a URL" },
  [STEP_NEW_FOLDER]: { title: "New folder", placeholder: "Folder name" },
  [STEP_PICK_FOLDER]: { title: "Save to", placeholder: "Find a folder" },
};

const LIST_ID = "quick-switcher-list";
const ERROR_ID = "quick-switcher-error";
const optionId = (index) => `quick-switcher-option-${index}`;

/**
 * Command+K or Control+K: go to a folder, tag or link, search, add a link or
 * run an action, all from the keyboard.
 */
export default function QuickSwitcher() {
  const { isOpen, closeSwitcher, returnFocusRef } = useQuickSwitcher();
  const isCompact = useMatchMedia(COMPACT_MEDIA_QUERY);
  const inputRef = useRef(null);
  const afterClose = useRef(null);

  function close(then) {
    afterClose.current = then || null;
    closeSwitcher();
  }

  function handleCloseComplete() {
    const then = afterClose.current;
    afterClose.current = null;
    // The dialog gives focus back in a microtask, so go after that.
    if (then) setTimeout(then, 0);
  }

  return (
    <Modal
      isOpen={isOpen}
      onClose={() => close()}
      onCloseComplete={handleCloseComplete}
      initialFocusRef={inputRef}
      finalFocusRef={returnFocusRef}
      closeOnEsc={false}
      motionPreset="none"
      size={isCompact ? "full" : "xl"}
    >
      <ModalOverlay />
      <ModalContent
        aria-label="Quick switcher"
        overflow="hidden"
        maxWidth={isCompact ? "100%" : "40rem"}
        minHeight={isCompact ? "100%" : 0}
        marginTop={isCompact ? 0 : "12vh"}
        marginBottom={0}
        borderWidth={isCompact ? 0 : "thin"}
        borderColor="gray.200"
        borderRadius={isCompact ? "none" : "xl"}
      >
        <SwitcherPanel
          close={close}
          inputRef={inputRef}
          isCompact={isCompact}
        />
      </ModalContent>
    </Modal>
  );
}

// Mounted only while the switcher is open, so it always starts afresh.
function SwitcherPanel({ close, inputRef, isCompact }) {
  // Each step keeps its own text, so going back finds it as it was.
  const { initialStep, hasSingleKeys } = useQuickSwitcher();
  const [steps, setSteps] = useState([
    { query: "", ...(initialStep || { name: STEP_ROOT }) },
  ]);
  const [selectedId, setSelectedId] = useState(null);
  const [error, setError] = useState("");
  const [isBusy, setIsBusy] = useState(false);
  const isMounted = useRef(true);
  const listRef = useRef(null);
  const toast = useToast();

  const step = steps[steps.length - 1];
  const query = step.query.trim();
  const isRoot = step.name === STEP_ROOT;
  // A shortcut can open the switcher at a later step, with nothing before it.
  const canGoBack = steps.length > 1;
  const { title, placeholder } = STEPS[step.name];

  const { mutateAsync: saveLink } = useSaveLink();
  const { mutateAsync: updateLink } = useUpdateLink(step.link?.id);
  const { mutateAsync: createFolder } = useCreateFolder();
  const items = useSwitcherItems({ close, pushStep });

  // Only a full address turns the switcher into "add a link". "node.js" could
  // be one too, so for that the usual results stay.
  const address = parseAddress(query);
  const isAddress = isRoot && address !== null && hasScheme(query);
  const canFindLinks =
    isRoot && !isAddress && query.length >= MIN_LINK_QUERY_LENGTH;
  const debouncedQuery = useDebounce(query, 200);
  const suggestions = useLinkSuggestions(debouncedQuery, {
    enabled: canFindLinks && debouncedQuery === query,
  });
  const areLinksLoading =
    canFindLinks &&
    (debouncedQuery !== query || suggestions.isLoading || suggestions.isIdle);

  useEffect(
    () => () => {
      isMounted.current = false;
    },
    []
  );

  function reset() {
    setSelectedId(null);
    setError("");
  }

  function pushStep(next) {
    setSteps([...steps, { query: "", ...next }]);
    reset();
  }

  function goBack() {
    if (!canGoBack) {
      close();
      return;
    }
    setSteps(steps.slice(0, -1));
    reset();
  }

  function handleChange(e) {
    setSteps([...steps.slice(0, -1), { ...step, query: e.target.value }]);
    reset();
  }

  // Runs a request with the switcher open, so that a failure can be put right
  // in place. Someone who closed it meanwhile hears of a failure in a toast,
  // and nothing else happens to the page they moved on to.
  async function attempt(request, onSuccess) {
    if (isBusy) return;
    setIsBusy(true);
    setError("");
    try {
      const result = await request();
      if (isMounted.current) onSuccess(result);
    } catch (e) {
      const message =
        e.url || e.message || "That didn't work. Try again in a moment.";
      if (isMounted.current) {
        setError(message);
        setIsBusy(false);
        inputRef.current?.focus();
      } else {
        toast({
          title: message,
          status: "error",
          duration: 9000,
          isClosable: true,
        });
      }
    }
  }

  async function saveTo(url, folder) {
    const { isUnfiled } = await saveLink({ url, folderId: folder?.id });
    toast({
      title: isUnfiled
        ? `Link saved, but it couldn't be put in ${folder.name}`
        : folder
        ? `Link saved to ${folder.name}`
        : "Link saved",
      status: isUnfiled ? "warning" : "success",
      duration: 9000,
      isClosable: true,
    });
  }

  // A move reports how it went in a toast, so there is nothing to wait for.
  const handleMove = suppressMutationErrors((folder) => {
    close();
    return updateLink({
      folderId: folder ? folder.id : "root",
      toast: folder ? `Link moved to ${folder.name}` : "Link removed from folder",
    });
  });

  function handleSave(url, folder) {
    attempt(
      () => saveTo(url, folder),
      () => close()
    );
  }

  function handlePickFolder(folder) {
    if (step.link) {
      handleMove(folder);
    } else {
      handleSave(step.url, folder);
    }
  }

  function handleCreateAndPickFolder(name) {
    attempt(
      async () => {
        const folder = await makeFolder(name);
        if (!step.link) await saveTo(step.url, folder);
        return folder;
      },
      (folder) => (step.link ? handleMove(folder) : close())
    );
  }

  // The API answers with the whole tree, so the new folder is the one that
  // wasn't there before.
  async function makeFolder(name) {
    const { user } = await createFolder({ name });
    const known = new Set(items.folders.map((f) => f.id));
    return flattenTree(user.folderTree).find((f) => !known.has(f.id));
  }

  function makeSaveItems(url) {
    const { currentFolder } = items;
    return [
      {
        id: "save",
        icon: <AddIcon />,
        label: "Save link",
        detail: "No folder",
        verb: "Choose",
        run: () => handleSave(url),
      },
      currentFolder && {
        id: "save-current",
        icon: <FolderIcon />,
        label: `Save to ${currentFolder.name}`,
        detail: "The folder you're in",
        verb: "Choose",
        run: () => handleSave(url, currentFolder),
      },
      {
        id: "save-folder",
        icon: <FolderIcon />,
        label: "Save to a folder…",
        verb: "Choose",
        run: () => pushStep({ name: STEP_PICK_FOLDER, url }),
      },
    ].filter(Boolean);
  }

  function makeRootGroups() {
    if (query === "") {
      const { linkActions, recents, actions } = items;
      return [
        { title: "This link", items: linkActions },
        {
          title: "Recent",
          items: recents.slice(
            0,
            linkActions.length > 0 ? MAX_RECENTS_ON_LINK : MAX_RECENTS
          ),
        },
        { title: "Actions", items: actions },
      ];
    }

    if (isAddress) {
      return [
        { title: "Add link", items: makeSaveItems(address) },
        {
          title: "Search",
          items: items
            .makeSearchItems(query, "Search all links for this address")
            .slice(0, 1),
        },
      ];
    }

    const matches = [
      ["Folders", items.folderItems, MAX_FOLDERS],
      ["Tags", items.tagItems, MAX_TAGS],
      [
        "Actions",
        [...items.linkActions, ...items.actions, ...items.typedActions],
        MAX_ACTIONS,
      ],
    ]
      .map(([groupTitle, candidates, limit]) => ({
        title: groupTitle,
        ranked: rankItems(candidates, query, limit),
      }))
      .filter(({ ranked }) => ranked.length > 0)
      // The group with the best match leads.
      .sort((a, b) => b.ranked[0].score - a.ranked[0].score)
      .map(({ title: groupTitle, ranked }) => ({
        title: groupTitle,
        items: ranked.map((match) => match.item),
      }));

    const links = canFindLinks ? suggestions.data || [] : [];
    const isEmpty =
      matches.length === 0 && links.length === 0 && !areLinksLoading;

    return [
      ...matches,
      {
        title: "Links",
        isLoading: areLinksLoading,
        items: areLinksLoading ? [] : links.map(items.makeLinkItem),
        hint:
          suggestions.isError && canFindLinks
            ? "Links couldn't be loaded just now."
            : undefined,
      },
      { title: "Add link", items: address ? makeSaveItems(address) : [] },
      {
        title: "Search",
        isEmpty: isEmpty && !suggestions.isError,
        items: items.makeSearchItems(query),
      },
    ];
  }

  function makeFolderGroups() {
    const currentId = step.link?.folderId;
    const noFolderItem = {
      id: "no-folder",
      icon: <LinkIcon />,
      label: "No folder",
      detail: currentId === "root" ? "Current" : undefined,
      verb: "Choose",
      run: () => (currentId === "root" ? close() : handlePickFolder()),
    };
    const folderItems = items.folders.map((folder, i) => ({
      ...items.folderItems[i],
      // The full tree shows nesting by indenting, a filtered one by name.
      indent: query ? 0 : folder.parents.length,
      parents: query ? folder.parents : [],
      detail: folder.id === currentId ? "Current folder" : undefined,
      verb: "Choose",
      run: () => (folder.id === currentId ? close() : handlePickFolder(folder)),
    }));
    const choices = [noFolderItem, ...folderItems];
    if (!query) return [{ items: choices }];

    const isTaken = choices.some(
      ({ label }) => label.toLowerCase() === query.toLowerCase()
    );
    const createItem = {
      id: "create-folder",
      icon: <AddIcon />,
      label: `Create folder “${query}” and ${
        step.link ? "move it" : "save"
      } here`,
      run: () => handleCreateAndPickFolder(query),
    };
    return [
      {
        items: [
          ...rankItems(choices, query).map((match) => match.item),
          ...(isTaken ? [] : [createItem]),
        ],
      },
    ];
  }

  function makeGroups() {
    switch (step.name) {
      case STEP_NEW_LINK:
        return [
          {
            items: address ? makeSaveItems(address) : [],
            hint: query
              ? "Keep typing until this is a full web address."
              : "Paste an address, then choose where to save it.",
          },
        ];
      case STEP_NEW_FOLDER:
        return [
          {
            items: query
              ? [
                  {
                    id: "create-folder",
                    icon: <AddIcon />,
                    label: `Create folder “${query}”`,
                    run: () =>
                      attempt(
                        () => makeFolder(query),
                        (folder) => items.goToFolder(folder.id)
                      ),
                  },
                ]
              : [],
            hint: "Type a name for the folder.",
          },
        ];
      case STEP_PICK_FOLDER:
        return makeFolderGroups();
      default:
        return makeRootGroups();
    }
  }

  const groups = makeGroups().filter(
    (g) => g.items.length > 0 || g.isLoading || g.hint
  );
  const options = groups.flatMap((g) => g.items);
  const selectedIndex = Math.max(
    0,
    options.findIndex((item) => item.id === selectedId)
  );
  const selected = options[selectedIndex];

  useEffect(() => {
    if (selectedIndex === 0) {
      // Show the group's title too.
      listRef.current.scrollTop = 0;
    } else {
      document
        .getElementById(optionId(selectedIndex))
        ?.scrollIntoView({ block: "nearest" });
    }
  }, [selectedIndex, selected?.id]);

  function moveSelection(by) {
    if (options.length === 0) return;
    const next = (selectedIndex + by + options.length) % options.length;
    setSelectedId(options[next].id);
  }

  function handleInputKeyDown(e) {
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      moveSelection(e.key === "ArrowDown" ? 1 : -1);
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (!selected || isBusy || e.repeat) return;
      if (selected.openOriginal && hasShortcutModifier(e)) {
        selected.openOriginal();
      } else {
        selected.run();
      }
    } else if (
      e.key === "Backspace" &&
      step.query === "" &&
      canGoBack &&
      !e.repeat
    ) {
      e.preventDefault();
      goBack();
    }
  }

  // The pages underneath listen for keys on the document. Nothing typed here
  // is meant for them, except the shortcut that closes the switcher.
  function handleKeyDown(e) {
    if (isQuickSwitcherShortcut(e)) return;
    e.stopPropagation();
    if (e.nativeEvent.isComposing) return;
    if (e.key === "Escape") {
      e.preventDefault();
      goBack();
    } else if (e.target === inputRef.current) {
      handleInputKeyDown(e);
    }
  }

  function describeState() {
    if (isBusy) return "Working";
    if (areLinksLoading) return "Looking through your links";
    if (query === "") return "";
    return `${options.length} ${options.length === 1 ? "result" : "results"}`;
  }

  const subject = step.link ? step.link.title || step.link.url : step.url;
  let nextIndex = 0;

  return (
    <Flex direction="column" minHeight={0} onKeyDown={handleKeyDown}>
      <Flex
        align="center"
        height="3.5rem"
        flexShrink={0}
        paddingX={4}
        columnGap={3}
        borderBottomWidth="thin"
        borderColor="gray.100"
      >
        {isRoot ? (
          <Search2Icon boxSize="4" color="gray.600" aria-hidden="true" />
        ) : (
          <Flex align="center" marginLeft={canGoBack ? -2 : 0} columnGap={1}>
            {canGoBack && (
              <IconButton
                size="sm"
                variant="ghost"
                colorScheme="gray"
                icon={<ArrowBackIcon boxSize="4" />}
                aria-label="Back"
                onClick={() => {
                  goBack();
                  inputRef.current?.focus();
                }}
              />
            )}
            <Text fontSize="sm" fontWeight="semibold" whiteSpace="nowrap">
              {step.link ? "Move to" : title}
            </Text>
          </Flex>
        )}
        <Input
          ref={inputRef}
          variant="unstyled"
          flex="1"
          height="100%"
          fontSize="md"
          value={step.query}
          onChange={handleChange}
          readOnly={isBusy}
          placeholder={
            isRoot && isCompact ? "Folder, tag, link or action" : placeholder
          }
          _placeholder={{ color: "gray.600" }}
          role="combobox"
          aria-label={title ? `${title}: ${placeholder}` : placeholder}
          aria-autocomplete="list"
          aria-expanded={options.length > 0}
          aria-controls={LIST_ID}
          aria-activedescendant={selected && optionId(selectedIndex)}
          aria-invalid={error !== ""}
          aria-describedby={error ? ERROR_ID : undefined}
          autoComplete="off"
          autoCapitalize="none"
          autoCorrect="off"
          spellCheck={false}
        />
        {isBusy && <Spinner size="sm" color="link" emptyColor="brand.100" />}
        {isCompact && (
          <Button
            size="sm"
            variant="ghost"
            colorScheme="gray"
            marginRight={-2}
            onClick={() => close()}
          >
            Cancel
          </Button>
        )}
      </Flex>

      {subject && (
        <Text
          paddingX={4}
          paddingTop={3}
          fontSize="sm"
          color="gray.600"
          flexShrink={0}
          isTruncated
          title={subject}
        >
          {subject}
        </Text>
      )}
      {error && (
        <Text
          id={ERROR_ID}
          role="alert"
          paddingX={4}
          paddingTop={3}
          fontSize="sm"
          color="danger"
        >
          {error}
        </Text>
      )}

      <Box
        ref={listRef}
        id={LIST_ID}
        role="listbox"
        aria-label="Results"
        padding={2}
        // On a phone the on-screen keyboard covers the end of the list, so
        // leave room to scroll the last rows above it.
        paddingBottom={isCompact ? "45vh" : 2}
        maxHeight={isCompact ? "calc(100vh - 3.5rem)" : "min(25rem, 56vh)"}
        overflowY="auto"
        opacity={isBusy ? 0.55 : 1}
      >
        {groups.map((group, i) => (
          <Box
            key={group.title || step.name}
            role="group"
            aria-label={group.title}
            marginBottom={i < groups.length - 1 ? 2 : 0}
          >
            {group.isEmpty && (
              <Box paddingX={2} paddingTop={3} paddingBottom={4} fontSize="sm">
                <Text color="gray.800">Nothing matches “{query}”.</Text>
                <Text color="gray.600">
                  Check the spelling or try fewer words.
                </Text>
              </Box>
            )}
            {group.title && (
              <Text
                aria-hidden="true"
                paddingX={2}
                paddingY={1}
                fontSize="xs"
                fontWeight="semibold"
                color="gray.600"
              >
                {group.title}
              </Text>
            )}
            {group.isLoading && <LoadingRows isCompact={isCompact} />}
            {group.items.length === 0 && !group.isLoading && group.hint && (
              <Text padding={2} fontSize="sm" color="gray.600">
                {group.hint}
              </Text>
            )}
            {group.items.map((item) => {
              const index = nextIndex++;
              return (
                <QuickSwitcherRow
                  key={item.id}
                  id={optionId(index)}
                  item={item}
                  isSelected={index === selectedIndex}
                  isCompact={isCompact}
                  keys={isRoot && hasSingleKeys ? keysFor(item.id) : undefined}
                  onSelect={() => setSelectedId(item.id)}
                />
              );
            })}
          </Box>
        ))}
      </Box>

      {!isCompact && (
        <KeyLegend selected={selected} canGoBack={canGoBack} isBusy={isBusy} />
      )}
      <VisuallyHidden role="status" aria-live="polite">
        {describeState()}
      </VisuallyHidden>
    </Flex>
  );
}

function LoadingRows({ isCompact }) {
  return (
    <Box aria-hidden="true">
      {["70%", "54%", "62%"].map((width) => (
        <Flex
          key={width}
          align="center"
          height={isCompact ? "2.75rem" : "2.25rem"}
          paddingX={2}
          columnGap={3}
        >
          <Skeleton boxSize="1rem" borderRadius="sm" />
          <Skeleton height="0.625rem" width={width} borderRadius="sm" />
        </Flex>
      ))}
    </Box>
  );
}

function KeyLegend({ selected, canGoBack, isBusy }) {
  const enterDoes = selected?.openOriginal
    ? "Open in Linksort"
    : selected?.verb || "Select";

  return (
    <Flex
      aria-hidden="true"
      align="center"
      height="2.5rem"
      flexShrink={0}
      paddingX={4}
      columnGap={5}
      borderTopWidth="thin"
      borderColor="gray.100"
      fontSize="xs"
      color="gray.600"
    >
      <LegendEntry keys={["↑", "↓"]}>Move</LegendEntry>
      <LegendEntry keys={["↵"]}>{isBusy ? "Working…" : enterDoes}</LegendEntry>
      {selected?.openOriginal && (
        <LegendEntry keys={[MOD, "↵"]}>Open original</LegendEntry>
      )}
      <LegendEntry keys={["Esc"]} marginLeft="auto">
        {canGoBack ? "Back" : "Close"}
      </LegendEntry>
    </Flex>
  );
}

function LegendEntry({ keys, children, ...rest }) {
  return (
    <Flex align="center" columnGap={1.5} {...rest}>
      <KeyHint keys={keys} />
      {children}
    </Flex>
  );
}
