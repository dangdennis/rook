import Catalog
import Check
import Client
import Server
import Tool
import Value

Gallery :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		tempo!(helper)?
		phrasebook!(helper)?
		Tool.scratch!(
			|dir| {
				guestbook!(helper, [("ROOK_BACKEND", "sqlite"), ("ROOK_DB", "${dir}/guestbook.sqlite")])?
				toolcrib!(helper, [("ROOK_BACKEND", "sqlite"), ("ROOK_DB", "${dir}/toolcrib.sqlite")])
			},
		)?
		Check.say!("Passed all four gallery applications.")
	}

	postgres! : Str => Try({}, Str)
	postgres! = |helper| {
		toolcrib!(helper, [("ROOK_BACKEND", "postgres")])?
		Check.say!("Passed the Tool Crib HTTP and restart scenarios on PostgreSQL.")
	}
}

app! = |helper, name, expected| {
	binary = ".build/app-${name}"
	catalog = Catalog.inspect!(binary, [("ROOK_BACKEND", "invalid"), ("ROOK_PRINCIPALS", "invalid")])?
	found = Catalog.endpoints(Catalog.spec!(helper, name, catalog.actions)?)
	same = found.len() == expected.len() and found.all(|endpoint| expected.contains(endpoint)) and expected.all(|endpoint| found.contains(endpoint))
	Check.that!("${name} declares ${Str.inspect(expected)}", same, Str.inspect(found))?
	Ok(binary)
}

tempo! = |helper| {
	binary = app!(helper, "tempo", [("GET", "/")])?
	Server.with!(
		binary,
		[("ROOK_BACKEND", "invalid")],
		|port| {
			for (path, (bpm, quarter, eighth, sixteenth)) in [("/", ("120", "500", "250", "125")), ("/?bpm=30", ("30", "2000", "1000", "500")), ("/?bpm=137", ("137", "438", "219", "109")), ("/?bpm=300", ("300", "200", "100", "50"))] {
				reply = Client.get!(port, path)?
				json = (Client.header(reply, "Content-Type") ?? "").starts_with("application/json")
				Check.that!("tempo ${path} answers in JSON", reply.status == 200 and json, Str.inspect(reply))?
				expected = "{\"bpm\": ${bpm}, \"quarter_ms\": ${quarter}, \"eighth_ms\": ${eighth}, \"sixteenth_ms\": ${sixteenth}}"
				Check.that!("tempo ${path} is ${expected}", Value.parses_as(reply.body, expected), reply.body)?
			}
			for bpm in ["29", "301", "fast"] {
				Check.that!("tempo rejects bpm=${bpm}", Client.get!(port, "/?bpm=${bpm}")?.status == 400, "")?
			}
			Ok({})
		},
	)
}

phrasebook! = |helper| {
	binary = app!(helper, "phrasebook", [("GET", "/"), ("GET", "/chapters/{slug}")])?
	Server.with!(
		binary,
		[("ROOK_BACKEND", "invalid")],
		|port| {
			home = Client.get!(port, "/")?
			Check.that!("the phrasebook's home page answers", home.status == 200, "")?
			for (slug, phrase) in [("at-the-table", "Món này ngon quá!"), ("with-grandpa", "Hồi nhỏ ông thích chơi gì?")] {
				url = "/chapters/${slug}"
				Check.that!("the home page links ${url}", home.body.contains("href=\"${url}\""), home.body)?
				chapter = Client.get!(port, url)?
				Check.that!("${url} is Vietnamese with ${phrase}", chapter.status == 200 and chapter.body.contains(phrase) and chapter.body.contains("lang=\"vi\""), chapter.body)?
			}
			Check.that!("a missing chapter is 404", Client.get!(port, "/chapters/missing")?.status == 404, "")
		},
	)
}

guestbook! = |helper, sqlite| {
	binary = app!(helper, "guestbook", [("GET", "/"), ("POST", "/messages")])?
	Server.with!(
		binary,
		sqlite,
		|port| {
			Check.that!("an empty guestbook invites a first entry", Client.get!(port, "/")?.body.contains("Be the first"), "")?
			form = [("Content-Type", "application/x-www-form-urlencoded"), ("Origin", "http://127.0.0.1:${port.to_str()}")]
			post! = |name, message, headers| Client.request!(port, "POST", "/messages", Client.form([("author", name), ("message", message)]), headers)
			foreign = form.map(|(key, value)| if (key == "Origin") (key, "https://elsewhere.example") else (key, value))
			Check.that!("a post from another origin is 403", post!("Sam", "Hello", foreign)?.status == 403, "")?
			as_json = form.map(|(key, value)| if (key == "Content-Type") (key, "application/json") else (key, value))
			Check.that!("a JSON post is 415", post!("Sam", "Hello", as_json)?.status == 415, "")?
			Check.that!("a blank author is 422", post!(" ", "Hello", form)?.status == 422, "")?
			Check.that!("a 201-character message is 422", post!("Sam", Str.repeat("é", 201), form)?.status == 422, "")?
			first = post!("  Sam  ", "<b>Hello & welcome</b>", form)?
			Check.that!("a post redirects home", first.status == 303 and Client.header(first, "Location") == Ok("/"), Str.inspect(first))?
			Check.that!("a second post redirects", post!("Jo", "Second entry", form)?.status == 303, "")
		},
	)?
	Server.with!(
		binary,
		sqlite,
		|port| {
			home = Client.get!(port, "/")?
			Check.that!("after a restart the entries are escaped", home.status == 200 and !home.body.contains("<b>Hello"), home.body)?
			newest_first = match (home.body.split_first("Second entry"), home.body.split_first("&lt;b&gt;Hello &amp; welcome&lt;/b&gt;")) {
				(Ok(second), Ok(first)) => second.before.count_utf8_bytes() < first.before.count_utf8_bytes()
				_ => Bool.False
			}
			Check.that!("and newest first", newest_first, home.body)
		},
	)
}

