import React, { useEffect, useRef, useState } from "react";
import {
  Box,
  Button,
  Flex,
  Heading,
  IconButton,
  Popover,
  PopoverBody,
  PopoverContent,
  PopoverTrigger,
  Portal,
  Text,
  useRadio,
  useRadioGroup,
  VisuallyHidden,
} from "@chakra-ui/react";
import { CloseIcon } from "@chakra-ui/icons";

import { DEFAULT_READING, FONTS, SIZES, SPACINGS } from "../hooks/reading";

const LABEL = "Reading settings";
const FONT_GROUPS = ["Serif", "Sans-serif"];
const BLOCKS = "p, li, h1, h2, h3, h4, h5, h6, pre, blockquote, tr";
const MIN_VISIBLE_ARTICLE = 96;
const SAMPLE_HEIGHT = 80;
const PANEL_GAP = 16;

/** The block at the top of the visible article, and how much of it is hidden. */
function readingPosition(article, top) {
  if (!article || article.getBoundingClientRect().top >= top) return null;
  const block = Array.from(article.querySelectorAll(BLOCKS)).find(
    (el) => el.getBoundingClientRect().bottom > top
  );
  if (!block) return null;
  const rect = block.getBoundingClientRect();
  const hidden = top - rect.top;
  return { block, hidden, share: hidden > 0 ? hidden / rect.height : null };
}

function restorePosition({ block, hidden, share }, top) {
  const rect = block.getBoundingClientRect();
  const target = share === null ? hidden : share * rect.height;
  window.scrollBy(0, rect.top - (top - target));
}

function SettingLabel({ children }) {
  return (
    <Text fontSize="xs" color="gray.600" marginBottom={1.5}>
      {children}
    </Text>
  );
}

function Choice({ radioProps, label, ...rest }) {
  const { getInputProps, getCheckboxProps } = useRadio(radioProps);

  return (
    <Box as="label" flex="1" minWidth={0} position="relative">
      <input {...getInputProps()} aria-label={label} />
      <Flex
        {...getCheckboxProps()}
        align="center"
        justify="center"
        paddingX={2}
        borderRadius="lg"
        bg="gray.100"
        color="gray.800"
        cursor="pointer"
        fontSize="sm"
        whiteSpace="nowrap"
        transition="background-color 0.2s ease"
        _hover={{ bg: "gray.200" }}
        _checked={{ bg: "brand.500", color: "white" }}
        _focus={{ boxShadow: "outline" }}
        {...rest}
      >
        {label}
      </Flex>
    </Box>
  );
}

function ReadingPanel({ reading, onChange, controlHeight, sample, sampleRef }) {
  const { settings, style, isDefault } = reading;
  const fontGroup = useRadioGroup({
    name: "reading-font",
    value: settings.font,
    onChange: (font) => onChange({ font }),
  });
  const spacingGroup = useRadioGroup({
    name: "reading-spacing",
    value: settings.spacing,
    onChange: (spacing) => onChange({ spacing }),
  });
  const sizeIndex = SIZES.indexOf(settings.size);
  const sampleLine = settings.size * 0.2 * style["--reading-leading"];

  function renderSizeButton(label, step, fontSize) {
    const next = SIZES[sizeIndex + step];
    return (
      <Button
        flex="1"
        minWidth={0}
        height={controlHeight}
        fontWeight="normal"
        fontSize={fontSize}
        aria-label={label}
        // Not `disabled`: that would drop keyboard focus at the last step.
        aria-disabled={next === undefined}
        opacity={next === undefined ? 0.4 : 1}
        onClick={() => next !== undefined && onChange({ size: next })}
      >
        A
      </Button>
    );
  }

  return (
    <Flex direction="column" gap={`${PANEL_GAP}px`}>
      {sample && (
        <Box
          ref={sampleRef}
          aria-hidden="true"
          borderWidth="thin"
          borderColor="gray.200"
          borderRadius="lg"
          bg="gray.50"
          height="6.5rem"
          padding={3}
          overflow="hidden"
        >
          <Text
            data-testid="reading-sample"
            style={style}
            fontFamily="var(--reading-font)"
            fontSize="var(--reading-size)"
            lineHeight="var(--reading-leading)"
            noOfLines={Math.max(1, Math.floor(SAMPLE_HEIGHT / sampleLine))}
          >
            {sample}
          </Text>
        </Box>
      )}

      <Flex gap={3} {...fontGroup.getRootProps()} aria-label="Font">
        {FONT_GROUPS.map((group) => (
          <Box key={group} flex="1" minWidth={0}>
            <SettingLabel>{group}</SettingLabel>
            <Flex direction="column" gap={1.5}>
              {FONTS.filter((font) => font.group === group).map((font) => (
                <Choice
                  key={font.id}
                  radioProps={fontGroup.getRadioProps({ value: font.id })}
                  label={font.name}
                  height={controlHeight}
                  fontFamily={font.stack}
                  fontSize="md"
                />
              ))}
            </Flex>
          </Box>
        ))}
      </Flex>

      <Box role="group" aria-label="Text size">
        <SettingLabel>Text size</SettingLabel>
        <Flex gap={1.5}>
          {renderSizeButton("Smaller text", -1, "sm")}
          <Flex flex="1" align="center" justify="center" fontSize="sm" aria-live="polite">
            <VisuallyHidden>Text size </VisuallyHidden>
            {settings.size}%
          </Flex>
          {renderSizeButton("Larger text", 1, "xl")}
        </Flex>
      </Box>

      <Box>
        <SettingLabel>Line spacing</SettingLabel>
        <Flex gap={1.5} {...spacingGroup.getRootProps()} aria-label="Line spacing">
          {SPACINGS.map((spacing) => (
            <Choice
              key={spacing.id}
              radioProps={spacingGroup.getRadioProps({ value: spacing.id })}
              label={spacing.name}
              height={controlHeight}
            />
          ))}
        </Flex>
      </Box>

      <Button
        variant="ghost"
        colorScheme="gray"
        size="sm"
        height={controlHeight}
        aria-disabled={isDefault}
        opacity={isDefault ? 0.4 : 1}
        onClick={() => !isDefault && onChange(DEFAULT_READING)}
      >
        Reset to defaults
      </Button>
    </Flex>
  );
}

