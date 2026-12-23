import pf.Env
import pf.Monotonic
import Check
import Client
import Server
import Tool
import Value

Temporal :: [].{
	run! : Str => Try({}, Str)
	run! = |relative| {
		example = absolute!(relative)?
		_ = Server.run!("temporal", ["--version"], [], 30) ? |_| "Install the Temporal CLI, then run this again."
		repetitions = match Env.var_str!("ROOK_TEMPORAL_SAMPLES") {
			Ok(text) => U64.from_str(text) ?? 0
			Err(_) => 1
		}
		if repetitions < 1 or repetitions > 100 {
			return Err("ROOK_TEMPORAL_SAMPLES must be 1 through 100")
		}
		http = Server.free_port!()?
		grpc = Server.free_port!()?
		Tool.scratch!(
			|dir| {
				log = "${dir}/temporal.log"
				server = Server.launch!("temporal", ["server", "start-dev", "--headless", "--ip", "127.0.0.1", "--port", grpc.to_str(), "--http-port", http.to_str()], [], log)?
				result = workflows!(example, http, grpc, repetitions, server)
				_ = Server.halt!(server, 10)
				match result {
					Ok(summary) => Check.say!(summary)
					Err(message) => Err("${message}\n--- the dev server printed:\n${Tool.read!(log) ?? ""}")
				}
			},
		)
	}
}

absolute! = |relative| {
	cwd = Env.cwd!() ? |_| "No working directory"
	Ok(if (relative.starts_with("/")) relative else "${cwd.display()}/${relative}")
}

workflows! = |example, http, grpc, repetitions, server| {
	Server.wait_for!(
		15,
		"Temporal to become ready",
		|| {
			if server.poll!() != Ok(Running) {
				return Err("The dev server exited before accepting connections")
			}
			reply = Client.get!(http, "/api/v1/namespaces/default")
			Ok(
				match reply {
					Ok(answer) => answer.status >= 200 and answer.status < 400
					Err(_) => Bool.False
				},
			)
		},
	)?
	var $samples = []
	var $events = 0
	for _ in List.repeat(0, repetitions) {
		workflow = "rook-${uuid!()?}"
		env = [
			("TEMPORAL_HTTP", "http://127.0.0.1:${http.to_str()}"),
			("ROOK_TEMPORAL_ENDPOINT", "http://127.0.0.1:${grpc.to_str()}"),
			("TEMPORAL_NAMESPACE", "default"),
			("WORKFLOW_ID", workflow),
		]
		(samples, events) = approval!(example, env, http, workflow)?
		$samples = $samples.concat(samples)
		$events = events
	}
	Ok(summary(environment!(), repetitions, $events, $samples))
}

approval! = |example, env, http, workflow| {
	request = uuid!()?
	(run, first) = action!(example, env, "start", [("REQUEST_ID", request)])?
	Check.that!("start prints a run id", is_uuid(run), run)?
	irrelevant = uuid!()?
	approve = uuid!()?
	signal = |name, id| ("signal", [("SIGNAL_NAME", name), ("REQUEST_ID", id)], "signaled")
	steps = [
		("start", [("REQUEST_ID", request)], run),
		("work", [], "Waiting"),
		("describe", [], "Running"),
		signal("irrelevant", irrelevant),
		signal("irrelevant", irrelevant),
		("work", [], "Waiting"),
		signal("approve", approve),
		signal("approve", approve),
		("work", [], "Scheduled"),
		("activity", [], "record-approval ${run}/receipt\nActivityCompleted"),
		("work", [], "Completed"),
		("describe", [], "Completed"),
	]
	var $samples = [first]
	for (name, extra, expected) in steps {
		(printed, sample) = action!(example, env, name, extra)?
		$samples = $samples.append(sample)
		Check.that!("${name} prints ${expected.replace_each("\n", ", ")}", printed == expected, printed)?
	}
	reply = Client.get!(http, "/api/v1/namespaces/default/workflows/${workflow}/history")?
	Check.that!("the history answers", reply.status == 200, reply.body)?
	document = Value.parse(reply.body)?
	for (name, ok) in history_checks(document, run, workflow) {
		Check.that!(name, ok, reply.body)?
	}
	Ok(($samples, Value.items(Value.at(document, ["history", "events"]) ?? document).len()))
}

action! = |example, env, name, extra| {
	started = Monotonic.now!()
	output = Server.run!(example, [], env.concat([("ROOK_TEMPORAL_ACTION", name)]).concat(extra), 75)?
	elapsed = Monotonic.elapsed!(started).to_nanos()
	printed = Str.from_utf8_lossy(output.stdout_bytes)
	if output.status != Exited(0) {
		return Err("${name} returned ${Str.inspect(output.status)}: ${printed} ${Str.from_utf8_lossy(output.stderr_bytes)}")
	}
	Ok((printed.trim(), (name, elapsed)))
}

