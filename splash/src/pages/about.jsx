import React from "react"
import { Link as RouterLink } from "gatsby"
import {
  Box,
  Text,
  Heading,
  Link,
  Container,
  Wrap,
  Image,
  Stack,
  WrapItem,
} from "@chakra-ui/react"
import { GatsbyImage } from "gatsby-plugin-image"
import { graphql } from "gatsby"

import Layout from "../components/Layout"
import Metadata from "../components/Metadata"
import FloatingPill from "../components/FloatingPill"

function Bio({ name, blurb, imageSrc }) {
  return (
    <FloatingPill
      _hover={{ transform: "translateY(-0.4rem)" }}
      transition="ease 0.2s"
      height={["auto", "22rem"]}
      display="flex"
      flexDirection="column"
      alignItems="flex-start"
    >
      <Image
        as={GatsbyImage}
        image={imageSrc}
        alt=""
        borderRadius="100%"
        width="100%"
        maxWidth="5rem"
        marginBottom={5}
      />
      <Heading
        as="h3"
        fontSize="xl"
        fontWeight="normal"
        marginBottom={3}
        color="gray.900"
      >
        {name}
      </Heading>
      <Text fontSize="md" lineHeight="1.5" color="gray.800" fontWeight="normal">
        {blurb}
      </Text>
    </FloatingPill>
  )
}

export const query = graphql`
  query {
    alex: file(relativePath: { eq: "alex.png" }) {
      childImageSharp {
        gatsbyImageData(width: 400, placeholder: BLURRED, formats: [AUTO])
      }
    }
  }
`

export default function About({ data, location }) {
  return (
    <Layout location={location}>
      <Container
        maxWidth="3xl"
        paddingTop={["7rem", "7rem", "8rem"]}
        paddingX={6}
      >
        <Metadata title="About" />
        <Heading as="h1" mb={6}>
          About
        </Heading>
        <Stack spacing={12}>
          <Stack as="section" spacing={4}>
            <Text fontSize="lg" lineHeight="1.6">
              Linksort's mission is to make it{" "}
              <Text as="span" fontStyle="italic">
                effortless
              </Text>{" "}
              for you to{" "}
              <Text as="span" fontWeight="bold">
                save
              </Text>
              ,{" "}
              <Text as="span" fontWeight="bold">
                organize
              </Text>
              , and{" "}
              <Text as="span" fontWeight="bold">
                retrieve
              </Text>{" "}
              your links. Linksort aims to achieve these goals while being{" "}
              <Text as="span" fontStyle="italic">
                simple
              </Text>{" "}
              to use and{" "}
              <Text as="span" fontStyle="italic">
                beautiful
              </Text>{" "}
              to look at.
            </Text>
            <Text fontSize="lg" lineHeight="1.6">
              Read more about our motivation in our{" "}
              <Text as="span" textDecoration="underline">
                <RouterLink to="/blog/idea">introductory blog post</RouterLink>
              </Text>
              .
            </Text>
            <Text fontSize="lg" lineHeight="1.6">
              Questions? Email{" "}
              <Link href="mailto:alex@linksort.com" textDecoration="underline">
                alex@linksort.com
              </Link>
              .
            </Text>
          </Stack>
          <Box as="section" mb={6}>
            <Heading as="h2" fontSize="3xl" fontWeight="bold" mb={8}>
              Team
            </Heading>
            <Wrap spacing="2rem">
              <WrapItem key="alex" width={["100%", "calc(50% - 2rem)"]}>
                <Bio
                  name="Alexander Richey"
                  blurb="Alex is a Principal Engineer at Amazon Web Services. On nights and weekends, he is the founder of Linksort. He holds a bachelor's from N.Y.U. and a master's from Columbia University."
                  imageSrc={data.alex.childImageSharp.gatsbyImageData}
                />
              </WrapItem>
            </Wrap>
          </Box>
        </Stack>
      </Container>
    </Layout>
  )
}
