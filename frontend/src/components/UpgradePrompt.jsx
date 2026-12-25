import React from "react";
import { Link as RouterLink } from "react-router-dom";
import { Box, Button, Heading, HStack, Text, VStack, Wrap, WrapItem } from "@chakra-ui/react";
import { ExternalLinkIcon } from "@chakra-ui/icons";

import { useUser } from "../hooks/auth";
import { useOpenBillingPortal, useStartCheckout } from "../hooks/billing";
import {
  APPLE_SUBSCRIPTIONS_URL,
  formatPrice,
  getAppStoreBilling,
  PLUS_PLAN_NAME,
} from "../utils/billing";

export default function UpgradePrompt({
  title = PLUS_PLAN_NAME,
  description,
  variant = "card",
  showPlanLink = true,
  compact = false,
}) {
  const user = useUser();
  const checkoutMutation = useStartCheckout();
  const portalMutation = useOpenBillingPortal();

  const isPastDue = user?.billing?.status === "past_due";
  const isAppStoreBillingRetry =
    !isPastDue && getAppStoreBilling(user)?.status === "billing_retry";
  const priceText = formatPrice(user?.billing?.price);

  const resolvedDescription = isPastDue
    ? `Your ${PLUS_PLAN_NAME} payment is past due. Update your billing details to restore AI features.`
    : isAppStoreBillingRetry
    ? `Your ${PLUS_PLAN_NAME} App Store payment couldn't be processed. Update your payment method in Apple's subscription settings to restore AI features.`
    : description ||
      `${PLUS_PLAN_NAME} includes the AI assistant, automatic link reviews, auto tags, and AI summaries.`;

  const containerProps =
    variant === "panel"
      ? {
          width: "100%",
          bg: "gray.50",
          borderTop: "1px solid",
          borderTopColor: "gray.100",
          px: 4,
          py: 4,
        }
      : {
          width: "100%",
          bg: "gray.50",
          border: "1px solid",
          borderColor: "gray.200",
          borderRadius: "lg",
          px: compact ? 4 : 5,
          py: compact ? 3 : 4,
        };

  return (
    <Box {...containerProps} data-testid="upgrade-prompt">
      <VStack align="left" spacing={compact ? 2 : 3}>
        <HStack justify="space-between" align="baseline" wrap="wrap" spacing={2}>
          <Heading as="h3" fontSize="sm" fontWeight="semibold" color="gray.800">
            {title}
          </Heading>
          {!isPastDue && !isAppStoreBillingRetry && priceText && (
            <Text fontSize="xs" fontWeight="medium" color="gray.600">
              {priceText}
            </Text>
          )}
        </HStack>

        <Text fontSize="sm" color="gray.700" lineHeight="1.5">
          {resolvedDescription}
        </Text>

        <Wrap spacing={2} align="center">
          <WrapItem>
            {isPastDue ? (
              <Button
                size="sm"
                colorScheme="brand"
                onClick={() => portalMutation.mutate()}
                isLoading={portalMutation.isLoading}
              >
                Manage subscription
              </Button>
            ) : isAppStoreBillingRetry ? (
              <Button
                as="a"
                href={APPLE_SUBSCRIPTIONS_URL}
                target="_blank"
                rel="noopener noreferrer"
                size="sm"
                colorScheme="brand"
                rightIcon={<ExternalLinkIcon />}
              >
                Manage in the App Store
              </Button>
            ) : (
              <Button
                size="sm"
                colorScheme="brand"
                onClick={() => checkoutMutation.mutate()}
                isLoading={checkoutMutation.isLoading}
              >
                Upgrade to {PLUS_PLAN_NAME}
              </Button>
            )}
          </WrapItem>
          {showPlanLink && (
            <WrapItem>
              <Button
                as={RouterLink}
                to="/account"
                size="sm"
                variant="ghost"
                colorScheme="gray"
              >
                Plan details
              </Button>
            </WrapItem>
          )}
        </Wrap>
      </VStack>
    </Box>
  );
}
