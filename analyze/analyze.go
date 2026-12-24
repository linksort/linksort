package analyze

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/PuerkitoBio/goquery"
	"github.com/aws/aws-sdk-go-v2/service/bedrockruntime"
	"github.com/dyatlov/go-htmlinfo/htmlinfo"
	"github.com/dyatlov/go-opengraph/opengraph"
	"github.com/dyatlov/go-readability"
	"github.com/russross/blackfriday/v2"
	"github.com/yosssi/gohtml"

	"github.com/linksort/linksort/log"
)

const defaultHTTPRequestTimeoutSeconds = 30

var (
	ErrUnparsableURI            = errors.New("unparsable URI")
	ErrNoClassify               = errors.New("could not classify")
	errUnexpectedOembedResponse = errors.New("unexpected oembed response")
	errNoDiffbotResult          = errors.New("no result from diffbot")
	errNoIframelyResult         = errors.New("no result from iframely")
)

type Request struct {
	URL         string
	Title       string
	Favicon     string
	Site        string
	Image       string
	Description string
	Corpus      string
	// SkipClassify skips automatic tagging, for users whose plan does not
	// include it.
	SkipClassify bool
	// Recheck consent after fetching the page, just before tagging it.
	CanClassify func(context.Context) bool
}

type Response struct {
	URL         string
	Image       string
	Favicon     string
	Title       string
	Site        string
	Description string
	Original    string
	Corpus      string
	Tags        []*Tag
	Summary     string
	IsArticle   bool

	// FromProvider is set by GatherCorpus when the corpus came from an
	// extraction provider because the local result fell short. The
	// details (title, description, image, favicon, site) are then the
	// provider's, and better than what the save stored, wherever they are
	// not empty.
	FromProvider bool

	// errorPage is set when the page answered with an error status, so
	// that what it said about itself (often a bot wall or a login page) is
	// worth less than what the client sent.
	errorPage bool
}

type Tag struct {
	Name       string
	Confidence float32
}

type classifer interface {
	Classify(context.Context, *Response) (*Response, error)
	Close() error
}

type Client struct {
	classifer    classifer
	httpClient   *http.Client
	diffbotToken string
	iframelyKey  string
	aiClient     aiClient
	// providers are the extraction APIs that EXTRACTION_PROVIDER names,
	// in order. GatherCorpus asks them, after a link is saved, for pages
	// that local extraction cannot read. providersSet is false when
	// EXTRACTION_PROVIDER is not set; GatherCorpus then uses Diffbot as
	// it always has.
	providers    []Extractor
	providersSet bool
}

func New(ctx context.Context, bedrockC *bedrockruntime.Client) (*Client, error) {
	c := &http.Client{
		Timeout: time.Duration(defaultHTTPRequestTimeoutSeconds) * time.Second}

	classiferBackend, err := resolveBackend(ctx, c)
	if err != nil {
		return nil, fmt.Errorf("failed to initialize: %w", err)
	}

	aiClient, err := getAIClient(bedrockC)
	if err != nil {
		return nil, fmt.Errorf("failed to initialize AI client: %w", err)
	}

	client := &Client{
		httpClient:   c,
		classifer:    classiferBackend,
		diffbotToken: os.Getenv("DIFFBOT_TOKEN"),
		iframelyKey:  os.Getenv("IFRAMELY_KEY"),
		aiClient:     aiClient,
	}

	client.providers, client.providersSet, err = ProvidersFromEnv(diffbotExtractor{client})
	if err != nil {
		return nil, fmt.Errorf("failed to initialize extraction providers: %w", err)
	}

	switch {
	case client.providersSet && len(client.providers) > 0:
		names := make([]string, len(client.providers))
		for i, p := range client.providers {
			names[i] = p.Name()
		}
		log.Printf("page content is extracted locally, then by %s when local extraction falls short", strings.Join(names, ", then "))
	case client.providersSet:
		log.Print("page content is extracted locally only (EXTRACTION_PROVIDER=none)")
	case client.diffbotToken != "":
		log.Print("using Diffbot to gather page content")
	default:
		log.Print("page content is extracted locally because no extraction API is configured")
	}

	return client, nil
}

func (c *Client) Close() error {
	return c.classifer.Close()
}

