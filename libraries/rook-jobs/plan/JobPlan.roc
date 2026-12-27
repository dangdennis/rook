import rook.Duration
import rook.Instant

## The rules of rook-jobs without a database or a platform. `Jobs` names these types as
## `Jobs.Id`, `Jobs.Stage` and so on, and stores what `target` returns.
JobPlan :: [].{

	## A job's id, unique in the database, such as `order/42/ship`: 1 to 256 bytes.
	## Literals are checked at compile time; use `parse` for run-time text.
	Id :: Str.{
		from_quote : Str -> Try(Id, [BadQuotedBytes(Str)])
		from_quote = |text| {
			if (valid_id(text)) Ok(Id.(text)) else Err(BadQuotedBytes("a job id has 1 to 256 bytes"))
		}

		parse : Str -> Try(Id, [InvalidId])
		parse = |text| if (valid_id(text)) Ok(Id.(text)) else Err(InvalidId)

		to_str : Id -> Str
		to_str = |Id.(text)| text

		is_eq : Id, Id -> Bool
		is_eq = |Id.(a), Id.(b)| a == b

		to_inspect : Id -> Str
		to_inspect = |Id.(text)| "Jobs.Id(${text})"
	}

	## The name of a stage: 1 to 128 bytes. Literals are checked at compile time; use
	## `parse` for run-time text.
	Stage :: Str.{
		from_quote : Str -> Try(Stage, [BadQuotedBytes(Str)])
		from_quote = |text| {
			if (valid_name(text)) Ok(Stage.(text)) else Err(BadQuotedBytes("a stage has 1 to 128 bytes"))
		}

		parse : Str -> Try(Stage, [InvalidStage])
		parse = |text| if (valid_name(text)) Ok(Stage.(text)) else Err(InvalidStage)

		to_str : Stage -> Str
		to_str = |Stage.(text)| text

		is_eq : Stage, Stage -> Bool
		is_eq = |Stage.(a), Stage.(b)| a == b
	}

	## The name of a signal that a job waits for: 1 to 128 bytes. Literals are checked
	## at compile time; use `parse` for run-time text.
	Signal :: Str.{
		from_quote : Str -> Try(Signal, [BadQuotedBytes(Str)])
		from_quote = |text| {
			if (valid_name(text)) Ok(Signal.(text)) else Err(BadQuotedBytes("a signal has 1 to 128 bytes"))
		}

		parse : Str -> Try(Signal, [InvalidSignal])
		parse = |text| if (valid_name(text)) Ok(Signal.(text)) else Err(InvalidSignal)

		to_str : Signal -> Str
		to_str = |Signal.(text)| text

		is_eq : Signal, Signal -> Bool
		is_eq = |Signal.(a), Signal.(b)| a == b
	}

	## What a step sees. Match the stage with string patterns: `match job.stage {
	## "fetch" => ... }`.
	Job : { id : Id, trace : Str, stage : Stage, input : Str, attempt : I64, generation : I64 }

	State : [Pending, Running, Complete, Failed, Cancelled]

	New : { id : Id, stage : Stage, input : Str }

	## What happens after a step:
	##
	## - `Continue(stage)`: run `stage` now.
	## - `DeferUntil(at)`: no work was attempted. Reclaim this stage at `at` with the
	##   same attempt number.
	## - `SleepUntil(stage, at)`, `SleepFor(stage, wait)`: run `stage` later.
	## - `WaitFor({ signal, then })`: run stage `then` once `signal!` has sent `signal`,
	##   which may already have happened.
	## - `Retry(error)`: run this stage again after a backoff, and fail with `error`
	##   once the policy's attempts are used up.
	## - `Complete`, `Fail(error)`: finish.
	Decision(stage) : [
		Continue(stage),
		DeferUntil(Instant),
		SleepUntil(stage, Instant),
		SleepFor(stage, Duration),
		WaitFor({ signal : Signal, then : stage }),
		Retry(Str),
		Complete,
		Fail(Str),
	]

	## A decision with stages by name, as `Jobs` stores them.
	Next : Decision(Stage)

	## How many times a stage runs before its job fails, and the wait between tries,
	## doubling from `backoff` up to `max_backoff`.
	Policy :: { attempts : I64, initial : Duration, cap : Duration }.{
		new : { max_attempts : I64, backoff : Duration, max_backoff : Duration } -> Try(Policy, Str)
		new = |settings| {
			if settings.max_attempts < 1 {
				return Err("retry.max_attempts must be at least 1, not ${settings.max_attempts.to_str()}")
			}
			if settings.backoff < Duration.zero {
				return Err("retry.backoff must not be negative")
			}
			if settings.max_backoff < settings.backoff {
				return Err("retry.max_backoff must not be shorter than retry.backoff")
			}
			Ok(
				Policy.{
					attempts: settings.max_attempts,
					initial: settings.backoff,
					cap: settings.max_backoff,
				},
			)
		}

		max_attempts : Policy -> I64
		max_attempts = |policy| policy.attempts
	}

	## Five tries, waiting one second at first and up to an hour.
	default_policy : Policy
	default_policy =
		match Policy.new({ max_attempts: 5, backoff: Duration.seconds(1), max_backoff: Duration.hours(1) }) {
			Ok(policy) => policy
			# These constants pass every check of `Policy.new`.
			Err(_) => crash "invalid default retry policy"
		}

	## A decision for a step log. The caller controls redaction.
	describe : Next -> Str
	describe = |decision| match decision {
		Continue(stage) => "continue ${stage.to_str()}"
		DeferUntil(_) => "defer"
		SleepUntil(stage, _) => "sleep, then ${stage.to_str()}"
		SleepFor(stage, pause) => "sleep ${pause.to_millis().to_str()} ms, then ${stage.to_str()}"
		WaitFor({ signal, then }) => "wait for ${signal.to_str()}, then ${then.to_str()}"
		Retry(reason) => "retry: ${reason}"
		Complete => "complete"
		Fail(reason) => "fail: ${reason}"
	}

	## The wait before try `attempt + 1` of a stage.
	backoff : Policy, I64 -> Duration
	backoff = |policy, attempt| {
		var $delay = policy.initial
		if $delay == Duration.zero {
			return Duration.zero
		}
		var $tries = 1.I64
		while $tries < attempt and $delay < policy.cap {
			if $delay.to_millis() > policy.cap.to_millis() // 2 {
				return policy.cap
			}
			$delay = $delay.times(2)
			$tries = $tries + 1
		}
		$delay
	}

	state_name : State -> Str
	state_name = |state| match state {
		Pending => "pending"
		Running => "running"
		Complete => "complete"
		Failed => "failed"
		Cancelled => "cancelled"
	}

	parse_state : Str -> Try(State, [UnknownState])
	parse_state = |name| match name {
		"pending" => Ok(Pending)
		"running" => Ok(Running)
		"complete" => Ok(Complete)
		"failed" => Ok(Failed)
		"cancelled" => Ok(Cancelled)
		_ => Err(UnknownState)
	}

	Waiting : [Ready, For(Signal)]

	## What a job becomes after a step. `attempt` is the count to store.
	Target : {
		state : State,
		stage : Stage,
		available : Instant,
		waiting : Waiting,
		attempt : I64,
		error : [None, Some(Str)],
	}

	## The database keeps `""` for `Ready`, or `sig/NAME`.
	wait_key : Waiting -> Str
	wait_key = |waiting| match waiting {
		Ready => ""
		For(signal) => "sig/".concat(signal.to_str())
	}

	parse_wait_key : Str -> Try(Waiting, [UnknownWait])
	parse_wait_key = |key| {
		if key.is_empty() {
			return Ok(Ready)
		}
		if !key.starts_with("sig/") {
			return Err(UnknownWait)
		}
		signal = Signal.parse(key.drop_prefix("sig/")) ? |_| UnknownWait
		Ok(For(signal))
	}

	## The job's next state for a step's decision at `now`.
	target : Job, Next, Instant, Policy -> Target
	target = |job, next, now, policy| {
		# A step that succeeded clears the retries.
		done = { state: Pending, stage: job.stage, available: now, waiting: Ready, attempt: 0, error: None }
		match next {
			Continue(stage) => { ..done, stage }
			DeferUntil(at) => { ..done, available: at, attempt: job.attempt - 1 }
			SleepUntil(stage, at) => { ..done, stage, available: at }
			SleepFor(stage, wait) => { ..done, stage, available: now.plus(wait) }
			WaitFor({ signal, then }) => { ..done, stage: then, waiting: For(signal) }
			Retry(error) =>
				if job.attempt >= policy.max_attempts() {
					{ ..done, state: Failed, attempt: job.attempt, error: Some(error) }
				} else {
					retry_at = now.plus(backoff(policy, job.attempt))
					{ ..done, available: retry_at, attempt: job.attempt, error: Some(error) }
				}
			Complete => { ..done, state: Complete }
			Fail(error) => { ..done, state: Failed, attempt: job.attempt, error: Some(error) }
		}
	}

	valid_new : New -> Bool
	valid_new = |job| job.input.count_utf8_bytes() <= 65_536
}

