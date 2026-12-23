import React from "react"
import { Box } from "@chakra-ui/react"

export default function CheckGlyph(props) {
  return (
    <Box as="svg" viewBox="0 0 24 24" w="4" h="4" fill="none" flexShrink={0} aria-hidden="true" {...props}>
      <path
        d="M5 12.5l4.5 4.5L19 7.5"
        stroke="currentColor"
        strokeWidth="2.5"
        strokeLinecap="round"
        strokeLinejoin="round"
      />
    </Box>
  )
}
