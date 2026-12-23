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

export function stripEvent(event) {
  if (!event.request) return event;

  const request = stripKeys(event.request, ["url"]);
  if (request.headers) {
    request.headers = stripKeys(request.headers, ["Referer"]);
  }
  return { ...event, request };
}

export function stripBreadcrumb(breadcrumb) {
  if (!breadcrumb.data) return breadcrumb;

  return {
    ...breadcrumb,
    data: stripKeys(breadcrumb.data, ["from", "to", "url"]),
  };
}
