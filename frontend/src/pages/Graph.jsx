import React, { useEffect, useRef, useState } from "react";
import * as vis from "vis-network/standalone/umd";
import { Box, Center, useMediaQuery } from "@chakra-ui/react";

import ErrorScreen from "../components/ErrorScreen";
import NullScreen from "../components/NullScreen";
import LoadingScreen from "../components/LoadingScreen";
import GraphInfoPanel from "../components/GraphInfoPanel";
import UpgradePrompt from "../components/UpgradePrompt";
import AIDisabledNotice from "../components/AIDisabledNotice";
import { useLinks } from "../hooks/links";
import { useUser } from "../hooks/auth";
import theme, { darkColors, DARK_MODE_QUERY } from "../theme/theme";
import {
  hasFeature,
  isAIConsentDeclined,
  isBillingEnabled,
  PLUS_PLAN_NAME,
} from "../utils/billing";

// This is a hack to get out of the React lifecycle and use vis.js
// without having React re-render the graph on every load.
window.graph = null;
window.graphNode = document.createElement("div");
window.graphNode.style.height = "calc(100vh - 4rem)";
window.graphNode.style.width = "100%";
window.setSelectedLinkId = () => { };

// One pastel per top-level tag, matching the app's theme ramps at the 500
// step, assigned in a stable order so a given tag keeps its color.
const CLUSTER_COLORS = [
  "#78bbdd", // blue
  "#da9ee7", // purple
  "#e7a0ac", // red
  "#ccb233", // yellow
  "#4dcc34", // green
  "#e1a688", // orange
  "#26c9ad", // cyan
  "#e69ccd", // pink
  "#35cc67", // teal
  "#80a9ff", // brand
];

// The graph is drawn on a canvas, which can't read the theme's CSS variables.
function graphColors(isDark) {
  return isDark
    ? { label: darkColors.gray[700], selected: darkColors.link, edgeOpacity: 0.8 }
    : { label: theme.colors.gray[700], selected: theme.colors.link, edgeOpacity: 0.45 };
}

function clusterGroups(nodes, selectedColor) {
  const groups = {};
  let i = 0;
  nodes.forEach((n) => {
    if (groups[n.group]) return;
    const color = n.group === "None" ? "#aaaaaa" : CLUSTER_COLORS[i++ % CLUSTER_COLORS.length];
    groups[n.group] = {
      color: {
        background: color,
        border: color,
        highlight: { background: color, border: selectedColor },
        hover: { background: color, border: color },
      },
    };
  });
  return groups;
}

function maxConfidence(tagDetails) {
  let max = { name: "None", confidence: 0, path: "/None" };

  tagDetails.forEach((t) => {
    if (t.confidence > max.confidence) {
      max = t;
    }
  });

  return max.path.split("/")[1];
}

function determineNodesAndEdges(links) {
  const tags = new Set();
  const nodes = [];
  const edges = [];

  links.forEach((l) => {
    l.tagPaths.forEach((p) => {
      // Add each tagPath to the set of tags
      tags.add(p);
      // Link the tagPath to the node
      edges.push({ from: p, to: l.id });
    });

    if (l.tagPaths.length > 0) {
      nodes.push({
        id: l.id,
        label: l.title,
        shape: "dot",
        group: maxConfidence(l.tagDetails),
        size: 10,
        chosen: {
          node: (_, id) => window.setSelectedLinkId((_) => id),
        },
      });
    }
  });

  tags.forEach((t) => {
    const split = t.split("/");

    // Link each parent and child tag, e.g., 'Reference/Humanities' becomes
    // a 'Reference' node and a 'Humanities' node and a link from 'Reference'
    // to 'Reference/Humanities'
    if (split.length > 1) {
      let parent = "";
      for (let i = 0; i < split.length - 1; i++) {
        if (i === 0) {
          parent += split[i];
        } else {
          parent += "/" + split[i];
        }
      }

      let child = parent + "/" + split[split.length - 1];

      edges.push({
        from: parent,
        to: child,
      });
    }

    nodes.push({
      id: t,
      label: split[split.length - 1], // The most specific tag
      shape: "triangle",
      group: split[0], // The most general tag
    });
  });

  nodes.push({
    id: "None",
    label: "None",
    shape: "triangle",
    group: "None",
  });

  return { nodes, edges };
}