history_checks : Value, Str, Str -> List((Str, Bool))
history_checks = |document, run, workflow| {
	events = Value.items(Value.at(document, ["history", "events"]) ?? document)
	of = |kind| events.keep_if(|event| Value.text_at(event, ["eventType"]) == "EVENT_TYPE_${kind}")
	one = |kind|
		match of(kind) {
			[event] => Ok(event)
			_ => Err(NotOne)
		}
	found = |result|
		match result {
			Ok(_) => Bool.True
			Err(_) => Bool.False
		}
	field = |result, path|
		match result {
			Ok(event) => Value.at(event, path) ?? event
			Err(_) => document
		}
	refers = |a, a_path, b, b_path|
		match (a, b) {
			(Ok(x), Ok(y)) =>
				match (Value.at(x, a_path), Value.at(y, b_path)) {
					(Ok(p), Ok(q)) => Value.same(p, q)
					_ => Bool.False
				}
			_ => Bool.False
		}
	start = one("WORKFLOW_EXECUTION_STARTED")
	scheduled = one("ACTIVITY_TASK_SCHEDULED")
	started = one("ACTIVITY_TASK_STARTED")
	completed = one("ACTIVITY_TASK_COMPLETED")
	activity = field(scheduled, ["activityTaskScheduledEventAttributes"])
	[
		("the workflow started once", found(start)),
		("from the first run", Value.matches(field(start, ["workflowExecutionStartedEventAttributes"]), ["originalExecutionRunId"], Json.to_str(run))),
		("with its document as input", Value.matches(field(start, ["workflowExecutionStartedEventAttributes"]), ["input"], "[{\"document_id\": ${Json.to_str(workflow)}}]")),
		("each signal is recorded once", of("WORKFLOW_EXECUTION_SIGNALED").map(|event| Value.text_at(event, ["workflowExecutionSignaledEventAttributes", "signalName"])) == ["irrelevant", "approve"]),
		("four workflow tasks completed", of("WORKFLOW_TASK_COMPLETED").len() == 4),
		("one activity was scheduled, started and completed", found(scheduled) and found(started) and found(completed)),
		("it is RecordApproval with id receipt", Value.text_at(activity, ["activityType", "name"]) == "RecordApproval" and Value.text_at(activity, ["activityId"]) == "receipt"),
		("its start refers to its scheduling", refers(started, ["activityTaskStartedEventAttributes", "scheduledEventId"], scheduled, ["eventId"])),
		("its completion refers to both", refers(completed, ["activityTaskCompletedEventAttributes", "scheduledEventId"], scheduled, ["eventId"]) and refers(completed, ["activityTaskCompletedEventAttributes", "startedEventId"], started, ["eventId"])),
		("the workflow completed last", Value.text_at(events.last() ?? document, ["eventType"]) == "EVENT_TYPE_WORKFLOW_EXECUTION_COMPLETED"),
	]
}

uuid! : () => Try(Str, Str)
uuid! = || {
	digits = Tool.random_hex!(2)?.to_utf8()
	part = |start, len| Str.from_utf8_lossy(digits.sublist({ start, len }))
	variant = Str.from_utf8_lossy(["89ab".to_utf8().get(((digits.get(16) ?? 0) % 4).to_u64()) ?? '8'])
	Ok("${part(0, 8)}-${part(8, 4)}-4${part(13, 3)}-${variant}${part(17, 3)}-${part(20, 12)}")
}

