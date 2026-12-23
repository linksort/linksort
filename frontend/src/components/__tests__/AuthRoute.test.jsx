import React from "react";
import { fireEvent, render, screen } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { MemoryRouter, Route, Switch } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "react-query";

import AuthRoute from "../AuthRoute";
import ChangePassword from "../../pages/ChangePassword";
import SignIn from "../../pages/SignIn";
import SignUp from "../../pages/SignUp";
import apiFetch from "../../utils/apiFetch";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
  csrfStore: { get: () => "mock-csrf" },
}));

jest.mock("marked", () => ({ marked: (text) => text }));

const USER = { id: "user-1", billing: { enabled: true, status: "none" } };

function renderAt(path, user = {}) {
  window.__SERVER_DATA__ = { user };
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, staleTime: Infinity } },
  });

  render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <MemoryRouter initialEntries={[path]}>
          <Switch>
            <AuthRoute path="/change-password" component={ChangePassword} />
            <AuthRoute path="/sign-in" component={SignIn} />
            <AuthRoute path="/sign-up" component={SignUp} />
            <Route
              render={({ location }) => (
                <p>
                  at {location.pathname}
                  {location.search}
                </p>
              )}
            />
          </Switch>
        </MemoryRouter>
      </QueryClientProvider>
    </ChakraProvider>
  );
}

function submit() {
  apiFetch.mockResolvedValueOnce({ user: USER });
  fireEvent.click(screen.getByRole("button", { name: "Submit" }));
}

describe("signing up and signing in", () => {
  beforeEach(() => apiFetch.mockReset());
  afterEach(() => {
    window.__SERVER_DATA__ = {};
  });

  it.each([
    ["/sign-up", "at /"],
    ["/sign-in", "at /"],
    ["/sign-up?plan=plus", "at /account?billing=start"],
    ["/sign-in?plan=plus", "at /account?billing=start"],
  ])("continues from %s", async (path, destination) => {
    renderAt(path);
    submit();
    expect(await screen.findByText(destination)).toBeInTheDocument();
  });

  it("keeps the chosen plan when switching between the two pages", async () => {
    renderAt("/sign-up?plan=plus");
    fireEvent.click(
      screen.getByRole("link", { name: "Already have an account? Sign in." })
    );
    expect(
      screen.getByRole("heading", { name: "Sign in" })
    ).toBeInTheDocument();
    submit();
    expect(
      await screen.findByText("at /account?billing=start")
    ).toBeInTheDocument();
  });

  it("keeps reset details out of the header link", () => {
    renderAt("/change-password?s=SIG&t=1&u=me%40example.com");
    expect(screen.getByRole("link", { name: "Sign in" })).toHaveAttribute(
      "href",
      "/sign-in"
    );
  });

  it.each(["/sign-up", "/sign-in"])(
    "carries over only the plan from %s",
    (path) => {
      renderAt(`${path}?plan=plus&s=SIG&u=me%40example.com`);
      const other = path === "/sign-up" ? "/sign-in" : "/sign-up";
      const links = screen
        .getAllByRole("link")
        .map((link) => link.getAttribute("href"))
        .filter((href) => href.startsWith(other));
      expect(links).toEqual([`${other}?plan=plus`, `${other}?plan=plus`]);
    }
  );

  it("sends someone already signed in straight on", () => {
    renderAt("/sign-up?plan=plus", USER);
    expect(screen.getByText("at /account?billing=start")).toBeInTheDocument();
  });
});
