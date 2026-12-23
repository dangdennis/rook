import Attr
import Html

## A component that a client script mounts in a server-rendered page. The page renders a
## placeholder with the island's name, when to load it and its props:
##
## ```html
## <div data-island="breach" data-load="eager"><script type="application/json">{"sector":"0"}</script>…fallback…</div>
## ```
##
## The client script finds `[data-island]` elements, reads the JSON in the first child,
## imports the island's code and mounts it, replacing the fallback. Define an app's
## islands as one tag union and one function that calls `mount`, so each always gets a
## known name and its own props:
##
## ```roc
## Islands : [Clock({ zone : Str }), Chart({ points : List(F64) })]
##
## island : Islands -> Html
## island = |which| match which {
##     Clock(props) => Island.mount({ name: "clock", load: Idle, props, fallback: [] })
##     Chart(props) => Island.mount({ name: "chart", load: Visible, props, fallback: [] })
## }
## ```
Island :: [].{

	## Mount at once, when the browser is idle, or near the viewport.
	Load : [Eager, Idle, Visible]

	## The placeholder of an island. The fallback shows until it mounts, and without
	## scripts.
	mount : { name : Str, load : Load, props : _, fallback : List(Html) } -> Html
	mount = |{ name, load, props, fallback }|
		Html.div(
			[
				Attr.data("island", name),
				Attr.data(
					"load",
					match load {
						Eager => "eager"
						Idle => "idle"
						Visible => "visible"
					},
				),
			],
			[Html.json_data([], props)].concat(fallback),
		)
}

expect Island.mount({ name: "clock", load: Visible, props: { zone: "</script>" }, fallback: [Html.text("12:00")] }).render() == "<div data-island=\"clock\" data-load=\"visible\"><script type=\"application/json\">{\"zone\":\"\\u003c/script\\u003e\"}</script>12:00</div>"
