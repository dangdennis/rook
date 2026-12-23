import Ascii
import rook.Text

## Read elements, attributes and text from an HTML page. This is a tolerant scanner, not
## a browser parser: it never fails or runs anything, and an element ends at the first
## closing tag of its name. Treat what it returns as untrusted.
Markup :: [].{

	## The lower-case name of an element or an attribute, such as `"img"`, matched in
	## any case. Literals are checked at compile time; use `parse` for run-time text.
	Name :: Str.{
		from_quote : Str -> Try(Name, [BadQuotedBytes(Str)])
		from_quote = |raw| {
			message = "an element or attribute name has only lower-case letters, digits and - _ : . @"
			Name.parse(raw).map_err(|_| BadQuotedBytes(message))
		}

		parse : Str -> Try(Name, [InvalidName])
		parse = |raw|
			# `@` too, for attributes such as Alpine's `@click`.
			if !raw.is_empty() and raw.to_utf8().all(|b| is_name_byte(b) or b == '@') {
				Ok(Name.(raw))
			} else {
				Err(InvalidName)
			}

		to_str : Name -> Str
		to_str = |Name.(raw)| raw
	}

	## The attribute text of an opening tag. Only `elements` and `tags` make one, so
	## other text cannot take its place.
	Tag :: Str.{
		to_str : Tag -> Str
		to_str = |Tag.(raw)| raw
	}

	## The attribute text of an opening tag and the markup up to its closing tag.
	Element : { tag : Tag, inner : Str }

	## An opening tag, with the byte offsets of its `<` and of the end of its `>`.
	Opening : { name : Str, tag : Tag, at : U64, end : U64 }

	## `UnclosedQuote`: an attribute's quote does not close before the next markup, so
	## the tag was ended at its first `>`, where a browser may read on.
	Warning : [UnclosedQuote({ element : Str, at : U64 })]

	## Every opening tag in document order. A `<` that does not start a tag name is
	## text.
	tags : Str -> { tags : List(Opening), warnings : List(Warning) }
	tags = |html| {
		bytes = html.to_utf8()
		var $at = 0.U64
		var $tags = []
		var $warnings = []
		while True {
			open = match Ascii.find(bytes, ['<'], $at) {
				Ok(index) => index
				Err(_) => {
					break
				}
			}
			name_end = name_span(bytes, open + 1)
			if name_end == open + 1 or !boundary(bytes, name_end) {
				$at = open + 1
			} else {
				name = slice(bytes, open + 1, name_end).with_ascii_lowercased()
				match tag_end(bytes, name_end) {
					Ok({ close, unclosed }) => {
						$tags = $tags.append({ name, tag: Tag.(slice(bytes, name_end, close)), at: open, end: close + 1 })
						if unclosed {
							$warnings = $warnings.append(UnclosedQuote({ element: name, at: open }))
						}
						$at = close + 1
					}
					Err(_) => {
						break
					}
				}
			}
		}
		{ tags: $tags, warnings: $warnings }
	}

	## The markup between each opening tag and the first closing tag of its name, in
	## order: `""` for a void element or a tag that is never closed.
	contents : Str, List(Opening) -> List(Str)
	contents = |html, openings| {
		bytes = html.to_utf8()
		ends = closings(bytes)
		openings.map(|opening| content(bytes, ends, opening))
	}

	## Every element called `name` in document order, nested ones included.
	elements : Str, Name -> List(Element)
	elements = |html, element| {
		name = element.to_str()
		openings = tags(html).tags.keep_if(|opening| opening.name == name)
		List.map2(openings, contents(html, openings), |opening, inner| { tag: opening.tag, inner })
	}

	## The attributes of an opening tag: lower-case names, and values with character
	## references decoded.
	attrs : Tag -> List((Str, Str))
	attrs = |Tag.(raw)| scan(raw)

	## One attribute. When a name repeats, the first wins, as in a browser.
	attr : Tag, Name -> Try(Str, [Missing])
	attr = |Tag.(raw), attribute| {
		name = attribute.to_str()
		for (key, value) in scan(raw) {
			if key == name {
				return Ok(value)
			}
		}
		Err(Missing)
	}

	## The text of some markup, with tags removed, references decoded and whitespace
	## collapsed.
	text : Str -> Str
	text = |html| {
		parts = html.split_on("<")
		first = parts.first() ?? ""
		pieces = parts.drop_first(1).map(
			|part| match part.split_first(">") {
				Ok(tag) => tag.after
				Err(_) => ""
			},
		)
		decoded = decode(Str.join_with([first].concat(pieces), " "))
		# A no-break space counts as whitespace too.
		spaced = ["\u(00A0)", "\n", "\t", "\r", "\u(000C)"].fold(decoded, |done, blank| done.replace_each(blank, " "))
		Str.join_with(spaced.split_on(" ").keep_if(|word| !word.is_empty()), " ")
	}

	## Decode numeric character references and the named ones pages use for punctuation
	## and spacing. Others stay as written.
	decode : Str -> Str
	decode = |value| {
		if !value.contains("&") {
			return value
		}
		bytes = value.to_utf8()
		var $out = []
		var $at = 0.U64
		while $at < bytes.len() {
			b = bytes.get($at) ?? 0
			if b == '&' {
				match char_ref(bytes, $at + 1) {
					Ok({ decoded, next }) => {
						$out = $out.concat(decoded)
						$at = next
					}
					Err(_) => {
						$out = $out.append(b)
						$at = $at + 1
					}
				}
			} else {
				$out = $out.append(b)
				$at = $at + 1
			}
		}
		Str.from_utf8_lossy($out)
	}
}

