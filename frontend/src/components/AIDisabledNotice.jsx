import React from "react";
import { Link as RouterLink } from "react-router-dom";
import { Box, Heading, Link, Text, VStack } from "@chakra-ui/react";

export default function AIDisabledNotice({
  title = "AI is turned off",
  description = "AI features are turned off for this account. Saving links and reading saved pages continue to work as usual.",
  variant = "card",
  compact = false,
}) {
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
    <Box {...containerProps} data-testid="ai-disabled-notice">
      <VStack align="left" spacing={compact ? 1.5 : 2}>
        <Heading as="h3" fontSize="sm" fontWeight="semibold" color="gray.800">
          {title}
        </Heading>
        <Text fontSize="sm" color="gray.700" lineHeight="1.5">
          {description}{" "}
          <Link as={RouterLink} to="/account" textDecoration="underline">
            Change this in your account
          </Link>
          .
        </Text>
      </VStack>
    </Box>
  );
}
