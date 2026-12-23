import pf.Background
import pf.Random
import pf.Sqlite
import pf.UnixTime
import rook.Codec
import rook.Duration
import rook.Instant
import sql.SQLite
import plan.JobPlan
import tables.JobTables
import Queue

## Run durable jobs in SQLite. Each job keeps a stable ID and input as it
## moves from `Pending` to `Running`, then to another stage, a wait for a
## signal, or a terminal state (`Complete`, `Failed` or `Cancelled`).
##
## Workers commit the next step and its SQL writes atomically. An expired
## lease lets another worker repeat the step, so make external effects
## idempotent. A stale commit returns `LostLease` without applying writes.
Jobs :: [].{

	## The tables jobs keep, for your migrations. A tool without the web platform
	## imports `JobTables` from `rook-jobs/tables` instead.
	schema : List(Str)
	schema = JobTables.schema

	Id : JobPlan.Id

	Stage : JobPlan.Stage

	Signal : JobPlan.Signal

	Job : JobPlan.Job

	State : JobPlan.State

	Waiting : JobPlan.Waiting

	## A job as an operator sees it. `error` stays until a later step succeeds.
	Info : {
		id : Id,
		trace : Str,
		stage : Stage,
		input : Str,
		state : State,
		attempt : I64,
		available : Instant,
		waiting : Waiting,
		error : [None, Some(Str)],
		created : Instant,
		updated : Instant,
	}

	New : JobPlan.New

	Decision(stage) : JobPlan.Decision(stage)

	Next : JobPlan.Next

	## What commits in the step's transaction:
	##
	## - `Sql(query)`: trusted SQL that binds nothing.
	## - `Exec(write!)`: a function that writes with its own named parameters:
	##   `Exec(|tx| tx.execute!({ query: "UPDATE runs ... WHERE id=:id", params: { id }
	##   }))`.
	## - `Enqueue(job)`: adds a job.
	Write : [Sql(Str), Exec(Sqlite.Transaction => Try({}, Sqlite.QueryError)), Enqueue(New)]

	Step : { next : Next, writes : List(Write) }

	Policy : JobPlan.Policy

	default_policy : Policy
	default_policy = JobPlan.default_policy

	## `LostLease` means the lease ran out and another worker may hold the job, so
	## nothing was written.
	Outcome : [Committed, LostLease]

	## `Invalid`: a job or lease that breaks the rules, such as an input over the limit.
	## `Busy`: the database is locked; try again.
	Error : [Invalid, Busy, Storage(Str)]

	## A claimed job. Only `claim!` makes one.
	Lease :: { job : Job }.{
		details : Lease -> Job
		details = |lease| lease.job
	}

	## The time now in whole milliseconds, as jobs store it, so a time read back equals
	## the time written.
	now! : () => Instant
	now! = || {
		exact = Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch())
		Instant.from_unix_millis(exact.to_unix_millis())
	}

	## A decision for a step log. The caller controls redaction.
	describe : Next -> Str
	describe = JobPlan.describe

	## Ask the web host to run the jobs route now. Call it after `enqueue!` commits;
	## `add!`, `signal!` and `retry!` do it for you.
	wake! : () => {}
	wake! = || Background.wake!()

	## Add a job inside your own transaction. An id that exists is left as it is, until
	## that job is pruned.
	enqueue! : Sqlite.Transaction, New, Instant => Try([Added, Exists], Error)
	enqueue! = |tx, job, now| {
		if !JobPlan.valid_new(job) {
			return Err(Invalid)
		}
		trace = Codec.hex_encode(Random.bytes!(16) ? |_| Storage("no random bytes for the trace id"))
		query =
			\\INSERT INTO rook_jobs(id,trace,stage,input,available,created,updated)
			\\VALUES(:id,:trace,:stage,:input,:now,:now,:now)
			\\ON CONFLICT DO NOTHING
			\\RETURNING id
		params = {
			id: job.id.to_str(),
			trace,
			stage: job.stage.to_str(),
			input: job.input,
			now: now.to_unix_millis(),
		}
		added = Queue.returned_id!(SQLite.within(tx), query, params) ? sqlite_error
		Ok(if (added) Added else Exists)
	}

	## Commit application writes and job changes together with `enqueue!`, `signal_in!`
	## or `nudge_in!`, then wake the host once. Keep network calls outside.
	transaction! : Sqlite.Db, (Sqlite.Transaction => Try(value, Error)) => Try(value, Error)
	transaction! = |db, change!| {
		value = SQLite.transaction_with!(db, sqlite_error, change!)?
		wake!()
		Ok(value)
	}

	## Add a job in a transaction of its own, then wake the host.
	add! : Sqlite.Db, New => Try([Added, Exists], Error)
	add! = |db, job| Jobs.transaction!(db, |tx| enqueue!(tx, job, now!()))

	## Record a durable signal. It can come before the wait, and repeats are harmless.
	## `Missing` means the job does not exist.
	signal! : Sqlite.Db, { job : Id, signal : Signal } => Try([Sent, Missing], Error)
	signal! = |db, event| Jobs.transaction!(db, |tx| Jobs.signal_in!(tx, event))

	## Record a signal in the caller's transaction without waking the host.
	signal_in! : Sqlite.Transaction, { job : Id, signal : Signal } => Try([Sent, Missing], Error)
	signal_in! = |tx, { job: job_id, signal }| {
		job = job_id.to_str()
		name = JobPlan.wait_key(For(signal))
		found = Queue.returned_id!(SQLite.within(tx), "SELECT id FROM rook_jobs WHERE id=:id", { id: job }) ? sqlite_error
		if !found {
			return Ok(Missing)
		}
		record = "INSERT INTO rook_signals(job,name) VALUES(:id,:name) ON CONFLICT DO NOTHING"
		tx.execute!({ query: record, params: { id: job, name } }) ? sqlite_error
		release = "UPDATE rook_jobs SET wait_key='',updated=:now WHERE id=:id AND wait_key=:name"
		tx.execute!({ query: release, params: { id: job, name, now: now!().to_unix_millis() } }) ? sqlite_error
		Ok(Sent)
	}

	## `nudge!` inside the caller's transaction.
	nudge_in! : Sqlite.Transaction, Id => Try([Nudged, Unchanged], Error)
	nudge_in! = |tx, job_id| {
		changed = update_job!(SQLite.within(tx), job_id, nudge_sql)?
		Ok(if (changed) Nudged else Unchanged)
	}

	## Make a sleeping job due now, for example when a webhook says that what it polls
	## for has changed. Jobs in any other state are left alone.
	nudge! : Sqlite.Db, Id => Try([Nudged, Unchanged], Error)
	nudge! = |db, job_id| {
		changed = update_job!(SQLite.pool(db), job_id, nudge_sql)?
		if changed {
			wake!()
		}
		Ok(if (changed) Nudged else Unchanged)
	}

	## Lease the job that has been due longest. A running job whose lease ran out is due
	## again, with one more attempt counted. A job whose stored stage is not a valid
	## `Stage` fails, and the next one is claimed.
	claim! : Sqlite.Db, Instant, Duration => Try([Claimed(Lease), Idle], Error)
	claim! = |db, now, lease| {
		if !lease.is_positive() {
			return Err(Invalid)
		}
		at = now.to_unix_millis()
		result = SQLite.transaction!(
			db,
			|tx| {
				until = now.plus(lease).to_unix_millis()
				picked : [Some(StoredJob), None]
				picked = SQLite.query(Queue.claim).optional!(SQLite.within(tx), { now: at, until })?
				match picked {
					None => Ok(Idle)
					Some(row) => match stored_job(row) {
						Ok(job) => Ok(Claimed(Lease.{ job }))
						Err(error) => {
							tx.execute!({ query: fail_invalid_sql, params: { id: row.id, error, now: at } })?
							Ok(Skipped)
						}
					}
				}
			},
		) ? sqlite_error
		match result {
			Skipped => claim!(db, now, lease)
			Claimed(held) => Ok(Claimed(held))
			Idle => Ok(Idle)
		}
	}

	## Record a step's decision and run its writes in one transaction, if the lease
	## still holds at `now`.
	commit! : Sqlite.Db, Lease, Step, Instant, Policy => Try(Outcome, Error)
	commit! = |db, lease, step, now, policy| {
		job = lease.details()
		transition = JobPlan.target(job, step.next, now, policy)
		result = SQLite.transaction_with!(
			db,
			sqlite_error,
			|tx| {
				query =
					\\UPDATE rook_jobs
					\\SET state=:state,stage=:stage,available=:available,
					\\    wait_key=CASE
					\\      WHEN :wait='' OR EXISTS(
					\\        SELECT 1 FROM rook_signals WHERE job=:id AND name=:wait
					\\      ) THEN ''
					\\      ELSE :wait
					\\    END,
					\\    attempt=:attempt,error=:error,generation=generation+1,updated=:now
					\\WHERE id=:id AND generation=:generation AND state='running' AND available>:now
					\\RETURNING id
				changed = Queue.returned_id!(
					SQLite.within(tx),
					query,
					{
						state: state_name(transition.state),
						stage: transition.stage.to_str(),
						available: transition.available.to_unix_millis(),
						wait: JobPlan.wait_key(transition.waiting),
						attempt: transition.attempt,
						error: error_text(transition.error),
						now: now.to_unix_millis(),
						id: job.id.to_str(),
						generation: job.generation,
					},
				) ? sqlite_error
				if !changed {
					return Err(LostLease)
				}
				for write in step.writes {
					match write {
						Sql(statement) => tx.execute!({ query: statement, params: {} }) ? sqlite_error
						Exec(write!) => write!(tx) ? sqlite_error
						Enqueue(child) => {
							_ = enqueue!(tx, child, now)?
						}
					}
				}
				Ok(Committed)
			},
		)
		match result {
			Err(LostLease) => Ok(LostLease)
			Err(Invalid) => Err(Invalid)
			Err(Busy) => Err(Busy)
			Err(Storage(message)) => Err(Storage(message))
			Ok(Committed) => Ok(Committed)
		}
	}

	find! : Sqlite.Db, Id => Try([Found(Info), Missing], Error)
	find! = |db, id| {
		query = "SELECT ${columns} FROM rook_jobs WHERE id=:id"
		found : [Some(Row), None]
		found = SQLite.query(query).optional!(SQLite.pool(db), { id: id.to_str() }) ? sqlite_error
		match found {
			Some(row) => Ok(Found(info(row)?))
			None => Ok(Missing)
		}
	}

	## The most recently changed jobs.
	list! : Sqlite.Db, [All, Only(State)], U64 => Try(List(Info), Error)
	list! = |db, which, limit| {
		limits = { ..Sqlite.default_query_limits, max_rows: limit }
		count = limit.to_i64_wrap()
		newest = "ORDER BY updated DESC,id LIMIT :limit"
		rows : List(Row)
		rows = match which {
			All => {
				query = "SELECT ${columns} FROM rook_jobs ${newest}"
				Sqlite.query_many!({ db, query, params: { limit: count }, limits }) ? sqlite_error
			}
			Only(state) => {
				query = "SELECT ${columns} FROM rook_jobs WHERE state=:state ${newest}"
				params = { state: state_name(state), limit: count }
				Sqlite.query_many!({ db, query, params, limits }) ? sqlite_error
			}
		}
		rows.map_try(info)
	}

	counts! : Sqlite.Db => Try(List(Count), Error)
	counts! = |db| {
		query = "SELECT state,stage,COUNT(*) AS total FROM rook_jobs GROUP BY state,stage ORDER BY state,stage"
		rows : List({ state : Str, stage : Str, total : I64 })
		rows = Sqlite.query_many!({ db, query, params: {}, limits: Sqlite.default_query_limits }) ? sqlite_error
		rows.map_try(|row| Ok({ state: parse_state(row.state)?, stage: parse_stage(row.stage)?, total: row.total }))
	}

	Count : { state : State, stage : Stage, total : I64 }

	Dashboard : { counts : List(Count), failed : List(Info), active : List(Info) }

	## The operator view. Each state is limited separately, so a backlog cannot hide
	## running jobs. The reads are separate and can see different updates.
	dashboard! : Sqlite.Db, U64 => Try(Dashboard, Error)
	dashboard! = |db, per_state| {
		counts = Jobs.counts!(db)?
		failed = Jobs.list!(db, Only(Failed), per_state)?
		running = Jobs.list!(db, Only(Running), per_state)?
		pending = Jobs.list!(db, Only(Pending), per_state)?
		Ok({ counts, failed, active: running.concat(pending) })
	}

	## Run a failed or cancelled job again from the stage it stopped at. False when
	## there is no such job.
	retry! : Sqlite.Db, Id => Try(Bool, Error)
	retry! = |db, id| {
		changed = update_job!(SQLite.pool(db), id, retry_sql)?
		if changed {
			wake!()
		}
		Ok(changed)
	}

	## Stop a job that has not completed. A running step loses its lease, so its commit
	## changes nothing.
	cancel! : Sqlite.Db, Id => Try(Bool, Error)
	cancel! = |db, id| update_job!(SQLite.pool(db), id, cancel_sql)

	## Delete up to 1000 complete or cancelled jobs last changed before `before`, with
	## their signals, and return how many. Failed jobs stay.
	prune! : Sqlite.Db, Instant => Try(U64, Error)
	prune! = |db, cutoff| {
		before = cutoff.to_unix_millis()
		picked =
			\\SELECT id FROM rook_jobs
			\\WHERE state IN ('complete','cancelled') AND updated<:before
			\\ORDER BY updated LIMIT 1000
		SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: "DELETE FROM rook_signals WHERE job IN (${picked})", params: { before } })?
				query =
					\\DELETE FROM rook_jobs WHERE id IN (${picked})
					\\RETURNING id
				rows : List(Str)
				rows = SQLite.query(query).all!(SQLite.within(tx), { before: before })?
				Ok(rows.len())
			},
		).map_err(sqlite_error)
	}

	## The wait before try `attempt + 1` of a stage.
	backoff : Policy, I64 -> Duration
	backoff = JobPlan.backoff

	state_name : State -> Str
	state_name = JobPlan.state_name

	sqlite_error : Sqlite.QueryError -> Error
	sqlite_error = |e| match e {
		PoolSaturated | ResourceSaturated | SqliteErr(Busy, _) | SqliteErr(Locked, _) => Busy
		SqliteErr(_, message) => Storage(message)
		other => Storage(Str.inspect(other))
	}
}

