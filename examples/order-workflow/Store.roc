import jobs.Jobs
import pf.Sqlite
import rook.Instant
import sql.Migrate

Store :: [].{
	Submission : { trace : Str }

	Event : { stage : Str, attempt : I64, generation : I64, ts : I64 }

	Owned : { owner : Str, order : Str }

	migrations = [
		{
			version: 1.I64,
			statements: [
				"CREATE TABLE orders (id TEXT PRIMARY KEY, owner TEXT NOT NULL DEFAULT 'default')",
				"CREATE TABLE reservations (id TEXT PRIMARY KEY REFERENCES orders(id))",
				"CREATE TABLE confirmations (id TEXT PRIMARY KEY REFERENCES orders(id))",
				"CREATE TABLE job_events (id TEXT NOT NULL, generation INTEGER NOT NULL, stage TEXT NOT NULL, attempt INTEGER NOT NULL, ts INTEGER NOT NULL, PRIMARY KEY(id,generation,stage))",
			].concat(Jobs.schema),
		},
	]

	migrate! : Sqlite.Db => Try({}, [Failed])
	migrate! = |db| Migrate.apply!(db, migrations).map_err(|_| Failed)

	submit! : Sqlite.Db, Owned, Instant => Try(List(Submission), [Failed])
	submit! = |db, { owner, order: id }, now| {
		job = Jobs.Id.parse(id) ? |_| Failed
		tx = Sqlite.begin!(db, Immediate) ? |_| Failed
		tx.execute!({ query: "INSERT INTO orders(id,owner) VALUES(:id,:owner) ON CONFLICT DO NOTHING", params: { id, owner } }) ? |_| Failed
		_ = Jobs.enqueue!(tx, { id: job, stage: "reserve", input: "" }, now) ? |_| Failed
		tx.execute!({ query: "INSERT INTO job_events VALUES(:id,0,'submitted',0,:now) ON CONFLICT DO NOTHING", params: { id, now: now.to_unix_millis() } }) ? |_| Failed
		rows : List(Submission)
		rows = tx.query_many!({ query: "SELECT trace FROM rook_jobs JOIN orders USING(id) WHERE id=:id AND owner=:owner", params: { id, owner }, limits: Sqlite.default_query_limits }) ? |_| Failed
		tx.commit!() ? |_| Failed
		Ok(rows)
	}

	step : Jobs.Job, Jobs.Next, Instant -> Jobs.Step
	step = |job, next, now| {
		stage = match next {
			Continue(s) | SleepUntil(s, _) | SleepFor(s, _) | WaitFor({ then: s, .. }) => s.to_str()
			Retry(_) | DeferUntil(_) => job.stage.to_str()
			Complete => "complete"
			Fail(_) => "failed"
		}
		id = job.id.to_str()
		writes = match (job.stage.to_str(), stage) {
			("reserve", "confirm") => [Exec(|tx| tx.execute!({ query: "INSERT INTO reservations VALUES(:id)", params: { id } }))]
			("confirm", "complete") => [Exec(|tx| tx.execute!({ query: "INSERT INTO confirmations VALUES(:id)", params: { id } }))]
			_ => []
		}
		event = Exec(|tx| tx.execute!({ query: "INSERT INTO job_events VALUES(:id,:gen,:next,:attempt,:now)", params: { id, gen: job.generation, next: stage, attempt: job.attempt, now: now.to_unix_millis() } }))
		{ next, writes: writes.append(event) }
	}

	advance! : Sqlite.Db, Jobs.Lease, Jobs.Next, Instant => Try(Jobs.Outcome, Jobs.Error)
	advance! = |db, lease, next, now| Jobs.commit!(db, lease, step(lease.details(), next, now), now, Jobs.default_policy)

	visible! : Sqlite.Db, Owned => Try(Bool, [Failed])
	visible! = |db, { owner, order: id }| {
		rows : List({ id : Str })
		rows = Sqlite.query_many!({ db, query: "SELECT id FROM orders WHERE id=:id AND owner=:owner", params: { id, owner }, limits: Sqlite.default_query_limits }) ? |_| Failed
		Ok(!rows.is_empty())
	}

	events! : Sqlite.Db, Owned => Try(List(Event), [Failed])
	events! = |db, { owner, order: id }| Sqlite.query_many!({ db, query: "SELECT stage,attempt,generation,ts FROM job_events JOIN orders USING(id) WHERE id=:id AND owner=:owner ORDER BY generation", params: { id, owner }, limits: Sqlite.default_query_limits }).map_err(|_| Failed)

	event_after! : Sqlite.Db, Owned, I64 => Try(List(Event), [Failed])
	event_after! = |db, { owner, order: id }, after| Sqlite.query_many!({ db, query: "SELECT stage,attempt,generation,ts FROM job_events JOIN orders USING(id) WHERE id=:id AND owner=:owner AND generation>:after ORDER BY generation LIMIT 1", params: { id, owner, after }, limits: Sqlite.default_query_limits }).map_err(|_| Failed)
}
