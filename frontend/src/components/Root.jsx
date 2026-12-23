import React from "react";
import { BrowserRouter, Switch } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";
import { ChakraProvider } from "@chakra-ui/react";
import { extendTheme } from "@chakra-ui/react";
import { createBreakpoints } from "@chakra-ui/theme-tools";
import { HTML5Backend } from "react-dnd-html5-backend";
import { DndProvider } from "react-dnd";

import "../theme/prose.css";
import "../theme/shepherd.css";
import theme, { darkModeStyles } from "../theme/theme";

import AuthRoute from "./AuthRoute";
import SignIn from "../pages/SignIn";
import SignUp from "../pages/SignUp";
import ForgotPassword from "../pages/ForgotPassword";
import ForgotPasswordSentEmail from "../pages/ForgotPasswordSentEmail";
import ChangePassword from "../pages/ChangePassword";
import Home from "../pages/Home";
import LinkUpdate from "../pages/LinkUpdate";
import LinkView from "../pages/LinkView";
import Extensions from "../pages/Extensions";
import Account from "../pages/Account";
import Graph from "../pages/Graph";
import { ViewSettingProvider } from "../hooks/views";
import { GlobalFiltersProvider } from "../hooks/filters";
import { getScrollbarWidth } from "../utils/styles";

const chakraTheme = extendTheme({
  ...theme,
  breakpoints: createBreakpoints(theme.breakpoints),
  styles: {
    global: () => {
      const base = {
        ...darkModeStyles,
        body: { color: "gray.800", bg: "surface" },
        "::selection": { background: "brand.50", color: "gray.900" },
      };

      // Make scrollbars look less bad when shown.
      if (getScrollbarWidth() > 0) {
        return {
          ...base,
          "::-webkit-scrollbar": {
            background: "transparent",
            width: "10px",
            height: "10px",
          },
          "::-webkit-scrollbar-thumb": {
            background: "gray.200",
            borderRadius: "5px",
            border: "2px solid",
            borderColor: "surface",
          },
          "::-webkit-scrollbar-thumb:hover": {
            background: "gray.300",
          },
          "::-webkit-scrollbar-track": {
            background: "transparent",
          },
        };
      }

      return base;
    },
  },
});

const queryClient = new QueryClient();

export default function App() {
  return (
    <ChakraProvider theme={chakraTheme}>
      <GlobalFiltersProvider>
        <QueryClientProvider client={queryClient}>
          <DndProvider backend={HTML5Backend}>
            <ViewSettingProvider>
              <BrowserRouter>
                <Switch>
                  <AuthRoute
                    isAuthRequired={false}
                    path="/sign-in"
                    component={SignIn}
                  />
                  <AuthRoute
                    isAuthRequired={false}
                    path="/sign-up"
                    component={SignUp}
                  />
                  <AuthRoute
                    isAuthRequired={false}
                    path="/forgot-password"
                    component={ForgotPassword}
                  />
                  <AuthRoute
                    isAuthRequired={false}
                    path="/forgot-password-sent-email"
                    component={ForgotPasswordSentEmail}
                  />
                  <AuthRoute
                    isAuthRequired={false}
                    path="/change-password"
                    component={ChangePassword}
                  />
                  <AuthRoute
                    isAuthRequired={true}
                    path="/links/:linkId/update"
                    component={LinkUpdate}
                  />
                  <AuthRoute
                    isAuthRequired={true}
                    path="/links/:linkId"
                    component={LinkView}
                  />
                  <AuthRoute
                    isAuthRequired={true}
                    path="/graph"
                    component={Graph}
                  />
                  <AuthRoute
                    isAuthRequired={true}
                    path="/extensions"
                    component={Extensions}
                  />
                  <AuthRoute
                    isAuthRequired={true}
                    path="/account"
                    component={Account}
                  />
                  <AuthRoute isAuthRequired={true} path="/" component={Home} />
                </Switch>
              </BrowserRouter>
            </ViewSettingProvider>
          </DndProvider>
        </QueryClientProvider>
      </GlobalFiltersProvider>
    </ChakraProvider>
  );
}
