import React from "react";
import { Flex, Kbd } from "@chakra-ui/react";

import { isApplePlatform } from "../utils/keyboard";

// "mod" is drawn as the platform's own modifier.
export const MOD = "mod";

/**
 * Small key caps next to what they do. Decorative: the control they belong to
 * carries `aria-keyshortcuts` where it has a shortcut.
 */
export default function KeyHint({ keys, ...rest }) {
  return (
    <Flex
      as="span"
      align="center"
      columnGap={1}
      flexShrink={0}
      aria-hidden="true"
      {...rest}
    >
      {keys.map((key) => (
        <Kbd
          key={key}
          minWidth="1.25rem"
          height="1.375rem"
          paddingX={1}
          paddingY={0}
          fontFamily="body"
          fontSize="xs"
          fontWeight="medium"
          lineHeight="1.25rem"
          textAlign="center"
          color="gray.700"
          bg="gray.50"
          borderWidth="1px"
          borderBottomWidth="1px"
          borderColor="gray.200"
          borderRadius="md"
        >
          {key === MOD ? (isApplePlatform() ? "⌘" : "Ctrl") : key}
        </Kbd>
      ))}
    </Flex>
  );
}
