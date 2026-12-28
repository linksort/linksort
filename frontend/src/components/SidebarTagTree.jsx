import React from "react";
import { Link as RouterLink } from "react-router-dom";
import { Link, List, ListItem, Stack, Text, VStack } from "@chakra-ui/react";

import { TagIcon } from "./CustomIcons";
import SidebarButton, { SIDEBAR_ROW_GAP } from "./SidebarButton";
import { useUser } from "../hooks/auth";
import { useFilters } from "../hooks/filters";
import {
  hasFeature,
  isAIConsentDeclined,
  isBillingEnabled,
  PLUS_PLAN_NAME,
} from "../utils/billing";

function SidebarTagItem({ tag }) {
  const { makeTagLink, tagPath } = useFilters();
  const isSelected = tag.path === tagPath;
  const isChildSelected = tagPath.startsWith(`${tag.path}/`);
  const shouldShowChildren = isSelected || isChildSelected;

  return (
    <ListItem key={tag.path}>
      <SidebarButton
        as={RouterLink}
        to={makeTagLink(tag.path)}
        variant={isSelected ? "solid" : "ghost"}
        leftIcon={<TagIcon />}
      >
        <Text as="span" overflow="hidden" textOverflow="ellipsis">
          {tag.name}
        </Text>
      </SidebarButton>
      {shouldShowChildren && tag.children?.length > 0 && (
        <List
          paddingLeft={6}
          paddingTop={SIDEBAR_ROW_GAP}
          spacing={SIDEBAR_ROW_GAP}
        >
          {tag.children.map((childTag) => (
            <SidebarTagItem key={childTag.path} tag={childTag} />
          ))}
        </List>
      )}
    </ListItem>
  );
}

export default function SidebarTagTree() {
  const user = useUser();
  const { tagTree } = user;
  const aiConsentDeclined = isAIConsentDeclined(user);
  const canAutoTag = hasFeature(user, "autoTags");

  if (tagTree.children?.length === 0) {
    if (aiConsentDeclined) {
      return (
        <VStack spacing={2} align="left">
          <Text fontSize="sm" color="gray.600">
            AI is turned off for this account, so new links aren't auto-tagged.
            You can still organize links with folders and personal tags.
          </Text>
        </VStack>
      );
    }

    if (!canAutoTag) {
      return (
        <VStack spacing={2} align="left">
          <Text fontSize="sm" color="gray.600">
            Automatic tagging is part of {PLUS_PLAN_NAME}. You can still
            organize links with folders and personal tags.
          </Text>
          {isBillingEnabled(user) && (
            <Link
              as={RouterLink}
              to="/account"
              fontSize="sm"
              color="link"
              fontWeight="medium"
            >
              View plan
            </Link>
          )}
        </VStack>
      );
    }

    return (
      <VStack spacing={2}>
        <Text fontSize="sm" color="gray.600">
          As you save links, they will be automatically organized for you here.
        </Text>
        <Text fontSize="sm" color="gray.600">
          Drag and drop folders on top of each other to nest them.
        </Text>
      </VStack>
    );
  }

  return (
    <Stack as={List} spacing={SIDEBAR_ROW_GAP}>
      {tagTree.children?.map((tag) => (
        <SidebarTagItem key={tag.path} tag={tag} />
      ))}
    </Stack>
  );
}