void_elements = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]

## The offsets of the closing tags of each element name, in page order. One
## pass over the page, so many unclosed elements cannot make `contents` slow.
closings : List(U8) -> Dict(Str, List(U64))
closings = |bytes| {
	var $ends = Dict.empty()
	var $at = 0.U64
	while True {
		index = match Ascii.find(bytes, ['<', '/'], $at) {
			Ok(found) => found
			Err(_) => {
				break
			}
		}
		name_end = name_span(bytes, index + 2)
		if name_end > index + 2 and boundary(bytes, name_end) {
			name = slice(bytes, index + 2, name_end).with_ascii_lowercased()
			offsets = $ends.get(name) ?? []
			# Take the list out first: an append to a shared list copies it.
			$ends = $ends.insert(name, [])
			$ends = $ends.insert(name, offsets.append(index))
		}
		$at = name_end
	}
	$ends
}

content : List(U8), Dict(Str, List(U64)), Markup.Opening -> Str
content = |bytes, ends, opening| {
	if void_elements.contains(opening.name) {
		return ""
	}
	offsets = ends.get(opening.name) ?? []
	var $low = 0.U64
	var $high = offsets.len()
	while $low < $high {
		middle = $low + ($high - $low) // 2
		if (offsets.get(middle) ?? 0) < opening.end {
			$low = middle + 1
		} else {
			$high = middle
		}
	}
	match offsets.get($low) {
		Ok(index) => slice(bytes, opening.end, index)
		Err(_) => ""
	}
}

boundary : List(U8), U64 -> Bool
boundary = |bytes, index| match bytes.get(index) {
	Ok(b) => is_space(b) or b == '>' or b == '/'
	Err(_) => True
}

is_space : U8 -> Bool
is_space = |b| b == ' ' or b == '\n' or b == '\t' or b == '\r' or b == 12

