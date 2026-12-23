import Attr
import Csp
import HeaderName
import Html
import LocalUrl
import Req
import Res
import Script

## [htmx](https://htmx.org) support: attributes that make an element issue a
## request and swap the HTML answer into the page, helpers for the response
## headers htmx reads, and readers for the headers it sends.
##
## ```roc
## # A row whose button deletes it in place.
## todo_row : Todo -> Html
## todo_row = |todo|
##     Html.tr([Attr.id("todo-${todo.id}")], [
##         Html.td([], [Html.text(todo.title)]),
##         Html.td([], [
##             Html.button([
##                 Htmx.delete("/todos/${todo.id}"),
##                 Htmx.target("closest tr"),
##                 Htmx.swap(OuterHTML),
##                 Htmx.confirm("Delete ${todo.title}?"),
##             ], [Html.text("Delete")]),
##         ]),
##     ])
##
## # One handler for both a full page and an htmx swap.
## list_todos! = |req, ctx| {
##     rows = Db.todos!(ctx.db)?.map(todo_row)
##     if req.is_htmx() {
##         Ok(Html.response(Html.fragment(rows)) |> Htmx.vary)
##     } else {
##         Ok(Html.document_response(Html.page({ title: "Todos", head: [Htmx.script], body: [Html.table([], rows)] })) |> Htmx.vary)
##     }
## }
##
## # After a form POST, tell the page to refresh its list and go elsewhere.
## Res.no_content() |> Htmx.trigger_event("todos-changed") |> Htmx.redirect("/todos")
## ```
##
## Attribute values are escaped, but `on` and the `[...]` filter of a `trigger` hold
## code, so both take a `Script`, which only a string literal makes. `vals` and
## `headers` write JSON, which htmx never runs.
Htmx :: [].{

	## The name of an event for `on`: `click`, or `:after-request` for
	## `htmx:after-request`. It must be lower case, because HTML lowercases attribute
	## names: `hx-on:myEvent` would listen for `myevent`.
	EventName :: Str.{
		from_quote : Str -> Try(EventName, [BadQuotedBytes(Str)])
		from_quote = |text|
			if !text.is_empty() and text.to_utf8().all(is_event_byte) {
				Ok(EventName.(text))
			} else {
				Err(BadQuotedBytes("an event name is lower case ASCII letters, digits, -, _, . and :"))
			}

		to_str : EventName -> Str
		to_str = |EventName.(text)| text
	}

	Swap : [
		InnerHTML,
		OuterHTML,
		TextContent,
		BeforeBegin,
		AfterBegin,
		BeforeEnd,
		AfterEnd,
		Delete,
		None,
	]

	get : Str -> Attr
	get = |url| Attr.attr("hx-get", url)

	post : Str -> Attr
	post = |url| Attr.attr("hx-post", url)

	put : Str -> Attr
	put = |url| Attr.attr("hx-put", url)

	patch : Str -> Attr
	patch = |url| Attr.attr("hx-patch", url)

	delete : Str -> Attr
	delete = |url| Attr.attr("hx-delete", url)

	## What starts the request, such as `"click"`, `"keyup changed delay:300ms"` or
	## `"every 2s"`. A filter (`"click[ctrlKey]"`) is script, so this takes a literal.
	trigger : Script -> Attr
	trigger = |spec| Attr.script("hx-trigger", spec)

	confirm : Str -> Attr
	confirm = |question| Attr.attr("hx-confirm", question)

	## Prompt for a value and read it with `prompt_response`.
	prompt : Str -> Attr
	prompt = |question| Attr.attr("hx-prompt", question)

	## Send extra JSON values: `Htmx.vals({ page: 2 })`. An encoding failure omits the
	## attribute.
	vals : _ -> Attr
	vals = |extra|
		match Json.to_str_try(extra) {
			Ok(json) => Attr.attr("hx-vals", json)
			Err(_) => Attr.none
		}

	## Extra request headers: `headers([(Csrf.header_name, token.to_str())])`.
	headers : List((Str, Str)) -> Attr
	headers = |pairs| Attr.attr("hx-headers", json_object(pairs))

	## Include values from elements matching the selector.
	include : Str -> Attr
	include = |selector| Attr.attr("hx-include", selector)

	## Filter submitted parameters, for example `"a,b"` or `"not a,b"`.
	params : Str -> Attr
	params = |filter| Attr.attr("hx-params", filter)

	## Use `"multipart/form-data"` to upload files.
	encoding : Str -> Attr
	encoding = |media_type| Attr.attr("hx-encoding", media_type)

	## Coordinate requests with a strategy such as `"closest form:abort"`.
	sync : Str -> Attr
	sync = |spec| Attr.attr("hx-sync", spec)

	## Choose a swap target such as `"#list"` or `"closest tr"`.
	target : Str -> Attr
	target = |selector| Attr.attr("hx-target", selector)

	swap : Swap -> Attr
	swap = |how| Attr.attr("hx-swap", swap_name(how))

	## `swap_with(InnerHTML, "settle:200ms scroll:top")`.
	swap_with : Swap, Str -> Attr
	swap_with = |how, modifiers| {
		extra = modifiers.trim()
		Attr.attr("hx-swap", if (extra.is_empty()) swap_name(how) else "${swap_name(how)} ${extra}")
	}

	## Swap a response element by ID or strategy, such as `"beforeend:#log"`.
	swap_oob : Str -> Attr
	swap_oob = |spec| Attr.attr("hx-swap-oob", spec)

	## Extract the matching response fragment.
	select : Str -> Attr
	select = |selector| Attr.attr("hx-select", selector)

	## Use `"true"` for the request URL, `"false"` to disable history or supply a URL.
	push_url : Str -> Attr
	push_url = |spec| Attr.attr("hx-push-url", spec)

	## Like `push_url`, but replaces the current history entry.
	replace_url : Str -> Attr
	replace_url = |spec| Attr.attr("hx-replace-url", spec)

	## Apply the htmx-request class to matching elements during requests.
	indicator : Str -> Attr
	indicator = |selector| Attr.attr("hx-indicator", selector)

	## Disable matching elements during requests. Use `"this"` for the sender.
	disabled_elt : Str -> Attr
	disabled_elt = |selector| Attr.attr("hx-disabled-elt", selector)

	## Toggle htmx navigation for nested links and forms.
	boost : Bool -> Attr
	boost = |on_off| Attr.attr("hx-boost", if (on_off) "true" else "false")

	## Keep this element across swaps. Requires a stable ID.
	preserve : Attr
	preserve = Attr.attr("hx-preserve", "true")

	## Enable extensions by name: `ext("json-enc")`.
	ext : Str -> Attr
	ext = |names| Attr.attr("hx-ext", names)

	## Run script on an event: `on("htmx:after-request", "this.reset()")`. Both
	## arguments must be string literals, so user input cannot get into the code.
	on : EventName, Script -> Attr
	on = |event, code| Attr.script("hx-on:${event.to_str()}", code)

	## Load htmx 2.0.4 from the jsDelivr CDN. Put it in the page's head, and allow
	## `script_source` in the page's `Csp`.
	script : Html
	script = Html.script([Attr.src(script_url)], [])

	## The source that `script` loads, for a `Csp`:
	##
	## ```roc
	## policy = Csp.same_origin.script_src(["'self'", Htmx.script_source])
	## ```
	script_source : Csp.Source
	script_source = "https://cdn.jsdelivr.net/npm/htmx.org@2.0.4/dist/htmx.min.js"

	## Load a URL as a full page (`HX-Redirect`). A `LocalUrl` stays on this site.
	redirect : Res, LocalUrl -> Res
	redirect = |res, url| res.set_header("HX-Redirect", url.to_str())

	## Navigate as a boosted link would, without a full reload (`HX-Location`).
	location : Res, LocalUrl -> Res
	location = |res, url| res.set_header("HX-Location", url.to_str())

	## Like `location`, swapping the element that the selector finds.
	location_with : Res, { path : LocalUrl, target : Str } -> Res
	location_with = |res, options| {
		json = Json.to_str({ path: options.path.to_str(), target: options.target })
		res.set_header("HX-Location", header_text(json))
	}

	## Reload the whole page (`HX-Refresh`).
	refresh : Res -> Res
	refresh = |res| res.set_header("HX-Refresh", "true")

	## Override the swap target with a CSS selector.
	retarget : Res, Str -> Res
	retarget = |res, selector| res.set_header("HX-Retarget", header_text(selector))

	## Override how the response is swapped (`HX-Reswap`).
	reswap : Res, Swap -> Res
	reswap = |res, how| res.set_header("HX-Reswap", swap_name(how))

	## Choose a response fragment by selector.
	reselect : Res, Str -> Res
	reselect = |res, selector| res.set_header("HX-Reselect", header_text(selector))

	## Append an event to fire when the response arrives.
	trigger_event : Res, Str -> Res
	trigger_event = |res, event| add_event(res, "HX-Trigger", event)

	## Like `trigger_event`, after the swap.
	trigger_after_swap : Res, Str -> Res
	trigger_after_swap = |res, event| add_event(res, "HX-Trigger-After-Swap", event)

	## Like `trigger_event`, after the settle step.
	trigger_after_settle : Res, Str -> Res
	trigger_after_settle = |res, event| add_event(res, "HX-Trigger-After-Settle", event)

	## Set HX-Push-Url. Use `"false"` to prevent a history entry.
	push_url_header : Res, Str -> Res
	push_url_header = |res, url| res.set_header("HX-Push-Url", header_url(url))

	## Replace the current history entry with this URL.
	replace_url_header : Res, Str -> Res
	replace_url_header = |res, url| res.set_header("HX-Replace-Url", header_url(url))

	## Status 286, which stops htmx polling.
	stop_polling : Res -> Res
	stop_polling = |res| res.with_status(286)

	## Add `HX-Request` to `Vary`, so caches keep a page and its fragment at the same
	## URL apart.
	vary : Res -> Res
	vary = |res| res.add_vary("HX-Request")

	## Check for boosted navigation, which expects a whole page.
	is_boosted : Req -> Bool
	is_boosted = |req| (req.header("HX-Boosted") ?? "") == "true"

	## Check for a history cache miss, which expects a whole page.
	is_history_restore : Req -> Bool
	is_history_restore = |req| (req.header("HX-History-Restore-Request") ?? "") == "true"

	## The browser's URL when htmx sent the request.
	current_url : Req -> Try(Str, [Missing])
	current_url = |req| req.header("HX-Current-URL")

	## The id of the target element.
	request_target : Req -> Try(Str, [Missing])
	request_target = |req| req.header("HX-Target")

	## The id of the element that triggered the request.
	request_trigger : Req -> Try(Str, [Missing])
	request_trigger = |req| req.header("HX-Trigger")

	## The name of the element that triggered the request.
	request_trigger_name : Req -> Try(Str, [Missing])
	request_trigger_name = |req| req.header("HX-Trigger-Name")

	## The user's answer to `prompt`.
	prompt_response : Req -> Try(Str, [Missing])
	prompt_response = |req| req.header("HX-Prompt")
}

