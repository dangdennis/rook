import Attr
import Res

## Build HTML from elements, attributes and escaped text. Functions named after a tag
## take attributes and children; void elements such as `img` take only attributes. Use
## `unsafe_raw` only for trusted markup.
##
## ```roc
## heading = Html.h1([Attr.class("title")], [Html.text(user.name)])
## page = Html.page({ title: "Profile", head: [], body: [heading] })
## response = Html.document_response(page)
## ```
##
## `document_response` includes the doctype. Use `Html.response(heading)`
## to send just the fragment.
Html :: [
	Element(Str, List(Attr), List(Html)),
	Void(Str, List(Attr)),
	Text(Str),
	Raw(Str),
	Fragment(List(Html)),
	Nothing,
].{

	## Text, escaped when rendered.
	text : Str -> Html
	text = |str| Text(str)

	## Insert trusted markup verbatim. Never pass unsanitized user data.
	unsafe_raw : Str -> Html
	unsafe_raw = |markup| Raw(markup)

	## Build a named tag such as `Html.element("my-chart", [], [])`. Invalid names drop
	## the subtree. Void tags ignore children.
	element : Str, List(Attr), List(Html) -> Html
	element = |tag, attrs, kids|
		if !is_valid_tag(tag) {
			Nothing
		} else if is_void_tag(tag) {
			Void(tag, attrs)
		} else {
			Element(tag, attrs, kids)
		}

	## Build a childless tag. Non-void tags still get a closing tag.
	void_element : Str, List(Attr) -> Html
	void_element = |tag, attrs| element(tag, attrs, [])

	## Several nodes without a wrapping element.
	fragment : List(Html) -> Html
	fragment = |nodes| Fragment(nodes)

	## Nothing at all.
	none : Html
	none = Nothing

	when : Bool, Html -> Html
	when = |condition, node| if (condition) node else Nothing

	## Render the value in `Ok` and skip `Err`.
	maybe : Try(ok, err), (ok -> Html) -> Html
	maybe = |result, build|
		match result {
			Ok(found) => build(found)
			Err(_) => Nothing
		}

	## Embed JSON for scripts to read through `textContent`. Escape HTML delimiters and
	## use `null` on encoding failure.
	json_script : Str, _ -> Html
	json_script = |element_id, val| json_data([Attr.id(element_id)], val)

	## `json_script` with other attributes than an id, for a script to find by its
	## place, as `Island.mount` does.
	json_data : List(Attr), _ -> Html
	json_data = |attrs, val| {
		encoded =
			match Json.to_str_try(val) {
				Ok(json) => script_json(json)
				Err(_) => "null"
			}
		Element("script", [Attr.type_("application/json")].concat(attrs), [Raw(encoded)])
	}

	## Escape `<`, `>` and `&` in JSON, so that it cannot close a `<script>` element.
	script_json : Str -> Str
	script_json = |json|
		json.replace_each("<", "\\u003c").replace_each(">", "\\u003e").replace_each("&", "\\u0026")

	## A whole HTML page. Its own type, so it cannot go where a fragment goes.
	Document :: { root : Html }

	## A page with UTF-8 `charset` and responsive `viewport` meta tags.
	##
	## ```roc
	## Html.page({
	##     title: "Todos",
	##     head: [Html.link([Attr.rel("stylesheet"), Attr.href("/app.css")])],
	##     body: [Html.h1([], [Html.text("Todos")])],
	## })
	## ```
	page : { title : Str, head : List(Html), body : List(Html) } -> Document
	page = |layout| {
		{ title: page_title, head: page_head, body: page_body } = layout
		document({
			html_attrs: [],
			title: page_title,
			head: page_head,
			body_attrs: [],
			body: page_body,
		})
	}

	## Like `page`, with attributes on the html and body elements, such as `lang`.
	document :
		{
			html_attrs : List(Attr),
			title : Str,
			head : List(Html),
			body_attrs : List(Attr),
			body : List(Html),
		} -> Document
	document = |layout| Document.{
		root: html(
			layout.html_attrs,
			[
				head(
					[],
					[
						meta([Attr.charset("utf-8")]),
						meta([Attr.name("viewport"), Attr.content(viewport)]),
						title([], [text(layout.title)]),
					].concat(layout.head),
				),
				body(layout.body_attrs, layout.body),
			],
		),
	}

	render : Html -> Str
	render = |node| write_node(Str.with_capacity(256), node)

	render_document : Document -> Str
	render_document = |doc| write_node(Str.with_capacity(256).concat("<!DOCTYPE html>"), doc.root)

	## A 200 HTML response with a fragment, such as one for htmx to swap in.
	response : Html -> Res
	response = |node| Res.html(render(node))

	## A 200 HTML response with a whole page, doctype included.
	document_response : Document -> Res
	document_response = |doc| Res.html(render_document(doc))

	## Escape HTML text and quoted attribute values.
	escape : Str -> Str
	escape = |str| write_escaped("", str)

	## For a whole page, use `page` or `document`, which add the doctype.
	html : List(Attr), List(Html) -> Html
	html = |attrs, kids| Element("html", attrs, kids)

	head : List(Attr), List(Html) -> Html
	head = |attrs, kids| Element("head", attrs, kids)

	body : List(Attr), List(Html) -> Html
	body = |attrs, kids| Element("body", attrs, kids)

	title : List(Attr), List(Html) -> Html
	title = |attrs, kids| Element("title", attrs, kids)

	## Prefer `Attr.src` for code and `json_script` for data. Browsers leave HTML
	## entities literal inside scripts.
	script : List(Attr), List(Html) -> Html
	script = |attrs, kids| Element("script", attrs, kids)

	## Use only trusted CSS with `unsafe_raw`.
	style : List(Attr), List(Html) -> Html
	style = |attrs, kids| Element("style", attrs, kids)

	noscript : List(Attr), List(Html) -> Html
	noscript = |attrs, kids| Element("noscript", attrs, kids)

	template : List(Attr), List(Html) -> Html
	template = |attrs, kids| Element("template", attrs, kids)

	header : List(Attr), List(Html) -> Html
	header = |attrs, kids| Element("header", attrs, kids)

	footer : List(Attr), List(Html) -> Html
	footer = |attrs, kids| Element("footer", attrs, kids)

	main : List(Attr), List(Html) -> Html
	main = |attrs, kids| Element("main", attrs, kids)

	nav : List(Attr), List(Html) -> Html
	nav = |attrs, kids| Element("nav", attrs, kids)

	section : List(Attr), List(Html) -> Html
	section = |attrs, kids| Element("section", attrs, kids)

	article : List(Attr), List(Html) -> Html
	article = |attrs, kids| Element("article", attrs, kids)

	aside : List(Attr), List(Html) -> Html
	aside = |attrs, kids| Element("aside", attrs, kids)

	h1 : List(Attr), List(Html) -> Html
	h1 = |attrs, kids| Element("h1", attrs, kids)

	h2 : List(Attr), List(Html) -> Html
	h2 = |attrs, kids| Element("h2", attrs, kids)

	h3 : List(Attr), List(Html) -> Html
	h3 = |attrs, kids| Element("h3", attrs, kids)

	h4 : List(Attr), List(Html) -> Html
	h4 = |attrs, kids| Element("h4", attrs, kids)

	h5 : List(Attr), List(Html) -> Html
	h5 = |attrs, kids| Element("h5", attrs, kids)

	h6 : List(Attr), List(Html) -> Html
	h6 = |attrs, kids| Element("h6", attrs, kids)

	p : List(Attr), List(Html) -> Html
	p = |attrs, kids| Element("p", attrs, kids)

	div : List(Attr), List(Html) -> Html
	div = |attrs, kids| Element("div", attrs, kids)

	span : List(Attr), List(Html) -> Html
	span = |attrs, kids| Element("span", attrs, kids)

	## Preserve the first newline in preformatted text.
	pre : List(Attr), List(Html) -> Html
	pre = |attrs, kids| Element("pre", attrs, kids)

	blockquote : List(Attr), List(Html) -> Html
	blockquote = |attrs, kids| Element("blockquote", attrs, kids)

	figure : List(Attr), List(Html) -> Html
	figure = |attrs, kids| Element("figure", attrs, kids)

	figcaption : List(Attr), List(Html) -> Html
	figcaption = |attrs, kids| Element("figcaption", attrs, kids)

	a : List(Attr), List(Html) -> Html
	a = |attrs, kids| Element("a", attrs, kids)

	strong : List(Attr), List(Html) -> Html
	strong = |attrs, kids| Element("strong", attrs, kids)

	em : List(Attr), List(Html) -> Html
	em = |attrs, kids| Element("em", attrs, kids)

	small : List(Attr), List(Html) -> Html
	small = |attrs, kids| Element("small", attrs, kids)

	b : List(Attr), List(Html) -> Html
	b = |attrs, kids| Element("b", attrs, kids)

	i : List(Attr), List(Html) -> Html
	i = |attrs, kids| Element("i", attrs, kids)

	u : List(Attr), List(Html) -> Html
	u = |attrs, kids| Element("u", attrs, kids)

	s : List(Attr), List(Html) -> Html
	s = |attrs, kids| Element("s", attrs, kids)

	sub : List(Attr), List(Html) -> Html
	sub = |attrs, kids| Element("sub", attrs, kids)

	sup : List(Attr), List(Html) -> Html
	sup = |attrs, kids| Element("sup", attrs, kids)

	mark : List(Attr), List(Html) -> Html
	mark = |attrs, kids| Element("mark", attrs, kids)

	abbr : List(Attr), List(Html) -> Html
	abbr = |attrs, kids| Element("abbr", attrs, kids)

	time : List(Attr), List(Html) -> Html
	time = |attrs, kids| Element("time", attrs, kids)

	code : List(Attr), List(Html) -> Html
	code = |attrs, kids| Element("code", attrs, kids)

	ul : List(Attr), List(Html) -> Html
	ul = |attrs, kids| Element("ul", attrs, kids)

	ol : List(Attr), List(Html) -> Html
	ol = |attrs, kids| Element("ol", attrs, kids)

	li : List(Attr), List(Html) -> Html
	li = |attrs, kids| Element("li", attrs, kids)

	dl : List(Attr), List(Html) -> Html
	dl = |attrs, kids| Element("dl", attrs, kids)

	dt : List(Attr), List(Html) -> Html
	dt = |attrs, kids| Element("dt", attrs, kids)

	dd : List(Attr), List(Html) -> Html
	dd = |attrs, kids| Element("dd", attrs, kids)

	table : List(Attr), List(Html) -> Html
	table = |attrs, kids| Element("table", attrs, kids)

	caption : List(Attr), List(Html) -> Html
	caption = |attrs, kids| Element("caption", attrs, kids)

	colgroup : List(Attr), List(Html) -> Html
	colgroup = |attrs, kids| Element("colgroup", attrs, kids)

	thead : List(Attr), List(Html) -> Html
	thead = |attrs, kids| Element("thead", attrs, kids)

	tbody : List(Attr), List(Html) -> Html
	tbody = |attrs, kids| Element("tbody", attrs, kids)

	tfoot : List(Attr), List(Html) -> Html
	tfoot = |attrs, kids| Element("tfoot", attrs, kids)

	tr : List(Attr), List(Html) -> Html
	tr = |attrs, kids| Element("tr", attrs, kids)

	th : List(Attr), List(Html) -> Html
	th = |attrs, kids| Element("th", attrs, kids)

	td : List(Attr), List(Html) -> Html
	td = |attrs, kids| Element("td", attrs, kids)

	## A literal POST endpoint owns the action, method and input names.
	form_for = |endpoint, attrs, build_fields| {
		target = endpoint.form_target()
		post_attrs = [Attr.method("post"), Attr.action(target.action)]
		Html.form(attrs.concat(post_attrs), build_fields(target.names))
	}

	## A captured endpoint formats and validates the link parameters.
	link_to = |endpoint, params, attrs, children|
		endpoint.href(params).map_ok(|href| Html.a(attrs.append(Attr.href(href)), children))

	## A form. Its `action` blocks `javascript:` URLs (see `Attr.safe_url`).
	form : List(Attr), List(Html) -> Html
	form = |attrs, kids| Element("form", attrs, kids)

	label : List(Attr), List(Html) -> Html
	label = |attrs, kids| Element("label", attrs, kids)

	## Set the initial value with a text child. Leading newlines are preserved.
	textarea : List(Attr), List(Html) -> Html
	textarea = |attrs, kids| Element("textarea", attrs, kids)

	## Give it `type_("button")` unless it submits its form.
	button : List(Attr), List(Html) -> Html
	button = |attrs, kids| Element("button", attrs, kids)

	select : List(Attr), List(Html) -> Html
	select = |attrs, kids| Element("select", attrs, kids)

	option : List(Attr), List(Html) -> Html
	option = |attrs, kids| Element("option", attrs, kids)

	optgroup : List(Attr), List(Html) -> Html
	optgroup = |attrs, kids| Element("optgroup", attrs, kids)

	fieldset : List(Attr), List(Html) -> Html
	fieldset = |attrs, kids| Element("fieldset", attrs, kids)

	legend : List(Attr), List(Html) -> Html
	legend = |attrs, kids| Element("legend", attrs, kids)

	output : List(Attr), List(Html) -> Html
	output = |attrs, kids| Element("output", attrs, kids)

	progress : List(Attr), List(Html) -> Html
	progress = |attrs, kids| Element("progress", attrs, kids)

	meter : List(Attr), List(Html) -> Html
	meter = |attrs, kids| Element("meter", attrs, kids)

	details : List(Attr), List(Html) -> Html
	details = |attrs, kids| Element("details", attrs, kids)

	summary : List(Attr), List(Html) -> Html
	summary = |attrs, kids| Element("summary", attrs, kids)

	dialog : List(Attr), List(Html) -> Html
	dialog = |attrs, kids| Element("dialog", attrs, kids)

	picture : List(Attr), List(Html) -> Html
	picture = |attrs, kids| Element("picture", attrs, kids)

	video : List(Attr), List(Html) -> Html
	video = |attrs, kids| Element("video", attrs, kids)

	audio : List(Attr), List(Html) -> Html
	audio = |attrs, kids| Element("audio", attrs, kids)

	canvas : List(Attr), List(Html) -> Html
	canvas = |attrs, kids| Element("canvas", attrs, kids)

	## Build SVG shapes with `element`.
	svg : List(Attr), List(Html) -> Html
	svg = |attrs, kids| Element("svg", attrs, kids)

	## Set a sandbox policy when embedding untrusted pages.
	iframe : List(Attr), List(Html) -> Html
	iframe = |attrs, kids| Element("iframe", attrs, kids)

	meta : List(Attr) -> Html
	meta = |attrs| Void("meta", attrs)

	link : List(Attr) -> Html
	link = |attrs| Void("link", attrs)

	base : List(Attr) -> Html
	base = |attrs| Void("base", attrs)

	img : List(Attr) -> Html
	img = |attrs| Void("img", attrs)

	br : List(Attr) -> Html
	br = |attrs| Void("br", attrs)

	hr : List(Attr) -> Html
	hr = |attrs| Void("hr", attrs)

	input : List(Attr) -> Html
	input = |attrs| Void("input", attrs)

	source : List(Attr) -> Html
	source = |attrs| Void("source", attrs)

	col : List(Attr) -> Html
	col = |attrs| Void("col", attrs)

	wbr : List(Attr) -> Html
	wbr = |attrs| Void("wbr", attrs)

	area : List(Attr) -> Html
	area = |attrs| Void("area", attrs)

	track : List(Attr) -> Html
	track = |attrs| Void("track", attrs)

	embed : List(Attr) -> Html
	embed = |attrs| Void("embed", attrs)

}