// GatherCorpus gathers a saved link's content in the background, so it never
// delays a save. A Response with an empty Corpus means there is nothing
// better than what the save stored; the caller then leaves the link alone.
//
// Without EXTRACTION_PROVIDER it does what it always has: Diffbot for every
// link when DIFFBOT_TOKEN is set, otherwise nothing. With it, the page is
// extracted locally first, and the providers are asked in order only when
// that falls short (see needsProvider). The first provider that finds
// more text than the local pass wins; if all fail, the error says why each did.
func (c *Client) GatherCorpus(ctx context.Context, url string) (*Response, error) {
	if !c.providersSet {
		if c.diffbotToken != "" {
			done := log.Step(ctx, "content provider diffbot")
			res, err := c.diffbot(ctx, url)
			done(err)

			return res, err
		}

		return &Response{URL: url, Original: url}, nil
	}

	rlog := log.FromContext(ctx)

	local, reason := c.localPage(ctx, url)
	if reason == "" || len(c.providers) == 0 || skipProviders(url) {
		res := &Response{URL: url, Original: url}
		// The save stored this corpus already. Store it again only to
		// mark the link as an article, which the save cannot tell
		// without iFramely. This is metadata, not summary eligibility.
		if reason == "" && local.IsArticle && c.iframelyKey == "" {
			res.Corpus, res.IsArticle = local.Content, true
		}

		return res, nil
	}

	var errs []error
	for _, p := range c.providers {
		done := log.Step(ctx, "content provider "+p.Name())
		page, err := p.Extract(ctx, url)
		done(err)

		if err != nil {
			errs = append(errs, err)
			continue
		}
		// A provider that fetched the same page as we did (String
		// returns the HTML for our own parser) can come back with the
		// same thin result; then the next provider should have a go.
		if local != nil && TextLength(page.Content) <= TextLength(local.Content) {
			errs = append(errs, fmt.Errorf("%s: no more text than the local result", p.Name()))
			continue
		}

		rlog.Printf("gathered content with %s because the local result was %s", p.Name(), reason)

		res := &Response{
			URL:          url,
			Original:     url,
			Corpus:       page.Content,
			IsArticle:    page.IsArticle,
			FromProvider: true,
			Description:  page.Description,
			Image:        page.Image,
			Favicon:      page.Favicon,
			Site:         page.Site,
		}
		if !isBlockedTitle(page.Title) {
			res.Title = page.Title
		}

		return res, nil
	}

	return nil, fmt.Errorf("local result was %s and no provider did better: %w", reason, errors.Join(errs...))
}

// minLocalTextLength is the amount of text below which a local extraction
// is taken to have missed the content: an empty page, a JavaScript shell
// or a consent or bot wall. Short pages exist, so this costs a provider
// call now and then for a page that really is short.
const minLocalTextLength = 500

// blockedMarkers are phrases from the interstitials that bot protection
// and JavaScript-only sites show instead of the page.
var blockedMarkers = []string{
	"just a moment...",
	"attention required",
	"verify you are human",
	"are you a robot",
	"access denied",
	"enable javascript",
	"javascript is disabled",
	"please enable cookies",
	"captcha",
}

// isBlockedTitle reports whether title is a bot wall's rather than a page's.
func isBlockedTitle(title string) bool {
	t := strings.ToLower(title)
	for _, m := range blockedMarkers {
		if strings.Contains(t, m) {
			return true
		}
	}

	return false
}

// localPage extracts a page the way a save does, and says why the result
// falls short, or "" when it does not.
func (c *Client) localPage(ctx context.Context, pageURL string) (*Page, string) {
	rawhtml, status, contentType, err := c.doSimpleHTTPHTMLRequest(ctx, pageURL)
	if err != nil {
		return nil, "unreachable"
	}

	return needsProvider(pageURL, rawhtml, status, contentType)
}

