import { useUser, useUpdateUser } from "./auth";
import once from "../utils/once";
import {
  hasFeature,
  isAIConsentDeclined,
  PLUS_PLAN_NAME,
} from "../utils/billing";

export function getAutoTagTourText(canAutoTag, aiConsentDeclined = false) {
  if (aiConsentDeclined) {
    return "AI is turned off for this account, so new links aren't auto-tagged. You can organize your links with personal tags and folders.";
  }
  if (canAutoTag) {
    return "As you save links, they will be automatically tagged based on their content and organized for you here.";
  }
  return `Auto tags are available with ${PLUS_PLAN_NAME}. On the free plan, you can organize your links with personal tags and folders.`;
}

function tour(Shepherd, canAutoTag, aiConsentDeclined) {
  const mql = window.matchMedia("(max-width: 1023px)");
  const isMobile = mql.matches;

  // Skip tour on mobile screens
  if (isMobile) {
    return;
  }

  const t = new Shepherd.Tour({
    useModalOverlay: true,
    defaultStepOptions: {
      classes: "shadow-md bg-purple-dark",
      scrollTo: true,
    },
  });

  t.addStep({
    id: "welcome",
    text: "Welcome to Linksort! Use this button to save new links. It's most useful when you have a URL that your're ready to copy-paste in.",
    attachTo: {
      element: "#new-link",
      on: "bottom",
    },
    buttons: [
      {
        text: "Got it",
        action: t.next,
      },
    ],
  });

  t.addStep({
    id: "filter-controls",
    text: "You can search, sort, group, and filter your links with these controls.",
    attachTo: {
      element: "#filter-controls",
      on: "right",
    },
    buttons: [
      {
        text: "Next",
        action: t.next,
      },
    ],
  });

  t.addStep({
    id: "auto-tag-controls",
    text: getAutoTagTourText(canAutoTag, aiConsentDeclined),
    attachTo: {
      element: "#auto-tag-controls",
      on: "right",
    },
    buttons: [
      {
        text: "Next",
        action: t.next,
      },
    ],
  });

  t.addStep({
    id: "folder-controls",
    text: "Finally, you can create folders to organize your links the way you want.",
    attachTo: {
      element: "#folder-controls",
      on: "right",
    },
    buttons: [
      {
        text: "Done",
        action: t.next,
      },
    ],
  });

  t.start();
}

const loadShepherd = once((cb, canAutoTag, aiConsentDeclined) => {
  Promise.all([
    import("shepherd.js"),
    import("shepherd.js/dist/css/shepherd.css"),
  ])
    .then(([{ default: Shepherd }]) => tour(Shepherd, canAutoTag, aiConsentDeclined))
    .catch(() => {
      // The app works without the tour.
    });

  cb();
});

export function useTour() {
  const user = useUser();
  const mutation = useUpdateUser();
  const canAutoTag = hasFeature(user, "autoTags");
  const aiConsentDeclined = isAIConsentDeclined(user);

  function markTourCompleted() {
    mutation.mutate({ hasSeenWelcomeTour: true });
  }

  if (!user?.hasSeenWelcomeTour) {
    loadShepherd(markTourCompleted, canAutoTag, aiConsentDeclined);
  }
}
