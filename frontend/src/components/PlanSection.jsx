import React, { useEffect, useState } from "react";
import { useLocation, useHistory } from "react-router-dom";
import { useQueryClient } from "react-query";
import queryString from "query-string";
import {
  Box,
  Button,
  CloseButton,
  Flex,
  Heading,
  HStack,
  Spinner,
  Text,
  VStack,
  Wrap,
  WrapItem,
} from "@chakra-ui/react";
import { ExternalLinkIcon } from "@chakra-ui/icons";

import { useUser } from "../hooks/auth";
import { useOpenBillingPortal, useStartCheckout } from "../hooks/billing";
import { PLUS_PURCHASE_EVENT, trackEvent } from "../utils/analytics";
import {
  APPLE_SUBSCRIPTIONS_URL,
  formatBillingDate,
  formatPrice,
  getAppStoreBilling,
  getTrialEnd,
  hasAppStorePlus,
  hasFeature,
  isBillingEnabled,
  PLUS_PLAN_NAME,
} from "../utils/billing";

// Polling delays after returning from checkout (?billing=success).
// Starts immediately and backs off over ~60 seconds before asking the user to refresh.
export const BILLING_POLL_DELAYS_MS = [
  0,
  1500,
  2000,
  3000,
  4000,
  5000,
  6000,
  8000,
  10000,
  10000,
  10500,
];

function StatusBadge({ children, isError = false }) {
  return (
    <Box
      as="span"
      display="inline-block"
      px={2}
      py={0.5}
      borderRadius="md"
      fontSize="xs"
      fontWeight="semibold"
      bg={isError ? "red.50" : "gray.100"}
      color={isError ? "danger" : "gray.800"}
      whiteSpace="nowrap"
    >
      {children}
    </Box>
  );
}