write_node : Str, Html -> Str
write_node = |buf, node| write_nested(buf, node, 0)

recursion_limit : U64
recursion_limit = 256

write_nested : Str, Html, U64 -> Str
write_nested = |buf, node, depth|
	if depth >= recursion_limit {
		write_deep(buf, node)
	} else {
		match node {
			Element(tag, attrs, kids) => {
				var $out = write_open(buf, tag, attrs, kids)
				for kid in kids {
					$out = write_nested($out, kid, depth + 1)
				}
				$out.concat("</").concat(tag).concat(">")
			}

			Void(tag, attrs) => write_attrs(buf.concat("<").concat(tag), attrs).concat(">")
			Text(str) => write_escaped(buf, str)
			Raw(markup) => buf.concat(markup)
			Fragment(nodes) => {
				var $out = buf
				for kid in nodes {
					$out = write_nested($out, kid, depth + 1)
				}
				$out
			}

			Nothing => buf
		}
	}

write_open : Str, Str, List(Attr), List(Html) -> Str
write_open = |buf, tag, attrs, kids| {
	opened = write_attrs(buf.concat("<").concat(tag), attrs).concat(">")
	if (eats_leading_newline(tag) and starts_with_newline(kids)) opened.concat("\n") else opened
}

write_deep : Str, Html -> Str
write_deep = |buf, root| {
	var $out = buf
	var $todo = [Visit(root)]
	var $more = True
	while $more {
		match $todo.last() {
			Ok(Visit(node)) => {
				$todo = $todo.drop_last(1)
				match node {
					Element(tag, attrs, kids) => {
						$out = write_open($out, tag, attrs, kids)
						# Push the children last to first, so the first is rendered
						# next.
						closing = $todo.append(Close(tag))
						$todo = kids.fold_rev(closing, |kid, todo| todo.append(Visit(kid)))
					}

					Void(tag, attrs) => {
						$out = write_attrs($out.concat("<").concat(tag), attrs).concat(">")
					}

					Text(str) => {
						$out = write_escaped($out, str)
					}

					Raw(markup) => {
						$out = $out.concat(markup)
					}

					Fragment(nodes) => {
						$todo = nodes.fold_rev($todo, |kid, todo| todo.append(Visit(kid)))
					}

					Nothing => {}
				}
			}

			Ok(Close(tag)) => {
				$todo = $todo.drop_last(1)
				$out = $out.concat("</").concat(tag).concat(">")
			}

			Err(_) => {
				$more = False
			}
		}
	}
	$out
}

