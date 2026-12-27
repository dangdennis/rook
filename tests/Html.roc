Html :: [].{
	Links : { hrefs : List(Str), ids : List(Str) }

	links : Str -> Try(Links, [DuplicateId(Str)])
	links = |text| {
		bytes = text.to_utf8()
		count = bytes.len()
		var $at = 0
		var $hrefs = []
		var $ids = []
		while $at < count {
			if at(bytes, $at) != '<' {
				$at = $at + 1
			} else if starts_at(bytes, $at, "<!--") {
				$at = find(bytes, $at + 4, "-->") + 3
			} else if is_letter(at(bytes, $at + 1)) {
				tag = start_tag(bytes, $at + 1)
				for (name, value) in tag.attributes {
					if name == "id" {
						if $ids.contains(value) {
							return Err(DuplicateId(value))
						}
						$ids = $ids.append(value)
					}
				}
				key = if (tag.name == "script") "src" else "href"
				match tag.attributes.find_last(|(name, _)| name == key) {
					Ok((_, value)) =>
						if !value.starts_with("data:") {
							$hrefs = $hrefs.append(value)
						}
					Err(_) => {}
				}
				$at = tag.end
				if tag.name == "script" or tag.name == "style" {
					$at = find_caseless(bytes, $at, "</${tag.name}")
				}
			} else {
				$at = find(bytes, $at + 1, ">") + 1
			}
		}
		Ok({ hrefs: $hrefs, ids: $ids })
	}

	resolve : Str, Str -> Str
	resolve = |base, href| {
		page = before(before(base, "#"), "?")
		if href.is_empty() {
			before(base, "#")
		} else if href.starts_with("#") {
			"${before(base, "#")}${href}"
		} else if href.starts_with("?") {
			"${page}${href}"
		} else if href.contains("://") or href.starts_with("//") or href.contains(":") and !href.contains("/") {
			href
		} else if href.starts_with("/") {
			normalize(href)
		} else {
			directory = match page.split_last("/") {
				Ok({ before: dir, after: _ }) => "${dir}/"
				Err(_) => "/"
			}
			normalize("${directory}${href}")
		}
	}
}

before : Str, Str -> Str
before = |text, separator|
	match text.split_first(separator) {
		Ok({ before: head, after: _ }) => head
		Err(_) => text
	}

normalize : Str -> Str
normalize = |reference| {
	(path, rest) = match reference.split_first("#") {
		Ok({ before: head, after }) => (head, "#${after}")
		Err(_) => (reference, "")
	}
	(plain, query) = match path.split_first("?") {
		Ok({ before: head, after }) => (head, "?${after}")
		Err(_) => (path, "")
	}
	segments = plain.split_on("/").drop_first(1)
	last = segments.last() ?? ""
	kept = segments.fold(
		[],
		|stack, segment|
			if segment == "." {
				stack
			} else if segment == ".." {
				stack.drop_last(1)
			} else {
				stack.append(segment)
			},
	)
	trailing = if ((last == "." or last == "..") and !kept.is_empty()) "/" else ""
	"/${Str.join_with(kept, "/")}${trailing}${query}${rest}"
}

Tag : { name : Str, attributes : List((Str, Str)), end : U64 }

start_tag : List(U8), U64 -> Tag
start_tag = |bytes, from| {
	count = bytes.len()
	name_end = skip(bytes, from, |b| is_letter(b) or (b >= '0' and b <= '9') or b == '-' or b == ':')
	var $at = name_end
	var $attributes = []
	var $open = True
	while $open and $at < count {
		$at = skip(bytes, $at, |b| is_space(b) or b == '/')
		if $at >= count or at(bytes, $at) == '>' {
			$open = False
		} else {
			key_end = skip(bytes, $at, |b| !(is_space(b) or b == '=' or b == '>' or b == '/'))
			key = text_between(bytes, $at, key_end).with_ascii_lowercased()
			after_key = skip(bytes, key_end, is_space)
			if at(bytes, after_key) == '=' {
				value_start = skip(bytes, after_key + 1, is_space)
				quote = at(bytes, value_start)
				if quote == '"' or quote == '\'' {
					close = skip(bytes, value_start + 1, |b| b != quote)
					$attributes = $attributes.append((key, unescape(text_between(bytes, value_start + 1, close))))
					$at = close + 1
				} else {
					value_end = skip(bytes, value_start, |b| !(is_space(b) or b == '>'))
					$attributes = $attributes.append((key, unescape(text_between(bytes, value_start, value_end))))
					$at = value_end
				}
			} else {
				$attributes = $attributes.append((key, ""))
				$at = if (key_end == $at) $at + 1 else after_key
			}
		}
	}
	{ name: text_between(bytes, from, name_end).with_ascii_lowercased(), attributes: $attributes, end: $at + 1 }
}

unescape : Str -> Str
unescape = |value|
	value
		.replace_each("&lt;", "<")
		.replace_each("&gt;", ">")
		.replace_each("&quot;", "\"")
		.replace_each("&#39;", "'")
		.replace_each("&#x27;", "'")
		.replace_each("&apos;", "'")
		.replace_each("&amp;", "&")

at : List(U8), U64 -> U8
at = |bytes, index| bytes.get(index) ?? 0

text_between : List(U8), U64, U64 -> Str
text_between = |bytes, start, end| Str.from_utf8_lossy(bytes.sublist({ start, len: end - start.min(end) }))

skip : List(U8), U64, (U8 -> Bool) -> U64
skip = |bytes, from, keep| {
	var $at = from
	while $at < bytes.len() and keep(at(bytes, $at)) {
		$at = $at + 1
	}
	$at
}

starts_at : List(U8), U64, Str -> Bool
starts_at = |bytes, index, prefix| bytes.sublist({ start: index, len: prefix.count_utf8_bytes() }) == prefix.to_utf8()

find : List(U8), U64, Str -> U64
find = |bytes, from, needle| {
	var $at = from
	while $at < bytes.len() and !starts_at(bytes, $at, needle) {
		$at = $at + 1
	}
	$at
}

find_caseless : List(U8), U64, Str -> U64
find_caseless = |bytes, from, needle| {
	length = needle.count_utf8_bytes()
	var $at = from
	while $at < bytes.len() and !text_between(bytes, $at, $at + length).caseless_ascii_equals(needle) {
		$at = $at + 1
	}
	$at
}

is_letter : U8 -> Bool
is_letter = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z')

is_space : U8 -> Bool
is_space = |b| b == ' ' or b == '\n' or b == '\t' or b == '\r' or b == 12

expect
	Html.links("<html><a class=\"x\" href=\"/a?x=1&amp;y=2\" id=top>t</a><!-- <a href=\"/no\"> --><script src='/s.js'>if (a<b) {}</script><link href=\"data:,\"><h2 id=\"b\">")
		== Ok({ hrefs: ["/a?x=1&y=2", "/s.js"], ids: ["top", "b"] })

expect Html.links("<p id=a></p><p id=a>") == Err(DuplicateId("a"))
expect Html.resolve("/guide/web.html", "#top") == "/guide/web.html#top"
expect Html.resolve("/guide/web.html", "sql.html#x") == "/guide/sql.html#x"
expect Html.resolve("/guide/web.html", "../assets/a.css") == "/assets/a.css"
expect Html.resolve("/", "/guide/./a/../b.html") == "/guide/b.html"
expect Html.resolve("/guide/", "..") == "/"
