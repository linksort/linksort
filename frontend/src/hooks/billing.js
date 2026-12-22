import { useEffect, useState } from "react";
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

function useBillingRedirectMutation(endpoint, errorTitle) {
  const toast = useToast();
  const queryClient = useQueryClient();
  const [isRedirecting, setIsRedirecting] = useState(false);

  // Going Back from the payment page can restore this page from the browser's
  // back/forward cache with its state intact, so the button would stay busy.
  useEffect(() => {
    const handlePageShow = (event) => {
      if (event.persisted) {
        setIsRedirecting(false);
      }
    };
    window.addEventListener("pageshow", handlePageShow);
    return () => window.removeEventListener("pageshow", handlePageShow);
  }, []);

  const mutation = useMutation(
    () =>
      apiFetch(endpoint, {
        method: "POST",
        body: {},
      }),
    {
      onSuccess: (data) => {
        if (data?.url) {
          setIsRedirecting(true);
          billingNavigation.redirect(data.url);
        }
      },
      onError: (error) => {
        setIsRedirecting(false);
        if (error?.status === 409) {
          queryClient.invalidateQueries("user");
        }
        toast({
          title:
            error?.status === 409 ? "Your plan status changed" : errorTitle,
          description: error?.message || "Please try again in a moment.",
          status: error?.status === 409 ? "info" : "error",
          duration: 6000,
          isClosable: true,
        });
      },
    }
  );

  return {
    ...mutation,
    isLoading: mutation.isLoading || isRedirecting,
  };
}

export function useStartCheckout() {
  return useBillingRedirectMutation(
    "/api/billing/checkout",
    "Could not start checkout"
  );
}

export function useOpenBillingPortal() {
  return useBillingRedirectMutation(
    "/api/billing/portal",
    "Could not open billing portal"
  );
}
