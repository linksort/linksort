import { renderHook, act } from "@testing-library/react-hooks";
import { QueryClient, QueryClientProvider, setLogger } from "react-query";

import apiFetch from "../../utils/apiFetch";
import { useLinkOperations } from "../links";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
}));

const mockToast = jest.fn();
jest.mock("@chakra-ui/react", () => ({
  useToast: () => mockToast,
}));

jest.mock("react-router-dom", () => ({
  useHistory: () => ({ push: jest.fn(), location: { pathname: "/" } }),
  useLocation: () => ({ pathname: "/", search: "" }),
}));

const LINK = { id: "link-1", title: "An article", isSummarized: false };

// react-query logs rejected mutations; these tests reject on purpose.
setLogger({ log: () => {}, warn: () => {}, error: () => {} });

describe("useLinkOperations", () => {
  let queryClient;
  let wrapper;

  beforeEach(() => {
    jest.clearAllMocks();
    queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
    });
    wrapper = ({ children }) => (
      <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
    );
    queryClient.setQueryData(["links", "detail", LINK.id], { ...LINK });
  });

  describe("handleGenerateSummary", () => {
    // LinkView calls this from an effect and cannot await it, so a failure
    // must end in the toast, not in a rejected promise nobody handles.
    it("reports a failed summary with a toast instead of a rejected promise", async () => {
      apiFetch.mockRejectedValueOnce(Object.assign(new Error(), { message: "Forbidden" }));

      const { result } = renderHook(() => useLinkOperations(LINK), { wrapper });

      let outcome;
      await act(async () => {
        outcome = await Promise.resolve(result.current.handleGenerateSummary()).then(
          () => "no rejection",
          (error) => `rejected with ${error}`
        );
      });

      expect(outcome).toBe("no rejection");
      expect(apiFetch).toHaveBeenCalledWith(`/api/links/${LINK.id}/summarize`, {
        method: "POST",
        body: {},
      });
      expect(mockToast).toHaveBeenCalledWith(
        expect.objectContaining({ title: "Error: Forbidden", status: "error" })
      );
      // Marked as summarized so that LinkView does not ask again in a loop.
      expect(queryClient.getQueryData(["links", "detail", LINK.id]).isSummarized).toBe(true);
    });

    it("stores the summarized link", async () => {
      const summarized = { ...LINK, isSummarized: true, summary: "A summary." };
      apiFetch.mockResolvedValueOnce({ link: summarized });

      const { result } = renderHook(() => useLinkOperations(LINK), { wrapper });

      await act(async () => {
        result.current.handleGenerateSummary();
      });

      expect(queryClient.getQueryData(["links", "detail", LINK.id])).toEqual(summarized);
      expect(mockToast).toHaveBeenCalledWith(
        expect.objectContaining({ title: "Summary generated", status: "success" })
      );
    });
  });
});