func needsProvider(pageURL, rawhtml string, status int, contentType string) (*Page, string) {
	if status >= 400 {
		return nil, fmt.Sprintf("status %d", status)
	}
	if !isHTMLContentType(contentType) {
		// The reason is logged, so it does not quote the page's header.
		return nil, "not a web page"
	}

	page, err := PageFromHTML(pageURL, rawhtml)
	if err != nil {
		return nil, "unparsable"
	}

	n := TextLength(page.Content)
	if n < minLocalTextLength {
		return page, fmt.Sprintf("too short (%d characters)", n)
	}
	if n < 2000 {
		text := strings.ToLower(page.Title + " " + PlainText(page.Content))
		for _, m := range blockedMarkers {
			if strings.Contains(text, m) {
				return page, fmt.Sprintf("a block page (%q)", m)
			}
		}
	}

	return page, ""
}

// skipProviders reports whether a link is one that Do deliberately stores
// without a corpus (YouTube and Twitter, which oEmbed describes), so that
// a provider is not paid to fill one in.
func skipProviders(pageURL string) bool {
	u, err := url.Parse(pageURL)
	if err != nil {
		return true
	}

	hn := strings.TrimPrefix(strings.TrimPrefix(u.Hostname(), "m."), "mobile.")

	return hn == "youtu.be" || strings.HasSuffix(hn, "youtube.com") ||
		strings.HasSuffix(hn, "twitter.com") || hn == "x.com" || strings.HasSuffix(hn, ".x.com")
}

func (c *Client) Summarize(ctx context.Context, text string) (string, error) {
	rawsummary, err := c.aiClient.Summarize(ctx, gohtml.Format(text))
	if err != nil {
		return "", fmt.Errorf("failed to generate summary: %w", err)
	}

	bytes := blackfriday.Run([]byte(rawsummary))
	summary := string(bytes)

	return summary, nil
}

func (c *Client) Do(ctx context.Context, req *Request) (*Response, error) {
	rlog := log.FromContext(ctx)
	// We use a new context here because we don't want to cancel the request if the
	// context is cancelled. It keeps the request's logger.
	nctx := log.Detach(ctx)

	urlobj, err := url.Parse(req.URL)
	if err != nil {
		return nil, fmt.Errorf("%w: %s", ErrUnparsableURI, err.Error())
	}

	urlobj.Host = strings.TrimPrefix(urlobj.Host, "m.")
	urlobj.Host = strings.TrimPrefix(urlobj.Host, "mobile.")
	cleanURL := urlobj.String()

	ld, err := c.extract(nctx, rlog, urlobj)
	if err != nil {
		// The page is empty, is not ours to read or cannot be reached from
		// here. None of that makes it any less worth keeping, so we make do
		// with what came with the request.
		rlog.Printf("failed to extract any info: %v", err)

		ld = nullResponse(req, urlobj)
	}

	ld = mergeRequest(req, urlobj, ld)

	if !req.SkipClassify && (req.CanClassify == nil || req.CanClassify(nctx)) {
		done := log.Step(nctx, "classification")
		ld, err = c.classifer.Classify(nctx, ld)
		if err != nil && !errors.Is(err, errTooFewTokens) {
			done(err)
			rlog.Printf("failed to classify text: %v", err)
		} else {
			// Too little text to classify is an answer, not a failure.
			done(nil)
		}
	}

	// Use Twitter's and YouTube's oembed APIs which don't provide much info but which
	// are more reliable than making ordinary reqests.
	if ld.Image == "" {
		if hn := urlobj.Hostname(); hn == "youtu.be" || strings.HasSuffix(hn, "youtube.com") {
			return c.handleYouTube(ctx, cleanURL, req.URL, ld)
		} else if strings.HasSuffix(hn, "twitter.com") {
			return c.handleTwitter(ctx, cleanURL, req.URL, ld)
		}
	}

	ld.Image = getValidUTF8NonZeroString(ld.Image, req.Image)

	return ld, nil
}

