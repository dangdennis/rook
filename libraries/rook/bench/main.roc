app [main!] {
	rook: "../main.roc",
}

import rook.App
import rook.Edge
import rook.Instant
import rook.Middleware
import rook.Req
import rook.PathSegment
import rook.Res
import rook.Route

user_post : Route.Endpoint({ id : PathSegment, post_id : PathSegment })
user_post = Route.get("/users/:id/posts/:post_id").params({ id: Route.text, post_id: Route.text })

routes = |_|
	[
		Route.get("/").handle(|_| Ok(Res.text("home"))),
		Route.get("/users").handle(|_| Ok(Res.text("users"))),
		Route.get("/users").capture_with("id", Route.text).handle(|input| Ok(Res.text(input.params.to_str()))),
		Route.post("/users").handle(|_| Ok(Res.text("created"))),
		user_post.handle(|_| Ok(Res.text("post"))),
		Route.get("/files").wildcard("path").handle(|_| Ok(Res.text("file"))),
		Route.get("/about").handle(|_| Ok(Res.text("about"))),
		Route.get("/blog").capture_with("slug", Route.text).handle(|_| Ok(Res.text("blog"))),
	]

main! = |args| {
	match args {
		[name, size] => {
			n = U64.from_str(size) ?? 0
			actions = routes(n)
			router = Route.router(actions)
			web = App.new(actions)
			edge = Edge.layer({ log!: |_line| {}, now!: || Instant.from_unix_nanos(0) }, Edge.defaults)
			stacked = |m|
				match m {
					"edge" => web |> App.with_layer(edge)
					"etag" => web |> App.with_layer(Middleware.etag())
					"all" => web |> App.with_layer(edge.then(Middleware.etag()))
					_ => web
				}
			targets_ = ["/", "/users/42", "/users/7/posts/9", "/files/a/b/c.css", "/blog/hello-world", "/nope"]
			var $total = 0.U64
			match name {
				"find" =>
					for i in 0.U64..<n {
						path = targets_.get(i % targets_.len()) ?? "/"
						match router.find(GET, path) {
							Matched(_) => {
								$total = $total + 1
							}
							_ => {}
						}
					}

				"req" =>
					for i in 0.U64..<n {
						path = targets_.get(i % targets_.len()) ?? "/"
						req = Req.get(path).with_header("Host", "localhost").with_header("Accept", "*/*")
						$total = $total + req.segments().len()
					}

				"handle" =>
					for i in 0.U64..<n {
						path = targets_.get(i % targets_.len()) ?? "/"
						req = Req.get(path).with_header("Host", "localhost").with_header("Accept", "*/*")
						res = web.handle!(req, {})
						$total = $total + res.status().to_u16().to_u64()
					}

				"edge" | "etag" | "all" => {
					with_stack = stacked(name)
					for i in 0.U64..<n {
						path = targets_.get(i % targets_.len()) ?? "/"
						req = Req.get(path).with_header("Host", "localhost").with_header("Accept", "*/*").with_nonce([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
						res = with_stack.handle!(req, {})
						$total = $total + res.status().to_u16().to_u64()
					}
				}

				"build" =>
					for _i in 0.U64..<n {
						$total = $total + routes(n).len()
					}

				_ => {
					echo!("unknown case\n")
				}
			}
			echo!("${name} ${n.to_str()} -> ${$total.to_str()}\n")
			Ok({})
		}

		_ => Err(Usage)
	}
}