nudge_sql =
	\\UPDATE rook_jobs SET available=:now,updated=:now
	\\WHERE id=:id AND state='pending' AND wait_key='' AND available>:now
	\\RETURNING id

retry_sql =
	\\UPDATE rook_jobs
	\\SET state='pending',attempt=0,wait_key='',available=:now,generation=generation+1,updated=:now
	\\WHERE id=:id AND state IN ('failed','cancelled')
	\\RETURNING id

cancel_sql =
	\\UPDATE rook_jobs SET state='cancelled',generation=generation+1,updated=:now
	\\WHERE id=:id AND state IN ('pending','running','failed')
	\\RETURNING id

fail_invalid_sql =
	\\UPDATE rook_jobs
	\\SET state='failed',stage='invalid',error=:error,generation=generation+1,updated=:now
	\\WHERE id=:id

## True when `query` changed the job.
update_job! : SQLite.Connection, Jobs.Id, Str => Try(Bool, Jobs.Error)
update_job! = |connection, id, query| {
	params = { id: id.to_str(), now: Jobs.now!().to_unix_millis() }
	Queue.returned_id!(connection, query, params).map_err(Jobs.sqlite_error)
}

columns = "id,trace,stage,input,state,attempt,available,wait_key,error,created,updated"

Row : {
	id : Str,
	trace : Str,
	stage : Str,
	input : Str,
	state : Str,
	attempt : I64,
	available : I64,
	wait_key : Str,
	error : Str,
	created : I64,
	updated : I64,
}