func (c *Client) extract(ctx context.Context, rlog log.Printer, inputURL *url.URL) (*Response, error) {
	var simpleRes *Response
	var simpleErr error
	var iframelyRes *Response
	var iframelyErr error

	var wg sync.WaitGroup
	wg.Add(2)

	// Start both requests in parallel
	go func() {
		defer wg.Done()
		simpleRes, simpleErr = c.simpleExtract(ctx, inputURL.String())
	}()

	go func() {
		defer wg.Done()
		if c.iframelyKey == "" {
			// Without a key iFramely answers 403; don't ask.
			iframelyErr = errNoIframelyResult
			return
		}

		done := log.Step(ctx, "iframely")
		iframelyRes, iframelyErr = c.iframely(ctx, inputURL.String())
		if errors.Is(iframelyErr, errNoIframelyResult) {
			// iFramely answered that it has nothing for this page.
			done(nil)
		} else {
			done(iframelyErr)
		}
	}()

	wg.Wait()
	if simpleErr != nil && iframelyErr != nil {
		return nil, fmt.Errorf("multiple errors: (1) %s (2) %s", simpleErr, iframelyErr)
	}

	if simpleErr != nil {
		rlog.Printf("error when executing simpleExtract: %v", simpleErr)
		return iframelyRes, nil
	}
	if iframelyErr != nil {
		if !errors.Is(iframelyErr, errNoIframelyResult) {
			rlog.Printf("error when executing iframely: %v", iframelyErr)
		}
		rlog.Printf("not an article: %v", iframelyErr)
		return simpleRes, nil
	}

	return &Response{
		Title:       getValidUTF8NonZeroString(iframelyRes.Title, simpleRes.Title),
		URL:         getValidUTF8NonZeroString(iframelyRes.URL, simpleRes.URL),
		Site:        getValidUTF8NonZeroString(iframelyRes.Site, simpleRes.Site),
		Description: getValidUTF8NonZeroString(iframelyRes.Description, simpleRes.Description),
		Favicon:     getValidUTF8NonZeroString(iframelyRes.Favicon, simpleRes.Favicon),
		Image:       getValidUTF8NonZeroString(iframelyRes.Image, simpleRes.Image),
		Corpus:      getValidUTF8NonZeroString(iframelyRes.Corpus, simpleRes.Corpus),
		Original:    inputURL.String(),
		IsArticle:   iframelyRes.IsArticle,
	}, nil
}

func (c *Client) simpleExtract(ctx context.Context, inputURL string) (*Response, error) {
	rawhtml, status, contentType, err := c.doSimpleHTTPHTMLRequest(ctx, inputURL)
	if err != nil {
		return nil, fmt.Errorf("failed to do http request: %w", err)
	}

	done := log.Step(ctx, "page parsing")
	page, err := PageFromHTML(inputURL, rawhtml)
	done(err)

	if err != nil {
		return nil, err
	}

	// A PDF, an image or any other body that is not a web page parses
	// into nonsense; keep it out of the corpus. A missing Content-Type is
	// given the benefit of the doubt.
	if !isHTMLContentType(contentType) {
		page.Content = ""
	}
	if status >= 400 {
		page.Content = ""
	}

	return &Response{
		Title:       page.Title,
		URL:         page.URL,
		Site:        page.Site,
		Description: page.Description,
		Favicon:     page.Favicon,
		Image:       page.Image,
		Corpus:      page.Content,
		Original:    inputURL,
		IsArticle:   false,
		errorPage:   status >= 400,
	}, nil
}

// PageFromHTML extracts metadata and main content from a page's HTML, the
// way the server does for pages it fetches itself.
func PageFromHTML(pageURL, rawhtml string) (*Page, error) {
	info := htmlinfo.NewHTMLInfo()
	info.AllowMainContentExtraction = false
	contentType := "text/html"
	err := info.Parse(strings.NewReader(rawhtml), &pageURL, &contentType)
	if err != nil {
		return nil, fmt.Errorf("failed to parse html info: %w", err)
	}

	oembed := info.GenerateOembedFor(pageURL)
	description := getNonZeroString(info.OGInfo.Description, info.Description, oembed.Description)

	return &Page{
		Title:       oembed.Title,
		URL:         oembed.URL,
		Site:        oembed.ProviderName,
		Description: description,
		Favicon:     info.FaviconURL,
		Image:       getNonZeroString(oembed.ThumbnailURL, getOpenGraphImageURL(info.OGInfo.Images), info.ImageSrcURL),
		Content:     CorpusFromHTML(applyReadability(rawhtml)),
		IsArticle:   info.OGInfo.Type == "article",
	}, nil
}

