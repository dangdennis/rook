app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	temporal: "../../libraries/rook-temporal/main.roc",
}

import pf.Env
import pf.Http
import pf.Server
import pf.Sleep
import pf.Stdout
import pf.UnixTime
import rook.Instant
import rook.Io
import rook.Url
import temporal.Temporal
import temporal.TemporalWorker
import temporal.Workflow

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	mode = Env.var_str!("ROOK_TEMPORAL_ACTION") ?? ""
	match run!(mode) {
		Ok(message) => {
			_ = Stdout.line!(message)
			Err(Exit(0))
		}
		Err(detail) => {
			_ = Stdout.line!(detail)
			Err(Exit(1))
		}
	}
}

run! : Str => Try(Str, Str)
run! = |mode| {
	base = Url.parse(Env.var_str!("TEMPORAL_HTTP") ?? "http://127.0.0.1:7243") ? |_| "invalid TEMPORAL_HTTP"
	namespace = Env.var_str!("TEMPORAL_NAMESPACE") ?? "default"
	queue = "rook-approval"
	request_id! = || Env.var_str!("REQUEST_ID").map_err(|_| "Provide a stable REQUEST_ID for start or signal.")
	id = Env.var_str!("WORKFLOW_ID") ?? "example-approval"
	client = { base, namespace }
	io = Io.{
		send!: |request| Http.send_with!(request, Http.default_config.with_timeout_millis(5000).with_max_response_bytes(1_048_576)).map_err(|_| Transport),
		sleep!: |pause| Sleep.millis!(pause.to_millis().to_u64_try() ?? 0),
		now!: || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch()),
	}
	args : List(Str)
	args = []
	match mode {
		"start" => {
			started = Temporal.start!(io, client, { workflow_id: id, workflow_type: "AwaitApproval", queue, request_id: request_id!()?, input: [{ document_id: id }] }) ? |e| Str.inspect(e)
			Ok(started)
		}
		"signal" => {
			name = Env.var_str!("SIGNAL_NAME") ?? "approve"
			Temporal.signal!(io, client, { workflow_id: id, signal_name: name, request_id: request_id!()?, input: args }) ? |e| Str.inspect(e)
			Ok("signaled")
		}
		"describe" => {
			info = Temporal.describe!(io, client, id) ? |e| Str.inspect(e)
			Ok(Str.inspect(info.status))
		}
		"work" => {
			state = TemporalWorker.run_once!({ namespace, queue }, decide) ? |e| Str.inspect(e)
			Ok(Str.inspect(state))
		}
		"activity" => {
			state = TemporalWorker.activity_once!({ namespace, queue }, record_approval!) ? |e| Str.inspect(e)
			Ok(Str.inspect(state))
		}
		"serve-approval" => serve_approval!({ namespace, queue })
		_ => Err("Set ROOK_TEMPORAL_ACTION to start, signal, describe, work, activity or serve-approval.")
	}
}

serve_approval! : TemporalWorker.Config => Try(Str, Str)
serve_approval! = |config| {
	var $activity = Bool.False
	var $completed = Bool.False
	while !$completed {
		state = if $activity {
			TemporalWorker.activity_once!(config, record_approval!) ? |error| Str.inspect(error)
		} else {
			TemporalWorker.run_once!(config, decide) ? |error| Str.inspect(error)
		}
		match state {
			Idle => {}
			Completed => {
				$completed = Bool.True
			}
			Failed | ActivityFailed => return Err(Str.inspect(state))
			Waiting | Scheduled | ActivityCompleted => {
				Stdout.line!(Str.inspect(state)) ? |_| "Could not write worker status"
				$activity = state == Scheduled
			}
		}
	}
	Ok("Completed")
}

decide : Str, Workflow -> Try(Workflow, Workflow.Error)
decide = |name, flow| match name {
	"AwaitApproval" => flow.signal("approve")?.activity({ id: "receipt", name: "RecordApproval" })
	_ => Err(UnknownWorkflow)
}

record_approval! : TemporalWorker.Activity => Try({}, Str)
record_approval! = |activity| {
	if activity.name != "RecordApproval" {
		return Err("Unknown activity")
	}
	_ = Stdout.line!("record-approval ${activity.run_id}/${activity.id}")
	Ok({})
}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_request, _context| Err(ServerErr("No listener"))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_reason, _context| Ok({})
