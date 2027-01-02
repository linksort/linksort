import React from "react"
import { Box, Flex, Text, Heading, Button, SimpleGrid, Stack, List, ListItem } from "@chakra-ui/react"
import CheckGlyph from "./CheckGlyph"
import { FADE } from "./fade"
import { ALTERNATIVES, PLUS, CHECKED_ON } from "./prices"

const CHART = [PLUS, ...ALTERNATIVES]
const HIGHEST = Math.max(...CHART.map((p) => p.price))

const FREE_FEATURES = [
  "Save links from anywhere",
  "Folders and personal tags",
  "Search, sort, and three views",
  "Reader view, notes, and highlights",
]

const PLUS_FEATURES = [
  "Everything in Free",
  "An assistant that files and finds links",
  "Auto tags, which fill in the graph",
  "Summaries of what you save",
]

function Plan({ name, price, per, features, featured, href, action = "Sign up" }) {
  return (
    <Flex
      direction="column"
      bg={featured ? "brand.500" : "surface"}
      color={featured ? "white" : "gray.900"}
      border="1px solid"
      borderColor={featured ? "brand.500" : "gray.200"}
      borderRadius="xl"
      p={{ base: 6, md: 8 }}
    >
      <Heading as="h3" fontSize="md" fontWeight="semibold">
        {name}
      </Heading>
      <Flex align="baseline" gap={2} mt={1} mb={5}>
        <Text fontSize="4xl" fontWeight="bold" letterSpacing="-0.02em">
          ${price}
        </Text>
        <Text color={featured ? "whiteAlpha.900" : "gray.600"}>{per}</Text>
      </Flex>
      <Stack as={List} spacing={2} mb={8} flex="1">
        {features.map((f) => (
          <Flex as={ListItem} key={f} gap={3}>
            <CheckGlyph mt="4px" />
            <Text>{f}</Text>
          </Flex>
        ))}
      </Stack>
      <Button
        as="a"
        href={href}
        size="lg"
        bg={featured ? "white" : "brand.500"}
        color={featured ? "brand.600" : "white"}
        _hover={{ bg: featured ? "whiteAlpha.800" : "brand.600" }}
        _active={{ bg: featured ? "whiteAlpha.700" : "brand.700" }}
      >
        {action}
      </Button>
    </Flex>
  )
}

function PriceChart() {
  return (
    <Box bg={FADE} borderRadius="xl" px={{ base: 4, md: 12 }} py={{ base: 8, md: 12 }}>
      <Heading
        as="h3"
        fontSize={{ base: "lg", md: "2xl" }}
        letterSpacing="-0.01em"
        color="white"
        textAlign="center"
        mb={{ base: 6, md: 8 }}
      >
        Plus is less than half the price of these alternatives.
      </Heading>
      {/* The bars sit on a card because white text isn't readable over the pink end of the fade. */}
      <Box
        bg="surface"
        borderRadius="xl"
        boxShadow="0 24px 48px -16px rgba(0, 16, 51, 0.45)"
        px={{ base: 5, md: 8 }}
        py={{ base: 6, md: 8 }}
      >
        <Stack as={List} spacing={3}>
          {CHART.map((p) => {
            const isPlus = p === PLUS
            return (
              <ListItem key={p.name}>
                <Flex
                  justify="space-between"
                  fontSize="sm"
                  color={isPlus ? "gray.900" : "gray.700"}
                  fontWeight={isPlus ? "bold" : "normal"}
                  mb={1}
                >
                  <Text>{p.name}</Text>
                  <Text>${p.price}/year</Text>
                </Flex>
                <Box h="2.5" borderRadius="full" bg="gray.100" aria-hidden="true">
                  <Box
                    h="100%"
                    borderRadius="full"
                    w={`${(p.price / HIGHEST) * 100}%`}
                    bg={isPlus ? "brand.500" : "brand.200"}
                  />
                </Box>
              </ListItem>
            )
          })}
        </Stack>
        <Text fontSize="xs" color="gray.600" mt={6}>
          Annual plans in US dollars before tax, rounded to the dollar, from each company's website on {CHECKED_ON}.
          Features differ, and most of these apps also have a free version.
        </Text>
      </Box>
    </Box>
  )
}

export default function Pricing() {
  return (
    <Box maxW="56rem" mx="auto">
      <Box textAlign="center" mb={{ base: 8, md: 10 }}>
        <Heading as="h2" fontSize={{ base: "2xl", md: "4xl" }} letterSpacing="-0.02em" mb={3}>
          Get started. It's free.
        </Heading>
        <Text fontSize={{ base: "md", md: "lg" }} color="gray.700">
          Every new account starts with 7 days of Plus, no card needed.
        </Text>
      </Box>
      <SimpleGrid columns={{ base: 1, md: 2 }} spacing={6} mb={6}>
        <Plan name="Free" price={0} per="for as long as you like" features={FREE_FEATURES} href="/sign-up" />
        <Plan
          featured
          name={PLUS.name}
          price={PLUS.price}
          per="a year, after 7 days free"
          features={PLUS_FEATURES}
          href="/sign-up?plan=plus"
          action="Start free trial"
        />
      </SimpleGrid>
      <PriceChart />
      <Text fontSize="sm" color="gray.700" textAlign="center" mt={6}>
        If you signed up before Plus went on sale, everything stays free for you, as promised.
      </Text>
    </Box>
  )
}
