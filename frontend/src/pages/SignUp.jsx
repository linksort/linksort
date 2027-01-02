import React from "react";
import { Link, useLocation } from "react-router-dom";
import { useFormik } from "formik";
import {
  Heading,
  FormControl,
  FormLabel,
  Input,
  FormHelperText,
  FormErrorMessage,
  Button,
  Text,
} from "@chakra-ui/react";

import FloatingPill from "../components/FloatingPill";
import { suppressMutationErrors } from "../utils/mutations";
import { useSignUp } from "../hooks/auth";
import { getPlanSearch } from "../utils/billing";

export default function SignUp() {
  const search = getPlanSearch(useLocation().search);
  const mutation = useSignUp();
  const formik = useFormik({
    initialValues: {
      email: "",
      firstName: "",
      lastName: "",
      password: "",
    },
    onSubmit: suppressMutationErrors(mutation.mutateAsync),
  });

  return (
    <FloatingPill
      as="form"
      width="100%"
      maxWidth="36ch"
      margin="auto"
      onSubmit={formik.handleSubmit}
    >
      <Heading fontSize="3xl" mb={2}>
        Sign up
      </Heading>
      <Text color="gray.700" mb={6}>
        Starts with 7 days of Linksort Plus, free. No card needed.
      </Text>

      <FormControl
        id="firstName"
        isInvalid={mutation.error?.firstName}
        isRequired
        mb={6}
      >
        <FormLabel>First name</FormLabel>
        <Input
          type="text"
          name="firstName"
          onChange={formik.handleChange}
          value={formik.values.firstName}
          autoFocus
        />
        <FormErrorMessage>{mutation.error?.firstName}</FormErrorMessage>
      </FormControl>

      <FormControl id="lastName" isInvalid={mutation.error?.lastName} mb={6}>
        <FormLabel>Last name</FormLabel>
        <Input
          type="text"
          name="lastName"
          onChange={formik.handleChange}
          value={formik.values.lastName}
        />
        <FormErrorMessage>{mutation.error?.lastName}</FormErrorMessage>
      </FormControl>

      <FormControl
        id="email"
        isInvalid={mutation.error?.message || mutation.error?.email}
        isRequired
        mb={6}
      >
        <FormLabel>Email address</FormLabel>
        <Input
          type="email"
          name="email"
          onChange={formik.handleChange}
          value={formik.values.email}
        />
        <FormErrorMessage>
          {mutation.error?.message || mutation.error?.email}
        </FormErrorMessage>
        <FormHelperText>We'll never sell your email.</FormHelperText>
      </FormControl>

      <FormControl
        id="password"
        isInvalid={mutation.error?.password}
        isRequired
        mb={6}
      >
        <FormLabel>Password</FormLabel>
        <Input
          type="password"
          name="password"
          onChange={formik.handleChange}
          value={formik.values.password}
          required
        />
        <FormErrorMessage>{mutation.error?.password}</FormErrorMessage>
        <FormHelperText>
          Your password must be at least six characters long.
        </FormHelperText>
      </FormControl>

      <Button
        type="submit"
        isLoading={formik.isSubmitting}
        colorScheme="brand"
        mb={4}
        w="100%"
      >
        Submit
      </Button>

      <Button
        as={Link}
        variant="ghost"
        w="100%"
        to={{ pathname: "/sign-in", search }}
      >
        Already have an account? Sign in.
      </Button>
    </FloatingPill>
  );
}