StoredJob : { id : Str, trace : Str, stage : Str, input : Str, attempt : I64, generation : I64 }

stored_job : StoredJob -> Try(Jobs.Job, Str)
stored_job = |row| {
	match (Jobs.Id.parse(row.id), Jobs.Stage.parse(row.stage)) {
		(Ok(id), Ok(stage)) => {
			Ok({ id, trace: row.trace, stage, input: row.input, attempt: row.attempt, generation: row.generation })
		}
		(Err(InvalidId), _) => Err("the stored id is not 1 to 256 bytes")
		(_, Err(InvalidStage)) => Err("the stored stage ${Str.inspect(row.stage)} is not 1 to 128 bytes")
	}
}

parse_stage : Str -> Try(Jobs.Stage, Jobs.Error)
parse_stage = |text| {
	message = "the stored job stage ${Str.inspect(text)} is not 1 to 128 bytes"
	Jobs.Stage.parse(text).map_err(|_| Storage(message))
}

info : Row -> Try(Jobs.Info, Jobs.Error)
info = |row| Ok({
	id: Jobs.Id.parse(row.id).map_err(|_| Storage("a stored job id is not 1 to 256 bytes"))?,
	trace: row.trace,
	stage: parse_stage(row.stage)?,
	input: row.input,
	state: parse_state(row.state)?,
	attempt: row.attempt,
	available: Instant.from_unix_millis(row.available),
	waiting: JobPlan.parse_wait_key(row.wait_key) ? |_| Storage("unknown job wait ${row.wait_key}"),
	error: if (row.error.is_empty()) None else Some(row.error),
	created: Instant.from_unix_millis(row.created),
	updated: Instant.from_unix_millis(row.updated),
})

## The error column keeps `""` for no error.
error_text : [None, Some(Str)] -> Str
error_text = |error| match error {
	None => ""
	Some(text) => text
}

parse_state : Str -> Try(Jobs.State, Jobs.Error)
parse_state = |name| JobPlan.parse_state(name).map_err(|_| Storage("unknown job state ${name}"))

expect [Pending, Running, Complete, Failed, Cancelled].all(|state| parse_state(Jobs.state_name(state)) == Ok(state))
expect parse_state("Failed").is_err()

expect stored_job({ id: "a", trace: "t", stage: "fetch", input: "", attempt: 1, generation: 1 }).map_ok(|job| job.stage) == Ok("fetch")
expect stored_job({ id: "a", trace: "t", stage: "", input: "", attempt: 1, generation: 1 }) == Err("the stored stage \"\" is not 1 to 128 bytes")
expect stored_job({ id: "a", trace: "t", stage: Str.repeat("s", 129), input: "", attempt: 1, generation: 1 }).is_err()
expect parse_stage("fetch") == Ok("fetch")
expect parse_stage("") == Err(Storage("the stored job stage \"\" is not 1 to 128 bytes"))
