import Activity
import Host

## A typed workflow registered with a native worker.
Workflow :: { name : Str, run! : Str => Try(Str, Error) }.{
	Error : [Suspend, Failed]

	## Register a linear handler. JSON input and output types come from its signature.
	define = |name, handler!| Workflow.{
		name,
		run!: |raw| {
			input = Json.parse(raw) ? |_| Failed
			call! : _ => Try(_, Error)
			call! = handler!
			result = call!(input)?
			Json.to_str_try(result).map_err(|_| Failed)
		},
	}

	## Schedule a typed activity, or one child execution with its own history.
	run! : Activity(input, output), input => Try(output, Error)
	run! = |activity, input| {
		results = parallel!(activity, [input], 1)?
		results.first().map_err(|_| Failed)
	}

	child! : Activity(input, output), input => Try(output, Error)
	child! = |activity, input| {
		raw = activity.encode(input) ? |_| Failed
		_ = submit!(6, Json.to_str({ name: activity.name(), attempts: activity.attempts(), raw }))?
		activity.decode(read!(Host.read!)?).map_err(|_| Failed)
	}

	## Return results in input order. Empty batches start no work.
	parallel! : Activity(input, output), List(input), U64 => Try(List(output), Error)
	parallel! = |activity, inputs, concurrency| {
		width : U64
		width = concurrency
		if width < 1 or width > 32 or inputs.len() > 128 {
			return Err(Failed)
		}
		if inputs.is_empty() {
			return Ok([])
		}
		args = inputs.map_try(|input| activity.encode(input)) ? |_| Failed
		_ = submit!(4, Json.to_str({ name: activity.name(), attempts: activity.attempts(), args, width }))?
		values : List(Str)
		values = Json.parse(read!(Host.read!)?) ? |_| Failed
		if values.len() != inputs.len() {
			return Err(Failed)
		}
		values.map_try(|value| activity.decode(value)).map_err(|_| Failed)
	}

	sleep! : U64 => Try({}, Error)
	sleep! = |millis| {
		if millis == 0 {
			return Ok({})
		}
		_ = submit!(5, Json.to_str(millis))?
		Ok({})
	}

	## Publish a JSON value under a workflow event key.
	set_event! = |event_key, value| {
		key : Str
		key = event_key
		payload = Json.to_str_try({ key, value }) ? |_| Failed
		status = submit!(1, payload)?
		if status == 0 {
			Ok({})
		} else {
			Err(Failed)
		}
	}

	## Wait for a string message on a topic or a durable timeout.
	receive! : Str, U64 => Try([Received(Str), TimedOut], Error)
	receive! = |topic, timeout_seconds| {
		status = submit!(2, Json.to_str({ topic, timeout_seconds }))?
		match status {
			0 => Ok(Received(read!(Host.read!)?))
			3 => Ok(TimedOut)
			_ => Err(Failed)
		}
	}

	## Dispatch one replay by wire name. The native host supplies inputs and commits operations.
	dispatch! : List(Workflow) => Try({}, Error)
	dispatch! = |workflows| {
		name = read!(Host.name!)?
		match workflows.keep_if(|definition| definition.name == name) {
			[definition] => {
				raw = read!(Host.read!)?
				result = (definition.run!)(raw)?
				status = submit!(3, result)?
				if status == 0 {
					Ok({})
				} else {
					Err(Failed)
				}
			}
			_ => Err(Failed)
		}
	}
}

read! : (U64 => U16) => Try(Str, Workflow.Error)
read! = |byte_at!| {
	var $bytes = []
	while $bytes.len() <= limit {
		byte = byte_at!($bytes.len())
		if byte == 256 {
			return Str.from_utf8($bytes).map_err(|_| Failed)
		}
		if byte > 255 or $bytes.len() == limit {
			return Err(Failed)
		}
		$bytes = $bytes.append(byte.to_u8_wrap())
	}
	Err(Failed)
}

submit! : U8, Str => Try(U8, Workflow.Error)
submit! = |operation, payload| {
	bytes = payload.to_utf8()
	if bytes.len() > limit {
		return Err(Failed)
	}
	for byte in bytes {
		if Host.write!(byte) != 0 {
			return Err(Failed)
		}
	}
	status = Host.submit!(operation)
	match status {
		0 | 3 => Ok(status)
		1 => Err(Suspend)
		_ => Err(Failed)
	}
}

limit : U64
limit = 1048576
