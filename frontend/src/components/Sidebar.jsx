import React from "react";
import { Link as RouterLink, useRouteMatch } from "react-router-dom";
import {
  Flex,
  List,
  ListItem,
  Box,
  VisuallyHidden,
  Text,
  Stack,
} from "@chakra-ui/react";
import {
  ArrowDownIcon,
  ArrowForwardIcon,
  ArrowUpIcon,
  CopyIcon,
  EditIcon,
  StarIcon,
} from "@chakra-ui/icons";

import Logo from "./Logo";
import { HEADER_HEIGHT } from "../theme/theme";
import KeyHint from "./KeyHint";
import MouseType from "./MouseType";
import SidebarButton, { SIDEBAR_ROW_GAP } from "./SidebarButton";
import SidebarCollapsableSection from "./SidebarCollapsableSection";
import SidebarSearchInput from "./SidebarSearchInput";
import SidebarFolderTree from "./SidebarFolderTree";
import SidebarTagTree from "./SidebarTagTree";
import { useFilters } from "../hooks/filters";
import { useQuickSwitcher } from "../hooks/quickSwitcher";
import { GraphIcon, StarBorderIcon } from "./CustomIcons";
import SidebarTagCluster from "./SidebarTagCluster";
import { isApplePlatform, MOD } from "../utils/keyboard";

export default function Sidebar({
  width = "18rem",
  isMobile = false,
  onNavigate,
  onOpenSwitcher,
}) {
  const { openSwitcher, hasSingleKeys } = useQuickSwitcher();
  const {
    handleToggleSort,
    handleToggleGroup,
    makeToggleFavoritesLink,
    makeToggleAnnotationsLink,
    sortDirection,
    groupName,
    areFavoritesShowing,
    areAnnotationsShowing,
  } = useFilters();
  const isGraphPage = useRouteMatch("/graph");

  // In the mobile drawer, following any in-app link (folder, tag, Favorites,
  // logo…) should close the drawer so the results are visible. Sort/Group are
  // buttons and stay open; the folder kebab menu is a button inside a link.
  function handleLinkClick(e) {
    if (!onNavigate) return;
    const anchor = e.target.closest && e.target.closest("a[href]");
    if (
      !anchor ||
      e.target.closest("button") ||
      e.metaKey ||
      e.ctrlKey ||
      e.shiftKey ||
      e.altKey ||
      anchor.target === "_blank" ||
      anchor.origin !== window.location.origin
    ) {
      return;
    }
    onNavigate();
  }

  return (
    <Box
      onClick={handleLinkClick}
      position="fixed"
      minHeight="100vh"
      height="100%"
      width={width}
      paddingLeft={6}
      zIndex={2}
      overflowY="scroll"
      backgroundColor="gray.50"
      borderRightColor="gray.100"
      borderRightWidth="thin"
    >
      <Flex direction="column" justifyContent="space-between" minHeight="100vh">
        <Box>
          <Flex
            as="header"
            height={HEADER_HEIGHT}
            justifyContent="flex-start"
            alignItems="center"
            marginBottom={2}
          >
            <RouterLink to="/">
              <Logo />
              <VisuallyHidden>Linksort</VisuallyHidden>
            </RouterLink>
          </Flex>
          <Box as="nav">
            <List paddingRight={2}>
              <ListItem marginBottom={7}>
                <Stack
                  as={List}
                  spacing={SIDEBAR_ROW_GAP}
                  id={isMobile ? "mobile-filter-controls" : "filter-controls"}
                >
                  <ListItem>
                    <SidebarSearchInput
                      onNavigate={onNavigate}
                      enableShortcut={!isMobile && hasSingleKeys}
                    />
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={<ArrowForwardIcon />}
                      aria-haspopup="dialog"
                      aria-keyshortcuts={
                        isApplePlatform() ? "Meta+K" : "Control+K"
                      }
                      onClick={onOpenSwitcher || (() => openSwitcher())}
                    >
                      <Text as="span" flex="1" textAlign="left">
                        Quick switcher
                      </Text>
                      {!isMobile && <KeyHint keys={[MOD, "K"]} />}
                    </SidebarButton>
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={
                        sortDirection === "newest first" ? (
                          <ArrowDownIcon />
                        ) : (
                          <ArrowUpIcon />
                        )
                      }
                      onClick={handleToggleSort}
                    >
                      <Text as="span">
                        Sort by{" "}
                        <Text as="span" color="gray.600">
                          {sortDirection}
                        </Text>
                      </Text>
                    </SidebarButton>
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={<CopyIcon />}
                      onClick={handleToggleGroup}
                    >
                      <Text as="span">
                        Group by{" "}
                        <Text as="span" color="gray.600">
                          {groupName}
                        </Text>
                      </Text>
                    </SidebarButton>
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={
                        areFavoritesShowing ? <StarIcon /> : <StarBorderIcon />
                      }
                      as={RouterLink}
                      to={makeToggleFavoritesLink()}
                      variant={areFavoritesShowing ? "solid" : "ghost"}
                    >
                      Favorites
                    </SidebarButton>
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={<EditIcon />}
                      as={RouterLink}
                      to={makeToggleAnnotationsLink()}
                      variant={areAnnotationsShowing ? "solid" : "ghost"}
                    >
                      Notes &amp; highlights
                    </SidebarButton>
                  </ListItem>
                  <ListItem>
                    <SidebarButton
                      leftIcon={<GraphIcon />}
                      as={RouterLink}
                      to="/graph"
                      variant={isGraphPage ? "solid" : "ghost"}
                    >
                      Graph
                    </SidebarButton>
                  </ListItem>
                </Stack>
              </ListItem>
              <ListItem
                marginBottom={7}
                id={isMobile ? "mobile-folder-controls" : "folder-controls"}
              >
                <SidebarCollapsableSection title="Folders">
                  <SidebarFolderTree />
                </SidebarCollapsableSection>
              </ListItem>
              <ListItem
                marginBottom={7}
              >
                <SidebarCollapsableSection title="Personal Tags">
                  <SidebarTagCluster />
                </SidebarCollapsableSection>
              </ListItem>
              <ListItem
                id={isMobile ? "mobile-auto-tag-controls" : "auto-tag-controls"}
              >
                <SidebarCollapsableSection title="Auto Tags">
                  <SidebarTagTree />
                </SidebarCollapsableSection>
              </ListItem>
            </List>
          </Box>
        </Box>
        <Box paddingBottom={4} paddingTop={10}>
          <MouseType align="left" color="gray.600" fontSize="xs" />
        </Box>
      </Flex>
    </Box>
  );
}
