import pf.Env
import pf.OsStr
import pf.Path
import pf.Sqlite
import Check
import Client
import Html
import Server

Verify :: [].{

	manual! : Str, Try(Str, [None]) => Try(U64, Str)
	manual! = |binary, target|
		Server.with!(
			binary,
			[],
			|port| {
				manifest = Client.get!(port, "/manifest.json")?
				Check.that!("the manual lists its files", manifest.status == 200, manifest.body)?
				urls : List(Str)
				urls = Json.parse(manifest.body) ? |_| "The manifest is not a list of paths: ${manifest.body}"
				var $pages = []
				for path in urls {
					reply = Client.get!(port, path)?
					Check.that!("${path} answers", reply.status == 200 and !reply.bytes.is_empty(), reply.status.to_str())?
					Check.that!("${path} is nosniff", Client.header(reply, "X-Content-Type-Options") == Ok("nosniff"), Str.inspect(reply.headers))?
					if path == "/" or path.ends_with(".html") {
						policy = Client.header(reply, "Content-Security-Policy") ?? ""
						Check.that!("${path} has a heading and a strict policy", reply.body.contains("<h1>") and policy.contains("default-src 'none'"), policy)?
						links = Html.links(reply.body) ? |DuplicateId(id)| "${path} repeats the id ${id}"
						$pages = $pages.append((path, links))
					}
					if path == "/" {
						Check.that!("the front page highlights Roc", reply.body.contains("<span class=\"str\">") and reply.body.contains("Route"), reply.body)?
					}
					match target {
						Ok(directory) => {
							name = if (path == "/") "index.html" else path.drop_prefix("/")
							file = "${directory}/${name}"
							parent = match file.split_last("/") {
								Ok({ before, after: _ }) => before
								Err(_) => directory
							}
							Path.create_all!(path_of(parent)) ? |err| "Cannot create ${parent}: ${Str.inspect(err)}"
							Path.write_bytes!(path_of(file), reply.bytes) ? |err| "Cannot write ${file}: ${Str.inspect(err)}"
						}
						Err(None) => {}
					}
				}
				for (location, links) in $pages {
					broken = links.hrefs.keep_if(
						|href| {
							resolved = Html.resolve(location, href)
							# Absolute links leave the manual, like the quickstart's link to the
							# reader's own server on port 8000.
							external = resolved.starts_with("https://") or resolved.starts_with("http://")
							(url, anchor) = match resolved.split_first("#") {
								Ok({ before, after }) => (before, Ok(after))
								Err(_) => (resolved, Err(None))
							}
							known = urls.contains(url)
							if external {
								False
							} else {
								match anchor {
									Ok(id) =>
										match $pages.find_first(|(page, _)| page == url) {
											Ok((_, target_links)) => !(known and target_links.ids.contains(id))
											Err(_) => True
										}
									Err(None) => !known
								}
							}
						},
					)
					Check.that!("the links on ${location} resolve", broken.is_empty(), Str.inspect(broken))?
				}
				Check.that!("a missing page is 404", Client.get!(port, "/guide/missing.html")?.status == 404, "")?
				Check.that!("a path out of the assets is 404", Client.get!(port, "/assets/../main.roc")?.status == 404, "")?
				post = Client.request!(port, "POST", "/", "", [])?
				Check.that!("POST is 405 with Allow", post.status == 405 and Client.header(post, "Allow") == Ok("GET, HEAD, OPTIONS"), Str.inspect(post))?
				head = Client.request!(port, "HEAD", "/", "", [])?
				Check.that!("HEAD answers without a body", head.status == 200 and head.bytes.is_empty(), Str.inspect(head))?
				Check.that!("a query string is ignored", Client.get!(port, "/?q=roc")?.status == 200, "")?
				Check.that!("metrics are served", Client.get!(port, "/metrics")?.status == 200, "")?
				Ok($pages.len())
			},
		)

	starter! : Str => Try({}, Str)
	starter! = |binary|
		Server.with!(
			binary,
			[],
			|port| {
				hello = Client.get!(port, "/hello/Roc%20team")?
				Check.that!("the starter greets a decoded name", hello.status == 200 and hello.body == "Hello, Roc team!", Str.inspect(hello))?
				Check.that!("the starter is nosniff", Client.header(hello, "X-Content-Type-Options") == Ok("nosniff"), Str.inspect(hello.headers))?
				Check.that!("the starter answers 404", Client.get!(port, "/missing")?.status == 404, "")?
				Check.that!("the starter answers 405", Client.status!(port, "POST", "/hello/Roc", "", [])? == 405, "")
			},
		)

	counter! : Str, List((Str, Str)) => Try({}, Str)
	counter! = |binary, env| {
		base = "/counters/order'42"
		Server.with!(
			binary,
			env,
			|port| {
				increment! = |key, value| {
					reply = Client.request!(port, "POST", "${base}/increments/${key}", value, [])?
					Ok((reply.status, reply.body))
				}
				Check.that!("a foreign Origin is 403", Client.status!(port, "POST", "${base}/increments/foreign", "1", [("Origin", "https://other.example")])? == 403, "")?
				Check.that!("a foreign Host is 400", Client.status!(port, "POST", "${base}/increments/rebound", "1", [("Host", "other.example")])? == 400, "")?
				Check.that!("a cross-site fetch is 403", Client.status!(port, "POST", "${base}/increments/fetch", "1", [("Sec-Fetch-Site", "cross-site")])? == 403, "")?
				race = Client.all!(port, List.repeat({ method: "POST", path: "${base}/increments/retry", body: "2", headers: [] }, 8), 4)?
				results = race.map(|reply| (reply.status, reply.body))
				Check.that!("eight concurrent retries apply once", results.count_if(|r| r == (201, "2")) == 1 and results.count_if(|r| r == (200, "2")) == 7, Str.inspect(results))?
				Check.that!("a key reused with another value is 409", increment!("retry", "7")?.0 == 409, "")?
				Check.that!("a new key adds", increment!("next", "5")? == (201, "7"), "")?
				Check.that!("a retry replays its first answer", increment!("retry", "2")? == (200, "2"), "")?
				Check.that!("a non-number is 422", increment!("bad", "nope")?.0 == 422, "")?
				Check.that!("a large body is 413", increment!("large", Str.repeat("1", 33))?.0 == 413, "")?
				total = Client.get!(port, base)?
				Check.that!("the total reads back", (total.status, total.body) == (200, "7"), Str.inspect(total))?
				traced = Client.request!(port, "GET", base, "", [("X-Request-Id", "counter-trace-1")])?
				Check.that!("the counter sends the request id back", Client.header(traced, "x-request-id") == Ok("counter-trace-1"), Str.inspect(traced.headers))?
				Check.that!("and makes one when the request has none", (Client.header(total, "x-request-id") ?? "").count_utf8_bytes() == 32, Str.inspect(total.headers))?
				Check.that!("a missing counter is 404", Client.get!(port, "/counters/missing")?.status == 404, "")?
				Check.that!("DELETE is 405", Client.status!(port, "DELETE", base, "", [])? == 405, "")
			},
		)?
		Server.with!(
			binary,
			env,
			|port| {
				retry = Client.request!(port, "POST", "${base}/increments/retry", "2", [])?
				Check.that!("a retry after a restart replays", (retry.status, retry.body) == (200, "2"), Str.inspect(retry))?
				total = Client.get!(port, base)?
				Check.that!("the total survives a restart", (total.status, total.body) == (200, "7"), Str.inspect(total))
			},
		)
	}

	sqlite_counter! : Str => Try({}, Str)
	sqlite_counter! = |binary| {
		passed = Env.with_temp_dir!(
			|dir| {
				file = dir.join("counter.sqlite").display()
				env = [("ROOK_BACKEND", "sqlite"), ("ROOK_DB", file)]
				counter!(binary, env)?
				steps = count!(file, "SELECT count(*) FROM rook_steps")?
				Check.that!("the journal holds two steps", steps == 2, steps.to_str())?
				sql!(file, "INSERT INTO counters VALUES ('full', 9223372036854775807)")?
				Server.with!(
					binary,
					env,
					|port| Check.that!("an overflow is 500", Client.status!(port, "POST", "/counters/full/increments/overflow", "1", [])? == 500, ""),
				)?
				rolled_back = count!(file, "SELECT count(*) FROM rook_steps WHERE run='full'")?
				Check.that!("the overflow left no step", rolled_back == 0, rolled_back.to_str())?
				full = count!(file, "SELECT value FROM counters WHERE name='full'")?
				Check.that!("the overflow left the value", full == 9223372036854775807, full.to_str())?
				sql!(file, "UPDATE rook_migrations SET source='changed' WHERE version=1")?
				drift = Server.run!(binary, [], env, 5)?
				Check.that!("a changed migration stops startup with 2", drift.status == Exited(2), Str.inspect(drift))
			},
		)
		match passed {
			Ok({}) => Ok({})
			Err(CallbackErr(message)) => Err(message)
			Err(err) => Err("Scratch directory: ${Str.inspect(err)}")
		}
	}
}

path_of : Str -> Path
path_of = |text| Path.from_os_str(OsStr.from_str(text))

count! : Str, Str => Try(I64, Str)
count! = |file, query| {
	db = Sqlite.open!(path_of(file), {}) ? |err| "Cannot open ${file}: ${Str.inspect(err)}"
	value = db.query_one!(Sqlite.Query.new(query, []), Sqlite.Decoder.i64(0)) ? |err| "${query}: ${Str.inspect(err)}"
	db.close!() ? |err| "Cannot close ${file}: ${Str.inspect(err)}"
	Ok(value)
}

sql! : Str, Str => Try({}, Str)
sql! = |file, statement| {
	db = Sqlite.open!(path_of(file), {}) ? |err| "Cannot open ${file}: ${Str.inspect(err)}"
	db.execute!(Sqlite.Query.new(statement, [])) ? |err| "${statement}: ${Str.inspect(err)}"
	db.close!().map_err(|err| "Cannot close ${file}: ${Str.inspect(err)}")
}
