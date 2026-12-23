import React, { useEffect, useState } from "react"
import {
  Box,
  Flex,
  Text,
  Heading,
  Container,
  Link,
  HStack,
  Stack,
} from "@chakra-ui/react"

const MCP_URL = "https://linksort.com/mcp"
const SETUP_URL = "https://github.com/linksort/linksort#mcp-server"

// The same client entries as the "MCP Server" section of the root README.
const CLIENTS = [
  {
    id: "claude",
    label: "Claude Code",
    where: "Terminal",
    code: `claude mcp add --transport http \\
  linksort ${MCP_URL} \\
  --header "Authorization: Bearer $LINKSORT_TOKEN"`,
  },
  {
    id: "cursor",
    label: "Cursor",
    where: ".cursor/mcp.json",
    code: `{
  "mcpServers": {
    "linksort": {
      "url": "${MCP_URL}",
      "headers": {
        "Authorization": "Bearer \${env:LINKSORT_TOKEN}"
      }
    }
  }
}`,
  },
  {
    id: "vscode",
    label: "VS Code",
    where: ".vscode/mcp.json",
    code: `{
  "servers": {
    "linksort": {
      "type": "http",
      "url": "${MCP_URL}",
      "headers": {
        "Authorization": "Bearer \${env:LINKSORT_TOKEN}"
      }
    }
  }
}`,
  },
]

// Every tool the server registers (handler/mcp/tools.go), grouped the way
// the app groups things.
const TOOLS = [
  {
    group: "Links",
    names: [
      "get_links",
      "get_link",
      "create_link",
      "update_link",
      "delete_link",
      "summarize_link",
    ],
  },
  {
    group: "Folders",
    names: [
      "create_folder",
      "update_folder",
      "delete_folder",
      "add_link_to_folder",
      "remove_link_from_folder",
    ],
  },
  {
    group: "Highlights",
    names: ["create_highlight", "update_highlight", "delete_highlight"],
  },
  { group: "Account", names: ["get_user"] },
]

const linkStyle = {
  color: "brand.500",
  fontWeight: "semibold",
  textDecoration: "underline",
  textUnderlineOffset: "3px",
  textDecorationColor: "brand.200",
  _hover: { textDecorationColor: "brand.500" },
}

function ClientTabs({ value, onChange }) {
  return (
    <HStack
      role="tablist"
      aria-label="Choose an MCP client"
      spacing={0}
      display="inline-flex"
      border="1px solid"
      borderColor="gray.200"
      borderRadius="lg"
      overflow="hidden"
      bg="white"
    >
      {CLIENTS.map(c => {
        const on = c.id === value
        return (
          <Box
            key={c.id}
            as="button"
            type="button"
            role="tab"
            id={`mcp-tab-${c.id}`}
            aria-selected={on}
            aria-controls="mcp-panel"
            onClick={() => onChange(c.id)}
            px={3}
            h="8"
            fontSize="sm"
            fontWeight="semibold"
            whiteSpace="nowrap"
            color={on ? "white" : "gray.800"}
            bg={on ? "brand.500" : "transparent"}
            transition="background-color 0.2s ease, color 0.2s ease"
            _hover={{ bg: on ? "brand.600" : "gray.100" }}
            _focusVisible={{ boxShadow: "outline", zIndex: 1 }}
            position="relative"
          >
            {c.label}
          </Box>
        )
      })}
    </HStack>
  )
}

function CopyButton({ text }) {
  const [copied, setCopied] = useState(false)
  useEffect(() => {
    if (!copied) return
    const id = setTimeout(() => setCopied(false), 1600)
    return () => clearTimeout(id)
  }, [copied])

  const copy = () => {
    if (typeof navigator === "undefined" || !navigator.clipboard) return
    navigator.clipboard.writeText(text).then(
      () => setCopied(true),
      () => {},
    )
  }

  return (
    <Box
      as="button"
      type="button"
      onClick={copy}
      fontSize="xs"
      fontWeight="semibold"
      color="brand.500"
      px={2}
      h="6"
      borderRadius="md"
      _hover={{ bg: "gray.100" }}
      _focusVisible={{ boxShadow: "outline" }}
    >
      <Box as="span" aria-live="polite">
        {copied ? "Copied" : "Copy"}
      </Box>
    </Box>
  )
}