eats_leading_newline : Str -> Bool
eats_leading_newline = |tag| {
	length = tag.count_utf8_bytes()
	(length == 3 and tag.caseless_ascii_equals("pre"))
		or (length == 8 and tag.caseless_ascii_equals("textarea"))
		or (length == 7 and tag.caseless_ascii_equals("listing"))
}

starts_with_newline : List(Html) -> Bool
starts_with_newline = |nodes|
	leading_byte(nodes, 0) == Newline

leading_byte : List(Html), U64 -> [Newline, Other, Empty]
leading_byte = |nodes, depth|
	nodes.fold_until(
		Empty,
		|_, node|
			match node {
				Text(str) => first_byte_of(str)
				Raw(markup) => first_byte_of(markup)
				Element(_, _, _) => Break(Other)
				Void(_, _) => Break(Other)
				Fragment(inner) =>
					if depth >= recursion_limit {
						Break(Other)
					} else {
						match leading_byte(inner, depth + 1) {
							Empty => Continue(Empty)
							found => Break(found)
						}
					}

				Nothing => Continue(Empty)
			},
	)

first_byte_of : Str -> [Continue([Newline, Other, Empty]), Break([Newline, Other, Empty])]
first_byte_of = |str|
	if str.is_empty() {
		Continue(Empty)
	} else if str.starts_with("\n") {
		Break(Newline)
	} else {
		Break(Other)
	}

