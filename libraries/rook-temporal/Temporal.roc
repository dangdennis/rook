import http.Request
import rook.JsonValue
import rook.Io
import rook.Url

## Start, signal and describe workflows through Temporal's HTTP API at a trusted URL.
## Reuse a request id when retrying a start or a signal. `io.send!` can limit answers to
## 1 MiB.
Temporal :: [].{
	Client : { base : Url, namespace : Str }

	Error : [InvalidIdentifier, InvalidInput, Transport, Rejected(U16), InvalidResponse]

	Start(arg) : { workflow_id : Str, workflow_type : Str, queue : Str, request_id : Str, input : List(arg) }

	Signal(arg) : { workflow_id : Str, signal_name : Str, request_id : Str, input : List(arg) }

	Status : [Unspecified, Running, Completed, Failed, Canceled, Terminated, ContinuedAsNew, TimedOut, Paused, Other(Str)]

	Execution : { status : Status, run_id : Str }

	start! : Io, Client, Start(_) => Try(Str, Error)
	start! = |io, client, request| {
		url = workflow_url(client, request.workflow_id)?
		if request.workflow_type.is_empty() or request.queue.is_empty() or request.request_id.is_empty() {
			return Err(InvalidIdentifier)
		}
		body = Json.to_str_try({
			workflowType: { name: request.workflow_type },
			taskQueue: { name: request.queue },
			requestId: request.request_id,
			input: request.input,
		}) ? |_| InvalidInput
		raw = send!(io, json_post(url, body))?
		start_result(raw)
	}

	signal! : Io, Client, Signal(_) => Try({}, Error)
	signal! = |io, client, request| {
		url = workflow_url(client, request.workflow_id)?
		if !valid_segment(request.signal_name) or request.request_id.is_empty() {
			return Err(InvalidIdentifier)
		}
		body = Json.to_str_try({ requestId: request.request_id, input: request.input }) ? |_| InvalidInput
		_ = send!(io, json_post("${url}/signal/${request.signal_name}", body))?
		Ok({})
	}

	## Read the run id and status. `Other` keeps statuses this client does not know.
	describe! : Io, Client, Str => Try(Execution, Error)
	describe! = |io, client, workflow_id| {
		url = workflow_url(client, workflow_id)?
		raw = send!(io, Request.from_method(GET).with_uri(url))?
		describe_result(raw)
	}
}

checked_id : Str -> Try(Str, Temporal.Error)
checked_id = |id| if id.trim().is_empty() {
	Err(InvalidResponse)
} else {
	Ok(id)
}

start_result : Str -> Try(Str, Temporal.Error)
start_result = |raw| {
	result : Try({ runId : Str }, _)
	result = JsonValue.parse_typed(raw)
	value = result ? |_| InvalidResponse
	checked_id(value.runId)
}

describe_result : Str -> Try(Temporal.Execution, Temporal.Error)
describe_result = |raw| {
	result : Try({ workflowExecutionInfo : { status : Str, execution : { runId : Str } } }, _)
	result = JsonValue.parse_typed(raw)
	value = result ? |_| InvalidResponse
	info = value.workflowExecutionInfo
	run_id = checked_id(info.execution.runId)?
	Ok({ run_id, status: workflow_status(info.status) })
}

workflow_status : Str -> Temporal.Status
workflow_status = |value| match value {
	"WORKFLOW_EXECUTION_STATUS_UNSPECIFIED" => Unspecified
	"WORKFLOW_EXECUTION_STATUS_RUNNING" => Running
	"WORKFLOW_EXECUTION_STATUS_COMPLETED" => Completed
	"WORKFLOW_EXECUTION_STATUS_FAILED" => Failed
	"WORKFLOW_EXECUTION_STATUS_CANCELED" => Canceled
	"WORKFLOW_EXECUTION_STATUS_TERMINATED" => Terminated
	"WORKFLOW_EXECUTION_STATUS_CONTINUED_AS_NEW" => ContinuedAsNew
	"WORKFLOW_EXECUTION_STATUS_TIMED_OUT" => TimedOut
	"WORKFLOW_EXECUTION_STATUS_PAUSED" => Paused
	_ => Other(value)
}

## Segments have only letters, digits, `-` and `_`, so they need no escaping.
workflow_url : Temporal.Client, Str -> Try(Str, Temporal.Error)
workflow_url = |client, id| {
	if !valid_segment(client.namespace) or !valid_segment(id) {
		return Err(InvalidIdentifier)
	}
	base = "${client.base.origin().to_str()}${client.base.path().drop_suffix("/")}"
	Ok("${base}/api/v1/namespaces/${client.namespace}/workflows/${id}")
}

valid_segment : Str -> Bool
valid_segment = |s| !s.is_empty() and s.count_utf8_bytes() <= 255 and s.to_utf8().all(segment_byte)

segment_byte : U8 -> Bool
segment_byte = |b|
	(b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '-' or b == '_'

json_post = |url, body| Request.from_method(POST).with_uri(url).add_header("content-type", "application/json").with_body(Str.to_utf8(body))

send! : Io, Request.Request => Try(Str, Temporal.Error)
send! = |io, request| {
	send_request! = io.send!
	res = send_request!(request)?
	if res.status() < 200 or res.status() >= 300 {
		return Err(Rejected(res.status()))
	}
	text = Str.from_utf8(res.body()) ? |_| InvalidResponse
	Ok(text)
}

expect start_result("{\"runId\":\"run-1\"}") == Ok("run-1")
expect start_result("{\"runId\":\"\"}") == Err(InvalidResponse)
expect describe_result("{\"workflowExecutionInfo\":{\"status\":\"WORKFLOW_EXECUTION_STATUS_RUNNING\",\"execution\":{\"runId\":\" \"}}}") == Err(InvalidResponse)
expect describe_result("{\"workflowExecutionInfo\":{\"status\":\"WORKFLOW_EXECUTION_STATUS_PAUSED\",\"execution\":{\"runId\":\"run-1\"}}}") == Ok({ run_id: "run-1", status: Paused })
expect workflow_status("WORKFLOW_EXECUTION_STATUS_FUTURE") == Other("WORKFLOW_EXECUTION_STATUS_FUTURE")

expect {
	base = Url.parse("http://127.0.0.1:7243/") ?? crash "a URL"
	nested = Url.parse("https://temporal.example/frontend/?x=1") ?? crash "a URL"
	workflow_url({ base, namespace: "default" }, "order-1") == Ok("http://127.0.0.1:7243/api/v1/namespaces/default/workflows/order-1")
		and workflow_url({ base: nested, namespace: "default" }, "order-1") == Ok("https://temporal.example/frontend/api/v1/namespaces/default/workflows/order-1")
		and workflow_url({ base, namespace: "default" }, "order/1") == Err(InvalidIdentifier)
}
