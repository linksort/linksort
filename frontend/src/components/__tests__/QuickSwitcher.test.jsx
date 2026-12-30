import React from "react";
import {
  render,
  screen,
  fireEvent,
  waitFor,
  waitForElementToBeRemoved,
} from "@testing-library/react";
import { ChakraProvider, createStandaloneToast } from "@chakra-ui/react";
import { createMemoryHistory } from "history";
import { QueryClient, QueryClientProvider } from "react-query";
import { Router } from "react-router-dom";

import QuickSwitcher from "../QuickSwitcher";
import { GlobalFiltersProvider } from "../../hooks/filters";
import {
  QuickSwitcherProvider,
  useNotebookToggle,
} from "../../hooks/quickSwitcher";
import { ViewSettingProvider } from "../../hooks/views";
import apiFetch from "../../utils/apiFetch";
import { addRecent, RECENT_FOLDER } from "../../utils/recents";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
}));

jest.mock("../../hooks/chat", () => ({
  useChatContext: () => ({
    toggleChatVisible: jest.fn(),
    openChatDrawer: jest.fn(),
  }),
}));

const baking = { id: "f-baking", name: "Baking", children: [] };
const recipes = { id: "f-recipes", name: "Recipes", children: [baking] };
const user = {
  id: "u1",
  folderTree: { id: "root", name: "root", children: [recipes] },
  tagTree: {
    name: "root",
    path: "root",
    children: [{ name: "Food & Drink", path: "/Food & Drink", children: [] }],
  },
  userTags: { "café ideas": 1 },
};
const link = {
  id: "l1",
  title: "A slower sourdough",
  url: "https://slowloaf.example/sourdough",
  site: "slowloaf.example",
  folderId: "f-baking",
  isFavorite: false,
};

let responses;
let toggleNotebook;
let pageKeyDown;

function LinkPage() {
  useNotebookToggle(toggleNotebook);
  return <input aria-label="Page field" />;
}

function renderSwitcher(path = "/") {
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
              <QuickSwitcherProvider>
                <LinkPage />
                <QuickSwitcher />
              </QuickSwitcherProvider>
            </ViewSettingProvider>
          </GlobalFiltersProvider>
        </Router>
      </QueryClientProvider>
    </ChakraProvider>
  );
  return history;
}

const pressShortcut = (target = document.body) =>
  fireEvent.keyDown(target, { key: "k", ctrlKey: true });
const field = () => screen.getByRole("combobox");
const type = (value) => fireEvent.change(field(), { target: { value } });
const press = (key, options) => fireEvent.keyDown(field(), { key, ...options });
const optionNames = () =>
  screen.getAllByRole("option").map((o) => o.getAttribute("aria-label"));
const selectedName = () =>
  screen.getByRole("option", { selected: true }).getAttribute("aria-label");
const posts = () =>
  apiFetch.mock.calls.filter(([, options]) => options?.method);

beforeEach(() => {
  window.localStorage.clear();
  window.HTMLElement.prototype.scrollIntoView = jest.fn();
  window.open = jest.fn();
  toggleNotebook = jest.fn();
  pageKeyDown = jest.fn();
  document.addEventListener("keydown", pageKeyDown);
  responses = {
    "GET /api/links": () => ({ links: [link] }),
  };
  apiFetch.mockReset();
  apiFetch.mockImplementation(async (url, { method = "GET", body } = {}) => {
    const respond = responses[`${method} ${url.split("?")[0]}`];
    if (!respond) throw new Error(`Unexpected ${method} ${url}`);
    return respond(body);
  });
});

afterEach(() => {
  document.removeEventListener("keydown", pageKeyDown);
  // Toasts live outside the tree that each test renders.
  createStandaloneToast().closeAll();
});