write_escaped : Str, Str -> Str
write_escaped = |buf, str|
	if needs_escape(str) {
		buf.concat(Str.from_utf8_lossy(escape_bytes(str.to_utf8())))
	} else {
		buf.concat(str)
	}

needs_escape : Str -> Bool
needs_escape = |str| str.to_utf8().any(is_special)

is_special : U8 -> Bool
is_special = |byte| byte == '&' or byte == '<' or byte == '>' or byte == '"' or byte == '\''

escape_bytes : List(U8) -> List(U8)
escape_bytes = |bytes| {
	var $out = List.with_capacity(bytes.len() + 16)
	var $start = 0
	var $index = 0
	for byte in bytes {
		if is_special(byte) {
			$out = append_run($out, bytes, $start, $index).concat(entity(byte))
			$start = $index + 1
		}
		$index = $index + 1
	}
	append_run($out, bytes, $start, $index)
}

append_run : List(U8), List(U8), U64, U64 -> List(U8)
append_run = |buf, bytes, start, end|
	if end > start {
		buf.append_sublist(bytes, { start, len: end - start })
	} else {
		buf
	}

entity : U8 -> List(U8)
entity = |byte|
	if byte == '&' {
		['&', 'a', 'm', 'p', ';']
	} else if byte == '<' {
		['&', 'l', 't', ';']
	} else if byte == '>' {
		['&', 'g', 't', ';']
	} else if byte == '"' {
		['&', 'q', 'u', 'o', 't', ';']
	} else {
		['&', '#', '3', '9', ';']
	}

