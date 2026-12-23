import http.Request
import http.Response
import rook.Instant
import rook.Io

## Export spans over OTLP/HTTP JSON.
Trace :: [].{

	Span : { trace_id : Str, span_id : Str, name : Str, start : Instant, end : Instant }

	## 1 to 128 finished spans of one service, for a trusted collector.
	Export : { collector : Str, service : Str, spans : List(Span) }

	request : Export -> Try(Request, [InvalidSpan])
	request = |{ collector, service, spans }| {
		if service.is_empty() or service.count_utf8_bytes() > 256 or spans.is_empty() or spans.len() > 128 or spans.any(|s| !valid_id(s.trace_id, 32) or !valid_id(s.span_id, 16) or s.start.to_unix_nanos() < 0 or s.end < s.start or s.name.is_empty() or s.name.count_utf8_bytes() > 256) {
			return Err(InvalidSpan)
		}
		encoded = spans.map(|s| { traceId: s.trace_id, spanId: s.span_id, name: s.name, startTimeUnixNano: unix_nanos(s.start), endTimeUnixNano: unix_nanos(s.end), kind: 1.U8 })
		data = { resourceSpans: [{ resource: { attributes: [{ key: "service.name", value: { stringValue: service } }] }, scopeSpans: [{ scope: { name: "rook" }, spans: encoded }] }] }
		Ok(Request.from_method(POST).with_uri(collector).add_header("Content-Type", "application/json").with_body(Json.to_str(data).to_utf8()))
	}

	## Give `io.send!` a short timeout, such as 1.5 seconds, so that a slow collector
	## cannot hold up the app.
	export! : Io, Export => Try(List(U8), [InvalidSpan, Transport, Rejected(U16)])
	export! = |io, batch| {
		req = request(batch)?
		send! = io.send!
		res = send!(req)?
		status = Response.status(res)
		if status == 200 {
			Ok(Response.body(res))
		} else {
			Err(Rejected(status))
		}
	}
}

valid_id : Str, U64 -> Bool
valid_id = |id, size| id.count_utf8_bytes() == size and id.to_utf8().any(|c| c != '0') and id.to_utf8().all(|c| (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f'))

expect valid_id("0123456789abcdef", 16) and !valid_id("0000000000000000", 16) and !valid_id("0123456789ABCDEF", 16) and !valid_id("0123456789abcde", 16)

unix_nanos : Instant -> Str
unix_nanos = |at| at.to_unix_nanos().to_str()

span : Trace.Span
span = { name: "orders.read", trace_id: "11111111111111111111111111111111", span_id: "2222222222222222", start: Instant.from_unix_millis(10), end: Instant.from_unix_millis(11) }

expect
	match Trace.request({ collector: "http://127.0.0.1:4318/v1/traces", service: "shop", spans: [span] }) {
		Ok(req) => {
			body = Str.from_utf8_lossy(req.body())
			req.uri() == "http://127.0.0.1:4318/v1/traces" and body.contains("\"startTimeUnixNano\":\"10000000\"") and body.contains("\"endTimeUnixNano\":\"11000000\"")
		}
		Err(_) => False
	}

expect Trace.request({ collector: "http://localhost", service: "shop", spans: [{ ..span, end: Instant.from_unix_millis(9) }] }).is_err()
expect Trace.request({ collector: "http://localhost", service: "shop", spans: [{ ..span, start: Instant.from_unix_millis(-1) }] }).is_err()
expect Trace.request({ collector: "http://localhost", service: "", spans: [span] }).is_err()

expect
	match Trace.request({ collector: "http://localhost", service: "shop", spans: [{ ..span, start: Instant.from_unix_nanos(1_700_000_000_000_000_001), end: Instant.from_unix_nanos(1_700_000_000_000_000_999) }] }) {
		Ok(req) => {
			body = Str.from_utf8_lossy(req.body())
			body.contains("\"startTimeUnixNano\":\"1700000000000000001\"") and body.contains("\"endTimeUnixNano\":\"1700000000000000999\"")
		}
		Err(_) => False
	}
