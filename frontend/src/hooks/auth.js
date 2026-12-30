import { useMutation, useQuery, useQueryClient } from "react-query";
import { useHistory } from "react-router-dom";

import { SIGNUP_EVENT, trackEvent } from "../utils/analytics";
import apiFetch from "../utils/apiFetch";
import { clearRecents } from "../utils/recents";

const USER_SHAPE = {
  folderTree: { id: "root", name: "root", children: [] },
  id: false,
};

export function useUser() {
  const { data } = useQuery("user", () => apiFetch("/api/users").then(data => data.user), {
    initialData: () => {
      return Object.assign({}, USER_SHAPE, window.__SERVER_DATA__.user);
    },
    enabled: true,
  });

  return data;
}

/*
 * @param {Object} payload
 * @param {string} payload.email
 * @param {string} payload.password
 */
export function useSignIn() {
  const queryClient = useQueryClient();

  return useMutation(
    (payload) =>
      apiFetch(`/api/users/sessions`, {
        body: payload,
        method: "POST",
      }),
    {
      onSuccess: (data) => {
        queryClient.setQueryData("user", data?.user);
        // AuthRoute redirects once there is a user.
      },
    }
  );
}

export function useSignOut() {
  const history = useHistory();
  const queryClient = useQueryClient();

  return useMutation(
    () =>
      apiFetch(`/api/users/sessions`, {
        method: "DELETE",
      }),
    {
      onSuccess: () => {
        window.__SERVER_DATA__ = {};
        clearRecents();
        queryClient.setQueryData("user", USER_SHAPE);
        history.push("/sign-in");
        window.location.reload();
      },
    }
  );
}

/*
 * @param {Object} payload
 * @param {string} payload.email
 * @param {string} payload.password
 */
export function useSignUp() {
  const queryClient = useQueryClient();

  return useMutation(
    (payload) =>
      apiFetch(`/api/users`, {
        body: payload,
        method: "POST",
      }),
    {
      onSuccess: (data) => {
        trackEvent(SIGNUP_EVENT);
        queryClient.setQueryData("user", data.user);
        // AuthRoute redirects once there is a user.
      },
    }
  );
}

/*
 * @param {Object} payload
 * @param {string} payload.email
 */
export function useForgotPassword() {
  const history = useHistory();

  return useMutation(
    (payload) =>
      apiFetch(`/api/users/forgot-password`, {
        body: payload,
        method: "POST",
      }),
    {
      onSuccess: () => {
        history.push("/forgot-password-sent-email");
      },
    }
  );
}

/*
 * @param {Object} payload
 * @param {string} payload.email
 * @param {string} payload.password
 * @param {string} payload.signature
 * @param {string} payload.timestamp
 */
export function useChangePassword() {
  const history = useHistory();
  const queryClient = useQueryClient();

  return useMutation(
    (payload) =>
      apiFetch(`/api/users/change-password`, {
        body: payload,
        method: "POST",
      }),
    {
      onSuccess: (data) => {
        queryClient.setQueryData("user", data.user);
        history.push("/");
      },
    }
  );
}

export function useUpdateUser() {
  const queryClient = useQueryClient();

  return useMutation(
    (payload) =>
      apiFetch(`/api/users`, {
        body: payload,
        method: "PATCH",
      }),
    {
      onSuccess: (data) => {
        queryClient.setQueryData("user", data.user);
      },
    }
  );
}

/*
 * The mutation takes whether AI may be used in this account.
 */
export function useSetAIConsent() {
  const queryClient = useQueryClient();

  return useMutation(
    (allowed) =>
      apiFetch(`/api/users/ai-consent`, {
        body: { allowed },
        method: "PUT",
      }),
    {
      onSuccess: (data) => {
        queryClient.setQueryData("user", data.user);
      },
    }
  );
}

export function useDeleteUser() {
  const history = useHistory();
  const queryClient = useQueryClient();

  return useMutation(
    () =>
      apiFetch(`/api/users`, {
        method: "DELETE",
      }),
    {
      onSuccess: () => {
        window.__SERVER_DATA__ = {};
        clearRecents();
        queryClient.setQueryData("user", USER_SHAPE);
        history.push("/sign-in");
        window.location.reload();
      },
    }
  );
}
