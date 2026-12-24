import { keyframes } from "@chakra-ui/react";

const sans = `"Inter", system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Helvetica Neue", sans-serif`;
const serif = `Georgia, "Source Serif Pro", serif`;
const mono = `SFMono-Regular,Menlo,Monaco,Consolas,"Liberation Mono","Courier New",monospace`;

export const HEADER_HEIGHT = "4rem";
export const HEADER_HEIGHT_MOBILE = "3.5rem";
export const FOOTER_HEIGHT = "8rem";

export const DARK_MODE_QUERY = "(prefers-color-scheme: dark)";

// Chakra's own version of this writes the light grays in as fixed values.
const skeletonPulse = keyframes`
  from {
    border-color: var(--chakra-colors-gray-100);
    background: var(--chakra-colors-gray-100);
  }
  to {
    border-color: var(--chakra-colors-gray-400);
    background: var(--chakra-colors-gray-400);
  }
`;

const theme = {
  breakpoints: {
    sm: "640px",
    md: "768px",
    lg: "1024px",
    xl: "1280px",
  },

  fonts: {
    sans: sans,
    serif: serif,
    heading: sans,
    body: sans,
    mono: mono,
  },

  shadows: {
    outline: "0 0 0 3px #80a9ff",
    // Panel glow: the one shadow for things that float (menus, popovers).
    float: "rgba(0, 0, 0, 0.1) 0px 8px 24px -4px",
  },

  components: {
    Input: {
      defaultProps: {
        focusBorderColor: "accent",
      },
      variants: {
        outline: {
          field: {
            borderColor: "fieldBorder",
            _hover: { borderColor: "fieldBorderHover" },
          },
        },
      },
    },
    Textarea: {
      defaultProps: {
        focusBorderColor: "accent",
      },
      variants: {
        outline: {
          borderColor: "fieldBorder",
          _hover: { borderColor: "fieldBorderHover" },
        },
      },
    },
    Button: {
      baseStyle: {
        borderRadius: "lg",
        fontWeight: "semibold",
        // Show the ring for keyboard users only; a click should not leave a halo.
        _focus: { boxShadow: "none" },
        _focusVisible: { boxShadow: "outline" },
      },
      variants: {
        // Chakra's default gray solid is a flat mid-gray; our controls are
        // Paper Edge chips with Ink text and a one-step darker hover.
        solid: (props) =>
          props.colorScheme === "gray"
            ? {
                bg: "gray.100",
                color: "gray.800",
                _hover: { bg: "gray.200", _disabled: { bg: "gray.100" } },
                _active: { bg: "gray.300" },
              }
            : props.colorScheme === "red"
            ? {
                bg: "dangerSolid",
                _hover: { bg: "dangerSolidHover", _disabled: { bg: "dangerSolid" } },
                _active: { bg: "dangerSolidActive" },
              }
            : {},
        outline: (props) =>
          props.colorScheme === "gray"
            ? {
                borderColor: "gray.200",
                color: "gray.800",
                _hover: { bg: "gray.50" },
                _active: { bg: "gray.100" },
              }
            : props.colorScheme === "brand"
            ? { color: "brandText" }
            : {},
        ghost: (props) =>
          props.colorScheme === "gray"
            ? {
                color: "gray.800",
                _hover: { bg: "gray.100" },
                _active: { bg: "gray.200" },
              }
            : props.colorScheme === "brand"
            ? { color: "brandText" }
            : {},
      },
    },
    Menu: {
      baseStyle: {
        list: {
          bg: "surface",
          borderColor: "gray.200",
          borderRadius: "lg",
          boxShadow: "rgba(0, 0, 0, 0.1) 0px 8px 24px -4px",
          py: 1,
        },
        item: {
          fontSize: "sm",
          _focus: { bg: "gray.100" },
          _active: { bg: "gray.200" },
        },
      },
    },
    Popover: {
      baseStyle: {
        content: {
          "--popper-bg": "var(--chakra-colors-surface)",
          borderColor: "gray.200",
          borderRadius: "xl",
          boxShadow: "rgba(0, 0, 0, 0.12) 0px 12px 32px -8px",
          _focus: { boxShadow: "rgba(0, 0, 0, 0.12) 0px 12px 32px -8px" },
        },
        header: { borderBottomColor: "gray.100", fontWeight: "semibold" },
        body: { py: 4 },
      },
    },
    Modal: {
      baseStyle: {
        dialog: {
          bg: "surface",
          borderRadius: "xl",
          boxShadow: "rgba(0, 0, 0, 0.16) 0px 16px 48px -8px",
        },
      },
    },
    Drawer: {
      baseStyle: {
        dialog: { bg: "surface" },
      },
    },
    CloseButton: {
      baseStyle: {
        _hover: { bg: "closeHover" },
        _active: { bg: "closeActive" },
      },
    },
    Skeleton: {
      baseStyle: ({ speed }) => ({
        borderColor: "gray.100",
        background: "gray.400",
        animation: `${speed}s linear infinite alternate ${skeletonPulse}`,
      }),
    },
    Tooltip: {
      baseStyle: {
        bg: "gray.800",
        "--popper-arrow-bg": "var(--chakra-colors-gray-800)",
        color: "surface",
        borderRadius: "md",
        fontSize: "xs",
        px: 2,
        py: 1,
      },
    },
    Alert: {
      variants: {
        solid: {
          container: {
            bg: "brand.500",
          },
        },
      },
    },
  },

  colors: {
    transparent: "transparent",
    current: "currentColor",
    black: "#000000",
    white: "#FFFFFF",

    primary: "#558cff", // brand.300
    accent: "#80a9ff", // brand.200

    // Colors named for their job. Use these, not white, brand.500 or red.800,
    // wherever the dark theme needs a different answer: `white` and
    // `brand.500` are the same in both themes (a label on a solid button and
    // the button itself), while `surface` and `link` change.
    surface: "#FFFFFF", // panels, cards, menus, fields
    link: "#0a52ff", // blue text, icons and spinners; brand.500
    brandText: "#0042cc", // outline and ghost button labels; brand.600
    fieldBorder: "#DDDDDD", // edge of a text field; gray.200
    fieldBorderHover: "#CCCCCC", // gray.300
    danger: "#ca2e48", // red text; red.800
    dangerSolid: "#e7a0ac", // red button fill; red.500
    dangerSolidHover: "#e18595", // red.600
    dangerSolidActive: "#d86477", // red.700
    faviconPlate: "transparent",
    closeHover: "rgba(0, 0, 0, 0.06)", // blackAlpha.100
    closeActive: "rgba(0, 0, 0, 0.08)", // blackAlpha.200

    // Highlighter yellow: the one non-blue, non-gray color in the chrome,
    // reserved for text the user highlighted (article marks, quote edges,
    // the Notebook's cards). 100 is the resting fill (11.3:1 with gray.800,
    // 5.1:1 with gray.600); 200 is one step deeper for hover, focus, and the
    // jump-to flash. Nothing else may be yellow.
    highlight: {
      100: "#FFF3B0",
      200: "#FFE98A",
    },

    brand: {
      25: "#f6f9ff",
      50: "#d5e2ff",
      100: "#aac5ff",
      200: "#80a9ff",
      300: "#558cff",
      400: "#2b6fff",
      500: "#0a52ff",
      600: "#0042cc",
      700: "#003199",
      800: "#002166",
      900: "#001033",
    },

    whiteAlpha: {
      50: "rgba(255, 255, 255, 0.04)",
      100: "rgba(255, 255, 255, 0.06)",
      200: "rgba(255, 255, 255, 0.08)",
      300: "rgba(255, 255, 255, 0.16)",
      400: "rgba(255, 255, 255, 0.24)",
      500: "rgba(255, 255, 255, 0.36)",
      600: "rgba(255, 255, 255, 0.48)",
      700: "rgba(255, 255, 255, 0.64)",
      800: "rgba(255, 255, 255, 0.80)",
      900: "rgba(255, 255, 255, 0.92)",
    },

    blackAlpha: {
      25: "rgba(0, 0, 0, 0.02)",
      50: "rgba(0, 0, 0, 0.04)",
      100: "rgba(0, 0, 0, 0.06)",
      200: "rgba(0, 0, 0, 0.08)",
      300: "rgba(0, 0, 0, 0.16)",
      400: "rgba(0, 0, 0, 0.24)",
      500: "rgba(0, 0, 0, 0.36)",
      600: "rgba(0, 0, 0, 0.48)",
      700: "rgba(0, 0, 0, 0.64)",
      800: "rgba(0, 0, 0, 0.80)",
      900: "rgba(0, 0, 0, 0.92)",
    },

    gray: {
      50: "#FAFAFA",
      100: "#EEEEEE",
      200: "#DDDDDD",
      300: "#CCCCCC",
      400: "#AAAAAA",
      500: "#999999",
      600: "#666666",
      700: "#555555",
      800: "#333333",
      900: "#111111",
    },

    red: {
      50: "#fdf8f9",
      100: "#faeaec",
      200: "#f6dadf",
      300: "#f1c9d0",
      400: "#edb6bf",
      500: "#e7a0ac",
      600: "#e18595",
      700: "#d86477",
      800: "#ca2e48",
      900: "#840016",
    },

    orange: {
      50: "#fdf9f6",
      100: "#f8ebe4",
      200: "#f3dcd1",
      300: "#eeccbb",
      400: "#e8baa3",
      500: "#e1a688",
      600: "#d98e68",
      700: "#cf6f3f",
      800: "#c04202",
      900: "#722600",
    },

    yellow: {
      50: "#fbfaf1",
      100: "#f4eed2",
      200: "#ebe1b1",
      300: "#e2d48c",
      400: "#d8c463",
      500: "#ccb233",
      600: "#bd9d00",
      700: "#a28700",
      800: "#806b00",
      900: "#4b3f00",
    },

    green: {
      50: "#f4fcf2",
      100: "#dbf5d6",
      200: "#c0edb6",
      300: "#a0e493",
      400: "#7bd969",
      500: "#4dcc34",
      600: "#1fb900",
      700: "#1b9f00",
      800: "#157e00",
      900: "#0c4a00",
    },

    teal: {
      50: "#f2fcf5",
      100: "#d7f5e1",
      200: "#b8edca",
      300: "#94e4af",
      400: "#6ada8f",
      500: "#35cc67",
      600: "#00b93e",
      700: "#009f35",
      800: "#007e2a",
      900: "#004a19",
    },

    blue: {
      50: "#f5fafd",
      100: "#e1f0f7",
      200: "#cbe5f2",
      300: "#b3d9ec",
      400: "#97cbe5",
      500: "#78bbdd",
      600: "#54a9d4",
      700: "#2592c8",
      800: "#0072ab",
      900: "#004365",
    },

    cyan: {
      50: "#f1fcfa",
      100: "#d4f4ef",
      200: "#b3ece2",
      300: "#8de2d4",
      400: "#60d7c3",
      500: "#26c9ad",
      600: "#00b496",
      700: "#009b81",
      800: "#007a66",
      900: "#00483c",
    },

    purple: {
      50: "#fcf8fd",
      100: "#f7e9fa",
      200: "#f1d9f6",
      300: "#eac8f1",
      400: "#e3b4ec",
      500: "#da9ee7",
      600: "#d083e0",
      700: "#c360d7",
      800: "#af2aca",
      900: "#6e0084",
    },

    pink: {
      50: "#fdf8fb",
      100: "#f9e9f4",
      200: "#f5d9ec",
      300: "#f1c7e3",
      400: "#ecb3d9",
      500: "#e69ccd",
      600: "#df80bf",
      700: "#d65cad",
      800: "#c71e8e",
      900: "#7d0053",
    },
  },
};

