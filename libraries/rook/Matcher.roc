import http.Method
import Uri

## A routing tree: static segments, one `:param` child and `*` wildcard
## endpoints per node. `Route` builds it once at startup.
Matcher(h) :: {
	nodes : List(Node(h)),
	count : U64,
}.{

	## The route with its path parameters, or the methods the path allows.
	Found(h) : [
		Matched({ handler : h, params : List((Str, Str)), pattern : Str }),
		MethodNotAllowed(List(Str)),
		NotFound,
	]

	empty : () -> Matcher(h)
	empty = || { nodes: [empty_node()], count: 0 }

	add : Matcher(h), Str, Str, h -> Matcher(h)
	add = |router, method, pattern, handler| {
		route = {
			method: method.with_ascii_uppercased(),
			pattern: Uri.normalize_path(pattern),
			handler,
		}
		insert_route(router, route)
	}

	find : Matcher(h), Method, Str -> Matcher.Found(h)
	find = |router, method, path| search(router.nodes, method.to_str(), Uri.route_segments(path))

	len : Matcher(h) -> U64
	len = |router| router.count
}

Route(h) : { method : Str, pattern : Str, handler : h }

Endpoint(h) : { method : Str, handler : h, pattern : Str, param_names : List(Str) }

Node(h) : {
	statics : Dict(Str, U64),
	param : [NoParam, Param(U64)],
	wildcard : List(Endpoint(h)),
	endpoints : List(Endpoint(h)),
}

empty_node : () -> Node(h)
empty_node = || { statics: Dict.empty(), param: NoParam, wildcard: [], endpoints: [] }

Frame(h) : [
	Visit({ node : U64, pos : U64, values : List(Str) }),
	Rest({ endpoint : Endpoint(h), pos : U64, values : List(Str) }),
]

insert_route : Matcher(h), Route(h) -> Matcher(h)
insert_route = |router, route|
	match router {
		Matcher.{ nodes, count } => {
			segments = Uri.segments(route.pattern)
			param_names =
				segments
					.keep_if(|s| s.starts_with(":") or s.starts_with("*"))
					.map(|s| s.drop_prefix(":").drop_prefix("*"))
			endpoint = {
				method: route.method,
				handler: route.handler,
				pattern: route.pattern,
				param_names,
			}
			var $nodes = nodes
			var $current = 0
			var $wildcard = False
			for segment in segments {
				# Runs at startup, so a bad pattern stops the app.
				if $wildcard {
					crash "Matcher: `*` must be the last segment of ${route.pattern}"
				}
				if segment.starts_with("*") {
					$wildcard = True
				} else if segment.starts_with(":") {
					(next_nodes, child) = param_child($nodes, $current)
					$nodes = next_nodes
					$current = child
				} else {
					(next_nodes, child) = static_child($nodes, $current, segment)
					$nodes = next_nodes
					$current = child
				}
			}
			node = get_node($nodes, $current)
			updated = if $wildcard {
				{ ..node, wildcard: add_endpoint(node.wildcard, endpoint) }
			} else {
				{ ..node, endpoints: add_endpoint(node.endpoints, endpoint) }
			}
			$nodes = set_node($nodes, $current, updated)
			Matcher.{ nodes: $nodes, count: count + 1 }
		}
	}

get_node : List(Node(h)), U64 -> Node(h)
get_node = |nodes, index|
	match nodes.get(index) {
		Ok(node) => node
		Err(_) => crash "Matcher: node indexes are in range"
	}

set_node : List(Node(h)), U64, Node(h) -> List(Node(h))
set_node = |nodes, index, node|
	match nodes.set(index, node) {
		Ok(list) => list
		Err(_) => crash "Matcher: node indexes are in range"
	}

static_child : List(Node(h)), U64, Str -> (List(Node(h)), U64)
static_child = |nodes, parent, segment| {
	node = get_node(nodes, parent)
	match node.statics.get(segment) {
		Ok(child) => (nodes, child)
		Err(_) => {
			child = nodes.len()
			updated = set_node(nodes, parent, { ..node, statics: node.statics.insert(segment, child) })
			(updated.append(empty_node()), child)
		}
	}
}

param_child : List(Node(h)), U64 -> (List(Node(h)), U64)
param_child = |nodes, parent| {
	node = get_node(nodes, parent)
	match node.param {
		Param(child) => (nodes, child)
		NoParam => {
			child = nodes.len()
			updated = set_node(nodes, parent, { ..node, param: Param(child) })
			(updated.append(empty_node()), child)
		}
	}
}

add_endpoint : List(Endpoint(h)), Endpoint(h) -> List(Endpoint(h))
add_endpoint = |endpoints, endpoint| match endpoints.find_first(|e| e.method == endpoint.method) {
	Ok(previous) => {
		added = "${endpoint.method} ${endpoint.pattern}"
		crash "Matcher: ${added} conflicts with ${previous.method} ${previous.pattern}"
	}

	Err(_) => endpoints.append(endpoint)
}