func (c *Client) handleYouTube(ctx context.Context, link, original string, ld *Response) (*Response, error) {
	purl := fmt.Sprintf("https://www.youtube.com/oembed?url=%s&maxwidth=560&maxheight=400&format=json",
		html.EscapeString(link))

	msi, err := c.doSimpleHTTPJSONRequest(ctx, purl)
	if err != nil {
		log.FromContext(ctx).Printf("failed to do simple HTTP HTML request: %w", err)

		return ld, nil
	}

	title, ok := msi["title"].(string)
	if !ok {
		return nil, errUnexpectedOembedResponse
	}

	thumbnail, ok := msi["thumbnail_url"].(string)
	if !ok {
		return nil, errUnexpectedOembedResponse
	}

	ld.Site = "YouTube"
	ld.Favicon = "https://www.youtube.com/favicon.ico"
	ld.Title = getNonZeroString(title, ld.Title)
	ld.Image = thumbnail
	ld.Description = getNonZeroString(ld.Description, title)
	ld.Corpus = ""

	return ld, nil
}

func (c *Client) handleTwitter(ctx context.Context, link, original string, ld *Response) (*Response, error) {
	purl := fmt.Sprintf("https://publish.twitter.com/oembed?url=%s&omit_script=true&format=json",
		html.EscapeString(link))

	msi, err := c.doSimpleHTTPJSONRequest(ctx, purl)
	if err != nil {
		log.FromContext(ctx).Printf("failed to do simple HTTP HTML request: %w", err)

		return ld, nil
	}

	html, ok := msi["html"].(string)
	if !ok {
		return nil, errUnexpectedOembedResponse
	}

	info := htmlinfo.NewHTMLInfo()

	err = info.Parse(strings.NewReader(html), &link, nil)
	if err != nil {
		return nil, fmt.Errorf("failed to read html: %w", err)
	}

	oembed := info.GenerateOembedFor(link)

	ld.Site = "Twitter"
	ld.Favicon = "https://www.twitter.com/favicon.ico"
	ld.Title = getNonZeroString(oembed.Title, ld.Title)
	ld.Image = getNonZeroString(oembed.ThumbnailURL, ld.Image)
	ld.Description = getNonZeroString(oembed.Description, ld.Description)
	ld.Corpus = ""

	return ld, nil
}

func (c *Client) doSimpleHTTPJSONRequest(ctx context.Context, url string) (_ map[string]interface{}, err error) {
	done := log.Step(ctx, "oembed lookup")
	defer func() { done(err) }()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, fmt.Errorf("failed to create http request: %w", err)
	}

	req.Header.Set("Cache-Control", "no-cache")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("failed to do http request: %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("received non-200 status code: %w", errors.New(url))
	}

	var msi map[string]interface{}

	err = json.NewDecoder(resp.Body).Decode(&msi)
	if err != nil {
		return nil, fmt.Errorf("failed to decode response json: %w", err)
	}

	return msi, nil
}

// doSimpleHTTPHTMLRequest fetches a page and returns at most maxPageBytes of
// its body, with its status code and content type. The "page fetch" step
// that it logs ends when the body has been read.
func (c *Client) doSimpleHTTPHTMLRequest(ctx context.Context, url string) (_ string, _ int, _ string, err error) {
	done := log.Step(ctx, "page fetch")
	defer func() { done(err) }()

	httpreq, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return "", 0, "", fmt.Errorf("failed to create request: %w", err)
	}

	httpreq.Header.Set("User-Agent", "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)")
	httpreq.Header.Set("Cache-Control", "no-cache")

	resp, err := c.httpClient.Do(httpreq)
	if err != nil {
		return "", 0, "", fmt.Errorf("failed to do http request: %w", err)
	}
	defer resp.Body.Close()

	log.FromContext(ctx).Printf("doSimpleHTTPHTMLRequest: got status code=%d", resp.StatusCode)

	// A page larger than this is cut short rather than refused: its head,
	// which has the metadata, comes first.
	buf := new(bytes.Buffer)

	_, err = buf.ReadFrom(io.LimitReader(resp.Body, maxPageBytes))
	if err != nil {
		return "", 0, "", fmt.Errorf("failed read http response body: %w", err)
	}

	return buf.String(), resp.StatusCode, resp.Header.Get("Content-Type"), nil
}

// isHTMLContentType reports whether a Content-Type header value describes
// a web page. An empty value is assumed to.
func isHTMLContentType(v string) bool {
	if v == "" {
		return true
	}

	mt, _, err := mime.ParseMediaType(v)
	if err != nil {
		return false
	}

	return mt == "text/html" || mt == "application/xhtml+xml"
}

