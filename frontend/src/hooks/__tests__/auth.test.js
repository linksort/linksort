import React from "react";
import { act, renderHook } from "@testing-library/react-hooks";
import { QueryClient, QueryClientProvider } from "react-query";

import { useSignUp } from "../auth";
import apiFetch from "../../utils/apiFetch";

jest.mock("../../utils/apiFetch", () => ({
  __esModule: true,
  default: jest.fn(),
}));

const PAYLOAD = { email: "a@example.com", firstName: "A", password: "secret" };

function renderSignUp() {
  const client = new QueryClient();
  return renderHook(() => useSignUp(), {
    wrapper: ({ children }) => (
      <QueryClientProvider client={client}>{children}</QueryClientProvider>
    ),
  });
}

describe("useSignUp", () => {
  beforeEach(() => {
    apiFetch.mockReset();
    window.plausible = jest.fn();
  });

  afterEach(() => {
    delete window.plausible;
  });

  it("reports a sign-up once the account exists, with only the event name", async () => {
    apiFetch.mockResolvedValueOnce({ user: { id: "1" } });
    const { result } = renderSignUp();
    expect(window.plausible).not.toHaveBeenCalled();

    await act(() => result.current.mutateAsync(PAYLOAD));

    expect(window.plausible.mock.calls).toEqual([["Signup"]]);
  });

  it("reports nothing when sign-up fails", async () => {
    apiFetch.mockRejectedValueOnce(new Error("taken"));
    const { result } = renderSignUp();

    await act(() => result.current.mutateAsync(PAYLOAD).catch(() => {}));

    expect(window.plausible).not.toHaveBeenCalled();
  });
});
