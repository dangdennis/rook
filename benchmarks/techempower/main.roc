app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Random
import host.Local
import host.Serve
import rook.App
import rook.Decimal
import rook.Duration
import rook.Html
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import sql.Postgres

Context : Serve.Running(Postgres)

program = Serve.program({
	app_name: "rook-tfb",
	web: || web,
	init!: || Postgres.open(Duration.seconds(5)).map_err(|_| Fail("Invalid database deadline")),
	config!: Local.config!,
})

web = App.new([
	Route.get("/plaintext").handle(|_| Ok(Res.text("Hello, World!"))),
	Route.get("/json").handle(|_| Ok(Res.json({ message: "Hello, World!" }))),
	Route.get("/db").handle(
		|input| {
			row = world!(input.context)?
			Ok(Res.json(row))
		},
	),
	Route.get("/queries").handle(
		|input| {
			var $rows = []
			for _ in List.repeat(0, count(input.request)) {
				row = world!(input.context)?
				$rows = $rows.append(row)
			}
			Ok(Res.json($rows))
		},
	),
	Route.get("/updates").handle(
		|input| {
			var $rows = []
			for _ in List.repeat(0, count(input.request)) {
				row = world!(input.context)?
				$rows = $rows.append({ id: row.id, randomNumber: random_id!()?.to_i64_wrap() })
			}
			save!(input.context, $rows)?
			Ok(Res.json($rows))
		},
	),
	Route.get("/fortunes").handle(
		|input| {
			stored = fortunes!(input.context)?
			Ok(Html.document_response(fortunes_page(stored)))
		},
	),
]).with_layer(Middleware.after(|_, res| res.set_header("Server", "Rook")))

World : { id : I64, randomNumber : I64 }

# Reject the incomplete tail of the U16 range for a uniform distribution.
random_id! : () => Try(U64, [NoEntropy])
random_id! = || {
	bytes = Random.bytes!(2) ? |_| NoEntropy
	match bytes {
		[hi, lo] => {
			n = hi.to_u64() * 256 + lo.to_u64()
			if (n < 60000) Ok(n % 10000 + 1) else random_id!()
		}
		_ => Err(NoEntropy)
	}
}

world! : Postgres => Try(World, [NoEntropy, ReadFailed])
world! = |db| {
	id = random_id!()?.to_str()
	rows : List(World)
	rows = match db.query!("SELECT id, randomnumber AS \"randomNumber\" FROM world WHERE id = ${id}::integer") {
		Ok(found) => found
		Err(err) => {
			reason = match err {
				Database(_) => "Database"
				other => Str.inspect(other)
			}
			Serve.log!("tfb: ${reason}")
			return Err(ReadFailed)
		}
	}
	match rows {
		[row] => Ok(row)
		_ => Err(ReadFailed)
	}
}

# One statement updates every row, so the batch commits or fails together.
# Locking the rows in id order keeps concurrent batches from deadlocking.
save! : Postgres, List(World) => Try({}, [SaveFailed])
save! = |db, rows| {
	batch = Json.to_str(rows)
	saved : List({})
	saved = db.query!(
		"WITH wanted AS (SELECT DISTINCT ON (id) id, \"randomNumber\" FROM json_to_recordset(${batch}::json) AS r(id integer, \"randomNumber\" integer)), locked AS (SELECT world.id FROM world JOIN wanted USING (id) ORDER BY world.id FOR UPDATE OF world) UPDATE world SET randomnumber = wanted.\"randomNumber\" FROM wanted JOIN locked USING (id) WHERE world.id = wanted.id",
	) ? |err| {
		Serve.log!("tfb: ${Str.inspect(err)}")
		SaveFailed
	}
	_ = saved
	Ok({})
}

Fortune : { id : I64, message : Str }

fortunes! : Postgres => Try(List(Fortune), [ReadFailed])
fortunes! = |db| {
	found : List(Fortune)
	found = db.query!("SELECT id, message FROM fortune") ? |err| {
		Serve.log!("tfb: ${Str.inspect(err)}")
		ReadFailed
	}
	Ok(found)
}

fortunes_page : List(Fortune) -> Html.Document
fortunes_page = |stored| {
	rows = stored.append({ id: 0, message: "Additional fortune added at request time." }).sort_with(|a, b| byte_order(a.message.to_utf8(), b.message.to_utf8()))
	header = Html.tr([], [Html.th([], [Html.text("id")]), Html.th([], [Html.text("message")])])
	cells = rows.map(|fortune| Html.tr([], [Html.td([], [Html.text(fortune.id.to_str())]), Html.td([], [Html.text(fortune.message)])]))
	Html.page({ title: "Fortunes", head: [], body: [Html.table([], [header].concat(cells))] })
}

# The order TechEmpower asks for: by message, byte by byte.
byte_order : List(U8), List(U8) -> [Before, Same, After]
byte_order = |left, right| {
	var $at = 0.U64
	while $at < left.len() and $at < right.len() {
		a = left.get($at) ?? 0
		b = right.get($at) ?? 0
		if a < b {
			return Before
		}
		if a > b {
			return After
		}
		$at = $at + 1
	}
	if (left.len() < right.len()) Before else if (left.len() > right.len()) After else Same
}

expect byte_order([1, 2], [1, 3]) == Before
expect byte_order([1, 2], [1]) == After
expect byte_order([1, 2], [1, 2]) == Same

count : Req -> U64
count = |req| {
	raw = req.query("queries") ?? ""
	match Decimal.u64(raw) {
		Ok(n) => n.max(1).min(500)
		Err(OutOfRange) => 500
		Err(InvalidDecimal) => 1
	}
}

expect count(Req.get("/queries")) == 1
expect count(Req.get("/queries?queries=0")) == 1
expect count(Req.get("/queries?queries=abc")) == 1
expect count(Req.get("/queries?queries=20")) == 20
expect count(Req.get("/queries?queries=501")) == 500
