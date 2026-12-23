import Host

## Durable workflow client for the native DBOS platform.
Dbos :: [].{
	Workflow : { id : Str, name : Str, queue : Str, application : Str }

	Message : { id : Str, workflow_id : Str, topic : Str }

	Error : [InvalidInput, Configuration, Unavailable, Busy, TimedOut, OutcomeUnknown, Protocol]

	Status : [Missing, Pending, Enqueued, Delayed, Succeeded, Failed, Cancelled, RecoveryExhausted]

	## Enqueue portable positional arguments. Reuse the workflow ID on retry.
	enqueue! : Workflow, List(_) => Try(Str, Error)
	enqueue! = |workflow, args| {
		encoded = Json.to_str_try(args) ? |_| InvalidInput
		request = Json.to_str({ op: "enqueue", work: workflow, args: encoded })
		call!(request)
	}

	## Send a portable value. Reuse the message ID on retry.
	send! : Message, _ => Try({}, Error)
	send! = |destination, value| {
		encoded = Json.to_str_try(value) ? |_| InvalidInput
		request = Json.to_str({ op: "send", message: destination, value: encoded })
		_ = call!(request)?
		Ok({})
	}

	## Look up one workflow without waiting for completion.
	status! : Str => Try(Status, Error)
	status! = |id| {
		value = call!(Json.to_str({ op: "status", id }))?
		match value {
			"MISSING" => Ok(Missing)
			"PENDING" => Ok(Pending)
			"ENQUEUED" => Ok(Enqueued)
			"DELAYED" => Ok(Delayed)
			"SUCCESS" => Ok(Succeeded)
			"ERROR" => Ok(Failed)
			"CANCELLED" => Ok(Cancelled)
			"MAX_RECOVERY_ATTEMPTS_EXCEEDED" => Ok(RecoveryExhausted)
			_ => Err(Protocol)
		}
	}
}

call! : Str => Try(Str, Dbos.Error)
call! = |request| {
	if request.count_utf8_bytes() > 65536 {
		return Err(InvalidInput)
	}
	reply : { status : Str, value : Str }
	reply = Json.parse(Host.dbos_call!(request)) ? |_| Protocol
	match reply.status {
		"ok" => Ok(reply.value)
		"InvalidInput" => Err(InvalidInput)
		"Configuration" => Err(Configuration)
		"Unavailable" => Err(Unavailable)
		"Busy" => Err(Busy)
		"TimedOut" => Err(TimedOut)
		"OutcomeUnknown" => Err(OutcomeUnknown)
		_ => Err(Protocol)
	}
}