is_uuid : Str -> Bool
is_uuid = |text| {
	groups = text.split_on("-")
	groups.map(|group| group.count_utf8_bytes()) == [8, 4, 4, 4, 12] and groups.all(|group| group.to_utf8().all(|c| (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f')))
}

environment! = || {
	match Server.run!("uname", ["-s", "-r", "-m"], [], 10) {
		Ok(output) => Str.join_with(Str.from_utf8_lossy(output.stdout_bytes).trim().split_on(" "), "-")
		Err(_) => "unknown"
	}
}

summary : Str, U64, U64, List((Str, U64)) -> Str
summary = |environment, runs, events, samples| {
	actions = samples.fold([], |seen, (name, _)| if (seen.contains(name)) seen else seen.append(name))
	stats = actions.map(
		|name| {
			values = samples.keep_if(|(action, _)| action == name).map(|(_, nanos)| nanos).sort()
			n = values.len()
			middle = (n - 1) // 2
			median = if (n % 2 == 1) values.get(middle) ?? 0 else ((values.get(middle) ?? 0) + (values.get(middle + 1) ?? 0)) // 2
			high = values.get(((n * 95 + 99) // 100).max(1) - 1) ?? 0
			"    ${Json.to_str(name)}: {\n      \"n\": ${n.to_str()},\n      \"p50\": ${millis(median)},\n      \"p95\": ${millis(high)}\n    }"
		},
	)
	includes = "Fresh Roc process per action and a local Temporal server. Workers use native gRPC."
	"{\n  \"environment\": ${Json.to_str(environment)},\n  \"workflow_runs\": ${runs.to_str()},\n  \"history_events_per_run\": ${events.to_str()},\n  \"includes\": ${Json.to_str(includes)},\n  \"action_ms\": {\n${Str.join_with(stats, ",\n")}\n  }\n}"
}

millis : U64 -> Str
millis = |nanos| {
	hundredths = (nanos + 5_000) // 10_000
	whole = (hundredths // 100).to_str()
	cents = hundredths % 100
	if cents == 0 {
		"${whole}.0"
	} else if cents % 10 == 0 {
		"${whole}.${(cents // 10).to_str()}"
	} else if cents < 10 {
		"${whole}.0${cents.to_str()}"
	} else {
		"${whole}.${cents.to_str()}"
	}
}

expect millis(12_000_000) == "12.0"
expect millis(12_300_000) == "12.3"
expect millis(12_345_000) == "12.35"
expect millis(12_049_000) == "12.05"
expect is_uuid("0f8e2a4c-1b3d-4e5f-9a7b-0c1d2e3f4a5b")
expect !is_uuid("0f8e2a4c1b3d4e5f9a7b0c1d2e3f4a5b")
expect !is_uuid("0F8E2A4C-1B3D-4E5F-9A7B-0C1D2E3F4A5B")
expect summary("Linux", 1, 9, [("start", 2_000_000), ("work", 1_000_000), ("start", 4_000_000)]).contains("\"start\": {\n      \"n\": 2,\n      \"p50\": 3.0,\n      \"p95\": 4.0\n    }")

sample_history =
	\\{"history": {"events": [
	\\  {"eventId": "1", "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED", "workflowExecutionStartedEventAttributes": {"originalExecutionRunId": "r1", "input": [{"document_id": "w1"}]}},
	\\  {"eventId": "2", "eventType": "EVENT_TYPE_WORKFLOW_TASK_COMPLETED"},
	\\  {"eventId": "3", "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_SIGNALED", "workflowExecutionSignaledEventAttributes": {"signalName": "irrelevant"}},
	\\  {"eventId": "4", "eventType": "EVENT_TYPE_WORKFLOW_TASK_COMPLETED"},
	\\  {"eventId": "5", "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_SIGNALED", "workflowExecutionSignaledEventAttributes": {"signalName": "approve"}},
	\\  {"eventId": "6", "eventType": "EVENT_TYPE_WORKFLOW_TASK_COMPLETED"},
	\\  {"eventId": "7", "eventType": "EVENT_TYPE_ACTIVITY_TASK_SCHEDULED", "activityTaskScheduledEventAttributes": {"activityId": "receipt", "activityType": {"name": "RecordApproval"}}},
	\\  {"eventId": "8", "eventType": "EVENT_TYPE_ACTIVITY_TASK_STARTED", "activityTaskStartedEventAttributes": {"scheduledEventId": "7"}},
	\\  {"eventId": "9", "eventType": "EVENT_TYPE_ACTIVITY_TASK_COMPLETED", "activityTaskCompletedEventAttributes": {"scheduledEventId": "7", "startedEventId": "8"}},
	\\  {"eventId": "10", "eventType": "EVENT_TYPE_WORKFLOW_TASK_COMPLETED"},
	\\  {"eventId": "11", "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_COMPLETED"}
	\\]}}

failures : Str -> List(Str)
failures = |text|
	match Value.parse(text) {
		Ok(document) => history_checks(document, "r1", "w1").keep_if(|(_, ok)| !ok).map(|(name, _)| name)
		Err(message) => [message]
	}

expect failures(sample_history) == []
expect failures(sample_history.replace_each("\"startedEventId\": \"8\"", "\"startedEventId\": \"7\"")) == ["its completion refers to both"]
expect failures(sample_history.replace_each("\"approve\"", "\"irrelevant\"")) == ["each signal is recorded once"]
expect failures(sample_history.replace_each("\"document_id\": \"w1\"", "\"document_id\": \"w2\"")) == ["with its document as input"]
expect failures(sample_history.replace_each("{\"eventId\": \"10\", \"eventType\": \"EVENT_TYPE_WORKFLOW_TASK_COMPLETED\"},", "")) == ["four workflow tasks completed"]
