import React from "react"
import { Phone } from "./Devices"
import CheckGlyph from "./CheckGlyph"
import { FADE } from "./fade"
import { PLUS } from "./prices"
import {
  Box,
  Flex,
  Text,
  Heading,
  Container,
  Link,
  Stack,
  List,
  ListItem,
} from "@chakra-ui/react"

const POINTS = [
  "Share any link from any app.",
  "Use the Safari extension on iPhone and iPad.",
  "Chat with the assistant, browse the graph, and read saved articles.",
]

export default function MobileSection({ images }) {
  return (
    <Box
      as="section"
      id="ios"
      position="relative"
      zIndex={1}
      overflow="hidden"
      color="white"
    >
      {/* The hero's fade, angled the same way, so the page returns to the color it opened with. */}
      <Box
        aria-hidden="true"
        position="absolute"
        inset="-12% -10%"
        background={FADE}
        transform="rotate(-3deg)"
        zIndex={-1}
      />
      <Container maxWidth="7xl" px={6} py={{ base: 16, md: 24 }}>
        <Flex
          direction={{ base: "column", lg: "row" }}
          gap={{ base: 12, lg: 20 }}
          align="center"
        >
          <Box flex="1" maxW="34rem">
            <Heading
              as="h2"
              fontSize={{ base: "2xl", md: "4xl" }}
              letterSpacing="-0.02em"
              color="white"
              mb={4}
            >
              Linksort for iPhone and iPad.
            </Heading>
            <Text fontSize={{ base: "md", md: "lg" }} color="whiteAlpha.900" mb={6}>
              A native app for Linksort Plus members. Coming soon to the App Store.
            </Text>
            <Stack as={List} spacing={3} mb={8}>
              {POINTS.map((p) => (
                <Flex as={ListItem} key={p} gap={3} align="flex-start">
                  <Box color="white" pt="3px">
                    <CheckGlyph />
                  </Box>
                  <Text color="whiteAlpha.900">{p}</Text>
                </Flex>
              ))}
            </Stack>
            <Text fontSize="sm" color="whiteAlpha.900">
              Requires {PLUS.name}, ${PLUS.price} a year plus any tax.{" "}
              <Link
                href="#get-started"
                whiteSpace="nowrap"
                color="white"
                fontWeight="semibold"
                textDecoration="underline"
                textUnderlineOffset="3px"
                textDecorationColor="whiteAlpha.600"
                _hover={{ textDecorationColor: "white" }}
              >
                Get Plus
              </Link>{" "}
              on the web, then sign in on your iPhone or iPad. Early members already have it free.
            </Text>
          </Box>

          <Flex
            flex="1"
            w="100%"
            justify="center"
            align="flex-start"
            gap={{ base: 4, md: 8 }}
          >
            <Phone
              image={images.iphoneDetail}
              w={{ base: "46%", md: "42%" }}
              maxW="17rem"
              boxShadow="0 24px 48px -16px rgba(0, 16, 51, 0.45)"
            />
            <Phone
              image={images.iphoneCondensed}
              w={{ base: "46%", md: "42%" }}
              maxW="17rem"
              mt={{ base: 10, md: 16 }}
              boxShadow="0 24px 48px -16px rgba(0, 16, 51, 0.45)"
            />
          </Flex>
        </Flex>
      </Container>
    </Box>
  )
}
