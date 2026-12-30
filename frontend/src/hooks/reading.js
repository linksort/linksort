import { useMemo } from "react";

import { useLocalStorage } from "./localStorage";

const INTER = "Inter, system-ui, sans-serif";

export const FONTS = [
  // Today's face and measure, so nothing moves until a setting is changed.
  { id: "georgia", group: "Serif", name: "Georgia", stack: 'Georgia, "Source Serif Pro", serif', measure: "65ch" },
  { id: "literata", group: "Serif", name: "Literata", stack: "Literata, Georgia, serif" },
  { id: "source-serif", group: "Serif", name: "Source Serif", stack: '"Source Serif 4", Georgia, serif' },
  { id: "inter", group: "Sans-serif", name: "Inter", stack: INTER },
  { id: "source-sans", group: "Sans-serif", name: "Source Sans", stack: `"Source Sans 3", ${INTER}` },
  { id: "atkinson", group: "Sans-serif", name: "Atkinson", stack: `"Atkinson Hyperlegible Next", ${INTER}` },
];

/** Percentages of the 1.25rem reading size. */
export const SIZES = [80, 90, 100, 110, 120, 140, 160];

export const SPACINGS = [
  { id: "compact", name: "Compact", value: 1.35 },
  { id: "normal", name: "Normal", value: 1.5 },
  { id: "relaxed", name: "Relaxed", value: 1.8 },
];

export const DEFAULT_READING = { font: "georgia", size: 100, spacing: "normal" };

/** Whatever was stored, with anything missing or unknown put back to the default. */
export function normalizeReading(stored) {
  const { font, size, spacing } = stored || {};
  return {
    font: FONTS.some((f) => f.id === font) ? font : DEFAULT_READING.font,
    size: SIZES.includes(size) ? size : DEFAULT_READING.size,
    spacing: SPACINGS.some((s) => s.id === spacing) ? spacing : DEFAULT_READING.spacing,
  };
}

/** The custom properties that `.prose-reading` (theme/prose.css) reads. */
export function readingStyle({ font, size, spacing }) {
  const face = FONTS.find((f) => f.id === font);
  return {
    "--reading-font": face.stack,
    "--reading-heading-font": face.group === "Serif" ? INTER : face.stack,
    "--reading-size": `${size / 80}rem`,
    "--reading-leading": SPACINGS.find((s) => s.id === spacing).value,
    "--reading-measure": face.measure || "40em",
  };
}

/** The reader's font, size and spacing, kept on this device. */
export function useReadingSettings() {
  const [stored, setStored] = useLocalStorage("readingSettings", DEFAULT_READING);

  return useMemo(() => {
    const settings = normalizeReading(stored);
    return {
      settings,
      style: readingStyle(settings),
      isDefault: Object.keys(DEFAULT_READING).every((k) => settings[k] === DEFAULT_READING[k]),
      update: (patch) => setStored({ ...settings, ...patch }),
    };
  }, [stored, setStored]);
}
