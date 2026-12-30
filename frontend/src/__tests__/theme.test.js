import fs from "fs";
import path from "path";

import theme, {
  darkColors,
  darkModeStyles,
  DARK_MODE_QUERY,
} from "../theme/theme";
import splashTheme, {
  darkColors as splashDarkColors,
  darkModeStyles as splashDarkModeStyles,
} from "../../../splash/src/theme/theme";

const AA_TEXT = 4.5;
const AA_NON_TEXT = 3;

const lookUp = (colors, token) =>
  token.split(".").reduce((value, key) => value && value[key], colors);

// "gray.800" in the dark theme, falling back to the value both themes share.
const dark = (token) => lookUp(darkColors, token) || lookUp(theme.colors, token);

// The names a theme's CSS variables are made from: "surface", "gray-800".
const colorNames = (colors) =>
  Object.entries(colors).flatMap(([name, value]) =>
    typeof value === "string"
      ? [name]
      : Object.keys(value).map((shade) => `${name}-${shade}`)
  );

function luminance(hex) {
  const [r, g, b] = [1, 3, 5].map((i) => {
    const channel = parseInt(hex.slice(i, i + 2), 16) / 255;
    return channel <= 0.03928
      ? channel / 12.92
      : ((channel + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function contrast(a, b) {
  const [light, darker] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (light + 0.05) / (darker + 0.05);
}

const pairs = (foregrounds, backgrounds) =>
  foregrounds.flatMap((fg) => backgrounds.map((bg) => [fg, bg]));

describe("dark theme contrast", () => {
  it.each([
    // Text on the page, panels, resting fills and hover fills.
    ...pairs(
      ["gray.500", "gray.600", "gray.700", "gray.800", "gray.900", "link", "danger", "red.500"],
      ["surface", "gray.50", "gray.100", "gray.200"]
    ),
    // Placeholders and separators, which only sit on the quiet backgrounds.
    ...pairs(["gray.400"], ["surface", "gray.50"]),
    // Pressed gray buttons.
    ["gray.800", "gray.300"],
    // Outline and ghost brand buttons: resting, hovered, pressed.
    ...pairs(["brandText"], ["surface", "gray.50", "brand.50", "brand.100"]),
    ...pairs(["gray.600", "gray.800"], ["brand.25", "brand.50", "brand.100"]),
    // Labels on solid fills, which stay white.
    ...pairs(
      ["white"],
      ["brand.500", "brand.600", "brand.700", "dangerSolid", "dangerSolidHover", "dangerSolidActive", "red.800"]
    ),
    // Highlighted text, resting and selected; the error notice; tooltips.
    ...pairs(["gray.800"], ["highlight.100", "highlight.200"]),
    ["danger", "red.50"],
    ["surface", "gray.800"],
  ])("%s on %s is readable", (fg, bg) => {
    expect(contrast(dark(fg), dark(bg))).toBeGreaterThanOrEqual(AA_TEXT);
  });

  it.each([
    ...pairs(["fieldBorder", "fieldBorderHover", "accent", "primary"], ["surface", "gray.50", "gray.100"]),
    ["green.600", "surface"],
    ["white", "green.600"],
    ["red.800", "surface"],
    ["brand.500", "surface"],
  ])("%s is visible against %s", (fg, bg) => {
    expect(contrast(dark(fg), dark(bg))).toBeGreaterThanOrEqual(AA_NON_TEXT);
  });
});

describe("dark theme variables", () => {
  const variables =
    darkModeStyles[`@media ${DARK_MODE_QUERY}`][":root:root"];

  it("only redefines colors the light theme has", () => {
    const lightNames = colorNames(theme.colors);
    const darkNames = Object.keys(variables).map((name) =>
      name.replace("--chakra-colors-", "")
    );

    expect(darkNames).toContain("gray-800");
    expect(lightNames).toEqual(expect.arrayContaining(darkNames));
  });

  it.each(["public/index.html", "../handler/oauth/templates/oauth.html"])(
    "%s uses the same page color",
    (file) => {
      const html = fs.readFileSync(path.join(__dirname, "../..", file), "utf8");
      expect(html.toLowerCase()).toContain(
        `background-color: ${darkColors.surface.toLowerCase()}`
      );
    }
  );
});

// The marketing site keeps its own copy of the palette.
describe("splash dark theme", () => {
  const { fadeStart, fadeEnd, pillEdge, ...shared } = splashDarkColors;

  it("uses the web app's values", () => {
    expect(darkColors).toMatchObject(shared);
  });

  it("only redefines colors its light theme has", () => {
    const variables =
      splashDarkModeStyles[`@media ${DARK_MODE_QUERY}`][":root:root"];
    const darkNames = Object.keys(variables).map((name) =>
      name.replace("--chakra-colors-", "")
    );

    expect(colorNames(splashTheme.colors)).toEqual(
      expect.arrayContaining(darkNames)
    );
  });

  it("keeps white text readable across the fade", () => {
    [fadeStart, fadeEnd].forEach((color) =>
      expect(contrast("#FFFFFF", color)).toBeGreaterThanOrEqual(AA_TEXT)
    );
  });
});
