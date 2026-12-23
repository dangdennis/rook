# Rook Crawl

The parts of a scraper that are the same for every site, written so that a hostile or broken page cannot steer the program. The package has no platform. The caller passes its effects in, so one crawler runs from a CLI, from a web handler and from a background worker. The effects are one `rook.Io` record, the same type for both packages.

| Module | Contract |
| --- | --- |
| Fetch | `get!` and `get_text!` contact only the origins listed in the policy, never follow a redirect, retry a 429 or 5xx a bounded number of times, cap every wait (`Retry-After` included) and refuse a body over the size limit. `allowed` is the pure URL check: the URL's origin must be one of the policy's. URLs are `Url` values and origins are `Origin` values, both from `rook`. Errors: `Blocked` for a URL outside the policy, `Rejected(status)` for a final answer that is not 200, `TooLarge` and `Transport`. |
| Markup | `elements`, `tags`, `contents`, `attrs`, `attr`, `text` and `decode` read the tags, attributes and text a scraper needs. A tolerant scanner that never fails: tag names match in any case, character references (numeric and the common named ones) are decoded. `Url.resolve` in `rook` makes a link absolute as a browser does (`../`, `//host`, whitespace, `\`). An attribute quote left open past later markup ends the tag at its first `>` and is reported as a `Warning`. Attribute text inside another attribute's value does not match. |
| Inventory | `read(url, html)` lists every link-like value of a page as a `Url`, resolved against the page or its `<base href>` and labelled with where it came from: URL attributes, `srcset`, URL-shaped `data-*` and `value`s, `on*` handlers, `javascript:` links, CSS `url()`, and strings in scripts and embedded JSON. A URL attribute it cannot resolve, an unclosed quote or more than 5,000 links is a warning, so no link is lost without a word. |
| Sniff | `image` identifies PNG, JPEG, GIF and WebP by their leading bytes, so an HTML error page served as `.png` is rejected before it is stored. It returns a `Format` tag. `inspect` also reads the width and height. Use `media_type` and `extension` to render a format, or `from_media_type` to parse a stored value. |

```roc
rules = { ..Fetch.policy(["https://example.com", "https://cdn.example.com"]), user_agent: "my-reader" }
series : Url
series = "https://example.com/series/1"

page = Fetch.get_text!(io, rules, { url: series, referer: NoReferer })?
for image in Markup.elements(page, "img") {
    src = Markup.attr(image.tag, "src")?
    url = Url.resolve(series, src)?
    bytes = Fetch.get!(io, rules, { url, referer: Referer(series) })?
    info = Sniff.inspect(bytes)?
    content_type = Sniff.media_type(info.format)
}
```

`io` is the record described in [Rook S3](../rook-s3/README.md), so one value serves both packages. The policy's `backoff` and `max_wait` are `Duration` values from `rook`, and its origins are `rook`'s `Origin` values, the type that the CORS and CSRF checks use.

Element and attribute names are `Markup.Name` values, and an element's `tag` is a `Markup.Tag`, so `Markup.elements("img", page)` and `Markup.attr("src", image.tag)` do not compile. A quoted name must be in lower case, because Markup reads names in lower case: `"IMG"` does not compile. Use `Markup.Name.parse` for a name known only at run time.

## Limits

- An origin is a scheme and a host, with a port if needed, and no path. The compiler checks a quoted origin, and `Origin.parse` checks a value read at run time: `"https://example.com/login"` does not compile, and `parse` gives `Err(InvalidOrigin)` for it. An origin is kept in its normal form: the scheme and the host in lower case, with no `/` at the end and no default port (`https://Example.com:443/` is `https://example.com`). A `Url` is in the same normal form, so a URL passes when its origin is a listed one, whatever the spelling of its host and port. The policy uses only `https://` and `http://` origins, and ignores other schemes. List `http://` origins only for local fixtures.
- The policy checks the URL the program asks for. Give `send!` a transport that returns redirects as responses. basic-cli does with `Http.send!(request, {})`, and the Rook web host's `Http.send!` was observed to do the same. `zig build mangaka/test-crawl` checks both.
- `max_bytes` is checked after the transport has read the body. Also set the transport's own limit (the Rook web host defaults to 8 MiB per response). For pages from a host you do not trust, set both to about 1 MiB: a page of nested unclosed elements costs time that grows with the square of its size.
- `Markup` ends an element at the first closing tag of its name. It does not build a tree, run scripts or decode every named character reference. A page that builds its image URLs in JavaScript at run time needs a browser; `Inventory` finds only the URLs written in the page.
- Parsers and site rules belong to the application. Keep them pure and test them with saved pages.