// mergeRequest fills in what extraction did not find with what the client
// sent, and prefers the client's details over those of an error page.
// Title always ends up non-empty.
func mergeRequest(req *Request, urlobj *url.URL, ld *Response) *Response {
	title, site := ld.Title, ld.Site
	description, favicon, image := ld.Description, ld.Favicon, ld.Image
	if ld.errorPage {
		title = getNonZeroString(req.Title, title)
		site = getNonZeroString(req.Site, site)
		description = getNonZeroString(req.Description, description)
		favicon = getNonZeroString(req.Favicon, favicon)
		image = getNonZeroString(req.Image, image)
	}

	ld.Title = getValidUTF8NonZeroString(strings.TrimSpace(title), req.Title, urlobj.String())
	ld.Site = getValidUTF8NonZeroString(site, req.Site, urlobj.Hostname())
	ld.Description = getValidUTF8NonZeroString(description, req.Description)
	ld.Favicon = getValidUTF8NonZeroString(favicon, req.Favicon)
	// The client's image is not used for a page that has none, because a
	// missing image is what sends YouTube and Twitter links to oEmbed (see
	// Do), which fills it in.
	ld.Image = strings.ToValidUTF8(image, "")
	ld.URL = getNonZeroString(ld.URL, urlobj.String())
	ld.Original = getNonZeroString(ld.Original, req.URL)

	return ld
}

func nullResponse(req *Request, urlobj *url.URL) *Response {
	return &Response{
		Title:       getNonZeroString(req.Title, urlobj.String()),
		URL:         urlobj.String(),
		Site:        getNonZeroString(req.Site, urlobj.Hostname()),
		Description: req.Description,
		Favicon:     req.Favicon,
		Image:       req.Image,
		Corpus:      req.Corpus,
		Original:    req.URL,
	}
}

func getFaviconURL(urlobj *url.URL, given string) string {
	if given != "" {
		return given
	}

	return fmt.Sprintf("https://%s/favicon.ico", urlobj.Hostname())
}

func getNonZeroString(v ...string) string {
	for _, val := range v {
		if len(val) > 0 {
			return val
		}
	}

	return ""
}

func getValidUTF8NonZeroString(v ...string) string {
	return strings.ToValidUTF8(getNonZeroString(v...), "")
}

func getOpenGraphImageURL(images []*opengraph.Image) string {
	for _, i := range images {
		if len(i.SecureURL) > 0 {
			return i.SecureURL
		}
	}

	return ""
}

// Places an article element can sit without being what the page is about:
// sidebars, navigation, the footer, and anything the page does not show.
const notContentSelector = `aside, nav, footer, template, [hidden], [aria-hidden="true"], ` +
	`[role="complementary"], [role="navigation"], [role="contentinfo"]`

const mainRegionSelector = `main, [role="main"]`

// applyReadability returns the main content of a page as HTML, or "" when
// the page is too small to have any.
//
// When the whole page yields too little text to keep, and the page marks
// one article as its content, that article is extracted on its own as well
// and its result is kept if it holds more text. This matters for short
// posts made of lists: the library scores paragraphs only, so the post can
// lose to a teaser or the footer, and when those score the same the library
// picks among them in map order, which differs from one run to the next.
func applyReadability(body string) string {
	if len(body) < 4096 {
		return ""
	}

	// Remove figure tags from Diffbot.
	d, err := goquery.NewDocumentFromReader(strings.NewReader(body))
	if err != nil {
		return ""
	}

	d.Find("figure").Remove()
	d.Find("h1").Remove()
	cleanedHtml, err := d.Html()
	if err != nil {
		return ""
	}

	content := readableContent(cleanedHtml)

	article := soleArticle(d)
	if article == nil || TextLength(content) >= minLocalTextLength {
		return content
	}

	articleHtml, err := goquery.OuterHtml(article)
	if err != nil {
		return content
	}

	if fromArticle := readableContent(articleHtml); TextLength(fromArticle) > TextLength(content) {
		return fromArticle
	}

	return content
}