export default function McpSection() {
  const [active, setActive] = useState(CLIENTS[0].id)
  const client = CLIENTS.find(c => c.id === active)

  return (
    <Box as="section" id="mcp" position="relative" zIndex={1} bg="white">
      <Container maxWidth="7xl" px={6} py={{ base: 16, md: 24 }}>
        <Flex
          direction={{ base: "column", lg: "row-reverse" }}
          gap={{ base: 10, lg: 16 }}
          align="center"
        >
          <Box flex="1" maxW="34rem">
            <Text
              fontSize="xs"
              fontWeight="semibold"
              color="brand.500"
              textTransform="uppercase"
              letterSpacing="0.06em"
              mb={3}
            >
              New
            </Text>
            <Heading
              as="h2"
              fontSize={{ base: "2xl", md: "4xl" }}
              letterSpacing="-0.02em"
              color="gray.900"
              mb={4}
            >
              Access with MCP.
            </Heading>
            <Text fontSize={{ base: "md", md: "lg" }} color="gray.700" mb={4}>
              Linksort is now an MCP server. Connect Claude Code, Cursor, VS
              Code, or any other client that speaks the Model Context Protocol,
              and the assistant you already use can search, read, save, and
              organize your links.
            </Text>
            <Text fontSize={{ base: "md", md: "lg" }} color="gray.700" mb={6}>
              It signs in with the API token on your{" "}
              <Link href="/account" {...linkStyle}>
                account page
              </Link>
              , the same one the public API uses, so nothing is connected until
              you connect it.
            </Text>
            <Link href={SETUP_URL} isExternal fontSize="sm" {...linkStyle}>
              Read the setup notes on GitHub
            </Link>
          </Box>

          <Box
            flex={{ base: "1", lg: "0 0 30rem" }}
            w="100%"
            maxW="30rem"
            bg="white"
            border="1px solid"
            borderColor="gray.200"
            borderRadius="xl"
            overflow="hidden"
          >
            <Flex
              align="center"
              justify="space-between"
              gap={3}
              minH="12"
              px={4}
              py={2}
              wrap="wrap"
              borderBottom="1px solid"
              borderBottomColor="gray.100"
            >
              <Text fontWeight="bold" color="gray.900">
                Connect
              </Text>
              <ClientTabs value={active} onChange={setActive} />
            </Flex>

            <Box
              id="mcp-panel"
              role="tabpanel"
              aria-labelledby={`mcp-tab-${active}`}
              p={4}
            >
              <Box
                bg="gray.50"
                border="1px solid"
                borderColor="gray.200"
                borderRadius="lg"
                overflow="hidden"
              >
                <Flex
                  align="center"
                  justify="space-between"
                  h="8"
                  pl={3}
                  pr={1}
                  borderBottom="1px solid"
                  borderBottomColor="gray.200"
                >
                  <Text fontSize="xs" color="gray.600" fontFamily="mono">
                    {client.where}
                  </Text>
                  <CopyButton text={client.code} />
                </Flex>
                <Box
                  as="pre"
                  m={0}
                  px={3}
                  py={3}
                  minH="13.5rem"
                  fontFamily="mono"
                  fontSize="xs"
                  lineHeight="1.6"
                  color="gray.800"
                  overflowX="auto"
                  whiteSpace="pre"
                  tabIndex={0}
                  aria-label={`${client.label} configuration`}
                  _focusVisible={{ boxShadow: "outline" }}
                >
                  {client.code}
                </Box>
              </Box>
            </Box>

            <Stack
              spacing={3}
              px={4}
              py={4}
              borderTop="1px solid"
              borderTopColor="gray.100"
            >
              <Text fontSize="xs" fontWeight="semibold" color="gray.600">
                {TOOLS.reduce((n, g) => n + g.names.length, 0)} tools
              </Text>
              {TOOLS.map(g => (
                <Flex key={g.group} gap={3} align="flex-start">
                  <Text
                    fontSize="xs"
                    fontWeight="semibold"
                    color="gray.900"
                    w="4.5rem"
                    flexShrink={0}
                    pt="3px"
                  >
                    {g.group}
                  </Text>
                  <Flex wrap="wrap" gap={1.5} as="ul" listStyleType="none">
                    {g.names.map(n => (
                      <Box
                        as="li"
                        key={n}
                        fontFamily="mono"
                        fontSize="2xs"
                        color="gray.800"
                        bg="gray.100"
                        borderRadius="md"
                        px={1.5}
                        py="2px"
                      >
                        {n}
                      </Box>
                    ))}
                  </Flex>
                </Flex>
              ))}
              <Text fontSize="xs" color="gray.600">
                Writing a new summary with{" "}
                <Box as="span" fontFamily="mono" color="gray.800">
                  summarize_link
                </Box>{" "}
                needs Linksort Plus.
              </Text>
            </Stack>
          </Box>
        </Flex>
      </Container>
    </Box>
  )
}