pick : List(Endpoint(h)), Str -> Try(Endpoint(h), [NoMethod])
pick = |endpoints, method|
	match endpoints.find_first(|e| e.method == method) {
		Ok(e) => Ok(e)
		Err(_) =>
			match endpoints.find_first(|e| e.method == "*") {
				Ok(e) => Ok(e)
				Err(_) =>
					if method == "HEAD" {
						endpoints.find_first(|e| e.method == "GET").map_err(|_| NoMethod)
					} else {
						Err(NoMethod)
					}
			}
	}

methods_of : List(Endpoint(h)) -> List(Str)
methods_of = |endpoints| {
	methods = endpoints.map(|e| e.method)
	if (methods.contains("GET") and !methods.contains("HEAD")) methods.append("HEAD") else methods
}

search : List(Node(h)), Str, List(Str) -> Matcher.Found(h)
search = |nodes, method, segments| {
	total = segments.len()
	var $stack : List(Frame(h))
	var $stack = [Visit({ node: 0, pos: 0, values: [] })]
	var $allowed = []
	while True {
		frame =
			match $stack.last() {
				Ok(f) => f
				Err(_) => break
			}
		$stack = $stack.drop_last(1)
		match frame {
			Rest({ endpoint, pos, values }) => {
				rest = Str.join_with(segments.drop_first(pos), "/")
				return matched(endpoint, values.append(rest))
			}
			Visit({ node: index, pos, values }) => {
				node = get_node(nodes, index)
				# Only a wildcard needs the rest of the path, so plain routes stay
				# linear in the number of segments.
				if !node.wildcard.is_empty() and !has_slash(segments.drop_first(pos)) {
					match pick(node.wildcard, method) {
						Ok(endpoint) => {
							$stack = $stack.append(Rest({ endpoint, pos, values }))
						}
						Err(_) => {
							$allowed = $allowed.concat(methods_of(node.wildcard))
						}
					}
				}
				if pos == total {
					if !node.endpoints.is_empty() {
						match pick(node.endpoints, method) {
							Ok(endpoint) => return matched(endpoint, values)
							Err(_) => {
								$allowed = $allowed.concat(methods_of(node.endpoints))
							}
						}
					}
				} else {
					segment = segments.get(pos) ?? ""
					match node.param {
						Param(child) => {
							next = Visit({ node: child, pos: pos + 1, values: values.append(segment) })
							$stack = $stack.append(next)
						}
						NoParam => {}
					}
					match node.statics.get(segment) {
						Ok(child) => {
							$stack = $stack.append(Visit({ node: child, pos: pos + 1, values }))
						}
						Err(_) => {}
					}
				}
			}
		}
	}
	if ($allowed.is_empty()) NotFound else MethodNotAllowed(unique($allowed))
}

has_slash : List(Str) -> Bool
has_slash = |segments| segments.any(|segment| segment.contains("/"))

matched : Endpoint(h), List(Str) -> Matcher.Found(h)
matched = |endpoint, values| {
	params = endpoint.param_names.map2(values, |k, v| (k, v))
	Matched({ handler: endpoint.handler, params, pattern: endpoint.pattern })
}

unique : List(Str) -> List(Str)
unique = |items| items.fold([], |acc, item| if (acc.contains(item)) acc else acc.append(item))

outcome : Matcher(Str), Method, Str -> Str
outcome = |router, method, path|
	match router.find(method, path) {
		Matched({ handler, params, .. }) =>
			if params.is_empty() {
				handler
			} else {
				"${handler} ${params.map(|(k, v)| "${k}=${v}") |> Str.join_with(" ")}"
			}

		MethodNotAllowed(allowed) => "405 ${Str.join_with(allowed, ",")}"
		NotFound => "404"
	}

sample : () -> Matcher(Str)
sample = ||
	Matcher.empty()
		.add("GET", "/", "home")
		.add("GET", "/users", "list users")
		.add("POST", "/users", "create user")
		.add("GET", "/users/new", "new user form")
		.add("GET", "/users/:id", "show user")
		.add("PATCH", "/users/:id", "update user")
		.add("DELETE", "/users/:id", "delete user")
		.add("GET", "/users/:user_id/posts/:post_id", "show post")
		.add("GET", "/files/*path", "file")
		.add("GET", "/files/readme", "readme")
		.add("*", "/ping", "ping")

