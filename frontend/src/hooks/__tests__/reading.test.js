import { act, renderHook } from "@testing-library/react-hooks";

import { DEFAULT_READING, FONTS, normalizeReading, readingStyle, useReadingSettings } from "../reading";

beforeEach(() => window.localStorage.clear());

describe("reading settings", () => {
  it("defaults to the original article style", () => {
    expect(readingStyle(DEFAULT_READING)).toEqual({
      "--reading-font": 'Georgia, "Source Serif Pro", serif',
      "--reading-heading-font": "Inter, system-ui, sans-serif",
      "--reading-size": "1.25rem",
      "--reading-leading": 1.5,
      "--reading-measure": "65ch",
    });
  });

  it("keeps Inter headings with a serif font and matches them to a sans-serif one", () => {
    const heading = (font) => readingStyle({ ...DEFAULT_READING, font })["--reading-heading-font"];
    expect(heading("literata")).toBe("Inter, system-ui, sans-serif");
    expect(heading("atkinson")).toBe(FONTS.find((f) => f.id === "atkinson").stack);
  });

  it.each([null, "literata", 3, [], { font: "comic", size: 115, spacing: null }])(
    "falls back to the defaults for stored value %j",
    (stored) => expect(normalizeReading(stored)).toEqual(DEFAULT_READING)
  );

  it("keeps the valid parts of a stored value", () => {
    expect(normalizeReading({ font: "gone", size: 120 })).toEqual({ ...DEFAULT_READING, size: 120 });
  });

  it("remembers changes on this device and resets", () => {
    const first = renderHook(() => useReadingSettings());
    expect(first.result.current.isDefault).toBe(true);
    act(() => first.result.current.update({ font: "inter" }));
    act(() => first.result.current.update({ size: 140 }));

    const second = renderHook(() => useReadingSettings());
    expect(second.result.current.settings).toEqual({ font: "inter", size: 140, spacing: "normal" });
    expect(second.result.current.isDefault).toBe(false);

    act(() => second.result.current.update(DEFAULT_READING));
    expect(second.result.current.isDefault).toBe(true);
  });
});