valid_id : Str -> Bool
valid_id = |text| !text.is_empty() and text.count_utf8_bytes() <= 256

valid_name : Str -> Bool
valid_name = |text| !text.is_empty() and text.count_utf8_bytes() <= 128

at_ms : I64 -> Instant
at_ms = |ms| Instant.from_unix_millis(ms)

expect JobPlan.backoff(JobPlan.default_policy, 1) == Duration.seconds(1)
expect JobPlan.backoff(JobPlan.default_policy, 3) == Duration.seconds(4)
expect JobPlan.Policy.new({ max_attempts: 0, backoff: Duration.zero, max_backoff: Duration.zero }).is_err()
expect JobPlan.Policy.new({ max_attempts: 1, backoff: Duration.millis(-1), max_backoff: Duration.zero }).is_err()
expect JobPlan.Policy.new({ max_attempts: 1, backoff: Duration.seconds(1), max_backoff: Duration.zero }).is_err()

expect {
	policy = JobPlan.Policy.new({ max_attempts: 50, backoff: Duration.seconds(1), max_backoff: Duration.seconds(5) }) ?? crash "valid policy"
	JobPlan.backoff(policy, 40) == Duration.seconds(5)
}

expect {
	cap = Duration.millis(9_223_372_036_854_775_807)
	policy = JobPlan.Policy.new({ max_attempts: 100, backoff: Duration.millis(1), max_backoff: cap }) ?? crash "valid policy"
	immediate = JobPlan.Policy.new({ max_attempts: 100, backoff: Duration.zero, max_backoff: cap }) ?? crash "valid policy"
	JobPlan.backoff(policy, 64) == cap and JobPlan.backoff(immediate, 9_223_372_036_854_775_807) == Duration.zero
}