script_url : Str
script_url = "https://cdn.jsdelivr.net/npm/htmx.org@2.0.4/dist/htmx.min.js"

swap_name : Htmx.Swap -> Str
swap_name = |how|
	match how {
		InnerHTML => "innerHTML"
		OuterHTML => "outerHTML"
		TextContent => "textContent"
		BeforeBegin => "beforebegin"
		AfterBegin => "afterbegin"
		BeforeEnd => "beforeend"
		AfterEnd => "afterend"
		Delete => "delete"
		None => "none"
	}

json_object : List((Str, Str)) -> Str
json_object = |pairs| {
	fields = pairs.map(|(key, val)| "${json_string(key)}:${json_string(val)}")
	"{${Str.join_with(fields, ",")}}"
}

json_string : Str -> Str
json_string = |str| Json.to_str_try(str) ?? "\"\""

header_text : Str -> Str
header_text = |text|
	if text.to_utf8().any(is_control) {
		Str.from_utf8_lossy(text.to_utf8().drop_if(is_control))
	} else {
		text
	}

is_control : U8 -> Bool
is_control = |byte| (byte < 0x20 and byte != 0x09) or byte == 0x7F

header_url : Str -> Str
header_url = |url| Attr.safe_url(header_text(url))

is_event_byte : U8 -> Bool
is_event_byte = |byte|
	(byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or List.contains("-_.:".to_utf8(), byte)

add_event : Res, HeaderName, Str -> Res
add_event = |res, header, event| {
	clean = header_text(event)
	existing = res.header_all(header.to_str())
	if existing.is_empty() {
		res.set_header(header, clean)
	} else {
		res.set_header(header, "${Str.join_with(existing, ", ")}, ${clean}")
	}
}

expect Htmx.get("/todos").parts() == Value("hx-get", "/todos")
expect Htmx.post("/todos").parts() == Value("hx-post", "/todos")
expect Htmx.put("/todos/1").parts() == Value("hx-put", "/todos/1")
expect Htmx.patch("/todos/1").parts() == Value("hx-patch", "/todos/1")
expect Htmx.delete("/todos/1").parts() == Value("hx-delete", "/todos/1")
expect Htmx.target("closest tr").parts() == Value("hx-target", "closest tr")
expect Htmx.trigger("keyup changed delay:300ms").parts() == Value("hx-trigger", "keyup changed delay:300ms")
expect Htmx.select("#results").parts() == Value("hx-select", "#results")
expect Htmx.push_url("true").parts() == Value("hx-push-url", "true")
expect Htmx.replace_url("/a?b=1").parts() == Value("hx-replace-url", "/a?b=1")
expect Htmx.confirm("Delete it?").parts() == Value("hx-confirm", "Delete it?")
expect Htmx.prompt("Name?").parts() == Value("hx-prompt", "Name?")
expect Htmx.indicator("#spinner").parts() == Value("hx-indicator", "#spinner")
expect Htmx.include("[name='q']").parts() == Value("hx-include", "[name='q']")
expect Htmx.params("not secret").parts() == Value("hx-params", "not secret")
expect Htmx.disabled_elt("this").parts() == Value("hx-disabled-elt", "this")
expect Htmx.encoding("multipart/form-data").parts() == Value("hx-encoding", "multipart/form-data")
expect Htmx.sync("closest form:abort").parts() == Value("hx-sync", "closest form:abort")
expect Htmx.swap_oob("true").parts() == Value("hx-swap-oob", "true")
expect Htmx.ext("json-enc").parts() == Value("hx-ext", "json-enc")
expect Htmx.preserve.parts() == Value("hx-preserve", "true")
expect Htmx.boost(Bool.True).parts() == Value("hx-boost", "true")
expect Htmx.boost(Bool.False).parts() == Value("hx-boost", "false")

expect Htmx.swap(InnerHTML).parts() == Value("hx-swap", "innerHTML")
expect Htmx.swap(OuterHTML).parts() == Value("hx-swap", "outerHTML")
expect Htmx.swap(TextContent).parts() == Value("hx-swap", "textContent")
expect Htmx.swap(BeforeBegin).parts() == Value("hx-swap", "beforebegin")
expect Htmx.swap(AfterBegin).parts() == Value("hx-swap", "afterbegin")
expect Htmx.swap(BeforeEnd).parts() == Value("hx-swap", "beforeend")
expect Htmx.swap(AfterEnd).parts() == Value("hx-swap", "afterend")
expect Htmx.swap(Delete).parts() == Value("hx-swap", "delete")
expect Htmx.swap(None).parts() == Value("hx-swap", "none")
expect Htmx.swap_with(OuterHTML, " settle:200ms scroll:top ").parts() == Value("hx-swap", "outerHTML settle:200ms scroll:top")
expect Htmx.swap_with(InnerHTML, "").parts() == Value("hx-swap", "innerHTML")

expect Htmx.vals({ page: 2.U64, sort: "new" }).parts() == Value("hx-vals", "{\"page\":2,\"sort\":\"new\"}")
expect Htmx.vals({ quote: "\"</div>" }).parts() == Value("hx-vals", "{\"quote\":\"\\\"</div>\"}")
expect Htmx.vals(F64.nan).parts() == Skip
expect Htmx.headers([("X-CSRF-Token", "abc"), ("X-Note", "say \"hi\"")]).parts() == Value("hx-headers", "{\"X-CSRF-Token\":\"abc\",\"X-Note\":\"say \\\"hi\\\"\"}")
expect Htmx.headers([]).parts() == Value("hx-headers", "{}")

expect Htmx.on("click", "alert('hi')").parts() == Value("hx-on:click", "alert('hi')")
expect Htmx.on(":after-request", "this.reset()").parts() == Value("hx-on::after-request", "this.reset()")
expect Htmx.on("htmx:before-request", "x()").parts() == Value("hx-on:htmx:before-request", "x()")
expect Htmx.EventName.from_quote("htmx:after-request").map_ok(|event| event.to_str()) == Ok("htmx:after-request")
expect Htmx.EventName.from_quote("click onmouseover=alert(1)").is_err()
expect Htmx.EventName.from_quote("click\"").is_err()
expect Htmx.EventName.from_quote("myEvent").is_err()
expect Htmx.EventName.from_quote("").is_err()
expect Htmx.trigger("click[ctrlKey]").parts() == Value("hx-trigger", "click[ctrlKey]")

expect Html.button([Htmx.post("/todos?x=1&y=2"), Htmx.vals({ title: "<b>'hi'</b>" }), Htmx.swap(BeforeEnd)], [Html.text("Add")]).render()
	== "<button hx-post=\"/todos?x=1&amp;y=2\" hx-vals=\"{&quot;title&quot;:&quot;&lt;b&gt;&#39;hi&#39;&lt;/b&gt;&quot;}\" hx-swap=\"beforeend\">Add</button>"

expect Htmx.script.render() == "<script src=\"https://cdn.jsdelivr.net/npm/htmx.org@2.0.4/dist/htmx.min.js\"></script>"
expect Csp.empty.script_src([Htmx.script_source]).to_str() == "script-src ${script_url}"

expect {
	res = Res.no_content() |> Htmx.redirect("/login?next=%2Ftodos")
	res.status() == 204 and res.header("HX-Redirect") == Ok("/login?next=%2Ftodos")
}

expect LocalUrl.parse("javascript:alert(1)").is_err()
expect LocalUrl.parse("/a\r\nSet-Cookie: x=1").is_err()
expect (Res.no_content() |> Htmx.redirect("/a") |> Htmx.redirect("/b")).header_all("HX-Redirect") == ["/b"]
expect (Res.no_content() |> Htmx.location("/todos")).header("HX-Location") == Ok("/todos")
expect (Res.no_content() |> Htmx.location_with({ path: "/todos", target: "#main" })).header("HX-Location") == Ok("{\"path\":\"/todos\",\"target\":\"#main\"}")
expect (Res.no_content() |> Htmx.refresh).header("HX-Refresh") == Ok("true")
expect (Res.text("x") |> Htmx.retarget("#errors")).header("HX-Retarget") == Ok("#errors")
expect (Res.text("x") |> Htmx.retarget("#a\n#b")).header("HX-Retarget") == Ok("#a#b")
expect (Res.text("x") |> Htmx.reswap(OuterHTML)).header("HX-Reswap") == Ok("outerHTML")
expect (Res.text("x") |> Htmx.reselect("#main")).header("HX-Reselect") == Ok("#main")
expect (Res.text("x") |> Htmx.push_url_header("/todos?page=2")).header("HX-Push-Url") == Ok("/todos?page=2")
expect (Res.text("x") |> Htmx.push_url_header("false")).header("HX-Push-Url") == Ok("false")
expect (Res.text("x") |> Htmx.replace_url_header(" javascript:x")).header("HX-Replace-Url") == Ok("about:invalid#blocked")
expect (Res.text("x") |> Htmx.stop_polling).status() == 286

expect (Res.text("x") |> Htmx.trigger_event("saved")).header("HX-Trigger") == Ok("saved")
expect (Res.text("x") |> Htmx.trigger_event("saved") |> Htmx.trigger_event("todos-changed")).header_all("HX-Trigger") == ["saved, todos-changed"]
expect (Res.text("x") |> Htmx.trigger_after_swap("a") |> Htmx.trigger_after_swap("b")).header("HX-Trigger-After-Swap") == Ok("a, b")
expect (Res.text("x") |> Htmx.trigger_after_settle("done\r\nX-Evil: 1")).header("HX-Trigger-After-Settle") == Ok("doneX-Evil: 1")

expect (Res.text("x") |> Htmx.vary).header("Vary") == Ok("HX-Request")
expect (Res.text("x").add_header("Vary", "Accept") |> Htmx.vary).header_all("Vary") == ["Accept, HX-Request"]
expect (Res.text("x") |> Htmx.vary |> Htmx.vary).header_all("Vary") == ["HX-Request"]
expect (Res.text("x").add_header("Vary", "Accept").add_header("Vary", "Origin") |> Htmx.vary).header_all("Vary") == ["Accept, Origin, HX-Request"]
expect (Res.text("x").add_header("Vary", "Accept").add_header("Vary", "hx-request") |> Htmx.vary).header_all("Vary") == ["Accept", "hx-request"]
expect (Res.text("x").add_header("Vary", "*") |> Htmx.vary).header_all("Vary") == ["*"]
expect (Res.text("x").add_header("HX-Trigger", "a").add_header("HX-Trigger", "b") |> Htmx.trigger_event("c")).header_all("HX-Trigger") == ["a, b, c"]

expect {
	req =
		Req.get("/todos")
			.with_header("HX-Request", "true")
			.with_header("HX-Boosted", "true")
			.with_header("HX-Current-URL", "https://example.com/todos")
			.with_header("HX-Target", "list")
			.with_header("HX-Trigger", "add-button")
			.with_header("HX-Trigger-Name", "add")
			.with_header("HX-Prompt", "Ann")
			.with_header("HX-History-Restore-Request", "true")
	req.is_htmx()
		and Htmx.is_boosted(req)
		and Htmx.is_history_restore(req)
		and Htmx.current_url(req) == Ok("https://example.com/todos")
		and Htmx.request_target(req) == Ok("list")
		and Htmx.request_trigger(req) == Ok("add-button")
		and Htmx.request_trigger_name(req) == Ok("add")
		and Htmx.prompt_response(req) == Ok("Ann")
}

expect {
	req = Req.get("/todos")
	!req.is_htmx() and !Htmx.is_boosted(req) and !Htmx.is_history_restore(req) and Htmx.request_target(req) == Err(Missing)
}

expect !Req.get("/").with_header("HX-Request", "false").is_htmx()
