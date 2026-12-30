import React from "react";
import { Flex, Text } from "@chakra-ui/react";
import { AddIcon } from "@chakra-ui/icons";

import { hasShortcutModifier } from "../utils/keyboard";
import KeyHint from "./KeyHint";
import LinkItemFavicon from "./LinkItemFavicon";

function describe({ label, parents = [], kind, detail }) {
  return [label, parents.length > 0 && `in ${parents.join(", ")}`, kind, detail]
    .filter(Boolean)
    .join(", ");
}

function RowIcon({ icon, favicon }) {
  if (favicon !== undefined) {
    return (
      <LinkItemFavicon
        favicon={favicon}
        width="1rem"
        height="1rem"
        marginRight={0}
      />
    );
  }
  // The plus sign fills its box, unlike the other icons.
  const isPlus = icon.type === AddIcon;
  return React.cloneElement(icon, {
    boxSize: isPlus ? "3" : "3.5",
    marginX: isPlus ? "2px" : "1px",
    color: "gray.600",
    flexShrink: 0,
    "aria-hidden": true,
  });
}

export default function QuickSwitcherRow({
  item,
  id,
  isSelected,
  isCompact,
  keys,
  onSelect,
}) {
  const { label, parents = [], detail, indent = 0, run, openOriginal } = item;
  const isLink = openOriginal !== undefined;

  return (
    <Flex
      id={id}
      role="option"
      aria-selected={isSelected}
      aria-label={describe(item)}
      align="center"
      minHeight={isCompact ? "2.75rem" : "2.25rem"}
      paddingRight={2}
      paddingLeft={2 + indent * 6}
      columnGap={3}
      borderRadius="md"
      bg={isSelected ? "gray.100" : "transparent"}
      cursor="pointer"
      fontSize="sm"
      color="gray.800"
      onMouseMove={isSelected ? undefined : onSelect}
      // Keep focus in the field.
      onMouseDown={(e) => e.preventDefault()}
      onClick={(e) => (isLink && hasShortcutModifier(e) ? openOriginal() : run())}
    >
      <RowIcon {...item} />
      <Flex flex="1" minWidth={0} align="baseline" columnGap={2}>
        <Text as="span" isTruncated title={label}>
          {parents.length > 0 && (
            <Text as="span" color="gray.600">
              {parents.join(" / ")} /{" "}
            </Text>
          )}
          {label}
        </Text>
        {isLink && !isCompact && (
          <Text
            as="span"
            color="gray.600"
            isTruncated
            flexShrink={0}
            maxWidth="12rem"
          >
            {detail}
          </Text>
        )}
      </Flex>
      {!isLink && detail && (
        <Text as="span" fontSize="xs" color="gray.600" flexShrink={0}>
          {detail}
        </Text>
      )}
      {!isCompact && (isSelected || keys) && (
        <KeyHint keys={isSelected ? ["↵"] : keys} isSequence />
      )}
    </Flex>
  );
}