write_attrs : Str, List(Attr) -> Str
write_attrs = |buf, attrs| {
	count = attrs.len()
	if count == 0 {
		buf
	} else if count == 1 {
		write_attrs_with(buf, attrs, Single)
	} else if count <= 16 {
		write_attrs_with(buf, attrs, Pairwise)
	} else {
		last_positions =
			attrs.fold_with_index(
				Dict.empty(),
				|dict, attribute, index|
					match Attr.parts(attribute) {
						Value(key, _) => dict.insert(key.with_ascii_lowercased(), index)
						Flag(key) => dict.insert(key.with_ascii_lowercased(), index)
						Skip => dict
					},
			)
		write_attrs_with(buf, attrs, LastPositions(last_positions))
	}
}

write_attrs_with : Str, List(Attr), [Single, Pairwise, LastPositions(Dict(Str, U64))] -> Str
write_attrs_with = |buf, attrs, lookup| {
	var $out = buf
	var $index = 0
	var $class_written = False
	for attribute in attrs {
		if has_name(attribute, "class") {
			if !$class_written {
				$class_written = True
				$out = write_class($out, attrs)
			}
		} else {
			match Attr.parts(attribute) {
				Skip => {}
				Value(key, val) =>
					if is_last(attrs, $index, key, lookup) {
						opened = $out.concat(" ").concat(key).concat("=\"")
						$out = write_escaped(opened, val).concat("\"")
					}

				Flag(key) =>
					if is_last(attrs, $index, key, lookup) {
						$out = $out.concat(" ").concat(key)
					}
			}
		}
		$index = $index + 1
	}
	$out
}

is_last : List(Attr), U64, Str, [Single, Pairwise, LastPositions(Dict(Str, U64))] -> Bool
is_last = |attrs, index, key, lookup|
	match lookup {
		Single => Bool.True
		LastPositions(positions) => positions.get(key.with_ascii_lowercased()) == Ok(index)
		Pairwise => {
			var $position = 0
			var $later = False
			for attribute in attrs {
				if $position > index and has_name(attribute, key) {
					$later = True
					break
				}
				$position = $position + 1
			}
			!$later
		}
	}

write_class : Str, List(Attr) -> Str
write_class = |buf, attrs| {
	var $out = buf
	var $any = False
	for attribute in attrs {
		match Attr.parts(attribute) {
			Value(key, val) =>
				if is_class(key) {
					names = val.trim()
					if !names.is_empty() {
						$out = write_escaped($out.concat(if ($any) " " else " class=\""), names)
						$any = True
					}
				}

			_ => {}
		}
	}
	if ($any) $out.concat("\"") else $out
}

is_class : Str -> Bool
is_class = |key| key.caseless_ascii_equals("class")

has_name : Attr, Str -> Bool
has_name = |attribute, key|
	match Attr.parts(attribute) {
		Value(other, _) => other.caseless_ascii_equals(key)
		Flag(other) => other.caseless_ascii_equals(key)
		Skip => False
	}

is_valid_tag : Str -> Bool
is_valid_tag = |tag|
	!tag.is_empty()
		and tag.iter_utf8().fold(
			{ valid: Bool.True, first: Bool.True },
			|{ valid, first }, byte| {
				letter = (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')
				other = (byte >= '0' and byte <= '9') or List.contains("-_.:".to_utf8(), byte)
				{ valid: valid and (letter or (!first and other)), first: Bool.False }
			},
		).valid

is_void_tag : Str -> Bool
is_void_tag = |tag| void_tags.any(|void_tag| void_tag.caseless_ascii_equals(tag))

void_tags : List(Str)
void_tags = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]

viewport : Str
viewport = "width=device-width, initial-scale=1"

expect Html.p([Attr.class("note")], [Html.text("1 < 2"), Html.br([])]).render() == "<p class=\"note\">1 &lt; 2<br></p>"
expect Html.div([], []).render() == "<div></div>"
expect Html.text("").render() == ""
expect Html.none.render() == ""
expect Html.fragment([]).render() == ""
expect Html.fragment([Html.text("a"), Html.none, Html.b([], [Html.text("b")])]).render() == "a<b>b</b>"

expect {
	node : Html
	node = Html.span([], [Html.text("hi")])
	Html.render(node) == "<span>hi</span>"
}

