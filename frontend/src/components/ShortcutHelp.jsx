import React from "react";
import {
  Box,
  Flex,
  Heading,
  Modal,
  ModalCloseButton,
  ModalContent,
  ModalHeader,
  ModalOverlay,
  Switch,
  Text,
  VisuallyHidden,
} from "@chakra-ui/react";

import { useQuickSwitcher } from "../hooks/quickSwitcher";
import { isApplePlatform, MOD } from "../utils/keyboard";
import { SHORTCUT_GROUPS } from "../utils/shortcuts";
import KeyHint from "./KeyHint";

const SWITCH_ID = "single-key-shortcuts";
const SWITCH_HELP_ID = "single-key-shortcuts-help";

function spell(keys) {
  if (keys[0] === MOD) {
    return `${isApplePlatform() ? "Command" : "Control"}+${keys[1]}`;
  }
  return keys
    .map((key) => ({ "/": "Slash", "?": "Question mark" })[key] || key)
    .join(" then ");
}

function ShortcutGroup({ title, shortcuts, hasSingleKeys }) {
  return (
    <Box as="section" marginBottom={6}>
      <Heading as="h3" fontSize="sm" fontWeight="semibold" marginBottom={2}>
        {title}
      </Heading>
      <Box as="dl">
        {shortcuts.map(({ id, label, keys }) => {
          const isOn = hasSingleKeys || keys[0] === MOD;
          return (
            <Flex
              key={id}
              justify="space-between"
              align="center"
              minHeight="2rem"
              columnGap={4}
              fontSize="sm"
            >
              <Text as="dt" color={isOn ? "gray.800" : "gray.600"}>
                {label}
              </Text>
              <Box as="dd" flexShrink={0}>
                {isOn ? (
                  <>
                    <VisuallyHidden>{spell(keys)}</VisuallyHidden>
                    <KeyHint keys={keys} isSequence={keys[0] !== MOD} />
                  </>
                ) : (
                  <Text as="span" fontSize="xs" color="gray.600">
                    Off
                  </Text>
                )}
              </Box>
            </Flex>
          );
        })}
      </Box>
    </Box>
  );
}

/** The "?" sheet: every shortcut, and the switch for the single-key ones. */
export default function ShortcutHelp() {
  const { isHelpOpen, closeHelp, hasSingleKeys, setHasSingleKeys } =
    useQuickSwitcher();

  return (
    <Modal
      isOpen={isHelpOpen}
      onClose={closeHelp}
      size="2xl"
      scrollBehavior="inside"
    >
      <ModalOverlay />
      <ModalContent marginX={4} borderWidth="thin" borderColor="gray.200">
        <ModalHeader
          as="h2"
          fontSize="lg"
          letterSpacing="-0.01em"
          paddingX={6}
          paddingTop={5}
          paddingBottom={4}
        >
          Keyboard shortcuts
        </ModalHeader>
        <ModalCloseButton top={4} right={4} />
        <Box paddingX={6} overflowY="auto">
          {SHORTCUT_GROUPS.map((group) => (
            <ShortcutGroup
              key={group.title}
              {...group}
              hasSingleKeys={hasSingleKeys}
            />
          ))}
          <Text paddingBottom={4} fontSize="sm" color="gray.600">
            Shortcuts wait while you are typing in a field.
          </Text>
        </Box>
        <Flex
          as="label"
          htmlFor={SWITCH_ID}
          align="center"
          justify="space-between"
          columnGap={4}
          paddingX={6}
          paddingY={4}
          borderTopWidth="thin"
          borderColor="gray.100"
          cursor="pointer"
        >
          <Box fontSize="sm">
            <Text fontWeight="semibold">Single-key shortcuts</Text>
            <Text id={SWITCH_HELP_ID} color="gray.600">
              Turn off if you use voice control or press keys by accident. The
              quick switcher still opens.
            </Text>
          </Box>
          <Switch
            id={SWITCH_ID}
            colorScheme="brand"
            aria-label="Single-key shortcuts"
            aria-describedby={SWITCH_HELP_ID}
            isChecked={hasSingleKeys}
            onChange={(e) => setHasSingleKeys(e.target.checked)}
          />
        </Flex>
      </ModalContent>
    </Modal>
  );
}