// soleArticle returns the page's only article element when the markup
// presents it as the content: shown, outside the sidebars, navigation and
// footer, and inside the main region if the page has one. It returns nil
// otherwise.
func soleArticle(d *goquery.Document) *goquery.Selection {
	article := d.Find("article")
	if article.Length() != 1 || article.Closest(notContentSelector).Length() > 0 || hiddenInline(article) {
		return nil
	}

	if d.Find(mainRegionSelector).Length() > 0 && article.Closest(mainRegionSelector).Length() == 0 {
		return nil
	}

	return article
}

// hiddenInline reports whether an element, or one it sits inside, is hidden
// by a style attribute. Stylesheets are not consulted.
func hiddenInline(s *goquery.Selection) bool {
	for ; s.Length() > 0; s = s.Parent() {
		style, _ := s.Attr("style")

		// As in CSS, the last display declaration is the one that counts.
		hidden := false
		for _, declaration := range strings.Split(style, ";") {
			property, value, _ := strings.Cut(declaration, ":")
			if strings.EqualFold(strings.TrimSpace(property), "display") {
				value, _, _ = strings.Cut(value, "!")
				hidden = strings.EqualFold(strings.TrimSpace(value), "none")
			}
		}

		if hidden {
			return true
		}
	}

	return false
}

// readableContent runs Readability over an HTML document or fragment and
// returns the content it chose, limited to the elements a corpus may hold.
func readableContent(html string) string {
	doc, err := readability.NewDocument(html)
	if err != nil {
		return ""
	}

	doc.WhitelistTags = []string{
		"h2",
		"h3",
		"h4",
		"h5",
		"h6",
		"p",
		"a",
		"strong",
		"em",
		"i",
		"code",
		"pre",
		"ol",
		"ul",
		"li",
		"blockquote",
	}
	doc.WhitelistAttrs["a"] = []string{"href"}

	return strings.Trim(doc.Content(), "\r\n\t ")
}

func getContentTypeHeader(r *http.Response) *string {
	hs := r.Header.Values("Content-Type")
	if len(hs) > 0 {
		return &hs[0]
	}

	h := "text/html"

	return &h
}

type TestClient struct {
	mu         sync.Mutex
	gatherHook func(ctx context.Context, url string) (*Response, error)
}

func NewTestClient() *TestClient {
	return &TestClient{}
}

// SetGatherCorpusHook installs a test hook that intercepts GatherCorpus calls.
// Pass nil to restore default behavior.
func (c *TestClient) SetGatherCorpusHook(fn func(ctx context.Context, url string) (*Response, error)) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.gatherHook = fn
}

func (c *TestClient) Summarize(ctx context.Context, text string) (string, error) {
	return "summary", nil
}

func (c *TestClient) Do(ctx context.Context, req *Request) (*Response, error) {
	return &Response{
		URL:         req.URL,
		Image:       "https://via.placeholder.com/150",
		Favicon:     "https://via.placeholder.com/16",
		Title:       "Testing",
		Site:        "testing.com",
		Description: "It's only a test.",
		Original:    req.URL,
		Corpus:      "It's only a test.",
	}, nil
}

func (c *TestClient) GatherCorpus(ctx context.Context, url string) (*Response, error) {
	c.mu.Lock()
	hook := c.gatherHook
	c.mu.Unlock()

	if hook != nil {
		return hook(ctx, url)
	}

	return &Response{
		URL:       url,
		Corpus:    "Diffbot test corpus.",
		IsArticle: true,
	}, nil
}

func (c *TestClient) Close() error {
	return nil
}

func resolveBackend(ctx context.Context, httpClient *http.Client) (classifer, error) {
	if key := os.Getenv("ANALYZER_KEY"); key != "" {
		log.Print("using GCP for auto-tagging")
		return newGCPBackend(ctx, key)
	}

	if key := os.Getenv("MEANING_CLOUD_KEY"); key != "" {
		log.Print("using Meaning Cloud for auto-tagging")
		return newMCBackend(ctx, key, httpClient)
	}

	if key := os.Getenv("UCLASSIFY_KEY"); key != "" {
		log.Print("using uClassify for auto-tagging")
		return newUClassifyBackend(ctx, key, httpClient)
	}

	log.Print("links will not be auto-tagged because no analyzer key was found")
	return newNullBackend(ctx)
}