export default function Graph() {
  const user = useUser();
  const canAutoTag = hasFeature(user, "autoTags");
  const {
    data: links,
    isError,
    error,
    isLoading,
    isFetching,
    failureCount,
  } = useLinks({
    overrides: { size: 1000 },
    refetchOnMount: false,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
  });
  const [selectedLinkId, setSelectedLinkId] = useState("");
  const graphRef = useRef();
  const isMounted = useRef(false);
  const [isDark] = useMediaQuery(DARK_MODE_QUERY);
  const hasTaggedLinks =
    Array.isArray(links) && links.some((l) => l.tagPaths && l.tagPaths.length > 0);

  window.setSelectedLinkId = setSelectedLinkId;

  useEffect(() => {
    if (graphRef.current && !isMounted.current) {
      graphRef.current.appendChild(window.graphNode);
      isMounted.current = true;
    }

    if (graphRef.current && links.length > 0 && !window.graph) {
      const { nodes, edges } = determineNodesAndEdges(links);
      window.graph = new vis.Network(
        window.graphNode,
        {
          nodes: new vis.DataSet(nodes),
          edges: new vis.DataSet(edges),
        },
        {
          nodes: {
            borderWidth: 0,
            borderWidthSelected: 2,
            scaling: {
              min: 8,
              max: 24,
            },
            font: {
              size: 13,
              face: '"Inter", system-ui, -apple-system, sans-serif',
            },
            shadow: false,
          },
          edges: {
            width: 1,
            selectionWidth: 1,
            smooth: {
              type: "continuous",
            },
          },
          interaction: {
            hover: true,
            tooltipDelay: 200,
          },
          physics: {
            stabilization: false,
            barnesHut: {
              gravitationalConstant: nodes.length > 100 ? -40000 : -10000,
              springConstant: 0.001,
              springLength: 1,
            },
          },
        }
      );
    }

    return () => {
      isMounted.current = false;
    };
  }, [links, graphRef]);

  // Colors are set apart from the rest because the network outlives this
  // component and the system can switch theme at any point in its life.
  useEffect(() => {
    if (window.graph) {
      const colors = graphColors(isDark);
      window.graph.setOptions({
        groups: clusterGroups(window.graph.body.data.nodes.get(), colors.selected),
        nodes: { font: { color: colors.label } },
        edges: { color: { inherit: "from", opacity: colors.edgeOpacity } },
      });
    }
  }, [isDark, links]);

  if (isError) {
    return <ErrorScreen error={error} />;
  }

  if (isLoading || failureCount > 0) {
    return <LoadingScreen />;
  }

  if (!hasTaggedLinks && isAIConsentDeclined(user) && !isFetching) {
    return (
      <Center padding={6} paddingTop={12}>
        <Box maxWidth="48ch" width="100%">
          <AIDisabledNotice
            title="Topic Graph"
            description="AI is turned off for this account, so automatic tags aren't generated for the topic graph."
          />
        </Box>
      </Center>
    );
  }

  if (!hasTaggedLinks && !canAutoTag && isBillingEnabled(user) && !isFetching) {
    return (
      <Center padding={6} paddingTop={12}>
        <Box maxWidth="48ch" width="100%">
          <UpgradePrompt
            title="Topic Graph"
            description={`The topic graph connects links using automatic tags, which are included with ${PLUS_PLAN_NAME}.`}
          />
        </Box>
      </Center>
    );
  }

  if (links.length === 0 && !isFetching) {
    return <NullScreen />;
  }

  return (
    <Box
      position="relative"
      borderRightColor="gray.100"
      borderRightWidth="thin"
      borderLeftColor="gray.100"
      borderLeftWidth="thin"
    >
      <Box height="calc(100vh - 4rem)" width="100%" ref={graphRef} zIndex={1} />
      <Box position="absolute" right={0} top={0} zIndex={2}>
        <GraphInfoPanel linkId={selectedLinkId} />
      </Box>
    </Box>
  );
}
