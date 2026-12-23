import AttrName
import FormMethod
import Script

## Build HTML attributes with escaped values. Repeated classes merge in
## order. For other duplicate names, the last value wins.
##
## ```roc
## Html.a([Attr.href("/users/7"), Attr.class("link")], [Html.text("Ann")])
## Html.input([Attr.type_("email"), Attr.name("email"), Attr.required, Attr.when(locked, Attr.disabled)])
## Html.div([Attr.classes([("card", Bool.True), ("card--active", is_active)]), Attr.data("id", "7")], [])
## ```
## `AttrName` checks literal names at compile time, and URL attributes pass through
## `safe_url`. Escaping cannot make executable attributes safe: use literal code with
## `script`, `Htmx.on` or `Htmx.trigger`, and `Htmx.vals` or `Htmx.headers` for dynamic
## data.
Attr :: [Value(Str, Str), Flag(Str), Skip].{

	## An attribute with a value: `attr("lang", "en")`. URLs go through `safe_url`. A
	## `js:` or `javascript:` value of `hx-vals`, `hx-headers` or `hx-request` gives
	## `none`.
	attr : AttrName, Str -> Attr
	attr = |attr_name, val| {
		key = attr_name.to_str()
		if is_url_attribute(key) {
			Value(key, sanitize_url(val))
		} else if is_htmx_eval_attribute(key) and is_js_value(val) {
			Skip
		} else {
			Value(key, val)
		}
	}

	## An attribute whose value is code, such as `script("onclick", "history.back()")`.
	## The code must be a string literal. Write the name as a constant too; a malformed
	## one gives `none`.
	script : Str, Script -> Attr
	script = |key, code|
		if !AttrName.is_well_formed(key) {
			Skip
		} else if is_url_attribute(key) {
			Value(key, sanitize_url(code.to_str()))
		} else {
			Value(key, code.to_str())
		}

	## A boolean attribute: `flag("inert")`.
	flag : AttrName -> Attr
	flag = |attr_name| Flag(attr_name.to_str())

	## No attribute.
	none : Attr
	none = Skip

	## Include an attribute conditionally, as in `Attr.when(done, Attr.checked)`.
	when : Bool, Attr -> Attr
	when = |condition, attribute| if (condition) attribute else Skip

	## What an attribute holds after its checks, for rendering and tests.
	parts : Attr -> [Value(Str, Str), Flag(Str), Skip]
	parts = |attribute|
		match attribute {
			Value(key, val) => Value(key, val)
			Flag(key) => Flag(key)
			Skip => Skip
		}

	## Replace javascript, vbscript and HTML data URLs with `about:invalid#blocked`,
	## including mixed-case and whitespace variants. Check destinations separately.
	safe_url : Str -> Str
	safe_url = |url| sanitize_url(url)

	disabled : Attr
	disabled = Flag("disabled")

	checked : Attr
	checked = Flag("checked")

	selected : Attr
	selected = Flag("selected")

	required : Attr
	required = Flag("required")

	readonly : Attr
	readonly = Flag("readonly")

	multiple : Attr
	multiple = Flag("multiple")

	autofocus : Attr
	autofocus = Flag("autofocus")

	hidden : Attr
	hidden = Flag("hidden")

	novalidate : Attr
	novalidate = Flag("novalidate")

	open : Attr
	open = Flag("open")

	defer : Attr
	defer = Flag("defer")

	async : Attr
	async = Flag("async")

	id : Str -> Attr
	id = |val| Value("id", val)

	## Supply space-separated classes. Repeated class attributes merge.
	class : Str -> Attr
	class = |val| Value("class", val)

	## Include matching names with `Attr.classes([("btn", Bool.True), ("active",
	## active)])`.
	classes : List((Str, Bool)) -> Attr
	classes = |pairs|
		pairs
			.keep_if(|(_, on)| on)
			.map(|(names, _)| names.trim())
			.keep_if(|names| !names.is_empty())
			|> Str.join_with(" ")
			|> class

	## Set trusted inline CSS.
	style : Str -> Attr
	style = |val| Value("style", val)

	## Join trusted CSS pairs. Property names allow ASCII letters, digits and hyphens.
	styles : List((Str, Str)) -> Attr
	styles = |pairs|
		pairs
			.keep_if(|(property, _)| is_css_property(property))
			.map(|(property, val)| "${property}: ${val}")
			|> Str.join_with("; ")
			|> style

	href : Str -> Attr
	href = |url| Value("href", sanitize_url(url))

	src : Str -> Attr
	src = |url| Value("src", sanitize_url(url))

	action : Str -> Attr
	action = |url| Value("action", sanitize_url(url))

	formaction : Str -> Attr
	formaction = |url| Value("formaction", sanitize_url(url))

	alt : Str -> Attr
	alt = |val| Value("alt", val)

	title : Str -> Attr
	title = |val| Value("title", val)

	name : Str -> Attr
	name = |val| Value("name", val)

	value : Str -> Attr
	value = |val| Value("value", val)

	type_ : Str -> Attr
	type_ = |val| Value("type", val)

	placeholder : Str -> Attr
	placeholder = |val| Value("placeholder", val)

	## The `for` attribute of a `<label>`: the id of its control.
	for_ : Str -> Attr
	for_ = |val| Value("for", val)

	method : FormMethod -> Attr
	method = |form_method| Value("method", form_method.to_str())

	enctype : Str -> Attr
	enctype = |val| Value("enctype", val)

	rel : Str -> Attr
	rel = |val| Value("rel", val)

	target_ : Str -> Attr
	target_ = |val| Value("target", val)

	lang : Str -> Attr
	lang = |val| Value("lang", val)

	charset : Str -> Attr
	charset = |val| Value("charset", val)

	content : Str -> Attr
	content = |val| Value("content", val)

	## Width in pixels. For lengths such as `100%`, use `attr`.
	width : U64 -> Attr
	width = |pixels| Value("width", pixels.to_str())

	## Height in pixels. For lengths such as `100%`, use `attr`.
	height : U64 -> Attr
	height = |pixels| Value("height", pixels.to_str())

	min : Str -> Attr
	min = |val| Value("min", val)

	max : Str -> Attr
	max = |val| Value("max", val)

	step : Str -> Attr
	step = |val| Value("step", val)

	pattern : Str -> Attr
	pattern = |val| Value("pattern", val)

	rows : U64 -> Attr
	rows = |count| Value("rows", count.to_str())

	cols : U64 -> Attr
	cols = |count| Value("cols", count.to_str())

	maxlength : U64 -> Attr
	maxlength = |count| Value("maxlength", count.to_str())

	minlength : U64 -> Attr
	minlength = |count| Value("minlength", count.to_str())

	autocomplete : Str -> Attr
	autocomplete = |val| Value("autocomplete", val)

	role : Str -> Attr
	role = |val| Value("role", val)

	tabindex : I64 -> Attr
	tabindex = |index| Value("tabindex", index.to_str())

	## `aria("label", "Close")` is `aria-label="Close"`. An invalid suffix gives `none`.
	aria : Str, Str -> Attr
	aria = |suffix, val| dynamic("aria-${suffix}", val)

	## `data("user-id", "7")` is `data-user-id="7"`. An invalid suffix gives `none`, as
	## does `hx-on:click`, because htmx also reads `data-hx-on:click`.
	data : Str, Str -> Attr
	data = |suffix, val| dynamic("data-${suffix}", val)
}

