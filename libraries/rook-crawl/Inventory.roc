import Ascii
import rook.Text
import rook.Url
import Markup

## Collect likely links without executing the page: URL attributes, other attributes
## that look like URLs, handlers, `javascript:` links, styles and strings in scripts.
## This is a heuristic, not everything a browser can reach. Treat what it returns as
## untrusted.
Inventory :: [].{

	## A resolved URL, the element and attribute it came from, and a label of at most
	## 200 bytes: a link's text or an image's `alt`.
	Link : { url : Url, element : Str, attribute : Str, label : Str }

	## Reasons not to trust the list fully: `Unresolved` is a URL attribute that could
	## not be made a URL, and `TooManyLinks` means links past `max_links` were dropped.
	Warning : [
		UnclosedQuote({ element : Str, at : U64 }),
		Unresolved({ element : Str, attribute : Str, value : Str }),
		TooManyLinks(U64),
	]

	describe : Warning -> Str
	describe = |warning| match warning {
		UnclosedQuote({ element, at }) => {
			"An attribute quote of a <${element}> at byte ${at.to_str()} is never closed; the tag was ended at its first >"
		}
		Unresolved({ element, attribute, value }) => {
			"The ${attribute} of a <${element}> is not a usable URL: ${value}"
		}
		TooManyLinks(total) => {
			"The page has ${total.to_str()} links; only the first ${max_links.to_str()} are listed"
		}
	}

	## The most links returned for one page. It does not limit the markup scanned.
	max_links : U64
	max_links = 5000

	Found : { base : Url, links : List(Link), warnings : List(Warning) }

	## The links of `html`, fetched from `url`, in document order and without repeats.
	## `base` is the URL they were resolved against.
	read : Url, Str -> Found
	read = |url, html| {
		scanned = Markup.tags(html)
		base = base_of(url, scanned.tags)
		# Elements whose contents give a label, or hold URLs in script or CSS.
		labelled = scanned.tags.keep_if(|opening| ["a", "button", "script", "style"].contains(opening.name))
		contents = Markup.contents(html, labelled)
		inners = Dict.from_list(List.map2(labelled, contents, |opening, inner| (opening.at, inner)))
		warnings = scanned.warnings.map(|UnclosedQuote(spot)| UnclosedQuote(spot))
		var $result = { links: [], seen: Set.empty(), warnings }
		for opening in scanned.tags {
			inner = inners.get(opening.at) ?? ""
			pairs = Markup.attrs(opening.tag)
			label = label_of(opening.name, pairs, inner)
			for (name, value) in pairs {
				for candidate in candidates(name, value) {
					$result = collect($result, base, opening.name, name, label, candidate)
				}
			}
			embedded = match opening.name {
				"script" => script_urls(inner)
				"style" => style_urls(inner)
				_ => []
			}
			for raw in embedded {
				$result = collect($result, base, opening.name, opening.name, "", Loose(raw))
			}
		}
		{ links, seen, warnings: found } = $result
		total = seen.len()
		{ base, links, warnings: if (total > max_links) found.append(TooManyLinks(total)) else found }
	}
}

Candidate : [Exact(Str), Loose(Str)]

## The links so far, each (element, attribute, URL) seen, and warnings.
Collected : {
	links : List(Inventory.Link),
	seen : Set((Str, Str, Str)),
	warnings : List(Inventory.Warning),
}

collect : Collected, Url, Str, Str, Str, Candidate -> Collected
collect = |result, base, element, attribute, label, candidate| match result {
	{ links, seen, warnings } => {
		(raw, warn) = match candidate {
			Exact(value) => (value, True)
			Loose(value) => (value, False)
		}
		match Url.resolve(base, raw) {
			Ok(url) => {
				key = (element, attribute, url.to_str())
				if seen.contains(key) {
					return { links, seen, warnings }
				}
				# Past the cap, links are still counted in `seen` for the warning.
				kept = if (links.len() < Inventory.max_links) links.append({ url, element, attribute, label }) else links
				{ links: kept, seen: seen.insert(key), warnings }
			}
			Err(Invalid) if warn => {
				unresolved = Unresolved({ element, attribute, value: Text.truncate(raw, 200) })
				{ links, seen, warnings: warnings.append(unresolved) }
			}
			Err(_) => { links, seen, warnings }
		}
	}
}

## Attributes whose value is a URL, including common lazy-loading ones.
url_attributes = [
	"href",
	"src",
	"action",
	"formaction",
	"poster",
	"cite",
	"background",
	"longdesc",
	"manifest",
	"ping",
	"xlink:href",
	"hx-get",
	"hx-post",
	"data-href",
	"data-src",
	"data-url",
	"data-original",
	"data-lazy-src",
]

srcset_attributes = ["srcset", "imagesrcset", "data-srcset", "data-lazy-srcset"]

