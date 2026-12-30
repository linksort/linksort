import React from "react";
import { render, screen, fireEvent, waitFor } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { createMemoryHistory } from "history";
import { QueryClient, QueryClientProvider } from "react-query";
import { Route, Router } from "react-router-dom";

import AppLayout from "../AppLayout";
import LinkView from "../../pages/LinkView";
import { GlobalFiltersProvider } from "../../hooks/filters";
import { ViewSettingProvider } from "../../hooks/views";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(() => new Promise(() => {})),
}));

jest.mock("../../hooks/chat", () => ({
  ChatProvider: ({ children }) => children,
  useChatContext: () => ({}),
}));

jest.mock("../ChatSidepanel", () => () => null);
jest.mock("../SidebarFolderTree", () => () => null);

const user = {
  id: "u1",
  folderTree: { id: "root", name: "root", children: [] },
  tagTree: { name: "root", path: "root", children: [] },
  userTags: {},
};
const link = {
  id: "l1",
  title: "A slower sourdough",
  url: "https://slowloaf.example/sourdough",
  folderId: "root",
  createdAt: "2026-12-01T12:00:00Z",
  tagDetails: [],
  userTags: [],
};

function renderApp(path = "/", page = null) {
  const history = createMemoryHistory({ initialEntries: [path] });
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, staleTime: Infinity } },
  });
  queryClient.setQueryData("user", user);
  queryClient.setQueryData(["links", "detail", "l1"], link);
  render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <Router history={history}>
          <GlobalFiltersProvider>
            <ViewSettingProvider>
              <AppLayout>
                <input aria-label="Page field" />
                {page}
              </AppLayout>
            </ViewSettingProvider>
          </GlobalFiltersProvider>
        </Router>
      </QueryClientProvider>
    </ChakraProvider>
  );
  return history;
}

const press = (key, options) =>
  fireEvent.keyDown(document.activeElement, { key, ...options });
const place = (history) => history.location.pathname + history.location.search;

beforeEach(() => {
  window.localStorage.clear();
  window.scrollTo = jest.fn();
  window.open = jest.fn();
  window.HTMLElement.prototype.scrollIntoView = jest.fn();
});

describe("KeyboardShortcuts", () => {
  it.each([
    ["f", "/?favorite=1"],
    ["n", "/?annotated=1"],
    ["g", "/graph"],
    ["a", "/"],
  ])("goes somewhere with G then %s", (key, path) => {
    const history = renderApp("/account");
    press("g");
    press(key);
    expect(place(history)).toBe(path);
  });

  it("forgets G after another key", () => {
    const history = renderApp("/account");
    press("g");
    press("x");
    press("f");
    expect(place(history)).toBe("/account");
  });

  it("runs actions on an open link, and only there", () => {
    const history = renderApp("/links/l1");
    press("o");
    expect(window.open).toHaveBeenCalledWith(link.url, "_blank", "noopener");
    press("e");
    expect(place(history)).toBe("/links/l1/update");
    press("o");
    expect(window.open).toHaveBeenCalledTimes(1);
  });

  it("opens the switcher at a step, where Escape closes it", async () => {
    renderApp();
    press("n");
    expect(screen.getByRole("combobox")).toHaveAttribute(
      "placeholder",
      "Paste or type a URL"
    );
    expect(screen.queryByRole("button", { name: "Back" })).toBeNull();
    press("Escape");
    await waitFor(() => expect(screen.queryByRole("combobox")).toBeNull());
  });

  it("waits while someone types, holds a modifier or has a dialog open", () => {
    const history = renderApp("/links/l1");
    screen.getByLabelText("Page field").focus();
    press("e");
    press("?", { shiftKey: true });
    document.activeElement.blur();
    press("e", { ctrlKey: true });
    press("E", { shiftKey: true });
    expect(place(history)).toBe("/links/l1");
    expect(screen.queryByText("Single-key shortcuts")).toBeNull();

    press("?", { shiftKey: true });
    expect(screen.getByText("Single-key shortcuts")).toBeInTheDocument();
    press("e");
    expect(place(history)).toBe("/links/l1");
  });

  it("closes the Notebook drawer with B, but not while writing in it", async () => {
    renderApp(
      "/links/l1",
      <Route path="/links/:linkId">
        <LinkView />
      </Route>
    );
    press("b");
    const close = await screen.findByLabelText("Close notebook");
    screen.getByLabelText("Your note about this link").focus();
    press("b");
    close.focus();
    press("e");
    press("b", { ctrlKey: true });
    expect(screen.getByLabelText("Close notebook")).toBeInTheDocument();
    press("b");
    await waitFor(() =>
      expect(screen.queryByLabelText("Close notebook")).toBeNull()
    );
  });

  it("gives focus back after the help sheet gave way to the switcher", async () => {
    renderApp();
    // jsdom has no wide layout, so the sidebar's button counts as hidden.
    const start = screen.getByText("Quick switcher").closest("button");
    start.focus();
    press("?", { shiftKey: true });
    await waitFor(() => expect(start).not.toHaveFocus());
    press("k", { ctrlKey: true });
    await waitFor(() => expect(screen.getByRole("combobox")).toHaveFocus());
    await waitFor(() =>
      expect(screen.queryByText("Single-key shortcuts")).toBeNull()
    );
    press("Escape");
    await waitFor(() => expect(start).toHaveFocus());
  });

  it("can be turned off, slash included, and stays off", async () => {
    const history = renderApp("/links/l1");
    press("?", { shiftKey: true });
    fireEvent.click(screen.getByLabelText("Single-key shortcuts"));
    expect(screen.getAllByText("Off")).toHaveLength(12);
    press("Escape");
    await waitFor(() =>
      expect(screen.queryByText("Single-key shortcuts")).toBeNull()
    );
    press("e");
    press("?", { shiftKey: true });
    expect(place(history)).toBe("/links/l1");
    expect(screen.getByLabelText("Search links")).not.toHaveAttribute(
      "aria-keyshortcuts"
    );
    expect(window.localStorage.getItem("singleKeyShortcuts")).toBe("false");

    press("k", { ctrlKey: true });
    expect(screen.getByRole("combobox")).toBeInTheDocument();
  });
});
