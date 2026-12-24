import React from "react"
import {
  Box,
  Flex,
  Text,
  Container,
  Link,
  SimpleGrid,
} from "@chakra-ui/react"
import Pricing from "./Pricing"
import { HEADER_HEIGHT } from "../../theme/theme"

function LockGlyph(props) {
  return (
    <Box as="svg" viewBox="0 0 24 24" w="5" h="5" fill="none" {...props}>
      <rect x="5" y="10.5" width="14" height="10" rx="2" stroke="currentColor" strokeWidth="2" />
      <path d="M8 10.5V8a4 4 0 0 1 8 0v2.5" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />
    </Box>
  )
}

function CodeGlyph(props) {
  return (
    <Box as="svg" viewBox="0 0 24 24" w="5" h="5" fill="none" {...props}>
      <path
        d="M8 7l-5 5 5 5M16 7l5 5-5 5M14 4l-4 16"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </Box>
  )
}

function Promise({ glyph, title, children }) {
  return (
    <Flex
      gap={4}
      align="flex-start"
      bg="white"
      border="1px solid"
      borderColor="gray.100"
      borderRadius="xl"
      p={6}
    >
      <Box color="brand.500" pt="2px" flexShrink={0}>
        {glyph}
      </Box>
      <Box>
        <Text fontWeight="semibold" color="gray.900" mb={1}>
          {title}
        </Text>
        <Text fontSize="sm" color="gray.700">
          {children}
        </Text>
      </Box>
    </Flex>
  )
}

export default function Closing() {
  return (
    <>
      <Box as="section" id="promises" position="relative" zIndex={1} bg="brand.25">
        <Container maxWidth="7xl" px={6} py={{ base: 16, md: 24 }}>
          <SimpleGrid columns={{ base: 1, md: 2 }} spacing={6}>
            <Promise glyph={<LockGlyph />} title="Private by construction">
              We store what you save and write in Linksort, your chats with the
              assistant, and your account details. Data is encrypted at rest,
              never sold, and there are no tracking cookies, which is why
              there's no cookie banner.
            </Promise>
            <Promise glyph={<CodeGlyph />} title="Source available">
              The server, the web app, and the iOS app are all on{" "}
              <Link
                href="https://github.com/linksort/linksort"
                isExternal
                color="brand.500"
                fontWeight="semibold"
                textDecoration="underline"
                textUnderlineOffset="3px"
                textDecorationColor="brand.200"
                _hover={{ textDecorationColor: "brand.500" }}
              >
                GitHub
              </Link>
              . Read the code, run it yourself, or send a pull request.
            </Promise>
          </SimpleGrid>
        </Container>
      </Box>

      {/* No bottom padding: the footer's margin closes this section. */}
      <Box
        as="section"
        id="get-started"
        position="relative"
        zIndex={1}
        scrollMarginTop={HEADER_HEIGHT}
      >
        <Container maxWidth="7xl" px={6} pt={{ base: 16, md: 24 }}>
          <Pricing />
        </Container>
      </Box>
    </>
  )
}
