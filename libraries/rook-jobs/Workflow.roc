import pf.Sqlite
import Jobs

## Typed stages over `Jobs`. A job at a stage that the code no longer knows fails.
Workflow :: [].{

	Step(stage) : { next : Jobs.Decision(stage), writes : List(Jobs.Write) }

	## A decision with no writes.
	decide : Jobs.Decision(stage) -> Step(stage)
	decide = |next| { next, writes: [] }

	## For a read that can safely be tried again. It leaves out SQLite's message, which
	## can contain application data.
	sqlite_read_failure : Sqlite.QueryError -> Step(stage)
	sqlite_read_failure = |problem| decide(
		match problem {
			PoolSaturated | ResourceSaturated => Retry("SQLite is busy")
			SqliteErr(Busy, _) | SqliteErr(Locked, _) => Retry("SQLite is busy")
			QueryTimedOut => Retry("SQLite read timed out")
			ParameterValueOutsideRecord => Fail("SQLite parameters must be a record")
			SqliteErr(code, _) => Fail("SQLite read failed: ${Str.inspect(code)}")
			NoRowsReturned => Fail("SQLite read returned no rows")
			_ => Fail("SQLite read failed: check the query, bindings and result type")
		},
	)

	## An effect such as a service call. A retried or reclaimed step may run it again.
	Effect(value, problem) : () => Try(value, problem)

	## Run the effect once per invocation. The app decides what each failure means,
	## ambiguous sends included.
	effect! : Effect(value, problem), (value -> Step(stage)), (problem -> Step(stage)) => Step(stage)
	effect! = |perform!, success, failure| match perform!() {
		Ok(value) => success(value)
		Err(problem) => failure(problem)
	}

	## How stages are stored: `encode` gives the name and `decode` reads it.
	Definition(stage) : {
		decode : Jobs.Stage -> Try(stage, [UnknownStage]),
		encode : stage -> Jobs.Stage,
	}

	new : Definition(stage), { id : Jobs.Id, stage : stage, input : Str } -> Jobs.New
	new = |flow, job| {
		encode = flow.encode
		{ id: job.id, stage: encode(job.stage), input: job.input }
	}

	## Whether `stage` belongs to `flow`, for an app with several workflows.
	knows : Definition(stage), Jobs.Stage -> Bool
	knows = |flow, stage| {
		decode = flow.decode
		decode(stage).is_ok()
	}

	run! : Definition(stage), Jobs.Job, (stage, Jobs.Job => Step(stage)) => Jobs.Step
	run! = |flow, job, step!| {
		decode = flow.decode
		encode = flow.encode
		phase = match decode(job.stage) {
			Ok(known) => known
			Err(UnknownStage) => return { next: Fail("unknown stage ${job.stage.to_str()}"), writes: [] }
		}
		result = step!(phase, job)
		next = match result.next {
			Continue(n) => Continue(encode(n))
			DeferUntil(at) => DeferUntil(at)
			SleepUntil(n, at) => SleepUntil(encode(n), at)
			SleepFor(n, wait) => SleepFor(encode(n), wait)
			WaitFor({ signal, then }) => WaitFor({ signal, then: encode(then) })
			Retry(error) => Retry(error)
			Complete => Complete
			Fail(error) => Fail(error)
		}
		{ next, writes: result.writes }
	}
}

expect {
	flow : Workflow.Definition([Review, Ship])
	flow = {
		decode: |s| match s {
			"review" => Ok(Review)
			"ship" => Ok(Ship)
			_ => Err(UnknownStage)
		},
		encode: |stage| match stage {
			Review => "review"
			Ship => "ship"
		},
	}
	Workflow.new(flow, { id: "order-1", stage: Ship, input: "{}" }) == { id: "order-1", stage: "ship", input: "{}" }
}

expect {
	result : Workflow.Step([Watch])
	result = Workflow.decide(WaitFor({ signal: "reviewed", then: Watch }))
	result.writes.is_empty() and result.next == WaitFor({ signal: "reviewed", then: Watch })
}
expect Jobs.describe(Retry("busy")) == "retry: busy"

expect {
	result : Workflow.Step([Read])
	result = Workflow.sqlite_read_failure(ParameterValueOutsideRecord)
	result.next == Fail("SQLite parameters must be a record") and result.writes.is_empty()
}

expect {
	result : Workflow.Step([Read])
	result = Workflow.sqlite_read_failure(SqliteErr(Locked, "sensitive detail"))
	result.next == Retry("SQLite is busy") and result.writes.is_empty()
}

expect {
	result : Workflow.Step([Read])
	result = Workflow.sqlite_read_failure(SqliteErr(Error, "sensitive detail"))
	result.next == Fail("SQLite read failed: Error")
}

expect {
	result : Workflow.Step([Read])
	result = Workflow.sqlite_read_failure(QueryTimedOut)
	result.next == Retry("SQLite read timed out")
}
