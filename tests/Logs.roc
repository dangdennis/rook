import Check
import Client
import Server

Logs :: [].{

	## The HTTP logs of a failing route, an unknown path and an unavailable service.
	run! : {} => Try({}, Str)
	run! = |{}| {
		logs!()?
		Check.say!("Passed the HTTP logs.")
	}
}

Event : {
	event : Str,
	method : Str,
	status : U16,
	route : Try(Str, [Missing]),
	request_id : Str,
	duration_micros : Try(U64, [Missing]),
	error_code : Try(Str, [Missing]),
}

logs! = || {
	(_, log) = Server.logged!(
		".build/http-logs",
		[],
		|port| {
			failed = Client.request!(port, "GET", "/user/private-id?token=private-query", "", [("X-Request-Id", "r1"), ("Cookie", "private-cookie")])?
			Check.that!("a failing route is 500 with its request id", failed.status == 500 and Client.header(failed, "X-Request-Id") == Ok("r1"), Str.inspect(failed))?
			Check.that!("an unknown path is 404", Client.get!(port, "/private-missing")?.status == 404, "")?
			Check.that!("an unavailable service is 503", Client.get!(port, "/busy")?.status == 503, "")
		},
	)?
	Check.that!("the log keeps private values out", !log.contains("private-"), log)?
	events : List(Event)
	events = log.split_on("\n").keep_if(|line| line.starts_with("{")).map_try(|line| Json.parse(line).map_err(|_| "Not an event: ${line}"))?
	accesses = events.keep_if(|e| e.event == "http.access" and e.status == 500)
	failures = events.keep_if(|e| e.event == "http.error" and e.status == 500)
	match (accesses, failures) {
		([access], [failure]) => {
			Check.that!("the failure repeats its access event with an error code", failure == { ..access, event: "http.error", duration_micros: Err(Missing), error_code: Ok("user_lookup_failed") }, Str.inspect((access, failure)))?
			Check.that!("the access event names the route and request id", access.route == Ok("/user/:id") and access.request_id == "r1", Str.inspect(access))?
			Check.that!("the edge's access event has the duration", access.duration_micros.is_ok(), Str.inspect(access))?
		}
		_ => return Err("not ok - one access and one error event for the 500: ${log}")
	}
	Check.that!("a 404 names no route", events.any(|e| e.status == 404 and e.route == Err(Missing)), log)?
	Check.that!("the 503 names its error and route", events.any(|e| e.error_code == Ok("service_unavailable") and e.route == Ok("/busy")), log)
}