expect Html.text("& < > \" '").render() == "&amp; &lt; &gt; &quot; &#39;"
expect Html.text("<script>alert(1)</script>").render() == "&lt;script&gt;alert(1)&lt;/script&gt;"
expect Html.text("<<>>").render() == "&lt;&lt;&gt;&gt;"
expect Html.text("café — ünïcödé ✓").render() == "café — ünïcödé ✓"
expect Html.text("a&amp;b").render() == "a&amp;amp;b"
expect Html.escape("x\"y'z") == "x&quot;y&#39;z"
expect Html.escape("") == ""
expect Html.escape("plain") == "plain"

expect Html.script([], [Html.text("</script><script>alert(1)")]).render() == "<script>&lt;/script&gt;&lt;script&gt;alert(1)</script>"
expect Html.style([], [Html.text("</style><img src=x onerror=alert(1)>")]).render() == "<style>&lt;/style&gt;&lt;img src=x onerror=alert(1)&gt;</style>"
expect Html.title([], [Html.text("</title><script>")]).render() == "<title>&lt;/title&gt;&lt;script&gt;</title>"
expect Html.textarea([], [Html.text("</textarea><b>")]).render() == "<textarea>&lt;/textarea&gt;&lt;b&gt;</textarea>"
expect Html.script([], [Html.unsafe_raw("if (a < b) go()")]).render() == "<script>if (a < b) go()</script>"
expect Html.div([], [Html.unsafe_raw("<b>trusted</b>")]).render() == "<div><b>trusted</b></div>"

expect Html.div([Attr.title("\" onmouseover=\"alert(1)")], []).render() == "<div title=\"&quot; onmouseover=&quot;alert(1)\"></div>"
expect Html.div([Attr.data("x", "' autofocus onfocus='alert(1)")], []).render() == "<div data-x=\"&#39; autofocus onfocus=&#39;alert(1)\"></div>"
expect Html.input([Attr.value("a&b<c>")]).render() == "<input value=\"a&amp;b&lt;c&gt;\">"
expect Html.div([Attr.id("")], []).render() == "<div id=\"\"></div>"

expect Html.div([Attr.data("x onclick", "alert(1)"), Attr.id("a")], []).render() == "<div id=\"a\"></div>"
expect Html.div([Attr.script("\"><script>", ""), Attr.script("a/b", ""), Attr.data("a=b", ""), Attr.aria("x y", "")], []).render() == "<div></div>"
expect Html.div([Attr.script("hx-on:click", "go()"), Attr.flag("inert")], []).render() == "<div hx-on:click=\"go()\" inert></div>"

expect Html.a([Attr.href("javascript:alert(1)")], [Html.text("x")]).render() == "<a href=\"about:invalid#blocked\">x</a>"
expect Html.a([Attr.href(" \tJAVASCRIPT:alert(1)")], []).render() == "<a href=\"about:invalid#blocked\"></a>"
expect Html.img([Attr.src("javascript:alert(1)")]).render() == "<img src=\"about:invalid#blocked\">"
expect Html.form([Attr.action("javascript:alert(1)")], []).render() == "<form action=\"about:invalid#blocked\"></form>"
expect Html.button([Attr.formaction("javascript:alert(1)")], []).render() == "<button formaction=\"about:invalid#blocked\"></button>"
expect Html.iframe([Attr.src("data:text/html,<script>alert(1)</script>")], []).render() == "<iframe src=\"about:invalid#blocked\"></iframe>"
expect Html.a([Attr.attr("href", "javascript:alert(1)")], []).render() == "<a href=\"about:invalid#blocked\"></a>"
expect Html.a([Attr.href("/search?q=a&b=\"c\"")], []).render() == "<a href=\"/search?q=a&amp;b=&quot;c&quot;\"></a>"

expect Html.input([Attr.type_("checkbox"), Attr.checked, Attr.disabled]).render() == "<input type=\"checkbox\" checked disabled>"
expect Html.input([Attr.when(Bool.False, Attr.checked), Attr.none]).render() == "<input>"
expect Html.details([Attr.open], [Html.summary([], [Html.text("More")])]).render() == "<details open><summary>More</summary></details>"
expect Html.script([Attr.src("/app.js"), Attr.defer], []).render() == "<script src=\"/app.js\" defer></script>"

expect Html.div([Attr.flag("CLASS"), Attr.id("x"), Attr.class("a")], []).render() == "<div class=\"a\" id=\"x\"></div>"
expect Html.div([Attr.class("a"), Attr.id("x"), Attr.class("b c"), Attr.id("y")], []).render() == "<div class=\"a b c\" id=\"y\"></div>"
expect Html.div([Attr.class(" a "), Attr.classes([("b", Bool.False)]), Attr.attr("CLASS", "c")], []).render() == "<div class=\"a c\"></div>"
expect Html.div([Attr.class(""), Attr.classes([("x", Bool.False)])], []).render() == "<div></div>"
expect Html.div([Attr.class("<x>")], []).render() == "<div class=\"&lt;x&gt;\"></div>"
expect Html.div([Attr.attr("ID", "a"), Attr.id("b")], []).render() == "<div id=\"b\"></div>"
expect Html.input([Attr.disabled, Attr.attr("disabled", "x"), Attr.value("1")]).render() == "<input disabled=\"x\" value=\"1\">"
expect Html.input([Attr.value("1"), Attr.none, Attr.value("2")]).render() == "<input value=\"2\">"
expect Html.div([Attr.classes([("a", Bool.True), ("b", Bool.True)]), Attr.class("c")], []).render() == "<div class=\"a b c\"></div>"

