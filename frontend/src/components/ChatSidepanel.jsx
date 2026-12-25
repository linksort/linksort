import React from "react";
import {
  Box,
  VStack,
  HStack,
  Heading,
  IconButton,
  Tooltip,
  Text,
} from "@chakra-ui/react";
import { EditIcon } from "@chakra-ui/icons";

import { useChatContext } from "../hooks/chat";
import { useUser } from "../hooks/auth";
import MessageList from "./MessageList";
import MessageInput from "./MessageInput";
import UpgradePrompt from "./UpgradePrompt";
import AIDisabledNotice from "./AIDisabledNotice";
import { HEADER_HEIGHT } from "../theme/theme";
import {
  isAIConsentDeclined,
  isBillingEnabled,
  PLUS_PLAN_NAME,
} from "../utils/billing";

export default function ChatSidepanel({ isDrawer = false }) {
  const chat = useChatContext();
  const user = useUser();
  const messages = chat.activeConversation?.messages || [];
  const hasVisibleMessages = messages.some(
    (m) => m.kind !== "link_review_trigger"
  );
  const aiConsentDeclined =
    Boolean(chat.aiConsentDeclined) || isAIConsentDeclined(user);
  const canUseAssistant = chat.canUseAssistant !== false && !aiConsentDeclined;
  const showConsentPanel = aiConsentDeclined && hasVisibleMessages;
  const showUpgradePrompt =
    !aiConsentDeclined && (isBillingEnabled(user) || chat.upgradeRequired);
  const showBottomArea =
    Boolean(chat.unsentDraft) || showConsentPanel || showUpgradePrompt;

  return (
    <Box
      position="fixed"
      width={isDrawer ? "100%" : "25rem"}
      height="100dvh"
      bg="surface"
      borderLeft="1px"
      borderLeftColor="gray.100"
    >
      <VStack height="100%" spacing={0}>
        {/* Header */}
        <Box
          width="100%"
          borderBottom="1px"
          borderBottomColor="gray.100"
        >
          <HStack
            width="100%"
            px={4}
            justify="space-between"
            height={HEADER_HEIGHT}
          >
            <Box w="8" />
            <Heading as="h3" fontWeight="bold" fontSize="lg">
              Chat
            </Heading>
            <Tooltip label="New chat" openDelay={400}>
              <IconButton
                aria-label="New chat"
                icon={<EditIcon />}
                size="sm"
                variant="ghost"
                colorScheme="gray"
                onClick={chat.handleCreateConversation}
                isDisabled={!canUseAssistant || messages.length === 0 || chat.isStreaming}
              />
            </Tooltip>
          </HStack>
        </Box>

        {/* Messages Area */}
        <MessageList
          messages={messages}
          streamingResponse={chat.streamingResponse}
          isStreaming={chat.isStreaming}
          handleCreateConversation={chat.handleCreateConversation}
          onSendMessage={chat.handleSendMessage}
          canUseAssistant={canUseAssistant}
          aiConsentDeclined={aiConsentDeclined}
        />

        {/* Input Area */}
        {canUseAssistant ? (
          <MessageInput
            onSendMessage={chat.handleSendMessage}
            isLoading={chat.isLoading}
            isStreaming={chat.isStreaming}
            onAbort={chat.abortStreaming}
            initialValue={chat.unsentDraft || ""}
          />
        ) : showBottomArea ? (
          <Box width="100%">
            {chat.unsentDraft && (
              <Box
                px={4}
                pt={3}
                pb={showConsentPanel || showUpgradePrompt ? 1 : 3}
                borderTop="1px"
                borderColor="gray.100"
                bg="gray.50"
                data-testid="unsent-draft"
              >
                <Text fontSize="xs" fontWeight="medium" color="gray.600" mb={1}>
                  Your unsent message
                </Text>
                <Text
                  fontSize="xs"
                  color="gray.800"
                  bg="surface"
                  border="1px"
                  borderColor="gray.200"
                  borderRadius="md"
                  p={2}
                  whiteSpace="pre-wrap"
                  userSelect="text"
                >
                  {chat.unsentDraft}
                </Text>
              </Box>
            )}
            {showConsentPanel ? (
              <AIDisabledNotice
                variant="panel"
                title="AI is turned off"
                description="The AI assistant and automatic link reviews are turned off for this account."
              />
            ) : showUpgradePrompt ? (
              <UpgradePrompt
                variant="panel"
                title="AI Assistant"
                description={`Chat with your saved links, organize them into folders, and get automatic link reviews with ${PLUS_PLAN_NAME}.`}
              />
            ) : null}
          </Box>
        ) : null}
      </VStack>
    </Box>
  );
}
