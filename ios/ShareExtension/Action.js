// Safari share-sheet preprocessor: collects page metadata so the Share Extension
// can save a richer link (title, favicon, description, og:image).
var LinksortPreprocessor = function () {};

LinksortPreprocessor.prototype = {
  run: function (arguments) {
    function meta(selector) {
      var el = document.querySelector(selector);
      return el ? (el.getAttribute("content") || "") : "";
    }
    function favicon() {
      var links = document.querySelectorAll('link[rel~="icon"], link[rel="shortcut icon"], link[rel="apple-touch-icon"]');
      for (var i = 0; i < links.length; i++) {
        var href = links[i].href || "";
        if (href.indexOf("https://") === 0) { return href; }
      }
      return "";
    }
    arguments.completionFunction({
      URL: document.URL,
      title: document.title || "",
      favicon: favicon(),
      description: meta('meta[name="description"]') || meta('meta[property="og:description"]'),
      image: meta('meta[property="og:image"]') || meta('meta[name="twitter:image"]'),
    });
  },
  finalize: function (arguments) {},
};

var ExtensionPreprocessingJS = new LinksortPreprocessor();