expect {
	job = { id: "a", trace: "t", stage: "fetch", input: "", attempt: 2, generation: 4 }
	policy = JobPlan.Policy.new({ max_attempts: 2, backoff: Duration.millis(10), max_backoff: Duration.millis(100) }) ?? crash "valid policy"
	retried = JobPlan.target({ ..job, attempt: 1 }, Retry("timeout"), at_ms(100), policy)
	gave_up = JobPlan.target(job, Retry("timeout"), at_ms(100), policy)
	retried == { state: Pending, stage: "fetch", available: at_ms(110), waiting: Ready, attempt: 1, error: Some("timeout") } and gave_up.state == Failed and gave_up.error == Some("timeout")
}

expect JobPlan.target({ id: "a", trace: "t", stage: "fetch", input: "", attempt: 2, generation: 4 }, Fail("gone"), at_ms(5), JobPlan.default_policy) == { state: Failed, stage: "fetch", available: at_ms(5), waiting: Ready, attempt: 2, error: Some("gone") }
expect JobPlan.target({ id: "a", trace: "t", stage: "fetch", input: "", attempt: 3, generation: 4 }, WaitFor({ signal: "paid", then: "ship" }), at_ms(5), JobPlan.default_policy) == { state: Pending, stage: "ship", available: at_ms(5), waiting: For("paid"), attempt: 0, error: None }

expect {
	job = { id: "a", trace: "t", stage: "poll", input: "", attempt: 1, generation: 1 }
	later = JobPlan.target(job, SleepFor("poll", Duration.minutes(5)), at_ms(1_000), JobPlan.default_policy)
	exact = JobPlan.target(job, SleepUntil("poll", at_ms(301_000)), at_ms(1_000), JobPlan.default_policy)
	later.available == at_ms(301_000) and later == exact
}

expect JobPlan.Signal.parse("") == Err(InvalidSignal) and JobPlan.Stage.parse("") == Err(InvalidStage)
expect JobPlan.Signal.parse(Str.repeat("s", 129)) == Err(InvalidSignal) and JobPlan.Stage.parse(Str.repeat("s", 129)) == Err(InvalidStage)
expect JobPlan.Signal.parse(Str.repeat("s", 128)).map_ok(JobPlan.Signal.to_str) == Ok(Str.repeat("s", 128))
expect JobPlan.Stage.parse("ship").map_ok(JobPlan.Stage.to_str) == Ok("ship") and JobPlan.Signal.parse("paid").map_ok(JobPlan.Signal.to_str) == Ok("paid")
expect JobPlan.Stage.parse("ship") == Ok("ship") and JobPlan.Stage.parse("ship") != Ok("pack")

expect {
	named = |stage|
		match stage {
			"fetch" => "first"
			"ship" => "second"
			_ => "other"
		}
	[JobPlan.Stage.parse("fetch"), JobPlan.Stage.parse("ship"), JobPlan.Stage.parse("pack")].map(|s| s.map_ok(named)) == [Ok("first"), Ok("second"), Ok("other")]
}

expect JobPlan.target({ id: "a", trace: "t", stage: "fetch", input: "", attempt: 3, generation: 2 }, DeferUntil(at_ms(90)), at_ms(5), JobPlan.default_policy) == { state: Pending, stage: "fetch", available: at_ms(90), waiting: Ready, attempt: 2, error: None }

expect [Ready, For("paid")].all(|waiting| JobPlan.parse_wait_key(JobPlan.wait_key(waiting)) == Ok(waiting))
expect JobPlan.parse_wait_key("paid") == Err(UnknownWait) and JobPlan.parse_wait_key("sig/") == Err(UnknownWait)