toolcrib! = |helper, env| {
	binary = app!(helper, "toolcrib", [("GET", "/"), ("GET", "/tools/{id}"), ("GET", "/tools/{left}/compare/{right}"), ("GET", "/me/loans"), ("POST", "/me/loans/{tool}"), ("DELETE", "/me/loans/{tool}")])?
	loan = "/me/loans/cordless-drill"
	tool = "/tools/cordless-drill"
	Server.with!(
		binary,
		env,
		|port| {
			Check.that!("Tool Crib answers without principals", Client.get!(port, "/")?.status == 200, "")?
			Check.that!("and refuses every token", Client.status!(port, "POST", loan, "", [("Authorization", "Bearer unconfigured")])? == 401, "")
		},
	)?
	invalid = Server.run!(binary, [], env.append(("ROOK_PRINCIPALS", "broken")), 10)?
	Check.that!("broken principals stop it with status 3", invalid.status == Exited(3), Str.from_utf8_lossy(invalid.stderr_bytes))?
	Check.that!("and it says why", Str.from_utf8_lossy(invalid.stderr_bytes).contains("toolcrib: cannot start: ROOK_PRINCIPALS must be a JSON array"), Str.from_utf8_lossy(invalid.stderr_bytes))?
	people = [{ owner: "jo", token: Tool.random_hex!(3)? }, { owner: "sam", token: Tool.random_hex!(3)? }]
	principals = Str.join_with(people.map(|person| "{\"owner\": \"${person.owner}\", \"token\": \"${person.token}\"}"), ", ")
	signed = env.append(("ROOK_PRINCIPALS", "[${principals}]"))
	headers = people.map(|person| [("Authorization", "Bearer ${person.token}")])
	jo = headers.first() ?? []
	(winner, other) = Server.with!(
		binary,
		signed,
		|port| {
			home = Client.get!(port, "/")?
			Check.that!("the home page links the drill", home.status == 200 and home.body.contains(tool), home.body)?
			pair = Client.get!(port, "/tools/socket-set/compare/cordless-drill")?
			compared = Value.parses_with(pair.body, ["left", "slug"], "\"socket-set\"") and Value.parses_with(pair.body, ["right", "slug"], "\"cordless-drill\"")
			Check.that!("two tools compare", pair.status == 200 and compared, pair.body)?
			Check.that!("comparing with a missing tool is 404", Client.get!(port, "/tools/socket-set/compare/missing")?.status == 404, "")?
			Check.that!("comparing with an invalid slug is 400", Client.get!(port, "/tools/socket-set/compare/bad%20slug")?.status == 400, "")?
			Check.that!("a missing tool is 404", Client.get!(port, "/tools/missing")?.status == 404, "")?
			Check.that!("an invalid id is 400", Client.get!(port, "/tools/invalid%20id")?.status == 400, "")?
			Check.that!("borrowing a missing tool is 404", Client.status!(port, "POST", "/me/loans/missing", "", jo)? == 404, "")?
			challenge = Client.get!(port, "/me/loans")?
			Check.that!("loans without a token are a Bearer challenge", challenge.status == 401 and Client.header(challenge, "WWW-Authenticate") == Ok("Bearer realm=\"Tool Crib\""), Str.inspect(challenge))?
			Check.that!("a wrong token is 401", Client.status!(port, "POST", loan, "", [("Authorization", "Bearer wrong")])? == 401, "")?
			codes = Client.all!(port, headers.map(|given| { method: "POST", path: loan, body: "", headers: given }), 2)?.map(|reply| reply.status)
			Check.that!("of two concurrent borrows one wins", codes == [204, 409] or codes == [409, 204], Str.inspect(codes))?
			(won, lost) = if (codes == [204, 409]) (headers.get(0) ?? [], headers.get(1) ?? []) else (headers.get(1) ?? [], headers.get(0) ?? [])
			Check.that!("the other cannot return it", Client.status!(port, "DELETE", loan, "", lost)? == 404, "")?
			Ok((won, lost))
		},
	)?
	Server.with!(
		binary,
		signed,
		|port| {
			drill = Client.get!(port, tool)?
			Check.that!("after a restart the drill is on loan", drill.status == 200 and Value.parses_as(drill.body, "{\"slug\": \"cordless-drill\", \"label\": \"Cordless drill\", \"status\": \"on loan\"}"), drill.body)?
			mine = Client.request!(port, "GET", "/me/loans", "", winner)?
			private = (Client.header(mine, "Cache-Control") ?? "").contains("no-store")
			Check.that!("the winner's loans are private and list the drill", mine.status == 200 and private and Value.parses_as(mine.body, "[{\"tool\": \"cordless-drill\"}]"), Str.inspect(mine))?
			Check.that!("the other has none", Value.parses_as(Client.request!(port, "GET", "/me/loans", "", other)?.body, "[]"), "")?
			Check.that!("the winner returns the drill", Client.status!(port, "DELETE", loan, "", winner)? == 204, "")?
			Check.that!("only once", Client.status!(port, "DELETE", loan, "", winner)? == 404, "")?
			Check.that!("the drill is available again", Value.parses_with(Client.get!(port, tool)?.body, ["status"], "\"available\""), "")?
			Check.that!("and the other can borrow it", Client.status!(port, "POST", loan, "", other)? == 204, "")
		},
	)
}
