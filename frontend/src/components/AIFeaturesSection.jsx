import React from "react";
import {
  FormControl,
  FormLabel,
  Heading,
  Link,
  Switch,
  Text,
  useToast,
  VStack,
} from "@chakra-ui/react";

import { useSetAIConsent, useUser } from "../hooks/auth";
import { isAIConsentDeclined } from "../utils/billing";

export default function AIFeaturesSection() {
  const user = useUser();
  const mutation = useSetAIConsent();
  const toast = useToast();

  function handleChange(e) {
    const allowed = e.target.checked;
    mutation.mutate(allowed, {
      onError: () =>
        toast({
          title: `We couldn't turn AI ${allowed ? "on" : "off"}. Please try again.`,
          status: "error",
          duration: 9000,
          isClosable: true,
        }),
    });
  }

  return (
    <VStack maxWidth="48ch" spacing={4} align="left">
      <Heading as="h2" size="md">
        AI features
      </Heading>

      <FormControl display="flex" alignItems="center">
        <Switch
          id="ai-features"
          colorScheme="brand"
          isChecked={!isAIConsentDeclined(user)}
          isDisabled={mutation.isLoading}
          onChange={handleChange}
        />
        <FormLabel htmlFor="ai-features" mb={0} ml={3}>
          Use AI in this account
        </FormLabel>
      </FormControl>

      <Text>
        The assistant, link reviews and summaries can send your first name, chat
        messages, folders and saved links, with their page text, notes and
        highlights, to AWS Bedrock (Amazon). Auto tags send the text of saved
        pages to Google Cloud.
      </Text>
      <Text>
        Changing this applies to the web and the app. With AI off, saving and
        reading links still works.{" "}
        <Link
          href="https://linksort.com/privacy"
          isExternal
          textDecoration="underline"
        >
          Privacy policy
        </Link>
      </Text>
    </VStack>
  );
}