candidates : Str, Str -> List(Candidate)
candidates = |name, value| {
	if value.trim().is_empty() {
		[]
	} else if srcset_attributes.contains(name) {
		srcset(value).map(|url| Exact(url))
	} else if name.starts_with("on") {
		script_urls(value).map(|url| Loose(url))
	} else if name == "style" {
		style_urls(value).map(|url| Loose(url))
	} else if url_attributes.contains(name) {
		if value.trim().drop_prefix_caseless_ascii("javascript:").is_ok() {
			script_urls(value).map(|url| Loose(url))
		} else {
			[Exact(value)]
		}
	} else if url_shaped(value) {
		[Loose(value)]
	} else {
		[]
	}
}

srcset : Str -> List(Str)
srcset = |value| {
	# Each candidate is "URL descriptor"; an empty candidate is skipped.
	urls = value.split_on(",").map(|part| part.trim().split_on(" ").first() ?? "")
	urls.keep_if(|url| !url.is_empty())
}

base_of : Url, List(Markup.Opening) -> Url
base_of = |url, openings| {
	for opening in openings {
		if opening.name == "base" {
			match Markup.attr(opening.tag, "href") {
				Ok(href) => return Url.resolve(url, href) ?? url
				Err(_) => {}
			}
		}
	}
	url
}

label_of : Str, List((Str, Str)), Str -> Str
label_of = |element, pairs, inner| {
	value = if element == "a" or element == "button" {
		Markup.text(inner)
	} else {
		attribute = |wanted| pairs.find_first(|(name, _)| name == wanted).map_ok(|(_, found)| found)
		attribute("alt") ?? (attribute("title") ?? "")
	}
	Text.truncate(value, 200)
}

url_shaped : Str -> Bool
url_shaped = |raw| {
	value = raw.trim()
	if value.is_empty() or value.count_utf8_bytes() > 2048 or value.to_utf8().any(|b| b <= 32) {
		return False
	}
	lowered = value.with_ascii_lowercased()
	if ["http://", "https://", "./", "../"].any(|prefix| lowered.starts_with(prefix)) {
		True
	} else if lowered.starts_with("/") {
		value.count_utf8_bytes() > 1 and !lowered.starts_with("/*")
	} else {
		path = lowered.split_first("?").map_ok(|part| part.before) ?? lowered
		[".jpg", ".jpeg", ".png", ".gif", ".webp", ".avif"].any(|extension| path.ends_with(extension))
	}
}

script_urls : Str -> List(Str)
script_urls = |script| quoted_strings(script).keep_if(url_shaped).concat(absolute_runs(script))

quoted_strings : Str -> List(Str)
quoted_strings = |script| {
	var $found = []
	var $current = []
	var $quote = 0.U8
	var $escape = False
	for b in script.to_utf8() {
		if $quote == 0 {
			if b == '"' or b == '\'' or b == '`' {
				$quote = b
				$current = []
			}
		} else if $escape {
			$current = $current.append(b)
			$escape = False
		} else if b == '\\' {
			$current = $current.append(b)
			$escape = True
		} else if b == $quote {
			$found = $found.append(unescape(Str.from_utf8_lossy($current)))
			$quote = 0
		} else if b == '\n' and $quote != '`' {
			$quote = 0
		} else {
			$current = $current.append(b)
		}
	}
	$found
}

## Undo the escapes that scripts use in URLs, such as `\\/` and `\\u002F`.
unescape : Str -> Str
unescape = |text| {
	if !text.contains("\\") {
		return text
	}
	escapes = [
		("\\/", "/"),
		("\\u002F", "/"),
		("\\u002f", "/"),
		("\\u0026", "&"),
		("\\u003D", "="),
		("\\u003d", "="),
		("\\x2F", "/"),
		("\\x2f", "/"),
	]
	escapes.fold(text, |done, (escaped, plain)| done.replace_each(escaped, plain))
}

absolute_runs : Str -> List(Str)
absolute_runs = |text| {
	bytes = unescape(text).to_utf8()
	var $found = []
	var $at = 0.U64
	while True {
		$at = Ascii.find(bytes, ['h', 't', 't', 'p'], $at) ?? (break)
		if $at + 7 >= bytes.len() {
			break
		}
		suffix = if (Ascii.lower(bytes.get($at + 4) ?? 0) == 's') 5.U64 else 4.U64
		if bytes.sublist({ start: $at + suffix, len: 3 }) == [':', '/', '/'] {
			var $end = $at
			while $end < bytes.len() and !stops_run(bytes.get($end) ?? 0) {
				$end = $end + 1
			}
			$found = $found.append(Str.from_utf8_lossy(bytes.sublist({ start: $at, len: $end - $at })))
			$at = $end
		} else {
			$at = $at + 1
		}
	}
	$found
}

stops_run : U8 -> Bool
stops_run = |b| b <= 32 or ['"', '\'', '`', '<', '>', ')', '\\'].contains(b)

