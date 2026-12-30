import React from "react";
import { Link as RouterLink } from "react-router-dom";
import {
  Menu,
  MenuButton,
  MenuList,
  MenuItem,
  IconButton,
  Text,
  MenuDivider,
} from "@chakra-ui/react";
import { SettingsIcon } from "@chakra-ui/icons";

import TopRightViewPicker from "./TopRightViewPicker";
import KeyHint from "./KeyHint";
import { useSignOut } from "../hooks/auth";
import { useQuickSwitcher } from "../hooks/quickSwitcher";

export default function TopRightUserMenu({ isMobile }) {
  const signOutMutation = useSignOut();
  const { openHelp, hasSingleKeys } = useQuickSwitcher();

  return (
    <Menu>
      <MenuButton
        as={IconButton}
        className={isMobile ? "js-user-menu-mobile" : "js-user-menu"}
        aria-label="Options"
        icon={<SettingsIcon />}
        variant="solid"
        colorScheme="gray"
        size="sm"
        borderLeftRadius={isMobile ? "none" : "default"}
        borderLeftColor={isMobile ? "gray.200" : "none"}
        borderLeftWidth={isMobile ? "thin" : "none"}
        _focus={{ boxShadow: "none" }}
      />
      <MenuList>
        <MenuItem
          closeOnSelect={false}
          as="div"
          _hover={{ background: "unset" }}
          _focus={{ background: "unset" }}
          justifyContent="left"
        >
          <TopRightViewPicker />
        </MenuItem>

        <MenuDivider />

        <MenuItem>
          <Text as="a" href="/blog" target="_blank" width="100%">
            Blog
          </Text>
        </MenuItem>
        <MenuItem>
          <Text as={RouterLink} to="/extensions" width="100%">
            Browser extension
          </Text>
        </MenuItem>
        {!isMobile && (
          // The menu gives focus back to its button first, so that the help
          // sheet can do the same when it closes.
          <MenuItem onClick={() => setTimeout(openHelp, 50)}>
            <Text as="span" flex="1">
              Keyboard shortcuts
            </Text>
            {hasSingleKeys && <KeyHint keys={["?"]} />}
          </MenuItem>
        )}

        <MenuDivider />

        <MenuItem>
          <Text as={RouterLink} to="/account" width="100%">
            Manage account
          </Text>
        </MenuItem>
        <MenuItem onClick={signOutMutation.mutate}>Sign out</MenuItem>
      </MenuList>
    </Menu>
  );
}
