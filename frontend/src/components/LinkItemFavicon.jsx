import React from "react";
import { Image, Box } from "@chakra-ui/react";

export default function LinkItemFavicon({ favicon, ...rest }) {
  return (
    <Box
      height="1.3rem"
      width="1.3rem"
      display="flex"
      justifyContent="center"
      alignItems="center"
      flexShrink="0"
      marginRight={2}
      // Many favicons are dark glyphs on a transparent background, so the dark
      // theme puts a light plate behind them. It is transparent in light mode.
      backgroundColor="faviconPlate"
      borderRadius="sm"
      sx={{ boxShadow: "0 0 0 2px var(--chakra-colors-faviconPlate)" }}
      {...rest}
    >
      <Image
        height="100%"
        width="100%"
        src={favicon}
        fallbackSrc="/globe.png"
      />
    </Box>
  );
}
