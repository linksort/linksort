import React from "react"
import { graphql } from "gatsby"
import { GatsbyImage, withArtDirection } from "gatsby-plugin-image"
import { Box, Text, Heading, Container, Image, Button } from "@chakra-ui/react"
import { Global } from "@emotion/react"

import Layout from "../components/Layout"
import Metadata from "../components/Metadata"
import AssistantDemo from "../components/home/AssistantDemo"
import McpSection from "../components/home/McpSection"
import FeatureBox from "../components/home/FeatureBox"
import MobileSection from "../components/home/MobileSection"
import Closing from "../components/home/Closing"
import { FADE } from "../components/home/fade"
import { DARK_MODE_QUERY } from "../theme/theme"

export const query = graphql`
  query {
    hero: file(relativePath: { eq: "screenshot-hero.png" }) {
      childImageSharp {
        # Specify the image processing specifications right in the query.
        # Makes it trivial to update as your page's design changes.
        # 1.5 is not a default density; without it, 3x phones fetch the 2x file.
        gatsbyImageData(
          width: 1100
          quality: 80
          placeholder: BLURRED
          formats: [AUTO]
          outputPixelDensities: [0.25, 0.5, 1, 1.5, 2]
        )
      }
    }
    heroDark: file(relativePath: { eq: "screenshot-hero-dark.png" }) {
      childImageSharp {
        gatsbyImageData(
          width: 1100
          quality: 80
          placeholder: BLURRED
          formats: [AUTO]
          outputPixelDensities: [0.25, 0.5, 1, 1.5, 2]
        )
      }
    }
    iphoneDetail: file(relativePath: { eq: "devices/iphone-detail.png" }) {
      childImageSharp {
        gatsbyImageData(width: 600, quality: 80, placeholder: BLURRED, formats: [AUTO])
      }
    }
    iphoneCondensed: file(relativePath: { eq: "devices/iphone-condensed.png" }) {
      childImageSharp {
        gatsbyImageData(width: 600, quality: 80, placeholder: BLURRED, formats: [AUTO])
      }
    }
  }
`

// One picture with a source per theme, so the browser downloads only the one it
// shows. The blurred placeholder needs its own dark source: art direction covers
// the full image only.
function heroImage(light, dark) {
  const image = withArtDirection(light, [
    { media: DARK_MODE_QUERY, image: dark },
  ])
  return {
    ...image,
    placeholder: {
      ...light.placeholder,
      sources: [
        { media: DARK_MODE_QUERY, srcSet: dark.placeholder.fallback, type: "" },
      ],
    },
  }
}

export default function Index({ data, location }) {
  return (
    <Layout location={location}>
      <Metadata />
      <Global
        styles={{
          "::selection": {
            background: "var(--chakra-colors-brand-50)",
            color: "var(--chakra-colors-gray-900)",
          },
        }}
      />
      <Box
        position="relative"
        width="100%"
        overflow="hidden"
        paddingTop="7rem"
        paddingBottom="2rem"
      >
        <Box
          position="absolute"
          background={FADE}
          height="110%"
          width="180%"
          top={["-14rem", "-14rem", "-14rem", "-14rem", "-18rem"]}
          left="-10rem"
          transform={[
            "rotate(-5deg)",
            "rotate(-5deg)",
            "rotate(-5deg)",
            "rotate(-5deg)",
            "rotate(-3deg)",
          ]}
          zIndex="-1"
        />
        <Container maxWidth="7xl" centerContent px={6}>
          <Heading
            as="h2"
            color="white"
            fontWeight="bold"
            fontSize="2.4rem"
            letterSpacing="tight"
            width="100%"
            textAlign="center"
            marginBottom={4}
          >
            Save your links. Close{" "}
            <Text as="span" whiteSpace="nowrap">
              your tabs.
            </Text>
          </Heading>
          <Text color="white" marginBottom={4} textAlign="center">
            Linksort makes saving links and staying organized easy.
          </Text>
          <Button
            as="a"
            href="/sign-up"
            marginBottom={6}
            paddingX={10}
            background="white"
            color="#333333"
            _hover={{ background: "whiteAlpha.800" }}
            _active={{ background: "whiteAlpha.700" }}
            boxShadow="md"
          >
            Sign up
          </Button>
          <Image
            as={GatsbyImage}
            image={heroImage(
              data.hero.childImageSharp.gatsbyImageData,
              data.heroDark.childImageSharp.gatsbyImageData
            )}
            alt=""
            loading="eager"
            boxShadow="lg"
            borderRadius={10}
            maxWidth="60rem"
            width="100%"
            borderStyle="solid"
            borderWidth="thin"
            borderColor="gray.100"
          />
        </Container>
      </Box>
      <Box position="relative" mt={{ base: 10, md: 14 }}>
        <FeatureBox />
        <AssistantDemo />
        <MobileSection
          images={{
            iphoneDetail: data.iphoneDetail.childImageSharp.gatsbyImageData,
            iphoneCondensed: data.iphoneCondensed.childImageSharp.gatsbyImageData,
          }}
        />
        <McpSection />
        <Closing />
      </Box>
    </Layout>
  )
}
