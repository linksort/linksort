import { useMutation, useQueryClient } from "react-query";
import { useToast } from "@chakra-ui/react";

import apiFetch from "../utils/apiFetch";

export const billingNavigation = {
  redirect(url) {
    if (url) {
      window.location.assign(url);
    }
  },
};

export function useStartCheckout() {
  const toast = useToast();
  const queryClient = useQueryClient();

  return useMutation(
    () =>
      apiFetch("/api/billing/checkout", {
        method: "POST",
        body: {},
      }),
    {
      onSuccess: (data) => {
        if (data?.url) {
          billingNavigation.redirect(data.url);
        }
      },
      onError: (error) => {
        if (error?.status === 409) {
          queryClient.invalidateQueries("user");
        }
        toast({
          title:
            error?.status === 409
              ? "Your plan status changed"
              : "Could not start checkout",
          description: error?.message || "Please try again in a moment.",
          status: error?.status === 409 ? "info" : "error",
          duration: 6000,
          isClosable: true,
        });
      },
    }
  );
}

export function useOpenBillingPortal() {
  const toast = useToast();
  const queryClient = useQueryClient();

  return useMutation(
    () =>
      apiFetch("/api/billing/portal", {
        method: "POST",
        body: {},
      }),
    {
      onSuccess: (data) => {
        if (data?.url) {
          billingNavigation.redirect(data.url);
        }
      },
      onError: (error) => {
        if (error?.status === 409) {
          queryClient.invalidateQueries("user");
        }
        toast({
          title:
            error?.status === 409
              ? "Your plan status changed"
              : "Could not open billing portal",
          description: error?.message || "Please try again in a moment.",
          status: error?.status === 409 ? "info" : "error",
          duration: 6000,
          isClosable: true,
        });
      },
    }
  );
}