expect {
	many = List.from_iter((0.U64).until(30)).map(|n| Attr.data("n${(n % 10).to_str()}", n.to_str()))
	rendered = Html.div(many.append(Attr.class("a")).prepend(Attr.class("z")).append(Attr.attr("DATA-N0", "last")), []).render()
	expected = "<div class=\"z a\" data-n1=\"21\" data-n2=\"22\" data-n3=\"23\" data-n4=\"24\" data-n5=\"25\" data-n6=\"26\" data-n7=\"27\" data-n8=\"28\" data-n9=\"29\" DATA-N0=\"last\"></div>"
	rendered == expected
}

expect Html.img([Attr.src("/a.png"), Attr.alt("A")]).render() == "<img src=\"/a.png\" alt=\"A\">"
expect Html.fragment([Html.br([]), Html.hr([]), Html.wbr([]), Html.col([]), Html.area([]), Html.track([]), Html.embed([]), Html.source([]), Html.base([])]).render() == "<br><hr><wbr><col><area><track><embed><source><base>"
expect Html.meta([Attr.charset("utf-8")]).render() == "<meta charset=\"utf-8\">"
expect Html.link([Attr.rel("stylesheet"), Attr.href("/app.css")]).render() == "<link rel=\"stylesheet\" href=\"/app.css\">"

expect Html.element("my-widget", [Attr.data("a", "1")], [Html.text("x")]).render() == "<my-widget data-a=\"1\">x</my-widget>"
expect Html.svg([Attr.attr("viewBox", "0 0 10 10")], [Html.element("path", [Attr.attr("d", "M0 0h10")], [])]).render() == "<svg viewBox=\"0 0 10 10\"><path d=\"M0 0h10\"></path></svg>"
expect Html.element("br", [], [Html.text("dropped")]).render() == "<br>"
expect Html.element("BR", [], []).render() == "<BR>"
expect Html.void_element("hr", [Attr.class("x")]).render() == "<hr class=\"x\">"
expect Html.void_element("div", [Attr.id("a")]).render() == "<div id=\"a\"></div>"
expect Html.void_element("my-icon", []).render() == "<my-icon></my-icon>"
expect Html.element("", [], [Html.text("x")]).render() == ""
expect Html.element("div onclick=alert(1)", [], [Html.text("x")]).render() == ""
expect Html.element("script>alert(1)</script", [], []).render() == ""
expect Html.element("a/b", [], []).render() == ""
expect Html.element("a\"b", [], []).render() == ""
expect Html.element("a=b", [], []).render() == ""
expect Html.element("1abc", [], []).render() == ""
expect Html.element("-x", [], []).render() == ""
expect Html.element("é", [], []).render() == ""
expect Html.void_element("img src=x onerror=alert(1)", []).render() == ""

expect Html.when(Bool.True, Html.text("yes")).render() == "yes"
expect Html.when(Bool.False, Html.text("yes")).render() == ""

expect {
	found : Try(Str, [Missing])
	found = Ok("roc")
	missing : Try(Str, [Missing])
	missing = Err(Missing)
	Html.maybe(found, |q| Html.p([], [Html.text(q)])).render() == "<p>roc</p>" and Html.maybe(missing, |q| Html.p([], [Html.text(q)])).render() == ""
}

expect Html.pre([], [Html.text("\nindented")]).render() == "<pre>\n\nindented</pre>"
expect Html.textarea([], [Html.text("\nx")]).render() == "<textarea>\n\nx</textarea>"
expect Html.pre([], [Html.text("x\n")]).render() == "<pre>x\n</pre>"
expect Html.pre([], []).render() == "<pre></pre>"
expect Html.div([], [Html.text("\nx")]).render() == "<div>\nx</div>"
expect Html.pre([], [Html.none, Html.text(""), Html.fragment([Html.fragment([]), Html.text("\nx")])]).render() == "<pre>\n\nx</pre>"
expect Html.pre([], [Html.b([], [Html.text("\nx")])]).render() == "<pre><b>\nx</b></pre>"
expect Html.pre([], [Html.unsafe_raw("\n<b>x</b>")]).render() == "<pre>\n\n<b>x</b></pre>"
expect Html.element("PRE", [], [Html.text("\nx")]).render() == "<PRE>\n\nx</PRE>"

expect {
	list = Html.ul([Attr.class("todos")], [Html.li([], [Html.text("one")]), Html.li([Attr.class("done")], [Html.text("two")])])
	list.render() == "<ul class=\"todos\"><li>one</li><li class=\"done\">two</li></ul>"
}

