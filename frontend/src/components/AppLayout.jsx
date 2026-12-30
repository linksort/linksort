import React from "react";
import { Grid, GridItem, Container, Box } from "@chakra-ui/react";

import Sidebar from "./Sidebar";
import Header from "./Header";
import ChatSidepanel from "./ChatSidepanel";
import KeyboardShortcuts from "./KeyboardShortcuts";
import QuickSwitcher from "./QuickSwitcher";
import ShortcutHelp from "./ShortcutHelp";
import { HEADER_HEIGHT, HEADER_HEIGHT_MOBILE } from "../theme/theme";
import { ChatProvider, useChatContext } from "../hooks/chat";
import { QuickSwitcherProvider, useQuickSwitcher } from "../hooks/quickSwitcher";

function AppLayoutInner({ children }) {
  const { isChatVisible, toggleChatVisible } = useChatContext();

  return (
    <Container maxWidth="100vw" px={0} position="relative" overflowX="hidden">
      <Grid
        maxWidth="100%"
        width="100%"
        minHeight="100vh"
        templateColumns={["1fr", "1fr", "1fr", "1fr", "18rem 1fr", isChatVisible ? "18rem 1fr 25rem" : "18rem 1fr"]}
      >
        <GridItem
          height="100%"
          display={["none", "none", "none", "none", "block", "block"]}
          borderRight="1px"
          borderRightColor="gray.100"
        >
          <Sidebar />
        </GridItem>
        <GridItem
          width="100%"
          maxWidth={[
            "calc(100vw)",
            "calc(100vw)",
            "calc(100vw)",
            "calc(100vw)",
            "calc(100vw - 18rem)",
            isChatVisible ? "calc(100vw - 18rem - 25rem)" : "calc(100vw - 18rem)",
          ]}
        >
          <Box
            position="fixed"
            width="100%"
            top="0"
            left={["0", "0", "0", "0", "18rem", "18rem"]}
            zIndex={10}
          >
            <Header isChatVisible={isChatVisible} onToggleChat={toggleChatVisible} />
          </Box>
          <Box as="main" marginTop={[HEADER_HEIGHT_MOBILE, HEADER_HEIGHT_MOBILE, HEADER_HEIGHT_MOBILE, HEADER_HEIGHT_MOBILE, HEADER_HEIGHT]} marginX="auto" width="100%">
            {children}
          </Box>
        </GridItem>
        <GridItem
          width="25rem"
          height="100vh"
          display={["none", "none", "none", "none", "none", isChatVisible ? "block" : "none"]}
        >
          <ChatSidepanel />
        </GridItem>
      </Grid>
    </Container>
  );
}

function SingleKeys() {
  const { hasSingleKeys } = useQuickSwitcher();
  return hasSingleKeys ? <KeyboardShortcuts /> : null;
}

export default function AppLayout({ children }) {
  return (
    <ChatProvider>
      <QuickSwitcherProvider>
        <AppLayoutInner>{children}</AppLayoutInner>
        <QuickSwitcher />
        <ShortcutHelp />
        <SingleKeys />
      </QuickSwitcherProvider>
    </ChatProvider>
  );
}
