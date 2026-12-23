// Addresses can hold private values, such as the signature in a password reset
// link, so error reports carry them without their query and fragment.
function stripAddress(address) {
  return typeof address === "string" ? address.split(/[?#]/)[0] : address;
}

function stripKeys(object, keys) {
  const stripped = { ...object };
  keys.forEach((key) => {
    if (key in stripped) stripped[key] = stripAddress(stripped[key]);
  });
  return stripped;
}

// The page address is a stack frame's filename when the page itself throws.
function stripFrames(exception) {
  if (!exception.stacktrace?.frames) return exception;

  const frames = exception.stacktrace.frames.map((frame) =>
    stripKeys(frame, ["filename"])
  );
  return { ...exception, stacktrace: { ...exception.stacktrace, frames } };
}

export function stripEvent(event) {
  const stripped = { ...event };

  if (event.request) {
    stripped.request = stripKeys(event.request, ["url"]);
    if (event.request.headers) {
      stripped.request.headers = stripKeys(event.request.headers, ["Referer"]);
    }
  }
  if (event.exception?.values) {
    stripped.exception = {
      ...event.exception,
      values: event.exception.values.map(stripFrames),
    };
  }
  return stripped;
}

export function stripBreadcrumb(breadcrumb) {
  if (!breadcrumb.data) return breadcrumb;

  return {
    ...breadcrumb,
    data: stripKeys(breadcrumb.data, ["from", "to", "url"]),
  };
}