expect outcome(sample(), GET, "/") == "home"
expect outcome(sample(), GET, "/users") == "list users"
expect outcome(sample(), POST, "/users") == "create user"
expect outcome(sample(), GET, "/users/new") == "new user form"
expect outcome(sample(), GET, "/users/42") == "show user id=42"
expect outcome(sample(), PATCH, "/users/42") == "update user id=42"
expect outcome(sample(), GET, "/users/7/posts/9") == "show post user_id=7 post_id=9"
expect outcome(sample(), GET, "/files/a/b/c.txt") == "file path=a/b/c.txt"
expect outcome(sample(), GET, "/files/readme") == "readme"
expect outcome(sample(), GET, "/files") == "file path="
expect outcome(sample(), DELETE, "/ping") == "ping"
expect outcome(sample(), GET, "/users/") == "list users"
expect outcome(sample(), GET, "//users//42/") == "show user id=42"

expect outcome(sample(), PATCH, "/users/new") == "update user id=new"
expect outcome(sample(), GET, "/users/new/posts/3") == "show post user_id=new post_id=3"

expect outcome(sample(), GET, "/nope") == "404"
expect outcome(sample(), GET, "/users/1/2") == "404"
expect outcome(sample(), PUT, "/users") == "405 GET,POST,HEAD"
expect outcome(sample(), PUT, "/users/1") == "405 GET,PATCH,DELETE,HEAD"
expect outcome(sample(), POST, "/files/x") == "405 GET,HEAD"

expect outcome(sample(), HEAD, "/users/3") == "show user id=3"
expect outcome(sample().add("HEAD", "/users/:id", "head user"), HEAD, "/users/3") == "head user id=3"

expect outcome(sample(), GET, "/users/J%C3%BCrgen%20M") == "show user id=Jürgen M"
expect outcome(Matcher.empty().add("GET", "/café", "cafe"), GET, "/caf%C3%A9") == "cafe"
expect outcome(sample(), GET, "/users/100%") == "show user id=100%"

expect outcome(sample(), GET, "/files/private%2Fsecret.txt") == "404"
expect outcome(sample(), GET, "/files/a/b%2fc") == "404"
expect outcome(sample(), POST, "/files/a%2Fb") == "404"
expect outcome(sample(), GET, "/files/a%252Fb/c") == "file path=a%2Fb/c"

expect {
	r = Matcher.empty().add("GET", "/files/private/*path", "private").add("GET", "/files/*path", "public").add("GET", "/:a/:b", "pair")
	outcome(r, GET, "/files/private/x") == "private path=x"
		and outcome(r, GET, "/files/private%2Fx") == "pair a=files b=private/x"
		and outcome(r, GET, "/files/other%2Fx/y") == "404"
}

expect outcome(sample(), GET, "/users/a%2Fb") == "show user id=a/b"

expect {
	r = Matcher.empty().add("GET", "/a/:x", "ax").add("GET", "/:y/b", "yb")
	outcome(r, GET, "/a/b") == "ax x=b" and outcome(r, GET, "/z/b") == "yb y=z"
}

expect {
	r = Matcher.empty().add("GET", "/u/:id", "show").add("GET", "/u/:user_id/edit", "edit")
	outcome(r, GET, "/u/5") == "show id=5" and outcome(r, GET, "/u/5/edit") == "edit user_id=5"
}

expect {
	r = Matcher.empty().add("GET", "/*all", "catch all").add("GET", "/health", "health")
	outcome(r, GET, "/health") == "health" and outcome(r, GET, "/x/y") == "catch all all=x/y" and outcome(r, GET, "/") == "catch all all="
}

expect
	match sample().find(GET, "/users/42") {
		Matched({ pattern, .. }) => pattern == "/users/:id"
		_ => False
	}

expect outcome(Matcher.empty(), GET, "/") == "404"

expect sample().find(Unknown("delete"), "/users/1") == MethodNotAllowed(["GET", "PATCH", "DELETE", "HEAD"])
expect sample().find(Unknown("get"), "/users") == MethodNotAllowed(["GET", "POST", "HEAD"])
expect sample().find(Unknown("head"), "/users/1") == MethodNotAllowed(["GET", "PATCH", "DELETE", "HEAD"])
expect sample().find(Unknown("PURGE"), "/ping") == Matched({ handler: "ping", params: [], pattern: "/ping" })
expect Matcher.empty().add("purge", "/cache", "purge").find(Unknown("PURGE"), "/cache") == Matched({ handler: "purge", params: [], pattern: "/cache" })
expect Matcher.empty().add("purge", "/cache", "purge").find(Unknown("purge"), "/cache") == MethodNotAllowed(["PURGE"])

expect
	match sample().find(DELETE, "/users/1") {
		Matched({ handler, .. }) => handler == "delete user"
		_ => Bool.False
	}

expect {
	routes = sample().add("GET", "/files/:id", "single").add("POST", "/files/*rest", "upload")
	outcome(routes, GET, "/files/readme") == "readme"
		and outcome(routes, GET, "/files/x") == "single id=x"
		and outcome(routes, POST, "/files/readme") == "upload rest=readme"
		and outcome(routes, HEAD, "/files/a/b") == "file path=a/b"
		and outcome(routes, PUT, "/files/a/b") == "405 GET,POST,HEAD"
}
