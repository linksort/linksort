import React from "react";
import { render, screen, fireEvent } from "@testing-library/react";
import { ChakraProvider } from "@chakra-ui/react";
import { createMemoryHistory } from "history";
import { QueryClient, QueryClientProvider } from "react-query";
import { Router } from "react-router-dom";

import Header from "../Header";
import QuickSwitcher from "../QuickSwitcher";
import { GlobalFiltersProvider } from "../../hooks/filters";
import { QuickSwitcherProvider } from "../../hooks/quickSwitcher";
import { ViewSettingProvider } from "../../hooks/views";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(() => new Promise(() => {})),
}));

jest.mock("../../hooks/chat", () => ({ useChatContext: () => ({}) }));
jest.mock("../ChatSidepanel", () => () => null);
jest.mock("../SidebarFolderTree", () => () => null);

// Without the slide, whether the menu is open shows at once.
jest.mock("@chakra-ui/react", () => ({
  ...jest.requireActual("@chakra-ui/react"),
  Drawer: ({ isOpen, children }) => (isOpen ? children : null),
  DrawerOverlay: () => null,
  DrawerContent: ({ children }) => children,
}));

const user = {
  id: "u1",
  folderTree: { id: "root", name: "root", children: [] },
  tagTree: { name: "root", path: "root", children: [] },
  userTags: {},
};

function renderHeader(path) {
  const history = createMemoryHistory({ initialEntries: [path] });
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, staleTime: Infinity } },
  });
  queryClient.setQueryData("user", user);
  render(
    <ChakraProvider>
      <QueryClientProvider client={queryClient}>
        <Router history={history}>
          <GlobalFiltersProvider>
            <ViewSettingProvider>
              <QuickSwitcherProvider>
                <Header isChatVisible={false} onToggleChat={() => {}} />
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

const menuSearch = () => screen.queryByLabelText("Search links");

beforeEach(() => {
  window.localStorage.clear();
  window.HTMLElement.prototype.scrollIntoView = jest.fn();
});

describe("Header menu", () => {
  it("stays open when its search field is cleared", () => {
    const history = renderHeader("/?search=tide");
    fireEvent.click(screen.getByLabelText("Open menu"));
    fireEvent.click(screen.getByLabelText("Clear search"));
    expect(history.location.search).toBe("");
    expect(menuSearch()).toHaveFocus();
  });

  it("closes when the quick switcher goes somewhere", () => {
    const history = renderHeader("/");
    fireEvent.click(screen.getByLabelText("Open menu"));
    expect(menuSearch()).toBeInTheDocument();
    fireEvent.keyDown(document.body, { key: "k", ctrlKey: true });
    const field = screen.getByRole("combobox");
    fireEvent.change(field, { target: { value: "favorites" } });
    fireEvent.keyDown(field, { key: "Enter" });
    expect(history.location.search).toBe("?favorite=1");
    expect(menuSearch()).toBeNull();
  });
});