// The dark theme, as differences from `colors` above. The gray ramp keeps its
// meaning and changes direction: 50 is still the quietest fill and 900 the
// strongest text. Everything not listed is the same in both themes.
//
// Text pairs meet WCAG 2.1 AA (4.5:1) and field borders, status dots and focus
// rings meet 3:1. `src/__tests__/theme.test.js` checks them; run it after changing
// a value. Keep `surface` in step with `public/index.html` and the rest with
// `handler/oauth/templates/oauth.html`, which can't import it.
export const darkColors = {
  surface: "#161616",
  link: "#8FB3FF",
  brandText: "#8FB3FF",
  fieldBorder: "#7A7A7A",
  fieldBorderHover: "#A3A3A3",
  danger: "#F2919F",
  dangerSolid: "#ca2e48",
  dangerSolidHover: "#B02840",
  dangerSolidActive: "#962236",
  faviconPlate: "#E6E6E6",
  closeHover: "rgba(255, 255, 255, 0.08)",
  closeActive: "rgba(255, 255, 255, 0.16)",

  gray: {
    50: "#1E1E1E",
    100: "#2A2A2A",
    200: "#383838",
    300: "#4A4A4A",
    400: "#8C8C8C",
    500: "#A3A3A3",
    600: "#B0B0B0",
    700: "#C4C4C4",
    800: "#E6E6E6",
    900: "#F7F7F7",
  },

  // Only the tints change. 200 and up are the brand itself.
  brand: {
    25: "#171D2B",
    50: "#1B2A4D",
    100: "#263C70",
  },

  highlight: {
    100: "#4A3F0C",
    200: "#73621A",
  },

  red: { 50: "#37181D" },
  green: { 600: "#1b9f00" },
};

// Chakra publishes every color as a CSS variable, so redefining the variables
// under the media query is the whole theme switch: the browser does it, before
// first paint and again whenever the system setting changes, and components
// never ask which theme is on.
function colorVariables(colors, prefix = "--chakra-colors") {
  return Object.entries(colors).reduce(
    (vars, [name, value]) =>
      typeof value === "string"
        ? { ...vars, [`${prefix}-${name}`]: value }
        : { ...vars, ...colorVariables(value, `${prefix}-${name}`) },
    {}
  );
}

export const darkModeStyles = {
  ":root": { colorScheme: "light dark" },
  [`@media ${DARK_MODE_QUERY}`]: {
    // Doubled to outrank the `:root` rule Chakra writes the light values to.
    ":root:root": colorVariables(darkColors),
  },
};

export default theme;