export default function PlanSection({
  pollDelaysMs = BILLING_POLL_DELAYS_MS,
}) {
  const user = useUser();
  const location = useLocation();
  const history = useHistory();
  const queryClient = useQueryClient();
  const checkoutMutation = useStartCheckout();
  const portalMutation = useOpenBillingPortal();

  const billingParam = queryString.parse(location.search).billing;
  const [dismissedNotice, setDismissedNotice] = useState(false);
  const [pollAttempts, setPollAttempts] = useState(0);
  const [isPurchaseConfirmed, setIsPurchaseConfirmed] = useState(false);

  const billing = user?.billing || {};
  const status = billing.status || "none";
  const appStore = getAppStoreBilling(user);
  const appStoreStatus = appStore?.status || null;
  const hasApplePlus = hasAppStorePlus(user);
  const isAppStoreGracePeriod = appStoreStatus === "grace_period";
  const isAppStoreBillingRetry = appStoreStatus === "billing_retry";
  const isAppStoreExpired = appStoreStatus === "expired";
  const isAppStoreRevoked = appStoreStatus === "revoked";
  const hasOngoingAppStore =
    hasApplePlus || isAppStoreBillingRetry || Boolean(appStore?.autoRenew);
  const isGrandfathered = status === "grandfathered";
  const isActive = status === "active" || status === "trialing";
  const isCanceling = isActive && Boolean(billing.cancelAtPeriodEnd);
  const isPastDue = status === "past_due";
  const isConfirmedPlus = isGrandfathered || isActive || hasApplePlus;
  const hasAiAccess =
    hasFeature(user, "assistant") ||
    hasFeature(user, "autoTags") ||
    hasFeature(user, "summaries");
  const canManage =
    billing.canManage !== undefined
      ? Boolean(billing.canManage)
      : !isGrandfathered && (isActive || isPastDue);

  useEffect(() => {
    setDismissedNotice(false);
    setPollAttempts(0);
  }, [billingParam]);

  function clearBillingParam() {
    const parsed = queryString.parse(location.search);
    if (parsed.billing) {
      delete parsed.billing;
      const nextSearch = queryString.stringify(parsed);
      history.replace({
        pathname: location.pathname,
        search: nextSearch ? `?${nextSearch}` : "",
      });
    }
  }

  // Arriving from sign-up or sign-in with the paid plan already chosen.
  useEffect(() => {
    if (billingParam !== "start") {
      return;
    }
    // Clear it first, so Back from the payment page doesn't start checkout again.
    clearBillingParam();
    if (
      isBillingEnabled(user) &&
      !isConfirmedPlus &&
      !canManage &&
      !isAppStoreBillingRetry
    ) {
      checkoutMutation.mutate();
    }
    // Only the parameter starts checkout, not later changes to the plan.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [billingParam]);

  // Clearing the parameter counts each purchase once: a refresh or going back
  // to this page finds nothing to report.
  useEffect(() => {
    if (billingParam === "success" && isActive) {
      trackEvent(PLUS_PURCHASE_EVENT);
      setIsPurchaseConfirmed(true);
      clearBillingParam();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [billingParam, isActive]);

  const isSuccessReturn =
    (billingParam === "success" || isPurchaseConfirmed) && !dismissedNotice;
  const isCanceledReturn = billingParam === "canceled" && !dismissedNotice;
  const isConfirmingSuccess = isSuccessReturn && !isConfirmedPlus;
  const isPolling = isConfirmingSuccess && pollAttempts < pollDelaysMs.length;
  const pollTimedOut =
    isConfirmingSuccess && pollAttempts >= pollDelaysMs.length;

  useEffect(() => {
    if (!isConfirmingSuccess) {
      return undefined;
    }
    if (pollAttempts >= pollDelaysMs.length) {
      return undefined;
    }

    const delay = pollDelaysMs[pollAttempts];
    const timer = setTimeout(() => {
      queryClient.invalidateQueries("user");
      setPollAttempts((n) => n + 1);
    }, delay);

    return () => clearTimeout(timer);
  }, [isConfirmingSuccess, pollAttempts, pollDelaysMs, queryClient]);

  if (!isBillingEnabled(user)) {
    return null;
  }

  const priceText = formatPrice(billing.price);
  const periodEndText = formatBillingDate(billing.currentPeriodEnd);
  const appStoreExpiresText = formatBillingDate(appStore?.expiresAt);

  function getAppStoreBadge() {
    if (isAppStoreGracePeriod || isAppStoreBillingRetry) {
      return { label: "Payment issue", isError: true };
    }
    if (appStoreStatus === "active" && !appStore?.autoRenew) {
      return { label: "Cancels soon", isError: false };
    }
    return { label: "Active", isError: false };
  }

  function renderAppStoreManageButton(colorScheme) {
    return (
      <Box>
        <Button
          as="a"
          href={APPLE_SUBSCRIPTIONS_URL}
          target="_blank"
          rel="noopener noreferrer"
          size="sm"
          colorScheme={colorScheme}
          rightIcon={<ExternalLinkIcon />}
        >
          Manage in the App Store
        </Button>
      </Box>
    );
  }

  function renderAdditionalAppStoreSection(primaryKind) {
    const badge = getAppStoreBadge();
    const dateLine =
      isAppStoreGracePeriod || isAppStoreBillingRetry
        ? "Apple couldn't process your last payment."
        : appStore?.autoRenew
        ? appStoreExpiresText
          ? `Renews on ${appStoreExpiresText}.`
          : "Set to renew automatically."
        : appStoreExpiresText
        ? `Ends on ${appStoreExpiresText}.`
        : "Set to end at the close of the current period.";

    const contextLine =
      primaryKind === "stripe"
        ? "This account also has an App Store subscription. Manage or cancel it in Apple's subscription settings so you aren't billed twice."
        : "You also have an App Store subscription on file. You can cancel it in Apple's subscription settings.";

    return (
      <Box
        pt={3}
        borderTop="1px solid"
        borderTopColor="gray.200"
        data-testid="app-store-secondary-section"
      >
        <VStack align="left" spacing={2}>
          <Wrap spacing={2} align="center">
            <WrapItem>
              <Text fontSize="sm" fontWeight="semibold" color="gray.900">
                App Store subscription
              </Text>
            </WrapItem>
            <WrapItem>
              <StatusBadge isError={badge.isError}>{badge.label}</StatusBadge>
            </WrapItem>
            {appStore?.sandbox && (
              <WrapItem>
                <StatusBadge>Sandbox</StatusBadge>
              </WrapItem>
            )}
          </Wrap>
          <Text fontSize="sm" color="gray.700">
            {dateLine} {contextLine}
          </Text>
          {renderAppStoreManageButton()}
        </VStack>
      </Box>
    );
  }

  function handleDismissNotice() {
    setDismissedNotice(true);
    clearBillingParam();
  }

  function renderReturnNotice() {
    if (isCanceledReturn) {
      return (
        <Flex
          align="flex-start"
          justify="space-between"
          gap={3}
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={4}
          py={3}
          role="status"
          data-testid="billing-return-notice"
        >
          <Text fontSize="sm" color="gray.800">
            Checkout was canceled. Your plan hasn't changed.
          </Text>
          <CloseButton
            size="sm"
            onClick={handleDismissNotice}
            aria-label="Dismiss notice"
          />
        </Flex>
      );
    }

    if (isSuccessReturn) {
      return (
        <Flex
          align="flex-start"
          justify="space-between"
          gap={3}
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={4}
          py={3}
          role="status"
          data-testid="billing-return-notice"
        >
          {isConfirmedPlus ? (
            <Text fontSize="sm" color="gray.800">
              You're on {PLUS_PLAN_NAME}. AI assistant, auto tags, and summaries
              are ready to use.
            </Text>
          ) : isPolling ? (
            <HStack spacing={2.5} align="center">
              <Spinner
                size="xs"
                thickness="2px"
                color="link"
                emptyColor="brand.100"
                flexShrink={0}
              />
              <Text fontSize="sm" color="gray.800">
                Confirming your {PLUS_PLAN_NAME} subscription…
              </Text>
            </HStack>
          ) : pollTimedOut ? (
            <VStack align="left" spacing={2}>
              <Text fontSize="sm" color="gray.800">
                We haven't received confirmation for your plan yet. Refresh the
                page or try again in a moment.
              </Text>
              <Box>
                <Button
                  size="xs"
                  onClick={() => {
                    setPollAttempts(0);
                  }}
                >
                  Refresh status
                </Button>
              </Box>
            </VStack>
          ) : null}
          <CloseButton
            size="sm"
            onClick={handleDismissNotice}
            aria-label="Dismiss notice"
          />
        </Flex>
      );
    }

    return null;
  }

  function renderPlanCard() {
    if (isGrandfathered) {
      return (
        <Box
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={5}
          py={4}
        >
          <VStack align="left" spacing={canManage ? 3 : 2}>
            <Wrap spacing={2} align="center">
              <WrapItem>
                <Text fontWeight="semibold" color="gray.900">
                  {PLUS_PLAN_NAME}
                </Text>
              </WrapItem>
              <WrapItem>
                <StatusBadge>Free for early members</StatusBadge>
              </WrapItem>
            </Wrap>
            <Text fontSize="sm" color="gray.700">
              {canManage
                ? `You signed up early, so ${PLUS_PLAN_NAME} is free for you — always. You still have a paid subscription on file that you can cancel at any time.`
                : `You signed up early, so ${PLUS_PLAN_NAME} is free for you — always. You have full access to the AI assistant, automatic link reviews, auto tags, and AI summaries.`}
            </Text>
            {canManage && (
              <Box>
                <Button
                  size="sm"
                  onClick={() => portalMutation.mutate()}
                  isLoading={portalMutation.isLoading}
                >
                  Manage subscription
                </Button>
              </Box>
            )}
            {hasOngoingAppStore && renderAdditionalAppStoreSection("grandfathered")}
          </VStack>
        </Box>
      );
    }

    if (isPastDue) {
      return (
        <Box
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={5}
          py={4}
        >
          <VStack align="left" spacing={3}>
            <Wrap spacing={2} align="center">
              <WrapItem>
                <Text fontWeight="semibold" color="gray.900">
                  {PLUS_PLAN_NAME}
                </Text>
              </WrapItem>
              <WrapItem>
                <StatusBadge isError>Past due</StatusBadge>
              </WrapItem>
              {priceText && (
                <WrapItem>
                  <Text fontSize="sm" color="gray.600">
                    {priceText}
                  </Text>
                </WrapItem>
              )}
            </Wrap>
            <Text fontSize="sm" color="gray.700">
              {hasAiAccess
                ? "Your last payment didn't go through. Update your payment method to keep AI features active."
                : "Your last payment didn't go through. Update your payment method to restore AI features."}
            </Text>
            {canManage && (
              <Box>
                <Button
                  size="sm"
                  colorScheme="brand"
                  onClick={() => portalMutation.mutate()}
                  isLoading={portalMutation.isLoading}
                >
                  Manage subscription
                </Button>
              </Box>
            )}
            {hasOngoingAppStore && renderAdditionalAppStoreSection("stripe")}
          </VStack>
        </Box>
      );
    }

    if (isActive) {
      return (
        <Box
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={5}
          py={4}
        >
          <VStack align="left" spacing={3}>
            <Wrap spacing={2} align="center">
              <WrapItem>
                <Text fontWeight="semibold" color="gray.900">
                  {PLUS_PLAN_NAME}
                </Text>
              </WrapItem>
              <WrapItem>
                <StatusBadge>
                  {isCanceling
                    ? "Cancels soon"
                    : status === "trialing"
                    ? "Trial"
                    : "Active"}
                </StatusBadge>
              </WrapItem>
              {priceText && (
                <WrapItem>
                  <Text fontSize="sm" color="gray.600">
                    {priceText}
                  </Text>
                </WrapItem>
              )}
            </Wrap>

            {isCanceling ? (
              <Text fontSize="sm" color="gray.700">
                {periodEndText
                  ? `Cancels on ${periodEndText}. You'll keep ${PLUS_PLAN_NAME} features until then, and your saved links, notes, and existing tags stay yours.`
                  : `Your subscription is set to cancel at the end of the current billing period. Your saved links, notes, and existing tags stay yours.`}
              </Text>
            ) : (
              <Text fontSize="sm" color="gray.700">
                {periodEndText
                  ? `Renews on ${periodEndText}. Includes the AI assistant, automatic link reviews, auto tags, and AI summaries.`
                  : "Includes the AI assistant, automatic link reviews, auto tags, and AI summaries."}
              </Text>
            )}

            {canManage && (
              <Box>
                <Button
                  size="sm"
                  onClick={() => portalMutation.mutate()}
                  isLoading={portalMutation.isLoading}
                >
                  Manage subscription
                </Button>
              </Box>
            )}
            {hasOngoingAppStore && renderAdditionalAppStoreSection("stripe")}
          </VStack>
        </Box>
      );
    }

    if (hasApplePlus || isAppStoreBillingRetry) {
      const badge = getAppStoreBadge();
      let description;

      if (isAppStoreGracePeriod) {
        // No date: expiresAt is the end of the last paid period, already past.
        description = `Billed through the App Store. Apple couldn't process your last payment, and your ${PLUS_PLAN_NAME} access continues while Apple retries. Update your payment method in Apple's subscription settings.`;
      } else if (isAppStoreBillingRetry) {
        description = `Billed through the App Store. Apple couldn't process your last payment, so AI features are paused while Apple retries. Update your payment method in Apple's subscription settings to restore ${PLUS_PLAN_NAME}.`;
      } else if (appStore?.autoRenew) {
        description = appStoreExpiresText
          ? `Billed through the App Store. Renews on ${appStoreExpiresText}. Includes the AI assistant, automatic link reviews, auto tags, and AI summaries.`
          : "Billed through the App Store. Includes the AI assistant, automatic link reviews, auto tags, and AI summaries.";
      } else {
        description = appStoreExpiresText
          ? `Billed through the App Store. Ends on ${appStoreExpiresText}. You'll keep ${PLUS_PLAN_NAME} features until then, and your saved links, notes, and existing tags stay yours.`
          : `Billed through the App Store. Your subscription won't renew at the end of the current period. Your saved links, notes, and existing tags stay yours.`;
      }

      return (
        <Box
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={5}
          py={4}
        >
          <VStack align="left" spacing={3}>
            <Wrap spacing={2} align="center">
              <WrapItem>
                <Text fontWeight="semibold" color="gray.900">
                  {PLUS_PLAN_NAME}
                </Text>
              </WrapItem>
              <WrapItem>
                <StatusBadge isError={badge.isError}>{badge.label}</StatusBadge>
              </WrapItem>
              {appStore?.sandbox && (
                <WrapItem>
                  <StatusBadge>Sandbox</StatusBadge>
                </WrapItem>
              )}
            </Wrap>

            <Text fontSize="sm" color="gray.700">
              {description}
            </Text>

            {renderAppStoreManageButton(
              isAppStoreGracePeriod || isAppStoreBillingRetry
                ? "brand"
                : undefined
            )}
          </VStack>
        </Box>
      );
    }

    const trialEnd = getTrialEnd(user);
    if (trialEnd) {
      return (
        <Box
          bg="gray.50"
          border="1px solid"
          borderColor="gray.200"
          borderRadius="lg"
          px={5}
          py={4}
        >
          <VStack align="left" spacing={3}>
            <Wrap spacing={2} align="center">
              <WrapItem>
                <Text fontWeight="semibold" color="gray.900">
                  {PLUS_PLAN_NAME}
                </Text>
              </WrapItem>
              <WrapItem>
                <StatusBadge>Trial</StatusBadge>
              </WrapItem>
              {priceText && (
                <WrapItem>
                  <Text fontSize="sm" color="gray.600">
                    {priceText}
                  </Text>
                </WrapItem>
              )}
            </Wrap>
            <Text fontSize="sm" color="gray.700">
              Your free trial ends on {formatBillingDate(trialEnd)}. It includes
              the AI assistant, automatic link reviews, auto tags, and AI
              summaries. Your links, notes, and existing tags stay when it ends.
            </Text>
            {!isConfirmingSuccess && (
              <Box>
                <Button
                  size="sm"
                  colorScheme="brand"
                  onClick={() => checkoutMutation.mutate()}
                  isLoading={checkoutMutation.isLoading}
                >
                  Get {PLUS_PLAN_NAME}
                </Button>
              </Box>
            )}
          </VStack>
        </Box>
      );
    }

    // Free plan (status === "none" or "canceled", including expired/revoked App Store)
    const freeBadgeLabel = isAppStoreExpired
      ? "Expired"
      : isAppStoreRevoked
      ? "Refunded"
      : status === "canceled"
      ? "Canceled"
      : "Current plan";

    return (
      <Box
        bg="gray.50"
        border="1px solid"
        borderColor="gray.200"
        borderRadius="lg"
        px={5}
        py={4}
      >
        <VStack align="left" spacing={3}>
          <Wrap spacing={2} align="center">
            <WrapItem>
              <Text fontWeight="semibold" color="gray.900">
                Free
              </Text>
            </WrapItem>
            <WrapItem>
              <StatusBadge>{freeBadgeLabel}</StatusBadge>
            </WrapItem>
          </Wrap>

          {isAppStoreExpired && (
            <Text fontSize="sm" color="gray.700">
              {appStoreExpiresText
                ? `Your App Store subscription ended on ${appStoreExpiresText}. Your saved links, notes, and existing tags stay yours.`
                : "Your App Store subscription has ended. Your saved links, notes, and existing tags stay yours."}
            </Text>
          )}

          {isAppStoreRevoked && (
            <Text fontSize="sm" color="gray.700">
              Your App Store subscription was refunded or canceled. Your saved
              links, notes, and existing tags stay yours.
            </Text>
          )}

          <Text fontSize="sm" color="gray.700">
            Basic link saving, folders, favorites, search, notes, highlights,
            reader view, and API/MCP access.
          </Text>

          {!isConfirmingSuccess && (
            <Box pt={2} borderTop="1px solid" borderTopColor="gray.200">
              <VStack align="left" spacing={2}>
                <HStack justify="space-between" align="baseline" wrap="wrap" spacing={2}>
                  <Text fontSize="sm" fontWeight="semibold" color="gray.900">
                    {PLUS_PLAN_NAME}
                  </Text>
                  {priceText && (
                    <Text fontSize="sm" color="gray.600">
                      {priceText}
                    </Text>
                  )}
                </HStack>
                <Text fontSize="sm" color="gray.700">
                  Adds the AI assistant, automatic link reviews, auto tags, and AI
                  summaries.
                </Text>
                <Box pt={1}>
                  <Button
                    size="sm"
                    colorScheme="brand"
                    onClick={() => checkoutMutation.mutate()}
                    isLoading={checkoutMutation.isLoading}
                  >
                    Upgrade to {PLUS_PLAN_NAME}
                  </Button>
                </Box>
              </VStack>
            </Box>
          )}
        </VStack>
      </Box>
    );
  }

  return (
    <VStack maxWidth="48ch" spacing={4} align="left" data-testid="plan-section">
      <Heading as="h2" size="md">
        Plan
      </Heading>
      {renderReturnNotice()}
      {renderPlanCard()}
    </VStack>
  );
}
