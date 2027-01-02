import React from "react";
import { Button, CloseButton, Flex, Text } from "@chakra-ui/react";
import {
  differenceInCalendarDays,
  differenceInHours,
  parseISO,
} from "date-fns";

import { useUser } from "../hooks/auth";
import { useStartCheckout } from "../hooks/billing";
import { useLocalStorage } from "../hooks/localStorage";
import {
  formatBillingDate,
  formatPrice,
  getTrialEnd,
  isAIConsentDeclined,
  PLUS_PLAN_NAME,
} from "../utils/billing";

const HOURS_BEFORE_END = 48;

function describeDay(isoDate) {
  const days = differenceInCalendarDays(parseISO(isoDate), new Date());
  if (days <= 0) return "today";
  if (days === 1) return "tomorrow";
  return `on ${formatBillingDate(isoDate)}`;
}

/** Shown above the links during the last two days of a free trial. */
export default function TrialNotice(props) {
  const user = useUser();
  const checkoutMutation = useStartCheckout();
  // The end date of the trial whose notice was dismissed.
  const [dismissed, setDismissed] = useLocalStorage("trialNoticeDismissed", "");

  const trialEnd = getTrialEnd(user);
  if (
    !trialEnd ||
    dismissed === trialEnd ||
    isAIConsentDeclined(user) ||
    user.billing.canManage ||
    differenceInHours(parseISO(trialEnd), new Date()) >= HOURS_BEFORE_END
  ) {
    return null;
  }

  const priceText = formatPrice(user.billing.price);

  return (
    <Flex
      align="center"
      wrap={["wrap", "nowrap"]}
      gap={3}
      bg="gray.50"
      border="1px solid"
      borderColor="gray.200"
      borderRadius="lg"
      paddingLeft={4}
      paddingRight={3}
      paddingY={2.5}
      role="status"
      data-testid="trial-notice"
      {...props}
    >
      <Text flex="1 1 14rem" fontSize="sm" color="gray.800">
        Your {PLUS_PLAN_NAME} trial ends {describeDay(trialEnd)}.
        {priceText && ` Keep it for ${priceText}.`}
      </Text>
      <Button
        size="sm"
        colorScheme="brand"
        flexShrink={0}
        onClick={() => checkoutMutation.mutate()}
        isLoading={checkoutMutation.isLoading}
      >
        Get {PLUS_PLAN_NAME}
      </Button>
      <CloseButton
        size="sm"
        onClick={() => setDismissed(trialEnd)}
        aria-label="Dismiss notice"
      />
    </Flex>
  );
}
