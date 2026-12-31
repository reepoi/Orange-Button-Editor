// CloudFront Function, on every request outside /assets/: the app's routes are all index.html,
// even those with a dot, as a branch or tag such as v2.0 has.
function handler(event) {
  var request = event.request;
  if (request.uri !== "/ob.ico") {
    request.uri = "/index.html";
  }
  return request;
}