/**
 * The "Aa" control on the link toolbar: a popover from lg up, and below that a
 * sheet without an overlay, so changes show in the article above it.
 * `getTop` returns where the visible article starts, under the fixed bars.
 */
export default function ReadingSettings({ reading, articleRef, getTop, isPopover, isOpen, onOpen, onClose }) {
  const buttonRef = useRef(null);
  // State rather than a ref: the portal adds the sheet a render after opening.
  const [sheet, setSheet] = useState(null);
  const [sample, setSample] = useState("");
  const sampleRef = useRef(null);

  // Changes show in the article itself. While it is off screen, show a sample.
  useEffect(() => {
    if (!isOpen) return undefined;

    function updateSample() {
      const article = articleRef.current;
      if (!article) return;
      const rect = article.getBoundingClientRect();
      // Measure the sheet as it is without the sample, or the sample could
      // cover the article and so keep itself on screen.
      const sampleSpace = sampleRef.current ? sampleRef.current.offsetHeight + PANEL_GAP : 0;
      const covered = sheet ? Math.min(sheet.offsetHeight, sheet.scrollHeight - sampleSpace) : 0;
      const visible = Math.min(rect.bottom, window.innerHeight - covered) - Math.max(rect.top, getTop());
      const paragraph = article.querySelector("p");
      setSample(visible < MIN_VISIBLE_ARTICLE && paragraph ? paragraph.textContent : "");
    }

    updateSample();
    window.addEventListener("scroll", updateSample, { passive: true });
    window.addEventListener("resize", updateSample);
    return () => {
      window.removeEventListener("scroll", updateSample);
      window.removeEventListener("resize", updateSample);
    };
  }, [isOpen, sheet, articleRef, getTop]);

  useEffect(() => {
    if (sheet) sheet.focus({ preventScroll: true });
  }, [sheet]);

  // Keep the passage being read in place while the text reflows, and again
  // when a font that had to be downloaded arrives, unless the reader has
  // scrolled in the meantime.
  function handleChange(patch) {
    const top = getTop();
    const position = readingPosition(articleRef.current, top);
    reading.update(patch);
    if (!position) return;

    requestAnimationFrame(() => {
      restorePosition(position, top);
      const settledAt = window.scrollY;
      if (document.fonts) {
        document.fonts.ready.then(() => {
          if (window.scrollY === settledAt) restorePosition(position, top);
        });
      }
    });
  }

  function closeSheet() {
    onClose();
    if (buttonRef.current) buttonRef.current.focus({ preventScroll: true });
  }

  const button = (
    <IconButton
      ref={buttonRef}
      size="sm"
      aria-label={LABEL}
      title={LABEL}
      bg={isOpen ? "gray.200" : "gray.100"}
      fontSize="0.9375rem"
      flexShrink={0}
      icon={<span aria-hidden="true">Aa</span>}
      {...(isPopover
        ? {}
        : {
            "aria-haspopup": "dialog",
            "aria-expanded": isOpen,
            onClick: isOpen ? closeSheet : onOpen,
          })}
    />
  );
  const panel = (
    <ReadingPanel
      reading={reading}
      onChange={handleChange}
      controlHeight={isPopover ? 9 : "2.75rem"}
      sample={sample}
      sampleRef={sampleRef}
    />
  );

  if (isPopover) {
    return (
      <Popover isOpen={isOpen} onOpen={onOpen} onClose={onClose} placement="bottom-start" isLazy>
        <PopoverTrigger>{button}</PopoverTrigger>
        <Portal>
          <PopoverContent width="20rem" aria-label={LABEL}>
            <PopoverBody>{panel}</PopoverBody>
          </PopoverContent>
        </Portal>
      </Popover>
    );
  }

  return (
    <>
      {button}
      {isOpen && (
        <Portal>
          <Box
            ref={setSheet}
            tabIndex={-1}
            role="dialog"
            aria-label={LABEL}
            position="fixed"
            left={0}
            right={0}
            bottom={0}
            zIndex="modal"
            maxHeight="75vh"
            overflowY="auto"
            paddingX={4}
            paddingBottom="calc(0.75rem + env(safe-area-inset-bottom))"
            bg="surface"
            borderTopRadius="xl"
            borderTopWidth="thin"
            borderColor="gray.200"
            boxShadow="0 0 24px -2px rgba(0, 0, 0, 0.1)"
            outline="none"
            onKeyDown={(e) => {
              if (e.key === "Escape") closeSheet();
            }}
          >
            <Flex align="center" justify="space-between" height={12}>
              <Heading as="h2" fontSize="sm">
                Reading
              </Heading>
              <IconButton
                variant="ghost"
                colorScheme="gray"
                aria-label="Close"
                icon={<CloseIcon boxSize="2.5" />}
                onClick={closeSheet}
                width="2.75rem"
                height="2.75rem"
                marginRight={-3}
              />
            </Flex>
            {panel}
          </Box>
        </Portal>
      )}
    </>
  );
}