dynamic : Str, Str -> Attr
dynamic = |key, val|
	match AttrName.parse(key) {
		Ok(attr_name) => Attr.attr(attr_name, val)
		Err(_) => Skip
	}

is_htmx_eval_attribute : Str -> Bool
is_htmx_eval_attribute = |key| {
	eval_names = [
		"hx-vals",
		"hx-headers",
		"hx-request",
		"data-hx-vals",
		"data-hx-headers",
		"data-hx-request",
	]
	eval_names.any(|eval_name| eval_name.caseless_ascii_equals(key))
}

is_js_value : Str -> Bool
is_js_value = |val| {
	start = val.to_utf8().drop_if(|byte| byte <= 0x20).take_first(11).map(to_lower)
	start.starts_with("js:".to_utf8()) or start.starts_with("javascript:".to_utf8())
}

is_css_property : Str -> Bool
is_css_property = |property|
	!property.is_empty() and property.to_utf8().all(is_css_property_byte)

is_css_property_byte : U8 -> Bool
is_css_property_byte = |byte|
	(byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '-'

is_url_attribute : Str -> Bool
is_url_attribute = |key|
	url_attributes.any(|url_name| url_name.caseless_ascii_equals(key))

## Attributes whose value a browser loads or follows as a URL.
url_attributes : List(Str)
url_attributes = [
	"href",
	"src",
	"action",
	"formaction",
	"poster",
	"cite",
	"background",
	"xlink:href",
	"data",
	"codebase",
	"longdesc",
	"manifest",
]

blocked_url : Str
blocked_url = "about:invalid#blocked"

sanitize_url : Str -> Str
sanitize_url = |url|
	if url.starts_with("/") or url.starts_with("#") or url.starts_with("?") {
		url
	} else if runs_script(url) {
		blocked_url
	} else {
		url
	}

runs_script : Str -> Bool
runs_script = |url| {
	var $scheme = []
	var $found = False
	var $rest_start = 0
	var $index = 0
	for byte in url.to_utf8() {
		# Browsers skip leading spaces and every tab and newline in a scheme.
		leading_space = $scheme.is_empty() and byte <= 0x20
		ignored = leading_space or byte == 0x09 or byte == 0x0A or byte == 0x0D
		if ignored {
			$index = $index + 1
		} else if byte == ':' {
			$found = True
			$rest_start = $index + 1
			break
		} else if is_scheme_byte(byte, $scheme.is_empty()) {
			$scheme = $scheme.append(to_lower(byte))
			$index = $index + 1
		} else {
			break
		}
	}
	if !$found {
		False
	} else if $scheme == "javascript".to_utf8() or $scheme == "vbscript".to_utf8() {
		True
	} else if $scheme == "data".to_utf8() {
		media =
			url
				.to_utf8()
				.drop_first($rest_start)
				.drop_if(|byte| byte == 0x09 or byte == 0x0A or byte == 0x0D)
				.drop_if(|byte| byte == ' ')
				.take_first(9)
				.map(to_lower)
		media == "text/html".to_utf8()
	} else {
		False
	}
}

is_scheme_byte : U8, Bool -> Bool
is_scheme_byte = |byte, first|
	if (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') {
		True
	} else {
		!first and ((byte >= '0' and byte <= '9') or byte == '+' or byte == '-' or byte == '.')
	}

to_lower : U8 -> U8
to_lower = |byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte

expect Attr.attr("lang", "en").parts() == Value("lang", "en")
expect Attr.flag("inert").parts() == Flag("inert")
expect Attr.none.parts() == Skip
expect Attr.when(Bool.True, Attr.checked).parts() == Flag("checked")
expect Attr.when(Bool.False, Attr.checked).parts() == Skip

expect Attr.data("x onload", "1").parts() == Skip
expect Attr.data("x\"y", "1").parts() == Skip
expect Attr.data("", "1").parts() == Value("data-", "1")
expect Attr.data("hx-on:click", "alert(1)").parts() == Skip
expect Attr.data("hx-trigger", "click[alert(1)]").parts() == Skip
expect Attr.data("hx-vals", "js:{a: alert(1)}").parts() == Skip
expect Attr.data("hx-vals", "{\"a\":1}").parts() == Value("data-hx-vals", "{\"a\":1}")
expect Attr.data("one", "1").parts() == Value("data-one", "1")
expect Attr.aria("x=", "1").parts() == Skip
expect Attr.aria("hidden", "true").parts() == Value("aria-hidden", "true")

expect Attr.attr("hx-vals", "js:{a: window.x}").parts() == Skip
expect Attr.attr("hx-headers", " JavaScript:{}").parts() == Skip
expect Attr.attr("hx-request", "\tjs: timeout: 1").parts() == Skip
expect Attr.attr("hx-vals", "{\"js\": \"js:x\"}").parts() == Value("hx-vals", "{\"js\": \"js:x\"}")
expect Attr.attr("title", "js:x").parts() == Value("title", "js:x")

expect Attr.script("onclick", "history.back()").parts() == Value("onclick", "history.back()")
expect Attr.script("hx-on:htmx:after-request", "this.reset()").parts() == Value("hx-on:htmx:after-request", "this.reset()")
expect Attr.script("@click", "open = true").parts() == Value("@click", "open = true")
expect Attr.script(":class", "x").parts() == Value(":class", "x")
expect Attr.script("x-data", "{ open: false }").parts() == Value("x-data", "{ open: false }")
expect Attr.script("", "x").parts() == Skip
expect Attr.script("a b", "x").parts() == Skip
expect Attr.script("x\"onclick", "x").parts() == Skip
expect Attr.script("x>", "x").parts() == Skip
expect Attr.script("a/b", "x").parts() == Skip
expect Attr.script("a=b", "x").parts() == Skip
expect Attr.script("a\nb", "x").parts() == Skip
expect Attr.script("é", "x").parts() == Skip
expect Attr.script("href", "javascript:alert(1)").parts() == Value("href", "about:invalid#blocked")

expect Attr.method("post").parts() == Value("method", "post")
expect Attr.method("GET").parts() == Value("method", "get")
expect Attr.method("dialog").parts() == Value("method", "dialog")

expect Attr.title("\"><script>").parts() == Value("title", "\"><script>")

expect Attr.id("main").parts() == Value("id", "main")
expect Attr.class("a b").parts() == Value("class", "a b")
expect Attr.type_("submit").parts() == Value("type", "submit")
expect Attr.for_("email").parts() == Value("for", "email")
expect Attr.target_("_blank").parts() == Value("target", "_blank")
expect Attr.width(300).parts() == Value("width", "300")
expect Attr.height(200).parts() == Value("height", "200")
expect Attr.rows(4).parts() == Value("rows", "4")
expect Attr.cols(40).parts() == Value("cols", "40")
expect Attr.maxlength(80).parts() == Value("maxlength", "80")
expect Attr.minlength(2).parts() == Value("minlength", "2")
expect Attr.tabindex(-1).parts() == Value("tabindex", "-1")
expect Attr.aria("label", "Close").parts() == Value("aria-label", "Close")
expect Attr.data("user-id", "7").parts() == Value("data-user-id", "7")
expect Attr.disabled.parts() == Flag("disabled")
expect Attr.async.parts() == Flag("async")
expect Attr.defer.parts() == Flag("defer")
expect Attr.open.parts() == Flag("open")
expect Attr.novalidate.parts() == Flag("novalidate")

expect Attr.classes([("btn", Bool.True), ("btn--active", Bool.False), ("big", Bool.True)]).parts() == Value("class", "btn big")
expect Attr.classes([(" a ", Bool.True), ("", Bool.True), ("  ", Bool.True)]).parts() == Value("class", "a")
expect Attr.classes([("a", Bool.False)]).parts() == Value("class", "")
expect Attr.classes([]).parts() == Value("class", "")

expect Attr.styles([("color", "red"), ("margin-top", "0")]).parts() == Value("style", "color: red; margin-top: 0")
expect Attr.styles([("color: red; background", "url(x)"), ("", "1"), ("--brand", "#f00")]).parts() == Value("style", "--brand: #f00")
expect Attr.styles([]).parts() == Value("style", "")

expect Attr.href("/users/7?tab=posts#top").parts() == Value("href", "/users/7?tab=posts#top")
expect Attr.href("https://example.com/a:b").parts() == Value("href", "https://example.com/a:b")
expect Attr.href("mailto:ann@example.com").parts() == Value("href", "mailto:ann@example.com")
expect Attr.href("javascript:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("JaVaScRiPt:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("/javascript:alert(1)").parts() == Value("href", "/javascript:alert(1)")
expect Attr.href("?q=javascript:x#y").parts() == Value("href", "?q=javascript:x#y")
expect Attr.href(" /x").parts() == Value("href", " /x")
expect Attr.href(" javascript:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("  \u(1)\u(1F)javascript:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("java\tscript:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("java\nscr\ript:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("\njavascript\t:alert(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.href("vbscript:msgbox(1)").parts() == Value("href", "about:invalid#blocked")
expect Attr.src("data:text/html;base64,PHNjcmlwdD4=").parts() == Value("src", "about:invalid#blocked")
expect Attr.src("data: TEXT/HTML,<script>alert(1)</script>").parts() == Value("src", "about:invalid#blocked")
expect Attr.src("data:image/png;base64,iVBORw0KGgo=").parts() == Value("src", "data:image/png;base64,iVBORw0KGgo=")
expect Attr.action("javascript:alert(1)").parts() == Value("action", "about:invalid#blocked")
expect Attr.formaction("javascript:alert(1)").parts() == Value("formaction", "about:invalid#blocked")
expect Attr.attr("HREF", "javascript:alert(1)").parts() == Value("HREF", "about:invalid#blocked")
expect Attr.attr("poster", "javascript:alert(1)").parts() == Value("poster", "about:invalid#blocked")
expect Attr.attr("xlink:href", "javascript:alert(1)").parts() == Value("xlink:href", "about:invalid#blocked")
expect Attr.safe_url("java\u(0)script:alert(1)") == "java\u(0)script:alert(1)"
expect Attr.safe_url("./javascript:alert(1)") == "./javascript:alert(1)"
expect Attr.safe_url("&#106;avascript:alert(1)") == "&#106;avascript:alert(1)"
expect Attr.safe_url("1javascript:alert(1)") == "1javascript:alert(1)"
expect Attr.safe_url("") == ""
expect Attr.safe_url("javascript") == "javascript"
expect Attr.safe_url(" JaVa\tScRiPt:alert(1)") == "about:invalid#blocked"
expect Attr.title("javascript:alert(1)").parts() == Value("title", "javascript:alert(1)")