expect {
	no_kids : List(Html)
	no_kids = []
	tags =
		[
			Html.html,
			Html.head,
			Html.body,
			Html.title,
			Html.script,
			Html.style,
			Html.noscript,
			Html.template,
			Html.header,
			Html.footer,
			Html.main,
			Html.nav,
			Html.section,
			Html.article,
			Html.aside,
			Html.h1,
			Html.h2,
			Html.h3,
			Html.h4,
			Html.h5,
			Html.h6,
			Html.p,
			Html.div,
			Html.span,
			Html.pre,
			Html.blockquote,
			Html.figure,
			Html.figcaption,
			Html.a,
			Html.strong,
			Html.em,
			Html.small,
			Html.b,
			Html.i,
			Html.u,
			Html.s,
			Html.sub,
			Html.sup,
			Html.mark,
			Html.abbr,
			Html.time,
			Html.code,
			Html.ul,
			Html.ol,
			Html.li,
			Html.dl,
			Html.dt,
			Html.dd,
			Html.table,
			Html.caption,
			Html.colgroup,
			Html.thead,
			Html.tbody,
			Html.tfoot,
			Html.tr,
			Html.th,
			Html.td,
			Html.form,
			Html.label,
			Html.textarea,
			Html.button,
			Html.select,
			Html.option,
			Html.optgroup,
			Html.fieldset,
			Html.legend,
			Html.output,
			Html.progress,
			Html.meter,
			Html.details,
			Html.summary,
			Html.dialog,
			Html.picture,
			Html.video,
			Html.audio,
			Html.canvas,
			Html.svg,
			Html.iframe,
		]
			.map(|make| make([], no_kids).render())
			|> Str.join_with("")
	expected =
		"html head body title script style noscript template header footer main nav section article aside h1 h2 h3 h4 h5 h6 p div span pre blockquote figure figcaption a strong em small b i u s sub sup mark abbr time code ul ol li dl dt dd table caption colgroup thead tbody tfoot tr th td form label textarea button select option optgroup fieldset legend output progress meter details summary dialog picture video audio canvas svg iframe"
			.split_on(" ")
			.map(|tag| "<${tag}></${tag}>")
			|> Str.join_with("")
	tags == expected
}

expect {
	tags =
		[Html.meta, Html.link, Html.base, Html.img, Html.br, Html.hr, Html.input, Html.source, Html.col, Html.wbr, Html.area, Html.track, Html.embed]
			.map(|make| make([]).render())
			|> Str.join_with("")
	tags == "<meta><link><base><img><br><hr><input><source><col><wbr><area><track><embed>"
}

expect {
	deep = List.repeat({}, 2000).fold(Html.text("core"), |inner, _| Html.div([], [inner]))
	deep.render() == Str.concat(Str.repeat("<div>", 2000), "core").concat(Str.repeat("</div>", 2000))
}

expect {
	level = |inner| Html.fragment([Html.pre([Attr.class("x")], [Html.text("\n<")]), Html.section([Attr.id("s")], [Html.br([]), inner, Html.none, Html.unsafe_raw("<i>")])])
	deep = List.repeat({}, 300).fold(Html.text("&"), |inner, _| level(inner))
	expected_open = "<pre class=\"x\">\n\n&lt;</pre><section id=\"s\"><br>"
	expected_close = "<i></section>"
	deep.render() == Str.repeat(expected_open, 300).concat("&amp;").concat(Str.repeat(expected_close, 300))
}

expect {
	doc = Html.document({ html_attrs: [Attr.lang("en")], title: "Read", head: [], body_attrs: [Attr.class("reader")], body: [Html.text("<draft>")] })
	rendered = Html.render_document(doc)
	rendered.starts_with("<!DOCTYPE html><html lang=\"en\">") and rendered.contains("<body class=\"reader\">&lt;draft&gt;</body>")
}

expect {
	doc = Html.page({ title: "A & B", head: [Html.link([Attr.rel("stylesheet"), Attr.href("/app.css")])], body: [Html.h1([], [Html.text("Hi")])] })
	Html.render_document(doc)
		== "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>A &amp; B</title><link rel=\"stylesheet\" href=\"/app.css\"></head><body><h1>Hi</h1></body></html>"
}

expect {
	res = Html.response(Html.p([], [Html.text("<hi>")]))
	res.status() == 200 and res.header("Content-Type") == Ok("text/html; charset=utf-8") and res.body_text() == "<p>&lt;hi&gt;</p>"
}

expect {
	res = Html.document_response(Html.page({ title: "T", head: [], body: [] }))
	res.header("Content-Type") == Ok("text/html; charset=utf-8") and res.body_text().starts_with("<!DOCTYPE html><html><head>")
}

expect Html.json_script("data", { name: "</script><script>alert(1)</script>", n: 1.U8 }).render() == "<script type=\"application/json\" id=\"data\">{\"n\":1,\"name\":\"\\u003c/script\\u003e\\u003cscript\\u003ealert(1)\\u003c/script\\u003e\"}</script>"
expect Html.json_script("x", "a & b").render() == "<script type=\"application/json\" id=\"x\">\"a \\u0026 b\"</script>"
expect Html.json_script("x", F64.nan).render() == "<script type=\"application/json\" id=\"x\">null</script>"