style_urls : Str -> List(Str)
style_urls = |css| css.split_on("url(").drop_first(1).map(
	|part| {
		value = (part.split_first(")").map_ok(|found| found.before) ?? "").trim()
		Markup.decode(value.drop_prefix("\"").drop_suffix("\"").drop_prefix("'").drop_suffix("'"))
	},
)

urls : Str, Str -> List(Str)
urls = |page, html| Inventory.read(at(page), html).links.map(|link| link.url.to_str())

at : Str -> Url
at = |text| Url.parse(text) ?? crash "Inventory tests: the page URL is valid"

expect urls("https://example.com/s/1", "<A HREF=\"/ch/1\">Ch 1</A><IMG SRC='/p/1.png'>") == ["https://example.com/ch/1", "https://example.com/p/1.png"]

expect Inventory.read(at("https://example.com/s/1"), "<a href=/ch/27>No.&nbsp;27</a>").links == [{ url: "https://example.com/ch/27", element: "a", attribute: "href", label: "No. 27" }]

expect urls("https://example.com/s/1", "<a href=\"&#47;ch&#x2F;3\">3</a>") == ["https://example.com/ch/3"]

expect urls("https://example.com/s/1", "<a href = \"  /ch/4\n \" >4</a>") == ["https://example.com/ch/4"]

expect urls("https://example.com/s/1", "<a href=\"https://WWW.Example.com/ch/5\">5</a>") == ["https://www.example.com/ch/5"]

expect urls("https://example.com/s/1", "<img src=\"//cdn.example.net/6/001.webp\">") == ["https://cdn.example.net/6/001.webp"]

expect {
	found = Inventory.read(at("https://example.com/s/1"), "<a href=\"/ch/7>7</a><a href=\"/ch/8\">8</a>")
	found.links.map(|link| link.url) == ["https://example.com/ch/7", "https://example.com/ch/8"]
}
expect Inventory.read(at("https://example.com/s/1"), "<a href=\"/ch/7>7</a><a href=\"/ch/8\">8</a>").warnings == [UnclosedQuote({ element: "a", at: 0 })]

expect urls("https://example.com/s/one/list", "<a href=\"../two/9\">9</a>") == ["https://example.com/s/two/9"]
expect urls("https://example.com/s/one/list", "<base href=\"https://cdn.example.com/b/\"><img src=\"p/1.png\">") == ["https://cdn.example.com/b/", "https://cdn.example.com/b/p/1.png"]

expect {
	page = Str.join_with(
		[
			"<img data-src=\"/lazy/1.jpg\" srcset=\"/s/1.jpg 1x, /s/2.jpg 2x\" type=\"image/jpeg\" class=\"page\">",
			"<option value=\"/ch/10\">10</option><button onclick=\"location.href='/ch/11'\">11</button>",
			"<a href=\"javascript:open('/ch/12')\">12</a><div style=\"background:url('/bg.png')\"></div>",
			"<script>var pages = [\"https:\\/\\/img.example.com\\/13\\/1.png\", '/ch/14']; // don't",
			"var next = \"https://example.com/ch/15\";</script>",
			"<script type=\"application/json\">{\"image\":\"/16/1.webp\",\"title\":\"Chapter 16\"}</script>",
		],
		"\n",
	)
	urls("https://example.com/s/1", page) == [
		"https://example.com/lazy/1.jpg",
		"https://example.com/s/1.jpg",
		"https://example.com/s/2.jpg",
		"https://example.com/ch/10",
		"https://example.com/ch/11",
		"https://example.com/ch/12",
		"https://example.com/bg.png",
		"https://img.example.com/13/1.png",
		"https://example.com/ch/14",
		"https://example.com/ch/15",
		"https://example.com/16/1.webp",
	]
}

expect Inventory.read(at("https://example.com/"), "<a href=\"https://user@evil.example/\">x</a><a href=\"mailto:a@example.com\">m</a>").warnings == [Unresolved({ element: "a", attribute: "href", value: "https://user@evil.example/" })]

expect Inventory.read(at("https://example.com/"), Str.join_with(List.repeat("<a href=/x>", 2).concat(["<a href=/y>"]), "")).links.len() == 2

expect {
	page = "<A href='/A'>First</a><a href='/A'>Second</A><ScRiPt>HTtPs://cdn.example.com/A.webp</sCRipt><img src='/A'>"
	result = Inventory.read(at("https://example.com/"), page)
	result.links.map(|link| (link.attribute, link.url.to_str(), link.label)) == [
		("href", "https://example.com/A", "First"),
		("script", "https://cdn.example.com/A.webp", ""),
		("src", "https://example.com/A", ""),
	] and result.warnings.is_empty()
}

expect {
	page = "<a href='https://user@example.com/x' data-other='https://user@example.com/y'>x</a><script>https://user@example.com/z</script>"
	result = Inventory.read(at("https://example.com/"), page)
	result.links.is_empty() and result.warnings == [Unresolved({ element: "a", attribute: "href", value: "https://user@example.com/x" })]
}