is_name_byte : U8 -> Bool
is_name_byte = |b| (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or ['-', '_', ':', '.'].contains(b)

name_span : List(U8), U64 -> U64
name_span = |bytes, start| {
	first = Ascii.lower(bytes.get(start) ?? 0)
	if first < 'a' or first > 'z' {
		return start
	}
	var $at = start + 1
	while $at < bytes.len() {
		b = Ascii.lower(bytes.get($at) ?? 0)
		if is_name_byte(b) {
			$at = $at + 1
		} else {
			break
		}
	}
	$at
}

slice : List(U8), U64, U64 -> Str
slice = |bytes, start, stop| Str.from_utf8_lossy(bytes.sublist({ start, len: stop - start }))

## Where a tag that starts before `start` ends. One pass that stops at the next
## markup, so many unclosed quotes cannot make `tags` slow.
tag_end : List(U8), U64 -> Try({ close : U64, unclosed : Bool }, [Unclosed])
tag_end = |bytes, start| {
	first = Ascii.find(bytes, ['>'], start) ? |_| Unclosed
	var $state = 0.U8
	var $quote = 0.U8
	var $at = start
	while $at < bytes.len() {
		b = bytes.get($at) ?? 0
		space = is_space(b)
		if $state == 4 {
			if b == $quote {
				$state = 0
			}
		} else if b == '>' {
			return Ok({ close: $at, unclosed: False })
		} else if $state == 3 {
			if b == 34 or b == 39 {
				$quote = b
				$state = 4
			} else if !space {
				$state = 5
			}
		} else if $state == 5 {
			if space {
				$state = 0
			}
		} else if b == '=' and $state != 0 {
			$state = 3
		} else if b == '/' {
			$state = 0
		} else if space {
			$state = if ($state == 0) 0 else 2
		} else {
			$state = 1
		}
		if $at > first and starts_markup(bytes, $at) {
			break
		}
		$at = $at + 1
	}
	Ok({ close: first, unclosed: True })
}

starts_markup : List(U8), U64 -> Bool
starts_markup = |bytes, at|
	if bytes.get(at) == Ok('<') {
		next = Ascii.lower(bytes.get(at + 1) ?? 0)
		(next >= 'a' and next <= 'z') or next == '/' or next == '!'
	} else {
		False
	}

char_ref : List(U8), U64 -> Try({ decoded : List(U8), next : U64 }, [NotReference])
char_ref = |bytes, start| {
	if bytes.get(start) == Ok('#') {
		hex = bytes.get(start + 1) == Ok('x') or bytes.get(start + 1) == Ok('X')
		digits_start = if (hex) start + 2 else start + 1
		var $at = digits_start
		var $code = 0.U32
		while $at < bytes.len() and $at < digits_start + 8 {
			b = Ascii.lower(bytes.get($at) ?? 0)
			digit = if b >= '0' and b <= '9' {
				Ok((b - '0').to_u32())
			} else if hex and b >= 'a' and b <= 'f' {
				Ok((b - 'a' + 10).to_u32())
			} else {
				Err(NotDigit)
			}
			match digit {
				Ok(d) => {
					$code = $code * (if (hex) 16 else 10) + d
					$at = $at + 1
				}
				Err(_) => {
					break
				}
			}
		}
		if $at == digits_start {
			return Err(NotReference)
		}
		next = if (bytes.get($at) == Ok(';')) $at + 1 else $at
		Ok({ decoded: Text.encode_code_point(if ($code == 0) 0xFFFD else $code), next })
	} else {
		var $at = start
		while $at < bytes.len() and $at < start + 10 {
			b = Ascii.lower(bytes.get($at) ?? 0)
			if (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') {
				$at = $at + 1
			} else {
				break
			}
		}
		if bytes.get($at) != Ok(';') {
			return Err(NotReference)
		}
		code = named(slice(bytes, start, $at)) ? |_| NotReference
		Ok({ decoded: Text.encode_code_point(code), next: $at + 1 })
	}
}

named : Str -> Try(U32, [Unknown])
named = |name| match name {
	"amp" => Ok(38)
	"lt" => Ok(60)
	"gt" => Ok(62)
	"quot" => Ok(34)
	"apos" => Ok(39)
	"nbsp" => Ok(160)
	"ensp" => Ok(8194)
	"emsp" => Ok(8195)
	"thinsp" => Ok(8201)
	"zwnj" => Ok(8204)
	"zwj" => Ok(8205)
	"ndash" => Ok(8211)
	"mdash" => Ok(8212)
	"lsquo" => Ok(8216)
	"rsquo" => Ok(8217)
	"ldquo" => Ok(8220)
	"rdquo" => Ok(8221)
	"bull" => Ok(8226)
	"hellip" => Ok(8230)
	"laquo" => Ok(171)
	"raquo" => Ok(187)
	"middot" => Ok(183)
	"copy" => Ok(169)
	"reg" => Ok(174)
	"trade" => Ok(8482)
	"times" => Ok(215)
	"sol" => Ok(47)
	"colon" => Ok(58)
	"period" => Ok(46)
	"quest" => Ok(63)
	"equals" => Ok(61)
	"num" => Ok(35)
	_ => Err(Unknown)
}

pair : List(U8), List(U8) -> (Str, Str)
pair = |name, value| (Str.from_utf8_lossy(name), Markup.decode(Str.from_utf8_lossy(value)))

scan : Str -> List((Str, Str))
scan = |tag| {
	var $attrs = []
	var $name = []
	var $value = []
	var $state = 0.U8
	var $quote = 0.U8
	for b in tag.to_utf8() {
		space = is_space(b)
		if $state == 0 {
			if !space and b != '/' {
				$name = [Ascii.lower(b)]
				$state = 1
			}
		} else if $state == 1 {
			if b == '=' {
				$state = 3
			} else if space {
				$state = 2
			} else if b == '/' {
				$attrs = $attrs.append(pair($name, []))
				$state = 0
			} else {
				$name = $name.append(Ascii.lower(b))
			}
		} else if $state == 2 {
			if b == '=' {
				$state = 3
			} else if !space {
				$attrs = $attrs.append(pair($name, []))
				if b == '/' {
					$state = 0
				} else {
					$name = [Ascii.lower(b)]
					$state = 1
				}
			}
		} else if $state == 3 {
			if b == 34 or b == 39 {
				$quote = b
				$value = []
				$state = 4
			} else if !space {
				$value = [b]
				$state = 5
			}
		} else if $state == 4 {
			if b == $quote {
				$attrs = $attrs.append(pair($name, $value))
				$state = 0
			} else {
				$value = $value.append(b)
			}
		} else {
			if space {
				$attrs = $attrs.append(pair($name, $value))
				$state = 0
			} else {
				$value = $value.append(b)
			}
		}
	}
	if $state == 1 or $state == 2 or $state == 3 {
		$attrs.append(pair($name, []))
	} else if $state == 4 or $state == 5 {
		$attrs.append(pair($name, $value))
	} else {
		$attrs
	}
}

expect Markup.attrs(Tag.(" href='/a?x=1&amp;y=2' Class=big disabled data-n = \"3\"")) == [("href", "/a?x=1&y=2"), ("class", "big"), ("disabled", ""), ("data-n", "3")]
expect Markup.attr(Tag.(" alt=\"x src='https://evil.example/a.png'\" src='/real.png'"), "src") == Ok("/real.png")
expect Markup.attr(Tag.(" src=a.png src=b.png"), "src") == Ok("a.png")
expect Markup.attr(Tag.(" data-src=a.png"), "src") == Err(Missing)
expect Markup.attr(Tag.(" title=It's src=a.png"), "src") == Ok("a.png")

expect Markup.elements("<abbr>x</abbr><a href='/1'>one <b>1</b></a><a\nhref=\"/2\" title=\"a > b\">two</a>", "a").map(|e| (e.tag.to_str(), e.inner)) == [(" href='/1'", "one <b>1</b>"), ("\nhref=\"/2\" title=\"a > b\"", "two")]
expect Markup.elements("<img src=a.png><img src=b.png/><imgx src=c.png>", "img").map(|e| Markup.attr(e.tag, "src")) == [Ok("a.png"), Ok("b.png/")]
expect Markup.elements("<img src=a.png><p>x</p></img>", "img").map(|e| (e.tag.to_str(), e.inner)) == [(" src=a.png", "")]
expect Markup.elements("<div><div>in</div></div>", "div").map(|e| e.inner) == ["<div>in", "in"]
expect Markup.elements("<a href='unclosed", "a").is_empty()
expect Markup.elements("plain", "a").is_empty()

expect Markup.Name.parse("IMG").is_err()
expect Markup.Name.parse("").is_err()
expect Markup.Name.parse("a b").is_err()
expect Markup.Name.parse("data-src").map_ok(|name| name.to_str()) == Ok("data-src")

expect Markup.text("  <span>No.\n 27</span><i>Tom &amp; Jerry</i> ") == "No. 27 Tom & Jerry"
expect Markup.text("&amp;lt;") == "&lt;"

expect Markup.elements("<A HREF='/1'>One</A><Img Src=a.png><a href=/2>Two</abbr></a>", "a").map(|e| (Markup.attr(e.tag, "href"), e.inner)) == [(Ok("/1"), "One"), (Ok("/2"), "Two</abbr>")]
expect Markup.elements("<IMG SRC=a.png>", "img").map(|e| Markup.attr(e.tag, "src")) == [Ok("a.png")]

expect {
	page = "<a href=\"/1>One</a> <a href=\"/2\">Two</a>"
	scanned = Markup.tags(page)
	scanned.tags.keep_if(|t| t.name == "a").len() == 2 and scanned.warnings == [UnclosedQuote({ element: "a", at: 0 })]
}
expect Markup.tags("<a title=\"a > b\" href=/x>").warnings == []
expect Markup.tags("<a b=\">\" c=<a b=\">\" c=").tags.map(|t| t.at) == [0, 11]
expect Markup.elements("</p><p>one<P>two</p ></pre>", "p").map(|e| e.inner) == ["one<P>two", "two"]
expect Markup.tags("<a href=\"/never>closed").tags.map(|t| t.tag.to_str()) == [" href=\"/never"]

expect Markup.decode("a&nbsp;b") == "a\u(00A0)b"
expect Markup.decode("&#47;ch&#x2F;12&#X2f;") == "/ch/12/"
expect Markup.decode("&#8217;&rsquo;&hellip;&#128512;") == "\u(2019)\u(2019)\u(2026)\u(1F600)"
expect Markup.decode("&#0;&#xD800;&#x110000;") == "\u(FFFD)\u(FFFD)\u(FFFD)"
expect Markup.decode("&#47&unknown; &amp &") == "/&unknown; &amp &"
expect Markup.text("No.&nbsp;27") == "No. 27"