describe("QuickSwitcher", () => {
  it("opens and closes with the shortcut, also from a field", async () => {
    renderSwitcher();
    pressShortcut(screen.getByLabelText("Page field"));
    expect(field()).toHaveFocus();
    pressShortcut(field());
    await waitForElementToBeRemoved(() => screen.queryByRole("combobox"));
  });

  it("lists recent places, then actions, before anything is typed", () => {
    addRecent("u1", { type: RECENT_FOLDER, id: "f-gone" });
    addRecent("u1", { type: RECENT_FOLDER, id: "f-baking" });
    renderSwitcher();
    pressShortcut();
    expect(optionNames().slice(0, 2)).toEqual([
      "Baking, in Recipes, folder",
      "New link…",
    ]);
  });

  it("filters folders and tags and goes to the one chosen", () => {
    const history = renderSwitcher("/?favorite=1");
    pressShortcut();
    type("bak");
    expect(selectedName()).toBe("Baking, in Recipes, folder");
    press("Enter");
    expect(history.location.search).toBe("?folder=f-baking");
  });

  it("moves with the arrow keys and wraps around", () => {
    renderSwitcher();
    pressShortcut();
    const names = optionNames();
    press("ArrowUp");
    expect(selectedName()).toBe(names[names.length - 1]);
    press("ArrowDown");
    expect(selectedName()).toBe(names[0]);
    expect(field()).toHaveAttribute(
      "aria-activedescendant",
      screen.getByRole("option", { selected: true }).id
    );
  });

  it("opens a link in Linksort, or the original with the modifier", async () => {
    const history = renderSwitcher();
    pressShortcut();
    type("sourdough");
    await screen.findByRole("option", { name: /A slower sourdough/ });
    press("Enter", { ctrlKey: true });
    expect(window.open).toHaveBeenCalledWith(link.url, "_blank", "noopener");
    expect(history.location.pathname).toBe("/");
    await waitForElementToBeRemoved(() => screen.queryByRole("combobox"));

    pressShortcut();
    type("sourdough");
    await screen.findByRole("option", { name: /A slower sourdough/ });
    press("Enter");
    expect(history.location.pathname).toBe("/links/l1");
  });

  it("falls back to the full search when nothing matches", async () => {
    responses["GET /api/links"] = () => ({ links: [] });
    const history = renderSwitcher();
    pressShortcut();
    type("zzz");
    expect(await screen.findByText("Nothing matches “zzz”.")).toBeVisible();
    press("Enter");
    expect(history.location.search).toBe("?search=zzz");
  });

  it("says so when links can't be loaded", async () => {
    responses["GET /api/links"] = () => {
      throw new Error("offline");
    };
    renderSwitcher();
    pressShortcut();
    type("zzz");
    expect(
      await screen.findByText("Links couldn't be loaded just now.")
    ).toBeVisible();
    expect(screen.queryByText(/Nothing matches/)).toBeNull();
  });

  it("saves a pasted address to a folder", async () => {
    responses["POST /api/links"] = () => ({ link, user });
    responses["PATCH /api/links/l1"] = () => ({ link, user });
    renderSwitcher();
    pressShortcut();
    type(link.url);
    press("ArrowDown");
    press("Enter");
    type("bak");
    press("Enter");
    await screen.findByText("Link saved to Baking");
    expect(posts()).toEqual([
      ["/api/links", { method: "POST", body: { url: link.url } }],
      ["/api/links/l1", { method: "PATCH", body: { folderId: "f-baking" } }],
    ]);
  });

  it("says when a link was saved but not filed", async () => {
    responses["POST /api/links"] = () => ({ link, user });
    responses["PATCH /api/links/l1"] = () => {
      throw new Error("offline");
    };
    renderSwitcher("/?folder=f-recipes");
    pressShortcut();
    type(link.url);
    press("ArrowDown");
    expect(selectedName()).toBe("Save to Recipes, The folder you're in");
    press("Enter");
    await screen.findByText("Link saved, but it couldn't be put in Recipes");
  });

  it("keeps the address in place when it can't be saved", async () => {
    responses["POST /api/links"] = () => {
      throw Object.assign(new Error(""), {
        url: "This link has already been saved.",
      });
    };
    renderSwitcher();
    pressShortcut();
    type(link.url);
    press("Enter");
    await screen.findByText("This link has already been saved.");
    expect(field()).toHaveValue(link.url);
    expect(field()).toHaveFocus();
  });

  it("takes a link out of its folder when \"No folder\" is typed", async () => {
    responses["PATCH /api/links/l1"] = () => ({ link, user });
    renderSwitcher("/links/l1");
    pressShortcut();
    type("move");
    press("Enter");
    type("No folder");
    expect(optionNames()).toEqual(["No folder"]);
    press("Enter");
    await waitFor(() =>
      expect(posts()).toEqual([
        ["/api/links/l1", { method: "PATCH", body: { folderId: "root" } }],
      ])
    );
  });

  it("offers a new folder after the ones that match in part", () => {
    renderSwitcher("/links/l1");
    pressShortcut();
    type("move");
    press("Enter");
    type("rec");
    expect(optionNames()).toEqual([
      "Recipes, folder",
      "Baking, in Recipes, folder, Current folder",
      "Create folder “rec” and move it here",
    ]);
    type("recipes");
    expect(optionNames()).not.toContain(
      "Create folder “recipes” and move it here"
    );
  });

  it("creates a folder and goes to it", async () => {
    const created = { id: "f-new", name: "Podcasts", children: [] };
    responses["POST /api/folders"] = () => ({
      user: {
        ...user,
        folderTree: { ...user.folderTree, children: [recipes, created] },
      },
    });
    const history = renderSwitcher();
    pressShortcut();
    type("new folder");
    press("Enter");
    type("Podcasts");
    press("Enter");
    await waitFor(() =>
      expect(history.location.search).toBe("?folder=f-new")
    );
  });

  it("goes back a step with Escape, then closes", async () => {
    renderSwitcher();
    pressShortcut();
    type("new link");
    press("Enter");
    expect(field()).toHaveAttribute("placeholder", "Paste or type a URL");
    press("Escape");
    expect(field()).toHaveValue("new link");
    press("Escape");
    await waitForElementToBeRemoved(() => screen.queryByRole("combobox"));
  });

  it("keeps its keys from the page underneath", () => {
    renderSwitcher();
    pressShortcut();
    pageKeyDown.mockClear();
    press("Escape");
    press("Enter");
    press("/");
    expect(pageKeyDown).not.toHaveBeenCalled();
  });

  it("leads with the open link's actions", async () => {
    renderSwitcher("/links/l1");
    pressShortcut();
    expect(optionNames().slice(0, 3)).toEqual([
      "Open the original page",
      "Add to favorites",
      "Move to a folder…",
    ]);
    type("notebook");
    press("Enter");
    await waitFor(() => expect(toggleNotebook).toHaveBeenCalledTimes(1), {
      timeout: 4000,
    });
  });
});
