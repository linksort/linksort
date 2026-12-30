import React from "react";
import { Flex, Kbd, Text } from "@chakra-ui/react";

import { isApplePlatform, MOD } from "../utils/keyboard";

/**
 * Small key caps, with "then" between the keys of a sequence, next to what they do. Decorative: the control they belong to
 * carries `aria-keyshortcuts` where it has a shortcut.
 */
export default function KeyHint({ keys, isSequence, ...rest }) {
  return (
    <Flex
      as="span"
      align="center"
      columnGap={1}
      flexShrink={0}
      aria-hidden="true"
      {...rest}
    >
      {keys.map((key, i) => (
        <React.Fragment key={i}>
          {i > 0 && isSequence && (
            <Text as="span" fontSize="xs" color="gray.600">
              then
            </Text>
          )}
          <Kbd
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
        </React.Fragment>
      ))}
    </Flex>
  );
}
