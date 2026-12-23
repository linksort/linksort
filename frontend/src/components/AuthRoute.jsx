import React from "react";
import { Route, Redirect } from "react-router-dom";

import AppLayout from "./AppLayout";
import AuthLayout from "./AuthLayout";
import { useUser } from "../hooks/auth";
import { getSignedInPath } from "../utils/billing";

function SmartLayout({ isAuthRequired, children }) {
  if (isAuthRequired) {
    return <AppLayout>{children}</AppLayout>;
  } else {
    return <AuthLayout>{children}</AuthLayout>;
  }
}

export default function AuthRoute({
  component: Component,
  isAuthRequired = false,
  ...rest
}) {
  const user = useUser();
  const shouldRedirect = isAuthRequired ? !user.id : !!user.id;

  return (
    <Route
      {...rest}
      render={({ location }) => {
        if (shouldRedirect) {
          return (
            <Redirect
              to={
                isAuthRequired
                  ? "/sign-in"
                  : getSignedInPath(user, location.search)
              }
            />
          );
        } else {
          return (
            <SmartLayout isAuthRequired={isAuthRequired}>
              <Component />
            </SmartLayout>
          );
        }
      }}
    />
  );
}
